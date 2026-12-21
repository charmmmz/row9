"""Single-worker subtitle timing for already resolved, local media files."""

import json
import math
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import tempfile
import threading
import time
from collections import OrderedDict, deque
from contextlib import closing
from dataclasses import dataclass, replace
from functools import lru_cache
from pathlib import Path

import log
from app import subtitle_index
from app.library_subtitle import VIDEO_EXTENSIONS
from app.subtitle_files import SubtitleError, digest, fingerprint
from config import Config

_MAX_SIZE = 8 * 1024 * 1024
_MIN_SHIFT = 100
_MAX_JOBS = 32
_TIMEOUT = 1800
_MARK = "校时版"
_MAX_REFERENCES = 4096
_next_trim = 0.0


@lru_cache(maxsize=2)
def _ready(binary, mtime):
    result = subprocess.run([binary, "--version"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=2)
    version = re.fullmatch(rb"2\.(\d+)\.\d+", result.stdout.strip())
    return result.returncode == 0 and version is not None and int(version[1]) >= 6


def available():
    binary = shutil.which("lapse")
    try:
        return bool(binary and _ready(binary, os.stat(binary).st_mtime_ns))
    except (OSError, subprocess.SubprocessError):
        return False


def pair_key(video, subtitle):
    if (not video.is_absolute() or video.parent != subtitle.parent
            or video.suffix.lower() not in VIDEO_EXTENSIONS
            or subtitle.suffix.lower() not in (".srt", ".ass", ".ssa")
            or not subtitle.name.startswith(video.stem + ".")
            or _MARK in subtitle.stem[len(video.stem):].split(".")):
        raise SubtitleError("请选择当前视频的原始外挂字幕")
    return digest((fingerprint(video), fingerprint(subtitle)))


@dataclass(frozen=True)
class _Job:
    video: Path
    subtitle: Path
    key: str
    item_id: str
    server: str
    adjustment: int = 0

    def check(self):
        if pair_key(self.video, self.subtitle) != self.key:
            raise SubtitleError("视频或字幕已变化")
        # A longer video name may now own this sidecar (Movie vs Movie.4K).
        for sibling in self.video.parent.iterdir():
            if (sibling != self.video and sibling.suffix.lower() in VIDEO_EXTENSIONS
                    and (sibling.stem == self.video.stem or sibling.stem.startswith(self.video.stem + "."))
                    and self.subtitle.name.startswith(sibling.stem + ".")):
                raise SubtitleError("字幕所属版本已变化")


def _read(path):
    if path.is_symlink() or not path.is_file():
        raise SubtitleError("无法读取字幕")
    with path.open("rb") as stream:
        data = stream.read(_MAX_SIZE + 1)
    if not data or len(data) > _MAX_SIZE:
        raise SubtitleError("字幕为空或过大")
    return data


def _only_times_changed(original, corrected):
    # Preserve text, styling and encoding. Refuse partial or truncated engine output.
    stamp = re.compile(rb"\d{1,3}:\d{2}:\d{2}[,.]\d{1,3}")
    if original.startswith((b"\xff\xfe", b"\xfe\xff")):
        if corrected[:2] != original[:2]:
            return False
        original = original.decode("utf-16").encode()
        corrected = corrected.decode("utf-16").encode()
    return stamp.search(original) is not None and stamp.split(original) == stamp.split(corrected)


def _publish(job, content):
    """Link a completed file without ever opening a library file for writing."""
    parent = job.video.parent
    suffix = job.subtitle.name[len(job.video.stem):]
    with tempfile.NamedTemporaryFile(dir=parent, prefix=".row9-", suffix=".tmp") as tmp:
        tmp.write(content)
        tmp.flush()
        os.fsync(tmp.fileno())
        os.fchmod(tmp.fileno(), 0o644)
        job.check()
        # Close the cancellation window before the first atomic link. A late stop
        # must never tell the caller that an already published file was cancelled.
        with _lock:
            if _active.get(job.key) == "stopping":
                raise _Stopped
            _stoppable.pop(job.key, None)
        for number in range(1, 1001):
            extra = "" if number == 1 else f".{number}"
            dest = parent / f"{job.video.stem}.{_MARK}{extra}{suffix}"
            try:
                os.link(tmp.name, dest)
            except FileExistsError:
                # A previous run may have published just before a restart.
                if (not dest.is_symlink() and dest.is_file() and dest.stat().st_size == len(content)
                        and _read(dest) == content):
                    return dest
                continue
            return dest
    raise SubtitleError("同名校时版过多")


def _trim_references(root, current):
    """The serial worker touches a directory on use. Only prune LAPSE's own files."""
    global _next_trim
    now = time.monotonic()
    if now < _next_trim:
        return
    _next_trim = now + 3600
    older = []
    for path in root.iterdir():
        if path != current and re.fullmatch("[0-9a-f]{64}", path.name) and not path.is_symlink() and path.is_dir():
            older.append((path.stat().st_mtime_ns, path))
    for _, path in sorted(older, reverse=True)[_MAX_REFERENCES - 1:]:
        try:
            for entry in path.iterdir():
                if re.fullmatch(r"[0-9a-f]{16}\.spans(?:\.tmp)?", entry.name):
                    entry.unlink()
            path.rmdir()
        except OSError:
            continue


def _reference_cache(video):
    # LAPSE keys by path, size, mtime, track and detector. Also isolate a replacement
    # with the same name, length and timestamp using Row 9's video-only fingerprint.
    root = Path(Config().get_config_path()).absolute() / "cache" / "lapse"
    folder = root / fingerprint(video)
    try:
        if root.parent.is_symlink() or root.is_symlink() or folder.is_symlink():
            return None
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        if any(p.is_symlink() or not p.is_file() for p in folder.iterdir()):
            return None
        os.utime(folder, None)
    except OSError:
        return None
    try:
        _trim_references(root, folder)
    except OSError:
        pass  # Cleanup must not block a calibration.
    return folder


def _run(job):
    job.check()
    original = _read(job.subtitle)
    ext = job.subtitle.suffix.lower()
    if job.adjustment:
        from app.subtitle_offset import shifted
        result = shifted(original, ext, job.adjustment)
        dest = _publish(job, result)
        return dict(state="synced", output=dest.name, offset_ms=job.adjustment)
    # Never give the engine a writable original or let guesses enter the library.
    with tempfile.TemporaryDirectory(prefix="row9-timing-") as folder:
        source = Path(folder) / ("source" + ext)
        output = Path(folder) / ("result" + ext)
        source.write_bytes(original)
        cache = _reference_cache(job.video)
        args = ["lapse", str(job.video), str(source), "--output", str(output), "--json",
                "--no-backup", "--no-sidecar", "--min-shift", str(_MIN_SHIFT), "--threads", "2"]
        if cache is None:
            args.append("--no-cache")
        proc = subprocess.run(
            args, env={**os.environ, "LAPSE_CACHE": str(cache)} if cache else None,
            cwd=folder, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, timeout=_TIMEOUT,
        )
        job.check()
        report = json.loads(proc.stdout)
        if proc.returncode not in (0, 2, 3) or not isinstance(report, dict):
            return {"state": "failed"}
        result = {}
        confidence = report.get("confidence")
        if type(confidence) in (int, float) and math.isfinite(confidence) and 0 <= confidence <= 1:
            result["confidence"] = confidence
        # A single offset cannot describe a different cut or a changing frame rate.
        shift = report.get("offset_ms")
        if report.get("mode") == "auto/shifted" and type(shift) is int:
            result["offset_ms"] = shift
        if proc.returncode in (2, 3) or report.get("verdict") != "solid":
            return dict(result, state="review")
        if report.get("unchanged") is True or ("offset_ms" in result and abs(shift) < _MIN_SHIFT):
            return dict(result, state="aligned")
        if report.get("written") is not True:
            return {"state": "failed"}
        content = _read(output)
        if content == original:
            return dict(result, state="aligned")
        if not _only_times_changed(original, content):
            return dict(result, state="review")
        dest = _publish(job, content)
    return dict(result, state="synced", output=dest.name)


def _refresh(job):
    from app.mediaserver import MediaServer

    media = MediaServer()
    if media.get_type().value == job.server and media.server and media.server.refresh_item(job.item_id):
        return
    log.warn("【字幕校准】已另存校时版，媒体服务器未确认单条刷新")


def _history(key, record=None):
    """Persist only finished results and file fingerprints, never library paths."""
    path = Path(Config().get_config_path()) / "cache" / "subtitle-sync.sqlite3"
    if record is None and not path.is_file():
        return None
    path.parent.mkdir(exist_ok=True)
    with closing(sqlite3.connect(path, timeout=0.25)) as db, db:
        if record is None:
            row = db.execute("SELECT result, stamp FROM history WHERE key = ?", (key,)).fetchone()
            if row:
                result = json.loads(row[0])
                result.pop("completed", None)
                return result, row[1]
        else:
            result, stamp = record
            db.execute("CREATE TABLE IF NOT EXISTS history (key TEXT PRIMARY KEY, result TEXT, stamp TEXT)")
            db.execute("INSERT OR REPLACE INTO history VALUES (?, ?, ?)",
                       (key, json.dumps(dict(result, completed=int(time.time()))), stamp))
            db.execute("DELETE FROM history WHERE rowid <= (SELECT MAX(rowid) FROM history) - 100000")


def record_download(video, subtitle):
    """The inventory joins the event only while this exact file still exists."""
    subtitle_index.modified(video)
    try:
        _history("download:" + digest((fingerprint(video), fingerprint(subtitle))), ({"state": "saved"}, None))
    except Exception as exc:
        log.warn(f"【字幕管理】下载记录未保存：{type(exc).__name__}")


def event_times():
    path = Path(Config().get_config_path()) / "cache" / "subtitle-sync.sqlite3"
    if not path.is_file():
        return {}
    try:
        with closing(sqlite3.connect(path, timeout=0.25)) as db:
            return {k: t for k, t in db.execute(
                "SELECT key, json_extract(result, '$.completed') FROM history ORDER BY rowid DESC LIMIT 10000"
            ) if type(t) is int}
    except sqlite3.Error:
        return {}


_lock = threading.Lock()
_idle = threading.Condition(_lock)
_pending = deque()
_active = {}
_recent = OrderedDict()
_stoppable = {}


class _Stopped(Exception):
    pass


def stop_token(key):
    with _lock:
        return _stoppable.get(key)


def stop(key, token):
    with _lock:
        if not token or _stoppable.get(key) != token:
            raise SubtitleError("校准任务已变化或正在保存，请刷新")
        del _stoppable[key]
        _active[key] = "stopping"


def _lookup(key, video):
    if key in _active:
        return {"state": _active[key]}
    try:
        record = _recent.get(key) or _history(key)
        if not record:
            return None
        saved, stamp = record
        if "output" in saved:
            name = saved["output"]
            if name != Path(name).name or fingerprint(video.parent / name) != stamp:
                return None
        return dict(saved)
    except (OSError, sqlite3.Error, ValueError, SubtitleError):
        return None


def status(video: Path, subtitle: Path) -> dict | None:
    key = pair_key(video, subtitle)
    with _lock:
        return _lookup(key, video)


def recent_states():
    """Only fingerprints cross the worker boundary. No library I/O when polling."""
    with _lock:
        return {**{k: v[0]["state"] for k, v in _recent.items()}, **_active}


def adjust(video, subtitle, *, item_id, server, expected, offset_ms):
    job = _job(video, subtitle, item_id, server)
    if job.key != expected:
        raise SubtitleError("视频或字幕已变化，请刷新")
    from app.subtitle_offset import shifted
    shifted(_read(subtitle), subtitle.suffix.lower(), offset_ms)
    with _lock:
        current = _lookup(job.key, video)
        if not current or current["state"] != "review":
            raise SubtitleError("校准状态已变化，请重新核对")
        return _enqueue(replace(job, adjustment=offset_ms))


def _job(video, subtitle, item_id, server):
    if server not in ("Jellyfin", "Emby") or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
        raise SubtitleError("无法定位媒体服务器条目")
    return _Job(video, subtitle, pair_key(video, subtitle), item_id, server)


def _enqueue(job, *, interactive=False):
    if len(_active) >= _MAX_JOBS:
        return {"state": "failed"}
    _pending.append(job)
    _active[job.key] = "queued"
    if interactive:
        _stoppable[job.key] = secrets.token_hex(16)
    if len(_active) == 1:
        try:
            threading.Thread(target=_work, name="subtitle-sync", daemon=True).start()
        except RuntimeError:
            del _active[job.key]
            _stoppable.pop(job.key, None)
            _pending.pop()
            return {"state": "failed"}
    return {"state": "queued"}


def submit(video: Path, subtitle: Path, *, item_id: str, server: str, expected=None) -> dict:
    job = _job(video, subtitle, item_id, server)
    if expected is not None and job.key != expected:
        raise SubtitleError("视频或字幕已变更，请刷新")
    if not available():
        return {"state": "failed"}
    with _lock:
        previous = _lookup(job.key, video)
        if previous and previous["state"] not in ("failed", "review", "stopped"):
            return previous
        return _enqueue(job, interactive=True)


def run_background(video, subtitle, *, item_id, server, expected, stopped):
    """Feed one verified pair at a time, leaving the queue free for interactive work."""
    job = _job(video, subtitle, item_id, server)
    if job.key != expected:
        return "skipped"
    if not available():
        return "failed"
    with _idle:
        while _active and not stopped.is_set():
            _idle.wait(timeout=1)
        if stopped.is_set():
            return "skipped"
        previous = _lookup(job.key, video)
        if previous and previous["state"] != "failed":
            return "skipped"
        if _enqueue(job)["state"] == "failed":
            return "failed"
        _idle.wait_for(lambda: job.key not in _active)
        result = _lookup(job.key, video)
        return result["state"] if result else "failed"


def _work():
    while True:
        with _lock:
            job = _pending.popleft()
            stopped = _active[job.key] == "stopping"
            if not stopped:
                _active[job.key] = "running"
        try:
            if stopped:
                raise _Stopped
            result = _run(job)
            stamp = fingerprint(job.video.parent / result["output"]) if "output" in result else None
        except _Stopped:
            result, stamp = {"state": "stopped"}, None
        except Exception as error:
            log.warn(f"【字幕校准】校准失败：{type(error).__name__}")
            result, stamp = {"state": "failed"}, None
        with _lock:
            _stoppable.pop(job.key, None)
            if _active[job.key] == "stopping":
                result, stamp = {"state": "stopped"}, None
        if result["state"] == "synced":
            try:
                _refresh(job)
            except Exception as error:
                log.warn(f"【字幕校准】已另存校时版，单条刷新失败：{type(error).__name__}")
        try:
            _history(job.key, (result, stamp))
        except Exception as error:
            log.warn(f"【字幕校准】状态保存失败：{type(error).__name__}")
        subtitle_index.modified(job.video)
        with _lock:
            # Keep polling responsive even when the on-disk cache is read-only.
            _recent[job.key] = (result, stamp)
            _recent.move_to_end(job.key)
            if len(_recent) > 128:
                _recent.popitem(last=False)
            del _active[job.key]
            _idle.notify_all()
            if not _pending:
                return
