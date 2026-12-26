"""Verify a one-file download before removing both links of a library version."""
import time
from dataclasses import dataclass
from typing import Any
from pathlib import Path

from sqlalchemy.orm import Session

import log
from app.activity import ActivityLog, Task
from app.download_state import torrent_state
from app.downloader import Downloader
from app.downloader.qbittorrent_storage import download_disks
from app.subtitle_files import SubtitleError, digest, fingerprint
from app.subtitle_origin import hardlink_sources
from app.transfer_history_paths import delete_planned_files, stat_signature
from app.utils.types import DownloaderType
from config import Config, PT_TAG
from web.backend import download_manager as manager
from web.backend.file_tools import contained

_UNVERIFIED = "无法唯一核对下载源文件和任务"
_SHARED = "下载任务包含多个文件，不能单独删除源文件"


@dataclass
class Download:
    source: Path
    kind: DownloaderType
    client: Any
    task: dict
    shared: bool

    def stamp(self, library_stamp):
        return digest(("full", library_stamp, fingerprint(self.source), self.task["identity"]))

    def preview(self, signer, library_stamp):
        info = dict(path=str(self.source), client=manager.LABELS[self.kind], name=self.task["name"])
        if self.shared:
            info["blocked"] = _SHARED
        else:
            info["ticket"] = signer.dumps(self.stamp(library_stamp))
        return info


def _source(video, data, locations):
    sources, libraries = locations
    # qBittorrent may save the same relative path on a second configured disk.
    disks = download_disks(Config().get_config() or {})
    allowed = {**sources, **{key: Path(d["nas"]) for key, d in disks.items()}}
    candidates = {
        p for p in hardlink_sources(video, data["kind"], data["mid"])
        if p != video and p.is_absolute() and contained(p, allowed)
        and not (p.name == video.name and p.parent.samefile(video.parent))
        and not any(contained(p, folders) for folders in libraries.values())
        and p.is_file() and p.samefile(video)
    }
    if len(candidates) != 1:
        raise SubtitleError(_UNVERIFIED)
    return candidates.pop()


def _matches(dl, source):
    """Check all clients, including untagged tasks, without walking media directories."""
    checks = 0
    for kind in manager.clients(dl):
        if kind not in manager.LABELS:
            raise SubtitleError(_UNVERIFIED)
        client = dl.activity_client(kind.value)
        rows, failed = client.get_torrents()
        if failed or rows is None:
            raise SubtitleError("下载器暂时不可用")
        for raw in rows:
            qb = kind == manager.QB
            folder = raw.get("save_path" if qb else "downloadDir")
            if not folder:
                raise SubtitleError(_UNVERIFIED)
            base = Path(client.get_replace_path(folder))
            if base not in source.parents:
                continue
            content = raw.get("content_path") if qb else None
            if content:
                path = Path(client.get_replace_path(content))
                if path != source and path not in source.parents:
                    continue
            # Older clients with a common save root may not report content paths.
            checks += 1
            task = manager.normalize(kind, raw)
            if checks > 12 or not task:
                raise SubtitleError(_UNVERIFIED)
            files = manager._files(client, task["id"], kind)
            if not files:
                raise SubtitleError(_UNVERIFIED)
            relative = source.relative_to(base).as_posix()
            members = [f for f in files if f["name"] == relative]
            if members:
                if len(members) != 1 or members[0]["size"] != source.stat().st_size:
                    raise SubtitleError(_UNVERIFIED)
                yield Download(source, kind, client, task, len(files) > 1), raw
            elif content and path == source:
                raise SubtitleError(_UNVERIFIED)


def _check_activity(owner, task):
    with Session(ActivityLog().engine) as db:
        rows = db.query(Task).filter_by(client=task["client"], digest=task["id"]).filter(
            Task.created.between(task["added"] - 120, task["added"] + 120))
        for row in rows:
            if row.owner != owner or row.state not in ("ready", "sorted", "handled"):
                raise SubtitleError("下载任务归属不明或仍在整理")


def inspect(video, data, locations, owner):
    source = _source(video, data, locations)
    matches = list(_matches(Downloader(), source))
    if len(matches) != 1:
        raise SubtitleError(_UNVERIFIED)
    download, raw = matches[0]
    qb = download.kind == manager.QB
    if (Config().get_config("pt") or {}).get("pt_monitor_only"):
        tags = [tag.strip() for tag in raw.get("tags", "").split(",")] if qb else raw.get("labels", [])
        if PT_TAG not in tags:
            raise SubtitleError(_UNVERIFIED)
    if not download.task["added"] or torrent_state(raw, qb=qb).activity != "complete":
        raise SubtitleError("下载尚未完成或文件状态已变化")
    _check_activity(owner, download.task)
    return download


def remove(download, owner, video, signature):
    # Never let a downloader recursively delete a save directory. Wait for the
    # task to disappear before unlinking exactly the two verified regular files.
    if download.shared:
        raise SubtitleError(_SHARED)
    task = download.task
    try:
        if download.client.delete_torrents(ids=task["id"], delete_file=False) is False:
            raise SubtitleError("下载任务移除失败，文件已保留", 503)
        for delay in (0, .2, .5):
            if delay:
                time.sleep(delay)
            rows, failed = download.client.get_torrents()
            key = "hash" if download.kind == manager.QB else "hashString"
            if not failed and rows is not None and not any(r.get(key, "").lower() == task["id"] for r in rows):
                break
        else:
            raise SubtitleError("未确认下载任务已移除，文件已保留，请核对下载器")
        if next(_matches(Downloader(), download.source), None):
            raise SubtitleError("还有任务使用下载源文件，已停止删除")
    except SubtitleError:
        raise
    except Exception as error:
        raise SubtitleError("下载任务状态未知，文件已保留，请核对下载器", 503) from error

    try:
        for path in (download.source, video):
            if path.resolve() != path or stat_signature(path.lstat()) != signature:
                raise ValueError("文件已变化")
        delete_planned_files({download.source: signature, video: signature}, shared_links=2)
    except (OSError, ValueError) as error:
        raise SubtitleError("已移除下载任务，文件未能全部删除，请核对下载目录和片库") from error
    try:
        manager.record_removal(owner, download.kind, task, True)
    except Exception as error:
        log.warn(f"【删除版本】下载记录更新失败：{type(error).__name__}")
