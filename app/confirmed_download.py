"""Run the policy chosen at download confirmation, independent of the browser."""
import json
import os
import re
import stat
from collections import Counter
from dataclasses import dataclass
from itertools import islice
from pathlib import Path

from sqlalchemy.orm import Session

import log
from app.activity import ActivityLog, Task, hash_media
from app.db.models import DownloadOrder
from app.torrent_recognition import is_extra_video
from app.utils.types import DownloaderType, MediaServerType, MediaType, RmtMode
from config import RMT_MEDIAEXT, RMT_SUBEXT


def managed_path(path):
    # Keep both folder monitors and the downloader's move/overwrite pass out.
    return bool(re.search(r"(?:^|[/\\])NAStool-[a-f0-9]{20}(?:[/\\]|$)", str(path or "")))


def occupied(stem):
    return next((stem + ext for ext in RMT_MEDIAEXT if os.path.lexists(stem + ext)), "")


def ordinary_jobs(client, jobs):
    """Exclude reserved jobs even if the client relocated their data."""
    jobs = [job for job in jobs or [] if not managed_path(job.get("path"))]
    def digest(job):
        return str(job.get("digest") or job.get("id")).lower()

    ids = [digest(job) for job in jobs if re.fullmatch("[a-f0-9]{40}", digest(job))]
    if not ids:
        return jobs
    claimed = {}
    with Session(ActivityLog().engine) as db:
        for start in range(0, len(ids), 500):
            for key, created in db.query(Task.digest, Task.created).join(
                    DownloadOrder, Task.id == DownloadOrder.task_id).filter(
                    Task.client == client, Task.digest.in_(ids[start:start + 500])):
                claimed.setdefault(key, []).append(created)
    return [job for job in jobs if not any(
        not job.get("added") or abs(int(job["added"]) - created) <= 120
        for created in claimed.get(digest(job), []))]


def safe_stem(root, stem):
    if not root or not stem or not os.path.isabs(root) or not os.path.isdir(root):
        return False
    parent, dest = os.path.realpath(root), os.path.abspath(stem)
    return (os.path.commonpath([parent, dest]) == parent and dest != parent
            and os.path.realpath(stem) == dest and os.path.basename(stem) not in ("", ".", ".."))


def _media_files(task, order, transfer):
    base = Path(order.directory)
    source = Path(task.source)
    if (not managed_path(str(base)) or not source.is_relative_to(base)
            or source.resolve() != source or base.resolve() != base):
        raise ValueError("下载目录已变化")
    files = source.rglob("*") if source.is_dir() else [source]
    for path in files:
        if path.suffix.lower() not in RMT_MEDIAEXT or path.suffix.lower() == ".strm":
            continue
        if path.resolve() != path or not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError("源文件已变化")
        if not transfer.is_below_minimum_size(str(path)) and transfer.check_ignore([str(path)])[0]:
            yield path


def _single_file(task, order, transfer):
    matches = list(islice(_media_files(task, order, transfer), 2))
    if len(matches) != 1:
        raise ValueError("无法确认唯一正片")
    return matches[0]


def _single_media(task, transfer, source):
    from app.media.meta import MetaInfo
    fields = json.loads(task.media)
    kind = MediaType.MOVIE if fields["type"] == "MOV" else MediaType.TV
    media = MetaInfo(title=source.name, mtype=kind)
    media.set_tmdb_info(transfer.media.get_tmdb_info(mtype=kind, tmdbid=fields["tmdbid"]))
    if not media.tmdb_info:
        return
    if kind == MediaType.TV:
        episode = re.fullmatch(r"S(\d+)E(\d+)", fields["episode"], re.I)
        if episode:
            media.begin_season, media.begin_episode = map(int, episode.groups())
            media.end_season = media.end_episode = None
    return media


def _link(source, root, stem):
    if (source.resolve() != source or not stat.S_ISREG(source.lstat().st_mode)
            or not safe_stem(root, stem) or source.stat().st_dev != os.stat(root).st_dev):
        raise ValueError("源文件或目标目录已变化")
    target = Path(stem + source.suffix)
    existing = occupied(stem)
    if existing and existing != str(target):
        raise FileExistsError
    target.parent.mkdir(parents=True, exist_ok=True)
    if not safe_stem(root, stem):
        raise ValueError("目录已变化")
    try:
        os.link(source, target, follow_symlinks=False)
    except FileExistsError:
        # A restart between link() and the activity commit is recoverable.
        if target.is_symlink() or not target.samefile(source):
            raise
    return target


def _after_links(task, transfer, root, linked):
    """Record actual files and notify the media server only about these paths."""
    refresh = []
    subtitles = {}
    for source, target, media in linked:
        try:
            if source.parent not in subtitles:
                subtitles[source.parent] = [p for p in source.parent.iterdir() if p.suffix.lower() in RMT_SUBEXT]
            for sub in subtitles[source.parent]:
                if sub.name.startswith(source.stem + ".") and sub.is_file() and not sub.is_symlink():
                    try:
                        os.link(sub, str(target.with_suffix("")) + sub.name[len(source.stem):], follow_symlinks=False)
                    except OSError:
                        continue
            if not media:
                media = _single_media(task, transfer, source)
            if media:
                transfer.dbhelper.insert_transfer_history(DownloaderType(task.client), RmtMode.LINK, str(source),
                                                          str(target), root, media)
        except Exception as exc:
            log.warn(f"【下载确认】已硬链接，整理记录未完成：{type(exc).__name__}")
        if transfer._refresh_mediaserver:
            item = {"target_path": root, "directory": str(target.parent), "filename": target.name}
            if media:
                item.update(type=media.type, category=media.category, title=media.title, year=media.year)
            refresh.append(item)
    if refresh:
        try:
            if transfer.mediaserver.get_type() != MediaServerType.JELLYFIN:
                refresh = [item for item in refresh if "type" in item]
            if refresh:
                transfer.mediaserver.refresh_library_by_items(refresh)
        except Exception as exc:
            log.warn(f"【下载确认】已硬链接，媒体库刷新未完成：{type(exc).__name__}")


@dataclass(frozen=True)
class EpisodePack:
    season: int
    first: int = 1
    last: int | None = None

    @classmethod
    def parse(cls, value):
        """Only an explicit single season or a bounded range within it."""
        match = re.fullmatch(r"S(\d{1,3})(?:\s*E(\d{1,4})-E?(\d{1,4}))?", value or "", re.I)
        if not match:
            return None
        season, first, last = match.groups()
        if first is None:
            return cls(int(season))
        if 0 < int(first) < int(last):
            return cls(int(season), int(first), int(last))
        return None

    def identify(self, source, base, info, total):
        from app.media.meta import MetaInfo

        media = MetaInfo(title=source.name)
        if media.end_season is not None or media.begin_season not in (None, self.season):
            return None
        for part in source.relative_to(base).parts:
            seasons = re.findall(r"(?i)(?<![a-z0-9])(?:S|Season[ ._-]*)(\d{1,3})(?!\d)", part)
            if any(int(n) != self.season for n in seasons):
                return None

        # MetaInfo may truncate E01-E03 or E01E02E03 to just E01. Only
        # continuous, unambiguous ranges can share one destination.
        markers = list(re.finditer(r"(?i)(?<![a-z])EP?(\d{1,4})(?!\d)", source.stem))
        if markers:
            first = int(markers[0][1])
            if media.begin_episode not in (None, first):
                return None
            media.begin_episode, media.end_episode = first, None
            tail = source.stem[markers[0].end():]
            span = re.match(r"(?i)^-(?:S\d{1,3})?E?(\d{1,4})(?![a-z0-9])", tail)
            if span and markers[-1].end() <= markers[0].end() + span.end():
                media.end_episode = int(span[1])
            elif len(markers) > 1:
                for index, marker in enumerate(markers[1:], 1):
                    if marker.start() != markers[index - 1].end() or int(marker[1]) != first + index:
                        return None
                media.end_episode = int(markers[-1][1])
        elif pair := re.search(r"(?i)(?<!\w)(\d{1,3})x(\d{1,4})(?!\w)", source.stem):
            if int(pair[1]) != self.season:
                return None
            media.begin_episode, media.end_episode = int(pair[2]), None
        start = media.begin_episode
        end = media.end_episode if media.end_episode is not None else start
        if start is None or not self.first <= start <= end <= min(self.last or 9999, total or 9999):
            return None
        media.begin_season = self.season
        media.set_tmdb_info(info)
        media.size = source.stat().st_size
        return media


def _finish_pack(store, task, order, transfer, fields):
    pack = EpisodePack.parse(fields.get("episode"))
    root = order.root
    if (not pack or not root or fields.get("type") != "TV" or not task.digest
            or not os.path.isdir(root) or os.path.realpath(root) != root):
        raise ValueError("无法确认剧集和片库目录")
    mid = fields["tmdbid"]
    with Session(store.engine) as db:
        saved = hash_media(db, task.digest)
    if saved is None or (saved and (saved["type"], saved["tmdbid"]) != ("TV", str(mid))):
        raise ValueError("种子对应的剧集已变化")
    info = transfer.media.get_tmdb_info(mtype=MediaType.TV, tmdbid=mid)
    if not info or str(info.get("id")) != str(mid) or not info.get("name"):
        raise ValueError("无法核对剧集资料")
    total = next((s.get("episode_count") for s in info.get("seasons") or []
                  if s.get("season_number") == pack.season), None)
    if not isinstance(total, int) or not 0 < total <= 9999:
        total = None

    # Decide conflicts before linking anything. Two files claiming the same
    # episode must not be resolved by directory traversal order.
    base = Path(order.directory)
    candidates, linked = [], []
    episodes, stems, skipped = Counter(), Counter(), Counter()
    for source in sorted(_media_files(task, order, transfer)):
        if is_extra_video(source.relative_to(base).as_posix()):
            continue
        try:
            media = pack.identify(source, base, info, total)
            if not media or media.type not in (MediaType.TV, MediaType.ANIME):
                skipped["集号不明或超出范围"] += 1
                continue
            current, stem = transfer.download_destination(media, str(base.parent))
            if current != root or not safe_stem(root, stem):
                raise ValueError("目标目录已变化")
            episodes.update(media.get_episode_list())
            stems[stem] += 1
            candidates.append((source, stem, media))
        except Exception as exc:
            log.warn(f"【下载确认】无法确认分集目标：{type(exc).__name__}")
            skipped["无法确认目标"] += 1
    for source, stem, media in candidates:
        if stems[stem] > 1 or any(episodes[n] > 1 for n in media.get_episode_list()):
            skipped["集号或文件名重复"] += 1
            continue
        try:
            target = _link(source, root, stem)
        except FileExistsError:
            skipped["目标已存在"] += 1
        except (ValueError, OSError, RuntimeError):
            skipped["硬链接失败"] += 1
        else:
            linked.append((source, target, media))

    issues = [f"{count} 个文件{reason}" for reason, count in skipped.items()]
    last = pack.last or total
    if last:
        missing = set(range(pack.first, last + 1)).difference(episodes)
        if missing:
            numbers = "、".join(f"E{n:02}" for n in sorted(missing)[:6])
            issues.append(f"未识别到 {numbers}" + (f" 等 {len(missing)} 集" if len(missing) > 6 else ""))
    if not linked and not issues:
        issues.append("没有可识别的剧集文件")
    failure = f"已硬链接 {len(linked)} 个文件，{'，'.join(issues)}，请核对" if issues else None
    store.transfer(task.id, files=[str(target) for _, target, _ in linked], failure=failure)
    _after_links(task, transfer, root, linked)


def finish_order(store, task, transfer):
    """Return False for ordinary jobs. Never fall back to the global transfer policy."""
    with Session(store.engine) as db:
        order = db.query(DownloadOrder).filter_by(task_id=task.id).first()
    if not order:
        return False
    fields = json.loads(task.media)
    options = json.loads(order.options)
    if task.state != "complete" or fields.get("delivery") != "link" or options.get("method") != "link":
        return True
    if options.get("episodePack") and not order.stem:
        try:
            _finish_pack(store, task, order, transfer, fields)
        except (ValueError, OSError, RuntimeError) as exc:
            log.warn(f"【下载确认】整季或多集整理失败：{type(exc).__name__}")
            store.transfer(task.id, failure="无法安全硬链接，请核对剧集、下载文件和片库目录")
        return True
    if not order.stem:
        return True
    try:
        source = _single_file(task, order, transfer)
        target = _link(source, order.root, order.stem)
    except FileExistsError:
        from app.activity_monitor import conflict_info
        conflict = None
        if fields.get("type") == "MOV":
            try:
                conflict = conflict_info(source, occupied(order.stem) or order.stem + source.suffix,
                                         fields.get("resolution"))
            except (OSError, ValueError):
                pass
        store.transfer(task.id, conflict=conflict, failure="入库目标已存在，保留两个文件，请手动核对")
        return True
    except (ValueError, OSError, RuntimeError):
        store.transfer(task.id, failure="无法安全硬链接，请核对下载文件和入库目录")
        return True
    store.transfer(task.id, files=[str(target)])
    _after_links(task, transfer, order.root, [(source, target, None)])
    return True
