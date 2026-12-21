"""Shared TMDB responses and public artwork. Never store a user's decorated cards or media-server images."""
import hashlib
import json
import logging
import re
import sqlite3
import time
from contextlib import closing
from functools import lru_cache
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qsl, urlencode, urlsplit
from weakref import WeakValueDictionary

from config import Config

DAY = 86400
MAX_BYTES = 256 * 1024 * 1024
_IMAGE = re.compile(r"/t/p/(original|[wh][0-9]+(?:_[a-zA-Z0-9_]+)?)/([a-zA-Z0-9_-]+\.(?:jpg|jpeg|png|webp|avif))")
_log = logging.getLogger(__name__)


def image_url(url, *, preview=False, portrait=False):
    """Only public CDN paths. Keep original artwork and list renditions separate."""
    try:
        parts = urlsplit(url or "")
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or parts.netloc.lower() not in ("image.tmdb.org", "media.themoviedb.org"):
        return None
    match = _IMAGE.fullmatch(parts.path)
    if not match:
        return None
    size, file = match.groups()
    if portrait:
        size = "w185"
    elif preview and size in ("original", "w1280"):
        size = "w780"
    return f"https://image.tmdb.org/t/p/{size}/{file}"


class TMDBCache:
    def __init__(self, path, limit=MAX_BYTES, clock=time.time):
        self.path = Path(path)
        self.limit = limit
        self.clock = clock
        self._guard = Lock()
        self._locks = WeakValueDictionary()

    def _lock(self, key):
        # Collapse concurrent misses for one rendition without holding a DB lock during a download.
        with self._guard:
            return self._locks.setdefault(key, Lock())

    def _open(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=1)
        db.execute("""CREATE TABLE IF NOT EXISTS entries (
            key TEXT PRIMARY KEY, updated INTEGER, mime TEXT, body BLOB, spec TEXT, used INTEGER)""")
        return db

    def _get(self, key, *, touch=False):
        try:
            now = int(self.clock())
            with closing(self._open()) as db, db:
                row = db.execute("SELECT updated, mime, body, used FROM entries WHERE key=? AND updated>?",
                                 (key, now - 7 * DAY)).fetchone()
                if touch and row and (row[3] or 0) < now - DAY:
                    db.execute("UPDATE entries SET used=? WHERE key=?", (now, key))
                return row
        except (OSError, sqlite3.Error):
            return None

    def _save(self, key, mime, body, spec=None, background=False):
        if not body or len(body) > min(self.limit, 8 * 1024 * 1024):
            return
        now = int(self.clock())
        try:
            with closing(self._open()) as db, db:
                db.execute("""INSERT INTO entries VALUES (?,?,?,?,?,?)
                          ON CONFLICT(key) DO UPDATE SET updated=excluded.updated, mime=excluded.mime,
                          body=excluded.body, used=COALESCE(excluded.used, entries.used)""",
                           (key, now, mime, body, spec, None if background else now))
                db.execute("DELETE FROM entries WHERE updated<=?", (now - 7 * DAY,))
                size = db.execute("SELECT SUM(length(body)) FROM entries").fetchone()[0] or 0
                if size > self.limit:
                    for rowid, length in db.execute(
                            "SELECT rowid,length(body) FROM entries ORDER BY updated,rowid").fetchall():
                        db.execute("DELETE FROM entries WHERE rowid=?", (rowid,))
                        size -= length
                        if size <= self.limit:
                            break
        except (OSError, sqlite3.Error) as exc:
            _log.warning("无法写入 TMDB 缓存，已直接返回结果 (%s)", type(exc).__name__)

    def recent(self):
        """Only revisit recently requested public first pages, never arbitrary searches."""
        try:
            with closing(self._open()) as db, db:
                db.execute("DELETE FROM entries WHERE updated<=?", (int(self.clock()) - 7 * DAY,))
                rows = db.execute("""SELECT spec FROM entries WHERE spec IS NOT NULL AND used>?
                                  ORDER BY used DESC LIMIT 12""", (int(self.clock()) - 7 * DAY,))
                return [tuple(json.loads(spec)) for spec, in rows]
        except (OSError, sqlite3.Error, ValueError):
            return []

    def feed(self, domain, action, query, language, load, *, refresh=False):
        params = sorted(parse_qsl(query))
        spec = json.dumps([action, urlencode(params), language])
        key = hashlib.sha256((domain + spec).encode()).hexdigest()
        ttl = 6 * 3600 if action.endswith("/day") else DAY
        # Readers can still use the last good page during the scheduled refresh.
        if not refresh:
            row = self._get(key, touch=True)
            if row and self.clock() - row[0] < ttl:
                return json.loads(row[2])
        with self._lock(key):
            row = self._get(key)
            if row and not refresh and self.clock() - row[0] < ttl:
                return json.loads(row[2])
            try:
                data = load()
            except Exception:
                if not row:
                    raise
                _log.warning("TMDB 榜单暂不可用，沿用上一次结果")
                return json.loads(row[2])
            if not isinstance(data, dict) or not isinstance(data.get("results"), list) or not data["results"]:
                return json.loads(row[2]) if row else data
            # The TMDB client adds local state only after reading this response.
            if not _daily_feed(action, params):
                spec = None
            self._save(key, "application/json", json.dumps(data, ensure_ascii=False).encode(), spec, refresh)
            return data

    def image(self, target):
        url = image_url(target)
        if not url:
            return None
        return self._cdn_image(url, "https://www.themoviedb.org/")

    def fanart_image(self, filename):
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,255}\.(?:jpg|jpeg|png|webp)", filename or ""):
            return None
        return self._cdn_image("https://assets.fanart.tv/fanart/" + filename, "https://fanart.tv/")

    def _cdn_image(self, url, referer):
        with self._lock(url):
            row = self._get(url)
            if row:
                return row[1], row[2]
            from app.utils import RequestUtils
            res = RequestUtils(headers={"User-Agent": Config().get_ua(), "Referer": referer},
                               proxies=Config().get_proxies(), timeout=10).get_res(url=url, allow_redirects=False)
            if res is None or res.status_code != 200 or not res.content:
                return None
            mime = (res.headers.get("content-type") or "image/jpeg").split(";")[0].strip().lower()
            if mime not in ("image/jpeg", "image/png", "image/webp", "image/avif"):
                return None
            self._save(url, mime, res.content)
            return mime, res.content


def _daily_feed(action, params):
    if len(dict(params)) != len(params):
        return False
    params = dict(params)
    if params.get("page") != "1":
        return False
    if re.fullmatch(r"/trending/(?:movie|tv|all)/(?:day|week)", action):
        return set(params) == {"page"}
    if action not in ("/discover/movie", "/discover/tv") or params.get("sort_by") != "popularity.desc":
        return False
    if len(params) != 4:
        return False
    if params.get("with_watch_monetization_types") == "flatrate":
        return bool(re.fullmatch("[A-Z]{2}", params.get("watch_region", "")))
    return params.get("with_release_type") == "2|3" and bool(re.fullmatch("[A-Z]{2}", params.get("region", "")))


@lru_cache(maxsize=1)
def tmdb_cache():
    return TMDBCache(Path(Config().get_config_path()) / "cache" / "tmdb.sqlite3")
