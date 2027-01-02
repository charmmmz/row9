"""Background recognition of real torrent files, independent of transfer and UI polling."""
import hashlib
import json
import os
import time
from dataclasses import dataclass, field
from pathlib import PurePosixPath

from sqlalchemy.orm import Session

import log
from app.activity import ActivityLog, Task, SHARED, hash_media, merge_media, optional
from app.db.models import DOWNLOADMEDIAIDENTITY, DownloadFileIdentity
from app.download_media_identity import info_hash, tmdb_key
from app.download_state import torrent_fields, torrent_state
from app.torrent_recognition import public_media, recognition_units, resolve, video_members
from app.utils.types import DownloaderType, MediaType
from config import Config

QB, TR = DownloaderType.QB, DownloaderType.TR


@dataclass(frozen=True)
class Job:
    client: str
    digest: str
    added: int
    name: str
    root: str = ""
    # Progress changes while TMDB responds. It is not part of the job's identity.
    activity: str | None = field(default=None, compare=False)
    progress: float = field(default=0, compare=False)
    speed: int = field(default=0, compare=False)
    finished: int = field(default=0, compare=False)

    @property
    def key(self):
        return self.client, self.digest, self.added


def _jobs(client, kind, roots=None, lookup=None):
    qb = kind == QB
    rows, failed = client.get_torrents(ids=[lookup]) if qb and lookup else client.get_torrents()
    if failed:
        raise ConnectionError("下载器不可用")
    for torrent in rows:
        row = torrent_fields(torrent)
        digest = info_hash(row.get("hash" if qb else "hashString"))
        added = int(row.get("added_on" if qb else "addedDate") or 0)
        if not digest or added <= 0:
            continue
        name = str(row.get("name") or "")
        if "://" in name or "magnet:?" in name.lower() or "/" in name or "\\" in name:
            name = ""
        path = row.get("content_path") if qb else None
        folder = row.get("save_path" if qb else "downloadDir")
        if not path and folder and name and name not in (".", ".."):
            path = os.path.join(folder, name)
        mapped = client.get_replace_path(path) if path else None
        root = os.path.normpath(mapped) if isinstance(mapped, str) and os.path.isabs(mapped) else ""
        if roots is not None and root:
            roots.setdefault(root, set()).add(digest)
        status = torrent_state(row, qb=qb)
        job = Job(kind.value, digest, added, name, root, status.activity, status.percent,
                  int(row.get("dlspeed" if qb else "rateDownload") or 0),
                  int(row.get("completion_on" if qb else "doneDate") or 0))
        if qb:
            ready = row.get("state") not in ("metaDL", "forcedMetaDL", "error", "missingFiles")
            size = row.get("total_size", row.get("size"))
        else:
            ready = float(row.get("metadataPercentComplete", 1) or 0) >= 1 and row.get("error") != 3
            size = row.get("totalSize")
        # A queued magnet often has a display name long before it has any files.
        yield job, ready and (size is None or int(size) > 0)


def _members(client, job):
    if job.client == TR.value:
        torrent = torrent_fields(client.trc.get_torrent(job.digest, arguments=["hashString", "files"]))
        if info_hash(torrent.get("hashString")) != job.digest:
            return None
        rows = torrent.get("files")
    else:
        rows = client.get_files(job.digest)
    if not rows:
        return None
    return video_members(rows.values() if isinstance(rows, dict) else rows)


def _signature(job, members):
    data = [job.name, [(m.path, m.size) for m in members]]
    return hashlib.sha256(json.dumps(data).encode()).hexdigest()


def _tasks(db, job):
    return db.query(Task).filter(Task.client == job.client, Task.digest == job.digest,
                                 Task.created.between(job.added - 120, job.added + 120)).all()


def _reviews(db):
    for task in db.query(Task).filter_by(state="identify", digest=None, source=None):
        info = json.loads(task.media).get("_torrent")
        if info:
            yield task, info


def _enrich(tasks, fields):
    for task in tasks:
        media = json.loads(task.media)
        if not tmdb_key(media.get("type"), media.get("tmdbid")):
            merge_media(media, fields)
            task.media = json.dumps(media, ensure_ascii=False)


def _owner(tasks):
    return tasks[0].owner if len(tasks) == 1 else SHARED


def _write(db, job, member, fields, tasks):
    if member:
        db.add(DownloadFileIdentity(digest=job.digest, path=member.path, size=member.size,
                                    kind=fields["type"], tmdbid=fields["tmdbid"]))
        return
    # An older record can have technical details but no valid TMDB key.
    record = db.query(DOWNLOADMEDIAIDENTITY).filter(
        DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID.collate("NOCASE") == job.digest
    ).order_by(DOWNLOADMEDIAIDENTITY.ID.desc()).first()
    if not record:
        record = DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=job.digest, CREATE_TIME=time.strftime("%Y-%m-%d %H:%M:%S"),
                                       NOTE="种子元数据")
        db.add(record)
    record.TYPE, record.TMDBID = fields["type"], fields["tmdbid"]
    record.TITLE, record.YEAR = fields["title"], fields["year"]
    record.POSTER, record.IMAGE = fields["image"], fields["backdrop"]
    _enrich(tasks, fields)


def _protected(db, job, tasks):
    # Recheck under the writer lock: a search download or a manual correction
    # may have finished while TMDB was responding.
    if hash_media(db, job.digest) != {}:
        return True
    for task in tasks:
        media = json.loads(task.media)
        if tmdb_key(media.get("type"), media.get("tmdbid")):
            return True
    return False


def _save(store, job, signature, decisions, filename):
    with store.writer() as db:
        tasks = _tasks(db, job)
        if _protected(db, job, tasks):
            return
        pending = set()
        for review, info in list(_reviews(db)):
            if tuple(info["key"]) != job.key:
                continue
            if info["signature"] != signature or review.owner != _owner(tasks):
                _close(store, db, review, "下载任务资料已更新")
            else:
                pending.add(info["path"])
        for member, hint, fields, choices in decisions:
            path = member.path if member else ""
            if path in pending or (member and db.get(DownloadFileIdentity, (job.digest, path))):
                continue
            if not member and db.query(DownloadFileIdentity).filter_by(digest=job.digest).first():
                continue
            if fields:
                _write(db, job, member, fields, tasks)
                continue
            # This is a review, not a download. Give it neither a control handle
            # nor a filesystem source. Direct client jobs are admin-only.
            info = dict(key=job.key, signature=signature, path=path, choices=choices)
            basename = PurePosixPath(path or filename).name
            media = dict(title=hint.title or basename, origin="下载识别",
                         year=hint.year, type=hint.kind, subscription=False, tmdbid="", _torrent=info)
            review = Task(owner=_owner(tasks), created=int(time.time()), media=json.dumps(media))
            db.add(review)
            db.flush()
            store.append(db, review, "identify", "待核对文件 · " + basename)


def _close(store, db, task, detail, fields=None):
    media = json.loads(task.media)
    media.pop("_torrent", None)
    if fields:
        merge_media(media, fields)
    task.media = json.dumps(media, ensure_ascii=False)
    store.append(db, task, "handled", detail)
    task.unread = 0


def _pending(store, kind, current, known, files):
    pending = {}
    expired = []
    with Session(store.engine) as db:
        for task, info in _reviews(db):
            key = tuple(info["key"])
            if key[0] != kind.value:
                continue
            if (key not in current or key[1] in known
                    or info["path"] in files.get(key[1], ())):
                expired.append(task.id)
            else:
                pending.setdefault(key, {})[info["path"]] = info["signature"]

    if expired:
        with store.writer() as db:
            for task in db.query(Task).filter(Task.id.in_(expired), Task.state == "identify"):
                _close(store, db, task, "任务已离开队列或已有关联")
    return pending


def _context(store, jobs):
    known, tasks, files = set(), {}, {}
    with Session(store.engine) as db:
        keys = list({j.digest for j in jobs})
        for i in range(0, len(keys), 400):
            part = keys[i:i + 400]
            for digest, kind, mid in db.query(DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID, DOWNLOADMEDIAIDENTITY.TYPE,
                                               DOWNLOADMEDIAIDENTITY.TMDBID).filter(
                    DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID.collate("NOCASE").in_(part)):
                if tmdb_key(kind, mid):
                    known.add(digest.lower())
            for row in db.query(Task).filter(Task.digest.in_(part)):
                tasks.setdefault((row.client, row.digest), []).append(row)
            for row in db.query(DownloadFileIdentity).filter(DownloadFileIdentity.digest.in_(part)):
                files.setdefault(row.digest, set()).add(row.path)
    return known, tasks, files


# A single scheduler instance runs this job. Failed requests are retried with
# bounded backoff; a restart can safely discard the in-memory timers.
_due = {}
_roots = {}


def _watch_jobs(paths):
    from app.downloader import Downloader
    from app.confirmed_download import managed_path

    if any(managed_path(path) for path in paths):
        return
    # Creation events can precede the first scheduled scan. Check the live
    # paths, including competing jobs, without guessing from release names.
    for kind, section, host in ((QB, "qbittorrent", "qbhost"), (TR, "transmission", "trhost")):
        if not (Config().get_config(section) or {}).get(host):
            continue
        client = Downloader().activity_client(kind.value)
        if not client:
            continue
        hints = {digest for path in paths for digest in _roots.get(path, ())} if kind == QB else set()
        if len(hints) == 1:
            live = [(job, ready) for job, ready in _jobs(client, kind, lookup=next(iter(hints)))
                    if job.root in paths and job.digest in hints]
            if live:
                for job, ready in live:
                    yield client, job, ready
                continue
        for job, ready in _jobs(client, kind):
            if job.root in paths:
                yield client, job, ready


def watch_matches(paths, *, for_identity=False):
    """A live source can supply metadata long before it proves completion."""
    from app.activity_episodes import selected_files

    jobs = list(_watch_jobs(paths))
    if for_identity:
        return {(job.root, job.digest) for _, job, ready in jobs if ready}
    if len(jobs) != 1:
        return set()
    client, job, ready = jobs[0]
    if not ready or job.activity != "complete":
        return set()
    files = selected_files(client, job.client, job.digest, job.root) or {}
    source = max(paths, key=len)
    if not files.get(source) or files[source] != os.path.getsize(source):
        return set()
    return {(job.root, job.digest)}


@optional
def pending_download(source):
    """A preallocated torrent must not replace a playable copy by apparent size."""
    from app.activity_monitor import source_roots

    return any(not ready or job.activity != "complete" for _, job, ready in _watch_jobs(source_roots(source)))


def _inspect(store, client, job, category, done, pending, search):
    members = _members(client, job)
    if members is None:
        return 20  # Empty file response. Try again on the next 30-second tick.
    if not members:
        return 1800
    signature = _signature(job, members)
    stale = any(sig != signature for sig in pending.values())
    if not stale:
        done = done.union(pending)
        if "" in done:
            return 300
    units = recognition_units(members, job.name, category)
    results = []
    failure = None
    for member, hint in units:
        if (member.path if member else "") in done:
            continue
        try:
            fields, choices = resolve(hint, search)
        except Exception as exc:
            failure = exc
            break
        results.append((member, hint, fields, choices))
        if len(results) == 6:
            break
    if results or stale:
        # A late response must not resurrect a removed or replaced job.
        live = _jobs(client, DownloaderType(job.client), lookup=job.digest)
        if not any(candidate == job and ready for candidate, ready in live) or _members(client, job) != members:
            return 30
        _save(store, job, signature, results, members[0].path)
    if failure:
        raise failure
    return 30 if len(results) == 6 else 300


def scan_client(store, client, kind, search):
    from app.activity_directory import monitor_links

    global _roots
    roots = {}
    snapshot = dict(_jobs(client, kind, roots))
    if kind == QB:
        _roots = roots
    current = {j.key for j in snapshot}
    for key in list(_due):
        if key[0] == kind.value and key not in current:
            del _due[key]
    known, indexed, files = _context(store, snapshot)
    optional(monitor_links)(store, client, kind, snapshot, indexed)
    pending = _pending(store, kind, current, known, files)
    now = time.monotonic()
    budget = 8
    for job, ready in sorted(snapshot.items(), key=lambda pair: _due.get(pair[0].key, (0, 0))[0]):
        tasks = [t for t in indexed.get((job.client, job.digest), []) if abs(t.created - job.added) <= 120]
        media = [json.loads(t.media) for t in tasks]
        manual = [m for m in media if m.get("origin") == "手动添加" and m.get("delivery") == "save"]
        if kind == TR and not manual:
            continue
        if any(tmdb_key(m.get("type"), m.get("tmdbid")) for m in media):
            continue
        if job.digest in known:
            if manual:
                with store.writer() as db:
                    saved = hash_media(db, job.digest)
                    if saved:
                        _enrich(_tasks(db, job), saved)
            continue
        due, failures = _due.get(job.key, (0, 0))
        if not ready or now < due:
            continue
        if not budget:
            break
        budget -= 1
        try:
            delay = _inspect(store, client, job, manual[0].get("type") if manual else None,
                             files.get(job.digest, set()), pending.get(job.key, {}), search)
            _due[job.key] = (time.monotonic() + delay, 0)
        except Exception as exc:
            _due[job.key] = (time.monotonic() + min(1800, 30 * 2**min(failures, 6)), failures + 1)
            log.warn(f"【下载识别】{job.digest[:8]} 暂时无法识别：{type(exc).__name__}")


@optional
def scan_download_metadata():
    from app.downloader import Downloader
    dl = Downloader()
    store = ActivityLog()
    for kind, section, host in ((QB, "qbittorrent", "qbhost"), (TR, "transmission", "trhost")):
        if not (Config().get_config(section) or {}).get(host):
            continue
        if kind == TR:
            with Session(store.engine) as db:
                if not db.query(Task.id).filter_by(client=TR.value).first():
                    continue
        client = dl.activity_client(kind.value)
        if client and dl.media.search:
            optional(scan_client)(store, client, kind, dl.media.search)


def confirm_metadata(store, downloader, owner, admin, rid, revision, kind, mid):
    """An inbox confirmation changes identity only. No transfer, ownership or queue control."""
    def read(db):
        return store.scope(db, owner, admin).filter_by(id=rid, latest=revision, state="identify").first()

    with Session(store.engine) as db:
        task = read(db)
        info = json.loads(task.media).get("_torrent") if task else None
    if not info:
        return False
    client_name, digest, added = info["key"]
    client = downloader.activity_client(client_name)
    if not client:
        raise ConnectionError
    mtype = MediaType.TV if kind == "TV" else MediaType.MOVIE
    data = downloader.media.get_tmdb_info(mtype=mtype, tmdbid=mid, chinese=False)
    if not data:
        raise ConnectionError
    fields = public_media(data, kind)
    if not fields or fields["tmdbid"] != mid:
        return False
    job = next((j for j, ready in _jobs(client, DownloaderType(client_name), lookup=digest)
                if ready and j.digest == digest and j.added == added), None)
    if not job:
        return False
    members = _members(client, job)
    if not members or _signature(job, members) != info["signature"]:
        return False
    member = next((m for m in members if m.path == info["path"]), None)
    with store.writer() as db:
        task = read(db)
        tasks = _tasks(db, job)
        if (not task or _owner(tasks) != task.owner or _protected(db, job, tasks)
                or (not info["path"] and db.query(DownloadFileIdentity).filter_by(digest=digest).first())
                or (info["path"] and (not member or db.get(DownloadFileIdentity, (digest, member.path))))):
            return False
        _write(db, job, member, fields, tasks)
        _close(store, db, task, "已确认下载任务的影片资料", fields)
        return True
