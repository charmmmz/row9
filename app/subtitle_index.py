"""Persistent subtitle inventory. Never use indexed paths to authorize a write."""
import json
import re
import sqlite3
import threading
import time
from contextlib import closing, contextmanager
from pathlib import Path

import log
from app.subtitle_files import digest
from config import Config

_lock = threading.Lock()
_timer = None
_delays = (2, 15, 60, 300)


def schedule(attempt=0):
    """Coalesce bursts. Idle indexes own no timer and do not touch library mounts."""
    global _timer
    with _lock:
        if _timer is not None:
            if _timer.interval <= _delays[attempt]:
                return
            _timer.cancel()
        timer = threading.Timer(_delays[attempt], _drain, args=(attempt,))
        timer.daemon = True
        _timer = timer
        try:
            timer.start()
        except RuntimeError:
            _timer = None
            log.warn("【字幕管理】未能启动增量更新，已保留待处理记录")


def _drain(attempt):
    global _timer
    with _lock:
        if _timer is not threading.current_thread():
            return
        _timer = None
    try:
        from web.backend.subtitle_center import maintain
        if maintain():
            return
    except Exception as exc:
        log.warn(f"【字幕管理】增量更新失败：{type(exc).__name__}")
    if attempt + 1 < len(_delays):
        schedule(attempt + 1)


def path():
    return Path(Config().get_config_path()) / "subtitle-index.sqlite3"


@contextmanager
def _connect():
    with closing(sqlite3.connect(path(), timeout=3)) as db, db:
        yield db


def load(scope):
    """Return None for an unbuilt index. An empty library is a valid snapshot."""
    try:
        with _connect() as db:
            db.execute("CREATE TABLE IF NOT EXISTS inventory (id INTEGER PRIMARY KEY, scope TEXT, header TEXT)")
            db.execute("""CREATE TABLE IF NOT EXISTS files (
                key TEXT PRIMARY KEY, media_id TEXT NOT NULL, revision TEXT NOT NULL, data TEXT NOT NULL)""")
            db.execute("""CREATE TABLE IF NOT EXISTS pending (
                seq INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT, item TEXT, UNIQUE(scope,item))""")
            db.execute("BEGIN")
            row = db.execute("SELECT header FROM inventory WHERE id=1 AND scope=?", (scope,)).fetchone()
            if not row:
                return None
            return json.loads(row[0]), [json.loads(data) for data, in db.execute("SELECT data FROM files")]
    except sqlite3.DatabaseError as exc:
        if getattr(exc, "sqlite_errorcode", None) not in (sqlite3.SQLITE_NOTADB, sqlite3.SQLITE_CORRUPT):
            raise
        # Preserve the damaged index. Never replace a locked or read-only database.
        file = path()
        file.rename(file.with_suffix(f".damaged-{time.time_ns()}"))
        return load(scope)


def save(scope, header, updates, removed=(), *, rebuild=False, consumed=()):
    rows = [(key, value["media_id"], value["revision"], json.dumps(value, ensure_ascii=False, separators=(",", ":")))
            for key, value in updates.items()]
    with _connect() as db:
        db.execute("BEGIN IMMEDIATE")
        if rebuild:
            db.execute("DELETE FROM files")
            db.execute("DELETE FROM pending WHERE scope != ?", (scope,))
        elif not db.execute("SELECT 1 FROM inventory WHERE id=1 AND scope=?", (scope,)).fetchone():
            raise RuntimeError("字幕索引所属媒体库已变化")
        db.executemany("DELETE FROM files WHERE key=?", ((key,) for key in removed))
        db.executemany("INSERT OR REPLACE INTO files VALUES (?,?,?,?)", rows)
        db.executemany("DELETE FROM pending WHERE scope=? AND seq=?", ((scope, seq) for seq in consumed))
        if header is not None:
            db.execute("INSERT OR REPLACE INTO inventory VALUES (1,?,?)", (scope, json.dumps(header)))


def pending(scope):
    with _connect() as db:
        return dict(db.execute("SELECT seq,item FROM pending WHERE scope=? ORDER BY seq", (scope,)))


def revision(item):
    """Compare the shelf's existing stream response without persisting its raw paths or URLs."""
    sources = item.get("MediaSources") or [item]
    tracks = []
    for source in sources:
        streams = source.get("MediaStreams")
        if streams is None and len(sources) == 1:
            streams = item.get("MediaStreams")
        subtitles = [tuple(s.get(k) for k in ("Codec", "Language", "Title", "DisplayTitle", "IsExternal",
                     "IsForced", "IsDefault", "IsCommentary", "IsHearingImpaired", "Path"))
                     for s in streams or [] if s.get("Type") == "Subtitle"]
        tracks.append((source.get("Id"), source.get("Path"), source.get("Size"), bool(streams), subtitles))
    return digest((item.get("SeriesId"), item.get("ParentIndexNumber"), item.get("IndexNumber"), tracks))


def library_synced(server, items=None):
    """Diff a completed spec sync. Never request another library snapshot here."""
    try:
        if not path().is_file():
            return
        from app.subtitle_automation import _scope
        scope = _scope()
        if not scope or (Config().get_config("media").get("media_server") or "emby").lower() != server.lower():
            return
        with _connect() as db:
            if not db.execute("SELECT 1 FROM inventory WHERE id=1 AND scope=?", (scope,)).fetchone():
                return
            # A lightweight sync contains owners only. Missing episode details
            # do not imply that those episodes were removed.
            changed = {"shelf:"}
            if items is not None:
                previous = dict(db.execute("SELECT media_id,revision FROM files"))
                changed.update(key for key in previous.keys() | items.keys()
                               if previous.get(key) != items.get(key) and re.fullmatch(r"[a-zA-Z0-9-]{1,128}", key))
            db.executemany("INSERT OR REPLACE INTO pending(scope,item) VALUES (?,?)",
                           ((scope, key) for key in changed))
        schedule()
    except Exception as exc:
        log.warn(f"【字幕管理】未能登记片库变化：{type(exc).__name__}")


def notify(server, item):
    """Webhook IDs are hints. The reader fetches the actual movie or episode from the server."""
    if type(item) not in (int, str) or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", str(item)):
        return
    _enqueue(str(item), server)


def modified(video):
    """Retain completions even when no browser is polling the in-memory job queue."""
    _enqueue("file:" + digest(str(video)))


def imported(video):
    """Known files may have been replaced even with automatic calibration disabled."""
    _enqueue("import:" + digest(str(video)))


def _enqueue(item, server=None):
    try:
        if not path().is_file():
            return
        from app.subtitle_automation import _scope
        scope = _scope()
        if not scope or (server and (Config().get_config("media").get("media_server") or "emby").lower() != server):
            return
        with _connect() as db:
            # REPLACE allocates a new sequence even for a repeat event during a scan.
            db.execute("INSERT OR REPLACE INTO pending(scope,item) VALUES (?,?)", (scope, str(item)))
        schedule()
    except Exception as exc:
        log.warn(f"【字幕管理】未能登记条目变化：{type(exc).__name__}")
