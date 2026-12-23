"""Write missing metadata to an authorized CloudDrive mount without opening videos."""

import json
import os
import stat
import tempfile
from collections import Counter
from pathlib import Path

import log
from app.media.scraper import Scraper
from app.media.tmdb_cache import tmdb_cache
from app.utils.types import MediaType
from config import TMDB_IMAGE_ORIGINAL_URL


class _SourceChanged(RuntimeError):
    pass


def _verify(video):
    path = Path(video["Path"])
    attrs = path.lstat()
    if (not stat.S_ISREG(attrs.st_mode) or path.resolve(strict=True) != path
            or (attrs.st_size, attrs.st_mtime_ns) != (video["Size"], video["mtime"])):
        raise OSError("视频已发生变化")


def _create(video, target, body, current):
    _verify(video)
    if target.parent not in Path(video["Path"]).parents or target.parent.resolve(strict=True) != target.parent:
        raise OSError("目录已发生变化")
    if not current():
        raise _SourceChanged("CloudDrive 挂载来源已变更，已停止写入")
    # Exclusive creation also protects an existing dangling link or a file
    # uploaded by another client between directory listing and publication.
    with target.open("xb") as output:
        created = os.fstat(output.fileno())
        try:
            output.write(body)
            output.flush()
        except OSError:
            # Do not leave truncated metadata that will be skipped on every retry.
            if created.st_ino and os.path.samestat(created, target.lstat()):
                target.unlink()
            raise


def _artwork(info, movie):
    stem = movie.stem if movie else ""
    yield stem or "poster", info.get("poster_path")
    yield (stem + "-" if stem else "") + "fanart", info.get("backdrop_path")
    logos = (info.get("images") or {}).get("logos") or []
    if logos:
        yield (stem + "-" if stem else "") + "logo", logos[0].get("file_path")


def _title_files(scraper, info, movie, folder, scratch, counts):
    options = {"basic": True, "credits": True}
    nfo = movie.with_suffix(".nfo") if movie else folder / "tvshow.nfo"
    if not nfo.exists() and not (movie and ((folder / "movie.nfo").exists() or movie.with_suffix(".xml").exists())):
        if movie:
            scraper.gen_movie_nfo_file(info, None, options, scratch, movie.stem)
        else:
            scraper.gen_tv_nfo_file(info, None, options, scratch)
        yield nfo, (scratch / nfo.name).read_bytes()
    for stem, image in _artwork(info, movie):
        if not image or any((folder / (stem + ext)).exists() for ext in (".jpg", ".png", ".jpeg", ".webp")):
            continue
        data = tmdb_cache().image(TMDB_IMAGE_ORIGINAL_URL % image)
        suffix = {"image/jpeg": ".jpg", "image/png": ".png", "image/webp": ".webp"}.get(data[0]) if data else None
        if not suffix:
            counts["failed"] += 1
            continue
        yield folder / (stem + suffix), data[1]


def _episode_files(scraper, mid, files, scratch, counts, current):
    seasons = {}
    for video in files:
        season, number = video["ParentIndexNumber"], video["IndexNumber"]
        target = Path(video["Path"]).with_suffix(".nfo")
        if not number or video.get("IndexNumberEnd") not in (None, number):
            counts["skipped"] += 1
            continue
        try:
            if target.exists() or target.with_suffix(".xml").exists():
                continue
            if season not in seasons:
                seasons[season] = scraper.media.get_tmdb_tv_season_detail(mid, season) or {}
            data = seasons[season]
            episodes = [ep for ep in data.get("episodes") or () if ep.get("episode_number") == number
                        and ep.get("season_number", season) == season and str(ep.get("show_id", mid)) == mid]
            if len(episodes) != 1 or not episodes[0].get("id"):
                counts["skipped"] += 1
                continue
            scraper.gen_tv_episode_nfo_file({"episodes": episodes}, {"episode_basic": True, "episode_credits": True},
                                            season, number, scratch, "episode")
            _create(video, target, (scratch / "episode.nfo").read_bytes(), current)
            counts["written"] += 1
        except FileExistsError:
            continue
        except (OSError, ValueError):
            counts["failed"] += 1


def export_missing(items, progress, current):
    """Only consume this scan's verified paths, never file names supplied by a client."""
    scraper = Scraper()
    counts = {"written": 0, "skipped": 0, "failed": 0}
    folders = Counter(row["path"] for row in items if row["type"] == "Series")
    for n, row in enumerate(items):
        if not current():
            raise _SourceChanged("CloudDrive 挂载来源已变更，已停止写入")
        progress.update(ptype="mediasync", value=70 + 29 * n // len(items), text="正在补齐 NFO 和图片")
        mid = row["tmdbid"]
        if not mid:
            counts["skipped"] += 1
            continue
        data = json.loads(row["mount_record"])
        files = data["files"]
        movie = Path(row["path"]) if row["type"] == "Movie" else None
        try:
            # Generate XML locally. Never pass the mount to the legacy scraper,
            # which can otherwise overwrite files or extract video thumbnails.
            with tempfile.TemporaryDirectory() as directory:
                scratch = Path(directory)
                if movie or (data["series_folder"] and folders[row["path"]] == 1):
                    info = scraper.media.get_tmdb_info(MediaType.MOVIE if movie else MediaType.TV, mid,
                                                       append_to_response="credits,external_ids,images")
                    if not info or str(info.get("id")) != mid:
                        raise ValueError("无法核对作品")
                    folder = movie.parent if movie else Path(row["path"])
                    for target, content in _title_files(scraper, info, movie, folder, scratch, counts):
                        try:
                            _create(files[0], target, content, current)
                            counts["written"] += 1
                        except FileExistsError:
                            continue
                if not movie:
                    _episode_files(scraper, mid, files, scratch, counts, current)
        except _SourceChanged:
            raise
        except Exception as error:
            counts["failed"] += 1
            log.warn(f"【CloudDrive】写入资料失败：{type(error).__name__}")
    return counts
