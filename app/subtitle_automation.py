"""Admin-controlled library runs and deferred, exact matches for new imports."""

import re
import sqlite3
import threading
import time
from contextlib import closing, contextmanager
from datetime import datetime, timezone
from pathlib import Path

import log
from app import subtitle_index, subtitle_sync
from app.library_specs import chinese_subtitles
from app.library_subtitle import LibrarySubtitleService, VIDEO_EXTENSIONS
from app.subtitle_files import SubtitleError, digest, fingerprint, local_video
from config import Config

_SCOPES = {"all": "Movie,Episode", "movies": "Movie", "episodes": "Episode"}
_RETRY = (90, 480, 2700)
_lock = threading.Lock()
_batch = None
_importing = None


def _scope():
    cfg = Config()
    media = cfg.get_config("media") or {}
    server = (media.get("media_server") or "emby").lower()
    target = cfg.get_config(server) or {}
    if server not in ("jellyfin", "emby") or not target.get("host") or not target.get("api_key"):
        return None
    return digest((server, target["host"], target["api_key"], media.get("movie_path"),
                   media.get("tv_path"), media.get("anime_path")))


def _path():
    return Path(Config().get_config_path()) / "subtitle-automation.sqlite3"


@contextmanager
def _store():
    # Paths are resolved anew from the trusted media server, never from a webhook or API payload.
    with closing(sqlite3.connect(_path(), timeout=3)) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, enabled INTEGER NOT NULL)")
        db.execute("""CREATE TABLE IF NOT EXISTS imports (
            key TEXT PRIMARY KEY, scope TEXT, hint TEXT, due INTEGER, attempt INTEGER)""")
        db.execute("CREATE TABLE IF NOT EXISTS declined (key TEXT PRIMARY KEY, until INTEGER)")
        yield db


def _enabled(db):
    return db.execute("SELECT enabled FROM settings WHERE id=1").fetchone() != (0,)


def set_enabled(enabled):
    with _lock:
        with _store() as db:
            db.execute("INSERT OR REPLACE INTO settings VALUES (1, ?)", (int(enabled),))
            if not enabled:
                db.execute("DELETE FROM imports")
        if not enabled and _importing:
            _importing.set()


def _warn(action, error):
    log.warn(f"【字幕校准】{action}：{type(error).__name__}")


def declined(video, subtitle):
    """Do not undo a per-download opt-out when a delayed library notification arrives."""
    try:
        key = subtitle_sync.pair_key(video, subtitle)
        now = int(time.time())
        with _store() as db:
            db.execute("DELETE FROM declined WHERE until < ?", (now,))
            db.execute("INSERT OR REPLACE INTO declined VALUES (?, ?)", (key, now + 86400))
    except Exception as error:
        _warn("未能记录本次跳过", error)


def _record(entries):
    scope = _scope()
    if not scope or not subtitle_sync.available():
        return
    with _store() as db:
        db.execute("BEGIN IMMEDIATE")
        if _enabled(db):
            due = int(time.time()) + 20
            db.execute("DELETE FROM imports WHERE scope != ?", (scope,))
            db.executemany("INSERT OR IGNORE INTO imports VALUES (?, ?, ?, ?, 0)",
                           ((key, scope, hint, due) for key, hint in entries))


def transferred(paths):
    """Called on the transfer helper thread after the original subtitle downloader returns."""
    try:
        entries = []
        for path in paths:
            video = Path(path)
            if not video.is_absolute() or video.suffix.lower() not in VIDEO_EXTENSIONS:
                continue
            try:
                entries.append((fingerprint(video), digest(video.name)))
                subtitle_index.imported(video)
            except (OSError, SubtitleError):
                continue
        if entries:
            _record(entries)
    except Exception as error:
        _warn("未能登记入库文件", error)


def added(server, item_id):
    try:
        if (type(item_id) in (str, int) and re.fullmatch(r"[a-zA-Z0-9-]{1,128}", str(item_id))
                and (Config().get_config("media").get("media_server") or "emby").lower() == server):
            _record([("id:" + str(item_id), "")])
    except Exception as error:
        _warn("未能登记入库事件", error)


def _new_item(row):
    # A notification is a hint, never permission to process a historical item. Only
    # the server's own timestamp counts. Row 9 transfers use file fingerprints instead.
    try:
        value = re.sub(r"\.\d+(?=Z|[+-]|$)", "", row.get("DateCreated") or "")
        stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if stamp.tzinfo is None:
            stamp = stamp.replace(tzinfo=timezone.utc)
        return -300 <= time.time() - stamp.timestamp() <= 86400
    except (ValueError, OverflowError, TypeError, OSError):
        return False


def _pages(client, kinds, *, ids=None, recent=False, streams=False, parent=None):
    offset = 0
    total = None
    seen = set()
    while True:
        params = {"Recursive": True, "IncludeItemTypes": kinds, "IsMissing": False,
                  "Fields": "Path,MediaSources,DateCreated", "EnableImages": False, "EnableUserData": False,
                  "EnableTotalRecordCount": True, "SortBy": "DateCreated,SortName", "SortOrder": "Descending",
                  "Limit": 100, "StartIndex": offset}
        if streams:
            params["Fields"] += ",MediaStreams"
        if ids:
            params["Ids"] = ",".join(ids)
        if parent:
            params["ParentId"] = parent
        page = client.library_tracks(params)
        items, count = page.get("Items"), page.get("TotalRecordCount")
        if (not isinstance(items, list) or type(count) is not int or count < offset + len(items)
                or (total is not None and total != count) or (not items and offset < count)):
            raise ValueError("媒体库分页已变化")
        total = count
        for row in items:
            key = str(row.get("Id") or "")
            if not key or key in seen:
                raise ValueError("媒体库条目重复或缺失")
            seen.add(key)
            if (re.fullmatch(r"[a-zA-Z0-9-]{1,128}", key) and row.get("Type") in kinds.split(",")
                    and not row.get("IsMissing") and row.get("LocationType") != "Virtual"
                    and (not ids or key in ids)):
                yield row, total
        offset += len(items)
        if offset >= total or (recent and offset >= 200):
            return


def _sources(row, names=None):
    sources = row.get("MediaSources") or [row]
    for source in sources:
        raw = source.get("Path") or (row.get("Path") if len(sources) == 1 else "")
        if not isinstance(raw, str) or source.get("IsRemote"):
            continue
        raw = raw.replace("\\", "/")
        if (not re.match(r"^(?:[a-zA-Z]:)?/(?!/)", raw) or "?" in raw or "#" in raw
                or (names is not None and digest(Path(raw).name) not in names)):
            continue
        video = local_video(raw, "MOV" if row["Type"] == "Movie" else "TV")
        if video:
            tracks = source.get("MediaStreams")
            yield video, tracks if tracks is not None or len(sources) != 1 else row.get("MediaStreams")


def _pairs(video, tracks):
    # A shared stem (Film.mp4 + Film.mkv) has no unambiguous owner.
    if any(f.stem == video.stem and f != video and f.suffix.lower() in VIDEO_EXTENSIONS
           for f in video.parent.iterdir()):
        return
    external = {Path(str(s.get("Path") or "").replace("\\", "/")).name: s for s in tracks or []
                if s.get("Type") == "Subtitle" and s.get("IsExternal") is True}
    for f in LibrarySubtitleService(media_paths=[], media_db={}).scan_existing_subtitles(str(video)):
        sub = Path(f["path"])
        if (sub.is_symlink() or sub.suffix.lower() not in (".srt", ".ass", ".ssa")
                or "校时版" in sub.stem[len(video.stem):].split(".")):
            continue
        track = external.get(sub.name) or {}
        chinese = chinese_subtitles([track])
        if chinese is None:
            chinese = chinese_subtitles([{"Language": f["language"]}])
        if not chinese:
            continue
        yield sub, subtitle_sync.pair_key(video, sub)


class _Run:
    def __init__(self, mode, scope, stopped):
        self.mode, self.scope, self.stopped = mode, scope, stopped
        self.stats = dict(state="scanning", scope=mode, total=0, scanned=0, candidates=0,
                          synced=0, aligned=0, review=0, skipped=0, failed=0, unavailable=0)
        self.jobs = {}

    def check(self):
        if self.stopped.is_set() or self.scope != _scope():
            self.stopped.set()
            return False
        return True

    def _collect(self, row, names=None, targets=None):
        item_id = str(row["Id"])
        mapped = set()
        try:
            for video, tracks in _sources(row, names):
                token = fingerprint(video)
                if targets is not None and token not in targets:
                    continue
                for sub, key in _pairs(video, tracks):
                    if key not in self.jobs:
                        self.jobs[key] = (video, sub, item_id)
                    elif self.jobs[key] and self.jobs[key][2] != item_id:
                        self.jobs[key] = None
                mapped.add(token)
        except (OSError, RuntimeError, SubtitleError):
            pass
        if not mapped and targets is None:
            self.stats["unavailable"] += 1
        self.stats["candidates"] = len(self.jobs)
        return mapped

    def _scan_imports(self, client, server, pending):
        found = set()
        ids = [k[3:] for k, _, _ in pending if k.startswith("id:")]
        for i in range(0, len(ids), 40):
            for row, _ in _pages(client, _SCOPES["all"], ids=ids[i:i + 40]):
                if not self.check():
                    return found
                if not _new_item(row) or self._collect(row):
                    found.add("id:" + str(row["Id"]))
        targets = {k: hint for k, hint, _ in pending if hint}
        if targets:
            names = set(targets.values())
            # Most imports are recent. Older replacements get one exhaustive lookup, not a scan per file.
            recent = all(attempt < len(_RETRY) for k, _, attempt in pending if k in targets)
            for row, _ in _pages(client, _SCOPES["all"], recent=recent):
                if not self.check():
                    return found
                matched = self._collect(row, names, targets)
                if matched:
                    subtitle_index.notify(server.lower(), row["Id"])
                    found.update(matched)
                if targets.keys() <= found:
                    break
        return found

    def run(self, pending=None):
        from app.mediaserver import MediaServer

        media = MediaServer()
        client, server = media.server, media.get_type().value
        if server not in ("Jellyfin", "Emby") or not client or not self.check():
            raise RuntimeError("媒体服务不可用")
        if pending is None:
            for row, count in _pages(client, _SCOPES[self.mode]):
                if not self.check():
                    return
                self.stats["total"] = count
                self._collect(row)
                self.stats["scanned"] += 1
        else:
            found = self._scan_imports(client, server, pending)
            with _store() as db:
                declined_keys = {v[0] for v in db.execute("SELECT key FROM declined WHERE until >= ?", (time.time(),))}
        self.stats["state"] = "running"
        for key, job in self.jobs.items():
            if not self.check():
                return
            if job is None or (pending is not None and key in declined_keys):
                self.stats["skipped"] += 1
                continue
            video, sub, item_id = job
            try:
                result = subtitle_sync.run_background(video, sub, item_id=item_id, server=server,
                                                      expected=key, stopped=self.stopped)
            except (OSError, SubtitleError):
                result = "skipped"
            self.stats[result] += 1
        if pending is not None:
            return found


def _finish_imports(pending, found):
    with _store() as db:
        for key, _, attempt in pending:
            if key in found or attempt >= len(_RETRY):
                db.execute("DELETE FROM imports WHERE key=?", (key,))
            else:
                db.execute("UPDATE imports SET attempt=attempt+1, due=? WHERE key=?",
                           (int(time.time()) + _RETRY[attempt], key))


def _process_imports(run, pending):
    global _importing
    found = set()
    try:
        found = run.run(pending) or set()
        log.info(f"【字幕校准】入库校准完成，另存 {run.stats['synced']}，已匹配 {run.stats['aligned']}，"
                 f"待核对 {run.stats['review']}，失败 {run.stats['failed']}")
    except Exception as error:
        _warn("入库校准暂不可用", error)
    finally:
        with _lock:
            _importing = None
            if not run.stopped.is_set():
                _finish_imports(pending, found)


def tick():
    """Keep scheduler threads free even while a single subtitle takes many minutes."""
    global _importing
    if not _path().exists():
        return
    with _lock:
        if _importing:
            return
        scope = _scope()
        with _store() as db:
            if not _enabled(db):
                return
            pending = db.execute("SELECT key, hint, attempt FROM imports WHERE scope=? AND due<=? "
                                 "ORDER BY due LIMIT 200", (scope, int(time.time()))).fetchall()
        if not pending or not subtitle_sync.available():
            return
        run = _Run("all", scope, threading.Event())
        _importing = run.stopped
        try:
            threading.Thread(target=_process_imports, args=(run, pending), daemon=True,
                             name="subtitle-imports").start()
        except RuntimeError:
            _importing = None
            raise


def _process_batch(run):
    try:
        run.run()
        run.stats["state"] = "stopped" if run.stopped.is_set() else "done"
    except Exception as error:
        _warn("未能完成片库校准", error)
        run.stats["state"] = "failed"
    finally:
        run.jobs.clear()


def start(mode):
    global _batch
    with _lock:
        if _batch and _batch.stats["state"] in ("scanning", "running"):
            raise SubtitleError("已有批量校准任务")
        scope = _scope()
        if not scope or not subtitle_sync.available():
            raise SubtitleError("请检查媒体服务器和 LAPSE 引擎", 503)
        run = _Run(mode, scope, threading.Event())
        _batch = run
        try:
            threading.Thread(target=_process_batch, args=(run,), daemon=True, name="subtitle-library").start()
        except RuntimeError:
            run.stats["state"] = "failed"
            raise


def stop():
    with _lock:
        if _batch and _batch.stats["state"] in ("scanning", "running"):
            _batch.stopped.set()


def status():
    with _lock, _store() as db:
        scope = _scope()
        result = dict(enabled=_enabled(db), available=bool(scope and subtitle_sync.available()),
                      pending=db.execute("SELECT COUNT(*) FROM imports WHERE scope=?", (scope,)).fetchone()[0])
        if _batch:
            result["batch"] = _batch.stats.copy()
            if _batch.stopped.is_set() and result["batch"]["state"] in ("scanning", "running"):
                result["batch"]["state"] = "stopping"
        return result
