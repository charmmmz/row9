"""Resolve an original release filename for one already authorized local video."""

import os
import re
from pathlib import Path

from sqlalchemy import or_
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine
from app.db.models import TRANSFERHISTORY as Transfer
from app.download_media_identity import tmdb_key
from app.library_subtitle import VIDEO_EXTENSIONS
from app.transfer_history_paths import audited_paths, current_library_paths, history_path, load_path_audit
from config import Config


def _records(video, identity):
    match = Transfer.DEST_FILENAME == video.name
    if identity:
        # Migrated libraries may have renamed both the file and its containing folder.
        match = or_(match, Transfer.TMDBID == int(identity[1]))
    with Session(_Engine) as db:
        return [r.as_dict() for r in db.query(Transfer).filter(match)]


def _safe_name(name):
    return (isinstance(name, str) and 0 < len(name) <= 255
            and not re.search(r'[/\\:?#\x00-\x1f\x7f]', name)
            and Path(name).suffix.lower() in VIDEO_EXTENSIONS)


def _matching_records(video, records, identity):
    direct, migrated = [], []
    for row in records:
        if not _safe_name(row.get("SOURCE_FILENAME")):
            continue
        media_id = row.get("TMDBID")
        if identity and media_id and tmdb_key(row.get("TYPE"), media_id) != identity:
            continue
        if row.get("DEST_FILENAME") == video.name and Path(row.get("DEST_PATH") or "") == video.parent:
            direct.append(row)
        else:
            migrated.append(row)

    if not direct and migrated:
        audit, mounts = load_path_audit(Config().get_config_path())
        for row in migrated:
            entry = audited_paths(row, audit)
            if entry and current_library_paths(entry, mounts) == [video]:
                direct.append(row)

    return direct


def hardlink_sources(video, kind, mid):
    """Candidates only. Callers must check live file identity and allowed roots."""
    identity = tmdb_key(kind, mid)
    for row in _matching_records(video, _records(video, identity), identity):
        if row.get("MODE") == "硬链接" and row.get("SOURCE_PATH"):
            yield Path(history_path(row, "SOURCE"))


def _resolve(video, records, identity, *, include_same=False):
    verified, recorded = set(), set()
    for row in _matching_records(video, records, identity):
        name = row["SOURCE_FILENAME"]
        if row.get("MODE") == "硬链接" and row.get("SOURCE_PATH"):
            source = Path(history_path(row, "SOURCE"))
            if not source.is_absolute() or ".." in source.parts:
                continue
            try:
                info = source.lstat()
            except FileNotFoundError:
                # The old downloads mount may no longer exist after a migration.
                pass
            else:
                if os.path.samestat(info, video.lstat()):
                    verified.add(name)
                continue
        recorded.add(name)
    names = verified or recorded
    if len(names) == 1:
        name = names.pop()
        if include_same or Path(name).stem.casefold() != video.stem.casefold():
            return name
    return None


def original_filename(video, kind, tmdbid, *, include_same=False):
    """History is optional. Never match on title, TMDB ID or basename alone."""
    try:
        identity = tmdb_key(kind, tmdbid)
        return _resolve(video, _records(video, identity), identity, include_same=include_same)
    except (OSError, SQLAlchemyError, ValueError, TypeError, KeyError) as error:
        log.warn(f"【整理记录】无法核对整理前的文件名：{type(error).__name__}")
        return None
