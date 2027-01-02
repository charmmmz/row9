"""Report individual episode deliveries without giving a child control of the torrent."""
import json
import os
import re
from pathlib import PurePosixPath

from app.activity import ACTIVE, Task, display_media_size
from app.download_state import torrent_fields
from app.torrent_recognition import video_members
from app.utils.types import DownloaderType


def is_pack(media):
    return (media.get("type") == "TV" and not media.get("delivery")
            and not re.fullmatch(r"S\d+E\d+", media.get("episode") or "", re.I))


def selected_files(client, kind, digest, source):
    """Use downloader bytes, never the apparent size of a preallocated hard link."""
    if kind == DownloaderType.TR.value:
        torrent = torrent_fields(client.trc.get_torrent(digest, arguments=["hashString", "files", "fileStats"]))
        if (torrent.get("hashString") or "").lower() != digest:
            return None
        stats = torrent.get("fileStats") or []
        rows = torrent.get("files") or []
        if len(stats) != len(rows):
            return None
        files = [(row, row.get("bytesCompleted") == row.get("length")) for row, stat in zip(rows, stats)
                 if stat.get("wanted")]
    else:
        rows = client.get_files(digest) or []
        files = [(row, row.get("progress") == 1) for row in rows if row.get("priority", 1)]
    members = video_members([row for row, _ in files])
    if not members:
        return None
    complete = {row["name"].replace("\\", "/") for row, done in files if done}
    selected = {}
    root = PurePosixPath(source)
    for member in members:
        relative = PurePosixPath(member.path)
        # A single-file qBittorrent job can report the file as content_path
        # while the manifest still includes its enclosing release directory.
        if len(members) == 1 and root.parts[-len(relative.parts):] == relative.parts:
            relative = PurePosixPath(".")
        elif relative.parts[0] == root.name:
            relative = relative.relative_to(root.name)
        selected[str(root / relative)] = member.size if member.path in complete else 0
    return selected


def split_episodes(store, task, entries, client=None):
    """One child per transferred file. Repeated polls and concurrent callbacks share the same writer."""
    if not entries:
        return []
    finished = selected_files(client, task.client, task.digest, task.source) if client else None
    if task.state in ACTIVE and not finished:
        return []
    media = json.loads(task.media)
    selected = set(finished) if finished else set(media.get("_selected", []))
    outputs = set(json.loads(task.files or "[]"))
    candidates = {}
    sources = set()
    for row in entries:
        episode = (row.SEASON_EPISODE or "").replace(" ", "").upper()
        if not re.fullmatch(r"S\d+E\d+(?:-E\d+)?", episode):
            continue
        source = os.path.join(row.SOURCE_PATH, row.SOURCE_FILENAME)
        if selected and source not in selected:
            continue
        if finished and not finished[source]:
            continue
        dest = os.path.join(row.DEST_PATH, row.DEST_FILENAME)
        if outputs and dest not in outputs:
            continue
        sources.add(source)
        candidates[dest] = (episode, display_media_size(finished.get(source)) if finished else "")
    if not candidates and not finished:
        return []
    if (task.state in ACTIVE and selected == set(media.get("_selected", []))
            and candidates.keys() <= media.get("_episodes", {}).keys()):
        return []
    created = []
    with store.writer() as db:
        parent = db.get(Task, task.id)
        if not parent or parent.latest != task.latest or parent.source != task.source:
            return []
        if parent.state not in ACTIVE + ("complete", "sorted"):
            return []
        media = json.loads(parent.media)
        if finished:
            media["_selected"] = sorted(selected)
        known = media.setdefault("_episodes", {})
        for path, (episode, size) in candidates.items():
            if path in known:
                continue
            fields = {k: v for k, v in media.items() if not k.startswith("_")}
            fields.update(episode=episode, size=size)
            child = Task(owner=parent.owner, created=parent.created, media=json.dumps(fields, ensure_ascii=False),
                         files=json.dumps([path]))
            db.add(child)
            db.flush()
            store.append(db, child, "complete", size)
            store.append(db, child, "sorted", "1 个文件")
            known[path] = child.id
            created.append(child)
        parent.media = json.dumps(media, ensure_ascii=False)
        if (parent.state in ("complete", "sorted") and known
                and (outputs <= known.keys() if outputs else selected <= sources)):
            store.append(db, parent, "handled", "已按集记录")
    return created
