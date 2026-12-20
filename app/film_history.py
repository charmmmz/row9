"""Read-only milestones for one title. Never convert shared history into personal tasks."""
import json
import os
import re
from collections import defaultdict
from datetime import datetime

from app.activity import optional, torrent_digest
from app.db.models import (ActivityEvent as Event, ActivityTask as Task, DOWNLOADHISTORY as Download,
                           DOWNLOADMEDIAIDENTITY as Identity, TRANSFERHISTORY as Transfer)
from app.download_media_identity import info_hash, tmdb_key
from app.library_specs import file_match


def _timestamp(value):
    # NAStool wrote local wall time. Jellyfin uses UTC with up to seven fractional digits.
    if not isinstance(value, str) or not re.match(r"^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d", value):
        return None
    try:
        stamp = datetime.fromisoformat(re.sub(r"\.\d+", "", value).replace("Z", "+00:00"))
        return int(stamp.timestamp())
    except (ValueError, OverflowError, OSError):
        return None


def _name(value):
    if not value or re.search(r"(?i)://|magnet:|[?#\r\n]", value):
        return ""
    return value.replace("\\", "/").rsplit("/", 1)[-1]


def _recorded(intervals, stamp):
    # A legacy write can happen before the monitor observes the same event.
    # Allow for writes on either side of the event's one-second precision.
    return any(start - 1 <= stamp <= end + 1 for start, end in intervals)


def _submissions(db, kind, mid, covered):
    names = defaultdict(set)
    for row in db.query(Identity.TYPE, Identity.TORRENT_NAME, Identity.DOWNLOAD_ID).filter(Identity.TMDBID == mid):
        digest = info_hash(row.DOWNLOAD_ID)
        if digest and row.TORRENT_NAME and tmdb_key(row.TYPE, mid) == (kind, mid):
            names[row.TORRENT_NAME].add(digest)

    seen = set()
    rows = db.query(Download.TYPE, Download.DATE, Download.TORRENT, Download.ENCLOSURE).filter(Download.TMDBID == mid)
    for row in rows:
        stamp = _timestamp(row.DATE)
        if not stamp or tmdb_key(row.TYPE, mid) != (kind, mid):
            continue
        digest = ""
        if (row.ENCLOSURE or "").lower().startswith("magnet:?"):
            digest = torrent_digest(row.ENCLOSURE)
        matches = names.get(row.TORRENT)
        if not digest and matches and len(matches) == 1:
            digest = next(iter(matches))
        # Re-adding a release later is a separate submission, even with the same hash.
        if digest and _recorded(covered.get(digest, ()), stamp):
            continue
        key = stamp, digest or row.TORRENT
        if key in seen:
            continue
        seen.add(key)
        yield {"kind": "submitted", "time": stamp, "detail": _name(row.TORRENT)}


@optional
def _library_dates(mid):
    from app.db.media_db import MediaDb
    from app.mediaserver.media_server import MediaServer
    from app.utils.types import MediaServerType

    if MediaServer().get_type() != MediaServerType.JELLYFIN:
        return {}
    dates = defaultdict(set)
    for row in MediaDb().film_rows("Jellyfin", ["Movie", "movie"], tmdbid=mid):
        key, stamp = file_match(row.PATH), _timestamp(row.DATE_CREATED)
        if key and stamp:
            dates[key].add(stamp)
    return {key: next(iter(values)) for key, values in dates.items() if len(values) == 1}


def _transfers(db, kind, mid, covered, library):
    rows = db.query(Transfer.TYPE, Transfer.DATE, Transfer.DEST_PATH, Transfer.DEST_FILENAME,
                    Transfer.SOURCE_PATH, Transfer.SOURCE_FILENAME,
                    Transfer.MODE, Transfer.SEASON_EPISODE).filter(Transfer.TMDBID == int(mid))
    seen = set()
    # A series creation date says nothing about when a particular episode was added.
    targets = defaultdict(set)
    for row in rows:
        stamp = _timestamp(row.DATE)
        if not stamp or tmdb_key(row.TYPE, mid) != (kind, mid):
            continue
        # Disc directory transfers have a source but no individual destination file.
        source = os.path.join(row.SOURCE_PATH or "", row.SOURCE_FILENAME or "")
        path = os.path.normpath(os.path.join(row.DEST_PATH or "", row.DEST_FILENAME)) if row.DEST_FILENAME else None
        key = stamp, path, source, row.SEASON_EPISODE
        if key in seen or (not path and not row.SOURCE_FILENAME):
            continue
        seen.add(key)
        if _recorded(covered.get(path, ()), stamp):
            continue
        name = _name(row.DEST_FILENAME or row.SOURCE_FILENAME)
        episode = row.SEASON_EPISODE if kind == "TV" else None
        detail = " · ".join(filter(None, (episode, row.MODE, name)))
        yield {"kind": "sorted", "time": stamp, "detail": detail}
        if library and kind == "MOV" and (key := file_match(path)):
            targets[key].add(path)
    if targets:
        for key, stamp in (_library_dates(mid) or {}).items():
            if key in targets and len(targets[key]) == 1:
                yield {"kind": "indexed", "time": stamp, "detail": "Jellyfin · " + _name(next(iter(targets[key])))}


def film_history(db, tasks, kind, mid, *, downloads, organize, library):
    submitted, sorted_files = defaultdict(list), defaultdict(list)
    milestones = tasks.join(Event, Event.task == Task.id).filter(Event.kind.in_(("submitted", "sorted")))
    for created, digest, files, kind_event, stamp in milestones.with_entities(
            Task.created, Task.digest, Task.files, Event.kind, Event.time):
        if downloads and kind_event == "submitted" and info_hash(digest):
            submitted[info_hash(digest)].append((created, stamp))
        if organize and kind_event == "sorted":
            for path in json.loads(files or "[]"):
                sorted_files[os.path.normpath(path)].append((created, stamp))
    events = []
    if downloads:
        events.extend(_submissions(db, kind, mid, submitted))
    if organize:
        events.extend(_transfers(db, kind, mid, sorted_files, library))
    order = {"submitted": 0, "sorted": 1, "indexed": 2}
    return sorted(events, key=lambda e: (e["time"], order[e["kind"]], e["detail"]), reverse=True)
