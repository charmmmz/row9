"""On-demand Douban scores for the shared Web and mobile film detail endpoint."""
import logging
import re
import sqlite3
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
from functools import lru_cache
from pathlib import Path
from threading import BoundedSemaphore, Lock
from weakref import WeakValueDictionary

from config import Config

_DAY = 24 * 60 * 60
_RETRY = 60 * 60
_workers = ThreadPoolExecutor(max_workers=2, thread_name_prefix="douban-rating")
_slots = BoundedSemaphore(8)
_log = logging.getLogger(__name__)


def _lookup(imdb_id, category, subject):
    """Return (confirmed ID, score), either nullable, or None for a failed lookup."""
    from app.media.doubanapi import DoubanApi

    api = DoubanApi()
    if subject:
        target = api.rating_detail(subject, category)
    else:
        data = api.rating_search(imdb_id)
        if not isinstance(data, dict) or data.get("banned") or data.get("localized_message"):
            return None
        items = data.get("items")
        if not isinstance(items, list) or type(data.get("total")) is not int:
            return None
        if data["total"] != 1 or len(items) != 1 or not isinstance(items[0], dict):
            return None, None
        item = items[0]
        if item.get("target_type") != category:
            return None, None
        subject = str(item.get("target_id") or "")
        target = item.get("target")

    if not isinstance(target, dict) or target.get("banned") or target.get("localized_message"):
        return None
    if not re.fullmatch(r"[1-9][0-9]{0,15}", subject) or str(target.get("id")) != subject:
        return None
    if target.get("type", category) != category or (target.get("imdb_id") or target.get("imdb") or imdb_id) != imdb_id:
        return None
    rating = target.get("rating")
    if not isinstance(rating, dict) or rating.get("max") != 10:
        return subject, None
    value, count = rating.get("value"), rating.get("count")
    if type(value) not in (float, int) or not 0 < value <= 10 or type(count) is not int or count <= 0:
        return subject, None
    return subject, value


class DoubanRatingCache:
    def __init__(self, path, clock=time.time):
        self.path = Path(path)
        self.clock = clock
        self._guard = Lock()
        self._locks = WeakValueDictionary()

    @contextmanager
    def _db(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(self.path, timeout=0.25)) as db, db:
            db.execute("""CREATE TABLE IF NOT EXISTS ratings (
                imdb_id TEXT, category TEXT, subject TEXT, value REAL, next_check REAL NOT NULL,
                PRIMARY KEY (imdb_id, category))""")
            yield db

    def _read(self, key):
        try:
            with self._db() as db:
                return db.execute("SELECT subject, value, next_check FROM ratings WHERE imdb_id=? AND category=?",
                                  key).fetchone()
        except (OSError, sqlite3.Error):
            return None

    def _refresh(self, key):
        # Recheck after acquiring the per-film lock. Never hold a database connection over HTTP.
        row = self._read(key)
        if row and self.clock() < row[2]:
            return row[:2]
        subject, value = row[:2] if row else (None, None)
        try:
            result = _lookup(*key, subject)
        except Exception as exc:
            _log.warning("豆瓣评分暂不可用 (%s)", type(exc).__name__)
            result = None

        # Keep a verified ID even before voting opens. A failed refresh must not erase a good score.
        if result is not None and (result[1] is not None or value is None):
            subject, value = result
            delay = _DAY
        else:
            delay = _RETRY
        try:
            with self._db() as db:
                # A transient read error must not replace a previously established mapping.
                db.execute("""INSERT INTO ratings (imdb_id, category, subject, value, next_check)
                              VALUES (?, ?, ?, ?, ?)
                              ON CONFLICT(imdb_id, category) DO UPDATE SET subject=excluded.subject,
                                value=COALESCE(excluded.value, ratings.value), next_check=excluded.next_check
                              WHERE ratings.subject IS NULL OR ratings.subject=excluded.subject""",
                           (*key, subject, value, self.clock() + delay))
        except (OSError, sqlite3.Error) as exc:
            _log.warning("无法写入豆瓣评分缓存 (%s)", type(exc).__name__)
        return subject, value

    def get(self, imdb_id, category):
        key = imdb_id, category
        row = self._read(key)
        if row and self.clock() < row[2]:
            return row[:2]

        with self._guard:
            lock = self._locks.setdefault(key, Lock())
        if not row or row[1] is None:
            with lock:
                return self._refresh(key)

        # Serve the last good score immediately, even when the refresh queue is full.
        if not lock.acquire(blocking=False):
            return row[:2]
        if not _slots.acquire(blocking=False):
            lock.release()
            return row[:2]

        def release(_):
            _slots.release()
            lock.release()

        try:
            _workers.submit(self._refresh, key).add_done_callback(release)
        except RuntimeError:
            release(None)
        return row[:2]


@lru_cache(maxsize=1)
def douban_ratings():
    return DoubanRatingCache(Path(Config().get_config_path()) / "cache" / "douban.sqlite3")
