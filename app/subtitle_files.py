"""Resolve a media server file to one configured library and publish one sidecar."""

import hashlib
import os
import re
import stat
import tempfile
import threading
from pathlib import Path

from app.library_subtitle import LibrarySubtitleService, VIDEO_EXTENSIONS
from config import Config


class SubtitleError(Exception):
    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


def digest(value):
    return hashlib.sha256(repr(value).encode()).hexdigest()


def local_video(remote, kind):
    """Do not guess a volume from a title when several libraries have the same layout."""
    source = Path(remote)
    if not remote or ".." in source.parts or source.suffix.lower() not in VIDEO_EXTENSIONS:
        return None
    cfg = Config().get_config("media") or {}
    roots = set()
    for category in (("movie_path",) if kind == "MOV" else ("tv_path", "anime_path")):
        paths = cfg.get(category) or []
        for raw in paths if isinstance(paths, list) else [paths]:
            if raw and os.path.isabs(raw):
                root = Path(raw).resolve()
                if root.parent != root:
                    roots.add(root)
    candidates = set()
    exact = [root for root in roots if root in source.parents]
    # Keep the volume prefix when Jellyfin mounts /media-N/movies at /media-N/library/movies.
    same_mount = [r for r in roots if r.parts[1:2] == source.parts[1:2]]
    if (not exact and not same_mount and len(source.parts) > 1 and
            re.fullmatch(r"media-\d+", source.parts[1]) and
            any(re.fullmatch(r"media-\d+", r.parts[1]) for r in roots)):
        return None
    for root in exact or same_mount or roots:
        file = source if exact else Path(LibrarySubtitleService.map_to_media_root(remote, str(root)))
        if root in file.parents and file.is_file() and file.resolve() == file:
            candidates.add(file)
    return next(iter(candidates)) if len(candidates) == 1 else None


def fingerprint(file):
    info = file.lstat()
    if not stat.S_ISREG(info.st_mode) or file.resolve() != file:
        raise SubtitleError("文件位置已变更，请重新选择版本")
    return digest((str(file), info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns))


def check_sidecar_owner(video):
    # Two containers with the same stem would both pick up the proposed subtitle.
    if any(other != video and other.stem == video.stem and other.suffix.lower() in VIDEO_EXTENSIONS
           for other in video.parent.iterdir()):
        raise SubtitleError("同名视频无法唯一匹配外挂字幕，请先整理版本")


def output_plan(video, tag, extension, source="assrt"):
    """The suggested names and conflict identity are both part of the confirmation."""
    if source not in ("assrt", "opensubtitles"):
        raise SubtitleError("字幕来源不可用，请重新搜索")
    stem = video.stem + tag + "." + source
    base = video.with_name(stem + extension)
    old = fingerprint(base) if os.path.lexists(base) else None
    copy = base
    if old:
        for index in range(1, 1000):
            copy = video.with_name(f"{stem}.{index}{extension}")
            if not os.path.lexists(copy):
                break
        else:
            raise SubtitleError("同名文件过多，请先整理字幕")
    return {"copy": copy.name, "replace": base.name if old else None, "previous": old}


_write_lock = threading.Lock()


def publish(video, expected, tag, extension, plan, replace, content, source="assrt"):
    """Keep partial downloads invisible. Never truncate the original, including hard links."""
    with _write_lock:
        check_sidecar_owner(video)
        if (fingerprint(video) != expected or output_plan(video, tag, extension, source) != plan
                or (replace and not plan["replace"])):
            raise SubtitleError("视频或同名字幕已变更，请重新确认")
        name = plan["replace" if replace else "copy"]
        destination = video.with_name(name)
        tmp = tempfile.NamedTemporaryFile(dir=video.parent, prefix=".row9-", delete=False)
        path = Path(tmp.name)
        try:
            with tmp:
                tmp.write(content)
                tmp.flush()
                os.fsync(tmp.fileno())
            check_sidecar_owner(video)
            if fingerprint(video) != expected:
                raise SubtitleError("视频文件已变更，请重新确认")
            os.chmod(path, stat.S_IMODE(destination.stat().st_mode) & 0o777 if replace else 0o644)
            if replace:
                if fingerprint(destination) != plan["previous"]:
                    raise SubtitleError("同名字幕已变更，请重新确认")
                os.replace(path, destination)
            else:
                os.link(path, destination)
        finally:
            path.unlink(missing_ok=True)
        return name
