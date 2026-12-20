"""Prepared title PNGs only. Keep private artwork out of the public TMDB cache."""
import hashlib
import json
import sqlite3
import time
from contextlib import closing
from functools import lru_cache
from pathlib import Path
from threading import Lock
from weakref import WeakValueDictionary

from config import Config


class LogoCache:
    def __init__(self, path, *, limit=64 * 1024 * 1024, clock=time.time):
        self.path = Path(path)
        self.limit = limit
        self.clock = clock
        self._guard = Lock()
        self._locks = WeakValueDictionary()

    def _open(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=0.25)
        db.execute("""CREATE TABLE IF NOT EXISTS logos (
            key TEXT PRIMARY KEY, expires INTEGER NOT NULL, png BLOB NOT NULL)""")
        return db

    def resolve(self, identity, load):
        """None means a failed request. Only a confirmed miss (empty bytes) gets a short TTL."""
        key = hashlib.sha256(json.dumps(identity).encode()).hexdigest()
        with self._guard:
            lock = self._locks.setdefault(key, Lock())
        with lock:
            try:
                with closing(self._open()) as db:
                    row = db.execute("SELECT png FROM logos WHERE key=? AND expires>?",
                                     (key, self.clock())).fetchone()
                    if row:
                        return row[0]
            except (OSError, sqlite3.Error):
                return load()

            png = load()
            if png is None or len(png) > self.limit:
                return png
            now = int(self.clock())
            expires = now + (7 * 86400 if png else 3 * 3600)
            try:
                with closing(self._open()) as db, db:
                    db.execute("DELETE FROM logos WHERE expires<=?", (now,))
                    db.execute("INSERT OR REPLACE INTO logos VALUES (?,?,?)", (key, expires, png))
                    count, size = db.execute("SELECT COUNT(*),SUM(length(png)) FROM logos").fetchone()
                    if count > 2048 or size > self.limit:
                        for rowid, length in db.execute("SELECT rowid,length(png) FROM logos ORDER BY rowid").fetchall():
                            db.execute("DELETE FROM logos WHERE rowid=?", (rowid,))
                            count -= 1
                            size -= length
                            if count <= 2048 and size <= self.limit:
                                break
            except (OSError, sqlite3.Error):
                pass
            return png


@lru_cache(maxsize=1)
def logo_cache():
    return LogoCache(Path(Config().get_config_path()) / "cache" / "clearlogo.sqlite3")
