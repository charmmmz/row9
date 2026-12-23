"""CloudDrive2 mounts. Only a library sync walks the configured trees."""

import hashlib
import json
import os
import re
import stat
from datetime import datetime, timezone
from pathlib import Path

from app.db import MediaDb
from app.library_specs import filename_summary
from app.media import Media
from app.media.meta import MetaInfo
from app.mediaserver.client._base import _IMediaClient
from app.torrent_recognition import Hint, Member, public_media, recognition_units, resolve
from app.utils.types import MediaServerType, MediaType
from config import Config, RMT_MEDIAEXT

_VIDEO = set(RMT_MEDIAEXT) - {".strm"}
_SKIP = {"@eadir", "#recycle", "extra", "extras", "featurette", "featurettes", "trailer", "trailers",
         "sample", "samples", "behind the scenes", "bdmv", "video_ts"}
_SEASON = re.compile(r"(?:season[ ._-]*|s|第)(\d{1,3})季?", re.I)
_TAG = re.compile(r"[\[{]tmdb(?:id)?[ =:-]+([1-9]\d{0,9})[\]}]", re.I)


def _key(value):
    return hashlib.sha256(value.encode()).hexdigest()


def roots(config):
    """Separate from the writable download/organizer destinations."""
    result = {}
    for kind, key in (("MOV", "movie_path"), ("TV", "tv_path")):
        paths = config.get(key) or []
        if isinstance(paths, str):
            paths = [paths]
        if not isinstance(paths, list):
            raise ValueError("请按行填写挂载目录")
        for raw in paths:
            if not isinstance(raw, str) or not raw.strip():
                raise ValueError("请按行填写挂载目录")
            path = Path(raw)
            if (not path.is_absolute() or path == path.parent or ".." in path.parts
                    or path.resolve(strict=True) != path or not path.is_dir()):
                raise ValueError("请填写可读取的绝对目录，不能使用根目录或符号链接")
            if any(p == path or p in path.parents or path in p.parents for _, p in result.values()):
                raise ValueError("CloudDrive 挂载目录不能重叠")
            result[_key(str(path))] = (kind, path)
    if not result:
        raise ValueError("请至少添加一个 CloudDrive 电影或剧集目录")
    return result


def check_mount(config, *, writable=False):
    for _, path in roots(config).values():
        with os.scandir(path) as entries:
            next(entries, None)
        if writable and not os.access(path, os.W_OK | os.X_OK):
            raise ValueError("挂载目录不可写，请检查 CloudDrive 权限和容器挂载方式，或关闭自动写回")


def _videos(root):
    # os.walk silently ignores some listing errors. A partial listing must not
    # replace the last good snapshot when a mount drops mid-scan.
    pending = [root]
    while pending:
        directory = pending.pop()
        if directory.resolve(strict=True) != directory:
            raise OSError("挂载目录已发生变化")
        with os.scandir(directory) as entries:
            for entry in entries:
                name = entry.name
                if name.startswith(".") or name.casefold() in _SKIP or entry.is_symlink():
                    continue
                if entry.is_dir(follow_symlinks=False):
                    pending.append(Path(entry.path))
                    continue
                path = Path(entry.path)
                if path.suffix.lower() not in _VIDEO or re.search(
                        r"(?i)(?:^|[ ._-])(?:sample|trailer)(?:[ ._-]\d+)?$", path.stem):
                    continue
                attrs = entry.stat(follow_symlinks=False)
                if stat.S_ISREG(attrs.st_mode) and attrs.st_size > 0:
                    yield path, attrs


def _describe(path, root, kind, attrs):
    folder = path.parent
    season_folder = _SEASON.fullmatch(folder.name) if kind == "TV" and folder != root else None
    if season_folder:
        folder = folder.parent
    parent = folder.name if folder != root else ""
    # Never send the mount name, category tree, or account information to TMDB.
    label = (Path(parent) / path.name).as_posix()
    tags = set(_TAG.findall(label))
    member = Member(_TAG.sub("", label), attrs.st_size)
    _, hint = recognition_units([member], "", None)[0]
    conflict = hint.conflict or len(tags) > 1 or (kind == "MOV" and hint.kind == "TV")
    hint = Hint(hint.title, hint.year, kind, conflict)
    video = {"Path": str(path), "Size": attrs.st_size, "mtime": attrs.st_mtime_ns}
    if kind == "TV":
        parsed = MetaInfo(path.name)
        season = int(season_folder[1]) if season_folder else parsed.begin_season
        if season_folder and parsed.begin_season is not None and parsed.begin_season != season:
            hint = Hint(hint.title, hint.year, kind, True)
        video.update(ParentIndexNumber=season if season is not None else 1,
                     IndexNumber=parsed.begin_episode, IndexNumberEnd=parsed.end_episode)
    return folder, hint, next(iter(tags)) if len(tags) == 1 else "", video


def record(row):
    return json.loads(row.JSON or "{}") if row.SERVER == "CloudDrive" else {}


def mounted_poster(row):
    return record(row).get("media", {}).get("image") or ""


def _lookup(media, hint, explicit):
    try:
        if explicit:
            info = media.get_tmdb_info(MediaType.TV if hint.kind == "TV" else MediaType.MOVIE, explicit)
            return public_media(info, hint.kind) if info and str(info.get("id")) == explicit else None
        return resolve(hint, media.search)[0]
    except Exception as exc:
        # A network exception can contain the full request URL and API key.
        raise RuntimeError(f"无法核对 TMDB 资料（{type(exc).__name__}）") from None


class CloudDrive(_IMediaClient):
    schema = "clouddrive"
    server_type = MediaServerType.CLOUDDRIVE.value

    def __init__(self, config=None):
        self.config = config if config is not None else Config().get_config(self.schema) or {}
        self.last_export = None

    @property
    def auto_writeback(self):
        return self.config.get("auto_writeback") is True

    @classmethod
    def match(cls, ctype):
        return ctype in (cls.schema, cls.server_type)

    def get_status(self):
        try:
            check_mount(self.config)
            return True
        except (OSError, ValueError, RuntimeError):
            return False

    def get_medias_count(self):
        stats = MediaDb().get_statistics(self.server_type)
        return {"MovieCount": int(stats.MOVIE_COUNT) if stats else 0,
                "SeriesCount": int(stats.TV_COUNT) if stats else 0, "SongCount": 0}

    def get_libraries(self):
        return [{"id": key, "name": kind} for key, (kind, _) in roots(self.config).items()]

    def get_items(self, parent):
        kind, root = roots(self.config)[parent]
        media = Media()
        if not media.tmdb:
            raise ValueError("请先配置 TMDB")
        tv = kind == "TV"
        item_type = "Series" if tv else "Movie"
        previous = MediaDb.mount_records(parent)
        groups = {}
        for path, attrs in _videos(root):
            folder, hint, explicit, video = _describe(path, root, kind, attrs)
            base = folder if tv else path
            group = (base, hint, explicit)
            groups.setdefault(group, []).append(video)
        if not groups:
            raise OSError("挂载目录未返回视频，保留上次片库")
        identified = {}
        for position, ((base, hint, explicit), videos) in enumerate(groups.items(), 1):
            # Stable across language changes and new episodes, distinct per copy.
            identity = str(base) if not tv else json.dumps([str(base), hint.title, hint.year, explicit, hint.conflict])
            item_id = _key(kind + identity)
            old = json.loads(previous[item_id]) if item_id in previous else {}
            match = old.get("media") if old.get("language") == media.tmdb.language else None
            if not match and not hint.conflict:
                lookup = (hint, explicit)
                if lookup not in identified:
                    identified[lookup] = _lookup(media, hint, explicit)
                match = identified[lookup]
            if not match and old.get("media"):
                raise RuntimeError("无法重新核对原有作品，保留上次片库")
            match = match or {}
            videos.sort(key=lambda v: v["Path"])
            specs = []
            for video in videos:
                first = video.get("IndexNumber") or 0
                last = video.get("IndexNumberEnd") or first
                if not tv or 0 < first <= last <= min(9999, first + 500):
                    summary = filename_summary(video)
                    specs.extend(dict(summary, season=video.get("ParentIndexNumber", 0), episode=n)
                                 for n in range(first, last + 1))
            created = max(v["mtime"] for v in videos) / 1e9
            data = {"media": match, "language": media.tmdb.language, "files": videos,
                    "series_folder": tv and base != root}
            yield {"id": item_id, "type": item_type, "library": parent, "path": str(base),
                   "scan_fraction": position / len(groups),
                   "title": match.get("title") or hint.title or Path(videos[0]["Path"]).stem,
                   "originalTitle": match.get("original_title"), "tmdbid": match.get("tmdbid"),
                   "year": match.get("year") or hint.year,
                   "dateCreated": datetime.fromtimestamp(created, timezone.utc).isoformat(),
                   "mount_record": json.dumps(data, ensure_ascii=False),
                   "shelf_specs": json.dumps(specs, ensure_ascii=False)}

    def get_movies(self, title, year=None):
        return [{"title": row.TITLE, "year": row.YEAR}
                for row in MediaDb().search_candidates(self.server_type, [], [title])
                if row.ITEM_TYPE == "Movie" and (not year or str(year) == row.YEAR)]

    def get_no_exists_episodes(self, meta_info, season, total_num):
        if not meta_info.tmdb_id:
            return None
        owned = set()
        for row in MediaDb().film_rows(self.server_type, ["Series"], tmdbid=str(meta_info.tmdb_id)):
            for file in record(row)["files"]:
                if file["ParentIndexNumber"] == season:
                    start = file["IndexNumber"]
                    end = file.get("IndexNumberEnd") or start
                    if not start or not 0 < start <= end <= min(9999, start + 500):
                        return None
                    owned.update(range(start, end + 1))
        return sorted(set(range(1, total_num + 1)) - owned)

    def get_iteminfo(self, itemid):
        rows = MediaDb().film_rows(self.server_type, ["Series", "Movie"], item_id=itemid)
        if not rows:
            return {}
        files = record(rows[0])["files"]
        return {"Id": itemid, "MediaSources": files}

    def film_episodes(self, itemid, season):
        files = self.get_iteminfo(itemid).get("MediaSources", ())
        selected = [v for v in files if season is None or v["ParentIndexNumber"] == season]
        # Return known episodes first. Consumers mark an incomplete season as
        # unknown instead of using it to infer which episodes to download.
        return {"Items": sorted(selected, key=lambda v: not v.get("IndexNumber"))}

    # There is no playback service and no remote library to refresh.
    def get_playing_sessions(self):
        return []

    def get_activity_log(self, num):
        return []

    def get_user_count(self):
        return 0

    def get_image_by_id(self, item_id, image_type):
        return None

    def refresh_root_library(self):
        return False

    def refresh_library_by_items(self, items):
        return False
