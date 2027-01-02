"""Directory transfers without an owning download belong to the admin review scope."""
import json
import os
import re
import stat
import time
from collections import defaultdict

from sqlalchemy import func, select
from sqlalchemy.orm import Session

import log
from app.activity import ACTIVE, ActivityLog, DIRECTORY, Event, Task, _image, hash_media, media_fields, optional
from app.activity_episodes import selected_files
from app.activity_monitor import source_roots, task_matches
from app.db import media_db
from app.db.models import (DOWNLOADHISTORY, DOWNLOADMEDIAIDENTITY, MEDIASYNCITEMS, SYSTEMDICT,
                           TRANSFERHISTORY)
from app.download_media_identity import tmdb_key
from app.film_history import _timestamp
from app.library_specs import file_match
from app.utils.types import MediaType, SyncType
from config import Config


def _record(store, db, source, target, media, stamp, *, digests=(), confirmed=None, indexed=None):
    """Serialize the ownership decision and insertion, including concurrent watcher retries."""
    files = func.json_each(Task.files).table_valued("value")
    if db.query(Task.id).filter(select(files.c.value).where(files.c.value == target).exists()).first():
        return

    roots = source_roots(source)
    match = Task.source.in_(roots)
    if digests:
        match |= Task.digest.in_(digests)
    owners = db.query(Task).filter(match).limit(2).all()
    if owners:
        # Never claim another user's file or guess between overlapping downloads.
        # Active downloads and season packs reconcile from transfer history after
        # the downloader confirms completion. Only finish a known single-file job.
        if indexed or len(owners) != 1:
            return
        task = owners[0]
        current = json.loads(task.media)
        if (task.source not in roots or task.state not in ("complete", "transfer_error", "conflict", "identify")
                or current.get("delivery") or (digests and task.digest and task.digest not in digests)):
            return
        key = tmdb_key(current.get("type"), current.get("tmdbid"))
        if key and key != (media["type"], media["tmdbid"]):
            return
        if not key and (task.source != source or current.get("type") not in (None, media["type"])):
            return
        if media["type"] == "TV" and current.get("episode") != media["episode"]:
            return
        store.record_files(db, task, [target], media)
        return

    task = Task(owner=DIRECTORY, source=source, created=stamp,
                media=json.dumps(dict(media, origin=SyncType.MON.value), ensure_ascii=False))
    db.add(task)
    db.flush()
    if confirmed:
        # watch_matches checks live completion and the downloader's actual path.
        # Never infer completion from a hard link, a saved hash or Jellyfin.
        saved = hash_media(db, confirmed)
        if saved and (saved["type"], saved["tmdbid"]) == (media["type"], media["tmdbid"]):
            store.append(db, task, "complete", media.get("size", ""), at=stamp)
    store.record_files(db, task, [target], at=stamp)
    if indexed:
        # The file may have been indexed before the transfer was logged.
        store.append(db, task, "ready", "Jellyfin", at=max(stamp, indexed), alert=False)
    return task


@optional
def directory_transferred(source, target, identified):
    """Called once for each file actually delivered, including partially successful batches."""
    from app.torrent_metadata import watch_matches

    key = tmdb_key(identified.type, identified.tmdb_id)
    if not key or not os.path.isabs(source) or not os.path.isabs(target):
        return
    stamp = int(time.time())
    media = media_fields(identified, False)
    media["type"], media["tmdbid"] = key
    if key[0] == "TV" and not re.fullmatch(r"S\d+E\d+(?:-E\d+)?", media["episode"]):
        return
    source, target = os.path.normpath(source), os.path.normpath(target)
    store = ActivityLog()
    # Do not hold a SQLite write lock during downloader I/O.
    roots = source_roots(source)
    confirmed = optional(watch_matches)(roots) or set()
    matches = (optional(task_matches)(store, roots) or set()) | confirmed
    digests = {digest for _, digest in matches}
    with store.writer() as db:
        _record(store, db, source, target, media, stamp, digests=digests,
                confirmed=next(iter(digests)) if confirmed and len(matches) == 1 else None)


def _linked_file(task):
    targets = json.loads(task.files or "[]")
    if len(targets) != 1:
        return
    try:
        source, target = os.lstat(task.source), os.lstat(targets[0])
    except OSError:
        return
    if stat.S_ISREG(source.st_mode) and os.path.samestat(source, target):
        return source


def monitor_links(store, client, kind, snapshot, indexed):
    """Follow early hard links without giving directory records control of the torrent."""
    roots = defaultdict(list)
    for job in snapshot:
        if job.root:
            roots[job.root].append(job)
    with Session(store.engine) as db:
        completed = db.query(Event.id).filter(Event.task == Task.id, Event.kind == "complete").exists()
        tasks = db.query(Task).filter(
            Task.owner == DIRECTORY, Task.digest.is_(None), Task.source.isnot(None), Task.files.isnot(None),
            Task.state.in_(ACTIVE + ("sorted", "ready")), ~completed).all()

    now = int(time.time())
    current_jobs = {job.key for job in snapshot}
    manifests = {}
    for task in tasks:
        media = json.loads(task.media)
        previous = media.get("_linkJob")
        if previous and previous[0] != kind.value:
            continue
        if previous and tuple(previous[:3]) not in current_jobs:
            # A removed torrent is not a completion signal. Keep the original
            # binding so a replacement at this path cannot finish this record.
            if task.state in ACTIVE:
                with store.writer() as db:
                    current = db.get(Task, task.id)
                    if current and current.latest == task.latest:
                        current.live = None
                        store.append(db, current, "sorted", "已保留硬链接，下载任务已离开队列")
            continue
        matches = [job for path in source_roots(task.source) for job in roots.get(path, ())]
        if len(matches) != 1:
            continue
        job, = matches
        if (not snapshot[job] or job.activity not in ("running", "paused", "queued", "complete")
                or job.added > task.created + 120 or indexed.get((job.client, job.digest))):
            continue
        done = job.activity == "complete"
        # Don't send new alerts for an old, already finished library on upgrade.
        if done and not previous and max(job.finished, task.created) < now - 120:
            continue
        if media.get("delivery") or (previous and tuple(previous[:3]) != job.key):
            continue
        live = dict(progress=job.progress, speed=job.speed, at=now)
        last = json.loads(task.live or "{}")
        if (previous and task.state == job.activity and job.progress == last.get("progress")
                and job.speed == last.get("speed") and now - last.get("at", 0) < 60):
            continue
        source = _linked_file(task)
        if not source:
            continue
        binding = [*job.key, job.root, source.st_ino]
        if previous and previous != binding:
            continue
        # A folder can contain unrelated files and skipped torrent members.
        # Membership and byte completion are checked separately from identity.
        if not previous or done:
            if job not in manifests:
                manifests[job] = selected_files(client, job.client, job.digest, job.root) or {}
            size = manifests[job].get(task.source)
            if size is None or (done and (not size or size != source.st_size)):
                continue
        with store.writer() as db:
            current = db.get(Task, task.id)
            if (not current or current.latest != task.latest or current.source != task.source
                    or current.files != task.files or current.digest or current.owner != DIRECTORY):
                continue
            saved = hash_media(db, job.digest)
            fields = json.loads(current.media)
            if not saved or (saved["type"], saved["tmdbid"]) != tmdb_key(fields.get("type"), fields.get("tmdbid")):
                continue
            fields["_linkJob"] = binding
            current.media = json.dumps(fields, ensure_ascii=False)
            current.live = None if done else json.dumps(live)
            store.append(db, current, job.activity, fields.get("size", "") if done else job.client)
            if done:
                # Ask the media server to confirm the exact version again.
                # Never treat an earlier index observation as download completion.
                fields.pop("_linkJob")
                current.media = json.dumps(fields, ensure_ascii=False)
                store.record_files(db, current, json.loads(task.files))


def _legacy_transfers(db):
    """Only recover downloads submitted before this installation started tracking activity."""
    first = db.query(func.min(Task.created)).scalar()
    if not first:
        return []
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(first))
    movie = MediaType.MOVIE.value
    legacy = db.query(DOWNLOADHISTORY.TMDBID).filter(
        DOWNLOADHISTORY.TYPE == movie, DOWNLOADHISTORY.DATE < since, DOWNLOADHISTORY.DATE != "")
    return db.query(TRANSFERHISTORY).filter(
        TRANSFERHISTORY.SOURCE == SyncType.MON.value, TRANSFERHISTORY.TYPE == movie,
        TRANSFERHISTORY.DATE >= since, TRANSFERHISTORY.TMDBID.in_(legacy)
    ).order_by(TRANSFERHISTORY.DATE, TRANSFERHISTORY.ID).all()


def _indexed_movies(mids):
    """Read only the local Jellyfin snapshot. No filesystem probes or server refresh."""
    index = defaultdict(set)
    row = MEDIASYNCITEMS
    with media_db._Engine.connect() as conn:
        for start in range(0, len(mids), 500):
            records = conn.execute(select(row.TMDBID, row.PATH, row.ITEM_ID, row.DATE_CREATED).where(
                row.SERVER == "Jellyfin", row.ITEM_TYPE.in_(("Movie", "movie")),
                row.TMDBID.in_(mids[start:start + 500])))
            for mid, path, item, date in records:
                index[mid, file_match(path)].add((item, _timestamp(date)))
    return index


@optional
def backfill_directory_activity():
    """One atomic startup migration. Never manufacture downloads, ownership or unread alerts."""
    if (Config().get_config("media") or {}).get("media_server") != "jellyfin":
        return 0
    store = ActivityLog()
    marker = dict(TYPE="activity", KEY="legacy-directory-movies-v1")
    count = 0
    with store.writer() as db:
        if db.query(SYSTEMDICT.ID).filter_by(**marker).first():
            return 0
        transfers = _legacy_transfers(db)
        mids = sorted({str(row.TMDBID) for row in transfers})
        index = _indexed_movies(mids)
        if transfers and not index:
            # A restored user database can predate the first local library snapshot.
            return 0
        for row in transfers:
            key = tmdb_key(row.TYPE, row.TMDBID)
            stamp = _timestamp(row.DATE)
            if not key or not stamp or not all((row.TITLE, row.SOURCE_PATH, row.SOURCE_FILENAME,
                                               row.DEST_PATH, row.DEST_FILENAME)):
                continue
            source = os.path.normpath(os.path.join(row.SOURCE_PATH, row.SOURCE_FILENAME))
            target = os.path.normpath(os.path.join(row.DEST_PATH, row.DEST_FILENAME))
            match = file_match(target)
            records = index.get((key[1], match))
            if not match or not records or len(records) != 1:
                continue
            item, indexed = next(iter(records))
            if not item or not indexed:
                continue
            media = dict(type="MOV", tmdbid=key[1], title=row.TITLE, year=row.YEAR or "",
                         episode="", subscription=False)
            art = db.query(DOWNLOADMEDIAIDENTITY.POSTER, DOWNLOADMEDIAIDENTITY.IMAGE).filter_by(
                TYPE="MOV", TMDBID=key[1]).order_by(DOWNLOADMEDIAIDENTITY.ID.desc()).first()
            if art:
                media.update(image=_image(art.POSTER), backdrop=_image(art.IMAGE))
            if _record(store, db, source, target, media, stamp, indexed=indexed):
                count += 1
        db.add(SYSTEMDICT(**marker, VALUE=str(count)))
    if count:
        log.info(f"【动态】已补录 {count} 部目录同步入库的电影，保留历史日期并标为已读")
    return count
