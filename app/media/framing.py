"""Analyze requested stills away from the HTTP path. Persist geometry only."""
import hashlib
import json
import logging
import os
import socket
import sqlite3
import struct
import time
from concurrent.futures import ThreadPoolExecutor, TimeoutError as FutureTimeout
from contextlib import closing
from functools import lru_cache
from io import BytesIO
from math import isfinite
from pathlib import Path
from threading import Lock
from typing import NamedTuple

import requests
from PIL import Image, ImageOps

log = logging.getLogger(__name__)
_VERSION = "v1"
_FACE_PREFIX = "faces:v2:"
_MAX_IMAGE = 8 * 1024 * 1024


def _box(left, top, right, bottom):
    return [round(max(0., min(1., v)), 5) for v in (left, top, right, bottom)]


def face_region(result):
    """Keep a group together, ignoring very small bystanders and weak matches."""
    w, h = result["imageWidth"], result["imageHeight"]
    if w <= 0 or h <= 0:
        return None
    faces = result["facial-recognition"]
    boxes, distant = [], []
    single = len(faces["boxes"]) == 1
    for rect, score in zip(faces["boxes"], faces["scores"], strict=True):
        x, y, u, v = rect
        if not all(map(isfinite, (x, y, u, v, score))):
            continue
        box = _box(x / w, y / h, u / w, v / h)
        width, height = box[2] - box[0], box[3] - box[1]
        # A close-up cut off by the original frame can score lower than a distant face.
        threshold = .55 if width >= .25 and height >= .45 else .65
        # Keep tiny background faces out of the crop when a lead is present.
        if (score >= threshold and width >= .035 and height >= .065) or (
                single and score >= .80 and width >= .025 and height >= .05):
            boxes.append(box)
        elif not single and score >= .70 and width >= .02 and height >= .045:
            distant.append((score, box))
    if not boxes and len(distant) >= 2:
        # In a wide shot look for peers at the same depth and eye level.
        confidence, lead = max(distant)
        height = lead[3] - lead[1]
        peers = [b for _, b in distant
                 if .6 * height <= b[3] - b[1] <= height / .6
                 and abs((b[1] + b[3]) - (lead[1] + lead[3])) <= 3 * height]
        if confidence >= .80 and len(peers) >= 2:
            boxes = peers
    if not boxes:
        return None
    tallest = max(b[3] - b[1] for b in boxes)
    selected = [b for b in boxes if b[3] - b[1] >= .35 * tallest]
    return _box(min(b[0] for b in selected) - .05, min(b[1] for b in selected) - .10,
                max(b[2] for b in selected) + .05, max(b[3] for b in selected) + .08)


def portrait_region(result):
    """Return the final square crop, in normalized coordinates of the original portrait."""
    w, h = result["imageWidth"], result["imageHeight"]
    if not all(isfinite(v) and v > 0 for v in (w, h)):
        return None
    faces = result["facial-recognition"]
    candidates = []
    for (x, y, u, v), score in zip(faces["boxes"], faces["scores"], strict=True):
        if not all(map(isfinite, (x, y, u, v, score))) or score < .6:
            continue
        x, y, u, v = max(0, x), max(0, y), min(w, u), min(h, v)
        fw, fh = u - x, v - y
        if fw < w * .10 or fh < h * .12:
            continue
        cx = (x + u) / 2
        # Prefer a prominent central face to a bystander in the background.
        weight = fw * fh * score * (1 - abs(cx / w - .5))
        candidates.append((weight, cx, y, fw, fh))
    if not candidates:
        return None
    _, cx, top, fw, fh = max(candidates)
    # Leave room for hair and chin inside the circle. Limit magnification of small faces.
    shortest = min(w, h)
    side = min(shortest, max(shortest * .5, fw / .53, fh / .63))
    left = min(w - side, max(0, cx - side / 2))
    # Detection returns boxes only. Estimate the eye line without requesting face embeddings.
    eye_y = top + .36 * fh
    upper = min(h - side, max(0, eye_y - .42 * side))
    return _box(left / w, upper / h, (left + side) / w, (upper + side) / h)


def contrast_region(image):
    """Estimate visual mass from local contrast. Percentiles suppress isolated edges."""
    gray = image.convert("L").resize((48, 28))
    pixels = gray.load()
    columns, rows = [0] * 48, [0] * 28
    for y in range(1, 27):
        for x in range(1, 47):
            dx = abs(pixels[x + 1, y] - pixels[x - 1, y])
            dy = abs(pixels[x, y + 1] - pixels[x, y - 1])
            weight = max(0, dx + dy - 12)
            columns[x] += weight
            rows[y] += weight
    if sum(rows) < 1200:
        return [0, 0, 1, 1]

    def span(weights):
        total = sum(weights)
        start, end = 0, 1
        mass = 0
        for i, weight in enumerate(weights):
            mass += weight
            if mass < total * .10:
                start = (i + 1) / len(weights)
            if mass >= total * .90:
                end = (i + 1) / len(weights)
                break
        half = max(.32, (end - start) / 2 + .04)
        center = min(1 - half, max(half, (start + end) / 2))
        return center - half, center + half

    x, u = span(columns)
    y, v = span(rows)
    return _box(x, y, u, v)


def detect(image, endpoint, *, portrait=False):
    preview = BytesIO()
    image.save(preview, "JPEG", quality=88)
    entries = {"facial-recognition": {
        "detection": {"modelName": "buffalo_l", "options": {"minScore": .55}}
    }}
    # Only a configured internal detector may receive a preview. Never follow redirects
    # or use the operator's outbound HTTP proxy for private artwork.
    with requests.Session() as client:
        client.trust_env = False
        response = client.post(endpoint.rstrip("/") + "/predict",
                               files={"image": ("still.jpg", preview.getvalue(), "image/jpeg")},
                               data={"entries": json.dumps(entries)}, timeout=(2, 3 if portrait else 12),
                               allow_redirects=False)
        if response.status_code != 200:
            raise ValueError("ML unavailable")
        return portrait_region(response.json()) if portrait else face_region(response.json())


def semantic_region(image, path, has_faces):
    """Exchange a fixed-size RGB preview and one normalized box on a local socket."""
    if not hasattr(socket, "AF_UNIX"):
        raise OSError("Unix sockets unavailable")
    preview = image.resize((384, 384), Image.Resampling.BICUBIC)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(6)
        client.connect(path)
        client.sendall(b"R9F1" + bytes([has_faces]) + preview.tobytes())
        with client.makefile("rb") as stream:
            box = struct.unpack("!4f", stream.read(16))
    if not (0 <= box[0] < box[2] <= 1 and 0 <= box[1] < box[3] <= 1):
        raise ValueError("Invalid semantic region")
    return box


def hybrid_region(base, subject, has_faces):
    """Preserve the entire padded face group. Without faces, retain some scene context."""
    if not has_faces:
        return _box(*(0.75 * s + 0.25 * a for a, s in zip(base, subject, strict=True)))

    result = list(base)
    for i in (0, 1):
        before = max(0, base[i] - subject[i])
        after = max(0, subject[i + 2] - base[i + 2])
        # Cap total expansion per axis so peripheral detail can't dwarf the faces.
        factor = .22 / max(.22, before + after)
        result[i] -= before * factor
        result[i + 2] += after * factor
    return _box(*result)


class CachedFrame(NamedTuple):
    region: list[float] | None
    faces: list[float] | None = None
    faces_pending: bool = False


class FrameCache:
    def __init__(self, path, endpoint="", framing_socket="", *, portrait=False):
        self.path = Path(path)
        self.endpoint = endpoint
        self.portrait = portrait
        self.framing_socket = "" if portrait else framing_socket
        self._profile = "portrait-v1" if portrait else ("hybrid-v1" if framing_socket else _VERSION)
        self._lock = Lock()
        self._pending = {}
        self._worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix="portrait-focus" if portrait else "still-focus")
        self._retry_after = 0
        self._semantic_retry_after = 0

    def _open(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=.02)
        db.execute("CREATE TABLE IF NOT EXISTS framing (digest TEXT PRIMARY KEY, region TEXT, expires INTEGER)")
        db.execute("CREATE INDEX IF NOT EXISTS framing_expiry ON framing(expires)")
        return db

    def lookup(self, data, *, with_faces=False):
        if not data or len(data) > _MAX_IMAGE or (self.portrait and not self.endpoint):
            return None
        digest = hashlib.sha256(data).hexdigest()
        key = f"{self._profile}:{bool(self.endpoint)}:{digest}"
        with self._lock:
            job = self._pending.get(key)
            if job is None:
                with closing(self._open()) as db:
                    hit = db.execute("SELECT region, expires FROM framing WHERE digest=? AND expires>?",
                                     (key, time.time())).fetchone()
                    if hit:
                        region = json.loads(hit[0])
                        if self.portrait:
                            return region
                        if not self.endpoint:
                            return CachedFrame(region) if with_faces else region
                        face_key = _FACE_PREFIX + key
                        group = db.execute("SELECT region FROM framing WHERE digest=? AND expires=?",
                                           (face_key, hit[1])).fetchone()
                        if group:
                            return CachedFrame(region, json.loads(group[0]) or None) if with_faces else region
                        # Reuse positive results. Both legacy miss formats (null and [])
                        # predate distant groups and need a single on-demand recheck.
                        legacy = db.execute("SELECT region FROM framing WHERE digest=? AND expires=?",
                                            ("faces:" + key, hit[1])).fetchone()
                        if legacy and (faces := json.loads(legacy[0])):
                            return CachedFrame(region, faces) if with_faces else region
                        if time.monotonic() >= self._retry_after:
                            self._schedule(face_key, data, faces_until=hit[1], recheck=bool(legacy))
                        return CachedFrame(region, faces_pending=True) if with_faces else region
                job = self._schedule(key, data)
                if job is None:
                    return None
        # A small budget for the avatar image alone lets warm detections apply on
        # first paint. A cold model can finish in the background for the next view.
        if self.portrait:
            try:
                return job.result(timeout=.22)
            except FutureTimeout:
                return None
        return None

    def _schedule(self, key, data, *, faces_until=None, recheck=False):
        # Caller holds _lock. Backfills share the bounded queue with new work.
        if key in self._pending or len(self._pending) >= 12:
            return None
        try:
            job = self._worker.submit(self._analyze, key, data, faces_until, recheck)
        except RuntimeError:
            return None
        self._pending[key] = job
        return job

    def _analyze(self, key, data, faces_until=None, recheck=False):
        try:
            with Image.open(BytesIO(data), formats=("JPEG", "PNG", "WEBP", "AVIF")) as source:
                if (not self.portrait and source.width <= source.height) or source.width * source.height > 24_000_000:
                    return
                source.thumbnail((780, 780))
                image = ImageOps.exif_transpose(source).convert("RGB")
            if not self.portrait and image.width <= image.height:
                return
            faces = None
            now = int(time.time())
            degraded = False
            if self.endpoint:
                if time.monotonic() < self._retry_after:
                    degraded = True
                else:
                    try:
                        faces = detect(image, self.endpoint, portrait=self.portrait)
                    except (requests.RequestException, KeyError, ValueError, TypeError, ArithmeticError):
                        self._retry_after = time.monotonic() + 60
                        degraded = True
                        log.warning("Row 9: 人脸检测不可用，暂用本地取景")
            if faces_until is not None:
                if degraded or faces_until <= time.time():
                    return
                # A newly recovered face also changes the crop used by tickets
                # and lineups. Other backfills can reuse the existing scene.
                if not recheck or not faces:
                    with closing(self._open()) as db, db:
                        db.execute("INSERT OR REPLACE INTO framing VALUES (?,?,?)",
                                   (key, json.dumps(faces or []), faces_until))
                    return
            region = faces if self.portrait else (faces or contrast_region(image))
            # A failed detector is different from a successful scan without faces.
            if self.framing_socket and not degraded:
                if time.monotonic() < self._semantic_retry_after:
                    degraded = True
                else:
                    try:
                        subject = semantic_region(image, self.framing_socket, bool(faces))
                        region = hybrid_region(region, subject, bool(faces))
                    except (OSError, ValueError, struct.error) as exc:
                        self._semantic_retry_after = time.monotonic() + 60
                        degraded = True
                        log.warning("Row 9: 语义取景不可用，暂用人脸或对比度取景 (%s)", type(exc).__name__)
            ttl = 300 if degraded else 90 * 86400
            scene_key = key.removeprefix(_FACE_PREFIX)
            with closing(self._open()) as db, db:
                db.execute("DELETE FROM framing WHERE expires<=?", (now,))
                if recheck and not db.execute("SELECT 1 FROM framing WHERE digest=? AND expires=?",
                                              (scene_key, faces_until)).fetchone():
                    return
                db.execute("INSERT OR REPLACE INTO framing VALUES (?,?,?)",
                           (scene_key, json.dumps(region), now + ttl))
                # Store negative results too, so they don't trigger a backfill.
                if self.endpoint and not self.portrait:
                    db.execute("INSERT OR REPLACE INTO framing VALUES (?,?,?)",
                               (_FACE_PREFIX + scene_key, json.dumps(faces or []), now + ttl))
            return region
        except Exception as error:
            log.debug("Row 9: 跳过图片取景 (%s)", type(error).__name__)
        finally:
            with self._lock:
                self._pending.pop(key, None)


@lru_cache(maxsize=1)
def frame_cache():
    from config import Config
    return FrameCache(Path(Config().get_config_path()) / "cache" / "framing.sqlite3",
                      os.getenv("ROW9_IMMICH_ML_URL", "").strip(),
                      os.getenv("ROW9_FRAMING_SOCKET", "").strip())


@lru_cache(maxsize=1)
def portrait_cache():
    # Do not queue small headshots behind the slower semantic analysis of backdrops.
    cache = frame_cache()
    return FrameCache(cache.path, cache.endpoint, portrait=True)


def attach_frame(response, data, *, portrait=False):
    """Return the original bytes even on a cold cache, storage failure or older ML service."""
    response.headers["Cache-Control"] = "private, no-store"
    try:
        if portrait:
            frame = CachedFrame(portrait_cache().lookup(data))
        else:
            frame = frame_cache().lookup(data, with_faces=True)
        if frame and frame.region:
            response.headers["X-Row9-Frame"] = json.dumps(frame.region, separators=(",", ":"))
            if frame.faces:
                response.headers["X-Row9-Faces"] = json.dumps(frame.faces, separators=(",", ":"))
            # A client reopening the detail should pick up a completed backfill immediately.
            if not frame.faces_pending:
                response.headers["Cache-Control"] = "private, max-age=300"
    except Exception as error:
        log.debug("Row 9: 无法读取取景缓存 (%s)", type(error).__name__)
    return response
