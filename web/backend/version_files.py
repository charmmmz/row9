"""Remove one live library video. The client supplies identity, never a filesystem path."""

import re
from pathlib import Path

import log
from app import subtitle_index
from app.activity import ActivityLog
from app.filetransfer import FileTransfer
from app.subtitle_files import SubtitleError, digest, fingerprint
from app.transfer_history_paths import delete_planned_files, stat_signature
from web.backend import subtitle_center, version_download
from web.backend.download_manager import verify
from web.backend.file_manager import VIDEO, roots
from web.backend.file_tools import contained
from web.backend.subtitles import resolve_version

_FIELDS = ("server", "kind", "mid", "item", "season", "episode", "key")


def _library_video(remote, kind, locations=None):
    # Only accept an exact path or the known same-volume /media-N/library bind mount.
    # A filename or a matching suffix on another disk cannot authorize deletion.
    path = Path(remote)
    if (not path.is_absolute() or path.suffix.lower() not in VIDEO
            or any(p.startswith(".") or p.upper() in {"BDMV", "VIDEO_TS"} for p in path.parts)):
        raise SubtitleError("仅支持删除片库中的独立视频文件")
    sources, libraries = locations or roots(ActivityLog(), FileTransfer())
    destinations = dict(libraries[kind])
    if kind == "TV":
        destinations.update(libraries["ANIME"])
    candidates = [path]
    if re.fullmatch(r"media-\d+", path.parts[1]) and path.parts[2:3] != ("library",):
        candidates.append(Path("/", path.parts[1], "library", *path.parts[2:]))
    matches = [p for p in candidates if contained(p, destinations) and p.is_file()]
    if len(matches) != 1 or contained(matches[0], sources) or any(root in path.parents for root in sources.values()):
        raise SubtitleError("无法唯一核对片库路径，或文件位于下载、监控目录，已取消删除")
    return matches[0]


def _notify(media, server, remote, item_id, video, key):
    try:
        subtitle_index.modified(video)
        subtitle_center.changed(key)
    except Exception as error:
        log.warn(f"【删除版本】字幕索引更新失败：{type(error).__name__}")
    try:
        if server == "jellyfin":
            return bool(media.server.notify_removed(remote))
        return bool(media.server.refresh_item(item_id))
    except Exception as error:
        log.warn(f"【删除版本】通知媒体服务器失败：{type(error).__name__}")
        return False


def _download_preview(video, data, locations, owner, links, signer, payload):
    if links > 2:
        return {"blocked": "还有其他硬链接，请先核对文件位置"}
    try:
        task = version_download.inspect(video, data, locations, owner)
        return task.preview(signer, payload)
    except SubtitleError as error:
        return {"blocked": str(error)}
    except Exception as error:
        log.warn(f"【删除版本】下载源核对失败：{type(error).__name__}")
        return {"blocked": "暂时无法核对下载任务"}


def handle(operation, data, types, signer, *, download_owner=None):
    from web.action import history_delete_lock

    remove = operation == "remove"
    full = remove and isinstance(data, dict) and data.get("scope") == "full"
    if full and not download_owner:
        raise SubtitleError("彻底删除需要下载管理权限", 403)
    fields = set(_FIELDS) | ({"confirmed", "ticket"} if remove else set())
    if full:
        fields.add("scope")
    if (operation not in ("preview", "remove") or not isinstance(data, dict) or set(data) != fields
            or data["server"] not in ("jellyfin", "emby")
            or (remove and (data["confirmed"] is not True or not isinstance(data["ticket"], str)
                            or not 1 <= len(data["ticket"]) <= 1024))):
        raise SubtitleError("请先核对要删除的版本并明确确认", 400)
    row, info, source, _, remote, media = resolve_version(data, types, exact_item=True)
    item_id = str(info.get("Id") or "")
    if (row.SERVER.lower() != data["server"] or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id)
            or (data["kind"] == "MOV" and item_id != data["item"])
            or info.get("Type") not in (None, "Movie" if data["kind"] == "MOV" else "Episode")
            or (info.get("PartCount") or 1) != 1 or source.get("IsRemote")
            or source.get("Protocol", "File") != "File"
            or remote != (source.get("Path") or info.get("Path"))):
        raise SubtitleError("无法核对独立的本地视频，请刷新片库")
    if data["kind"] == "TV" and (
            info.get("SeriesId", row.ITEM_ID) != row.ITEM_ID or info.get("ParentIndexNumber") != data["season"]
            or info.get("IndexNumber") != data["episode"]
            or (info.get("IndexNumberEnd") or info["IndexNumber"]) != data["episode"]):
        raise SubtitleError("无法单独删除合并文件或集号不明确的版本")
    locations = roots(ActivityLog(), FileTransfer())
    video = _library_video(remote, data["kind"], locations)
    with history_delete_lock:
        stat = video.lstat()
        if source.get("Size") is not None and source["Size"] != stat.st_size:
            raise SubtitleError("文件大小与片库不一致，请同步片库后重试")
        signature = stat_signature(stat)
        payload = digest(([data[k] for k in _FIELDS], fingerprint(video), signature, stat.st_nlink))
        if full:
            if stat.st_nlink != 2:
                raise SubtitleError("硬链接已变化，请重新核对")
            task = version_download.inspect(video, data, locations, download_owner)
            verify(signer, data["ticket"], task.stamp(payload))
            for path in (video, task.source):
                current = path.lstat()
                if path.resolve() != path or stat_signature(current) != signature or current.st_nlink != 2:
                    raise SubtitleError("文件已变化，请重新核对")
            version_download.remove(task, download_owner, video, signature)
        elif remove:
            verify(signer, data["ticket"], payload)
            delete_planned_files({video: signature}, shared_links=stat.st_nlink)
    if not remove:
        preview = {"ticket": signer.dumps(payload), "path": str(video), "size": stat.st_size, "links": stat.st_nlink}
        if download_owner and stat.st_nlink > 1:
            preview["download"] = _download_preview(video, data, locations, download_owner, stat.st_nlink, signer, payload)
        return preview
    return {"removed": True, "refreshed": _notify(media, data["server"], remote, item_id, video, data["key"])}
