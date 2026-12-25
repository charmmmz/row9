"""Whitelisted, per-stream fields for the Web and native file inspectors."""

import json
import re
import shutil
import sqlite3
import subprocess
import threading
from bisect import bisect_left
from collections import Counter
from contextlib import closing
from pathlib import Path

from app.library_specs import _primary
from app.stream_audio import number
from app.subtitle_files import SubtitleError, digest, fingerprint, local_video
from config import Config


def _field(label, value, unit=None):
    if not value:
        return None
    return {"label": label, "value": str(value), **({"unit": unit} if unit else {})}


def _rate(label, bps):
    if bps:
        if bps >= 1000000:
            return _field(label, f"{bps / 1e6:.2f}", "Mbps")
        return _field(label, f"{bps / 1000:.0f}" if bps >= 1000 else f"{bps / 1000:g}", "kbps")


def _plain(value):
    text = str(value or "").strip()
    if re.fullmatch(r"[A-Za-z0-9 ._:+()-]{1,32}", text) and text.lower() not in ("unknown", "unspecified", "none"):
        return text


def _aspect(value):
    ratio = str(value or "")
    if re.fullmatch(r"\d{1,5}(?:\.\d{1,4})?:[1-9]\d{0,4}", ratio):
        return ratio
    n = number(value, integer=False)
    if n:
        for w, h in ((16, 9), (4, 3), (3, 2), (9, 16)):
            if abs(n - w / h) < 0.001:
                return f"{w}:{h}"
        return f"{n:.2f}:1"


def _video(stream, mi):
    width = number(mi.get("Width")) or number(stream.get("Width"))
    height = number(mi.get("Height")) or number(stream.get("Height"))
    fps = (number(mi.get("FrameRate"), integer=False) or number(stream.get("RealFrameRate"), integer=False)
           or number(stream.get("AverageFrameRate"), integer=False))
    chroma = _plain(mi.get("ChromaSubsampling"))
    if not chroma:
        pix = re.fullmatch(r"yuv[aj]?([0-4])([0-4])([0-4])p(?:\d+(?:be|le))?", str(stream.get("PixelFormat") or ""))
        if pix:
            chroma = ":".join(pix.groups())
        elif stream.get("PixelFormat") in ("p010le", "p010be", "nv12"):
            chroma = "4:2:0"
    gamut = _plain(mi.get("colour_primaries")) or _plain(stream.get("ColorPrimaries"))
    gamut = {"bt2020": "BT.2020", "bt709": "BT.709"}.get(gamut, gamut)
    transfer = _plain(mi.get("transfer_characteristics")) or _plain(stream.get("ColorTransfer"))
    transfer = {"smpte2084": "PQ", "arib-std-b67": "HLG", "bt709": "BT.709"}.get(transfer, transfer)
    fields = [
        _field("分辨率", f"{width} × {height}" if width and height else None),
        _field("帧率", f"{fps:g}" if fps else None, "fps"),
        _rate("平均码率", number(mi.get("BitRate")) or number(stream.get("BitRate"))),
        _field("画幅", _aspect(mi.get("DisplayAspectRatio")) or _aspect(stream.get("AspectRatio"))),
        _field("色深", number(mi.get("BitDepth")) or number(stream.get("BitDepth")), "bit"),
        _field("色度采样", chroma),
        _field("色域", gamut),
        _field("编码档次", _plain(mi.get("Format_Profile")) or _plain(stream.get("Profile"))),
        _field("传递函数", transfer),
    ]
    return list(filter(None, fields))


_HEIGHT = frozenset("Lh Rh Ch Oh Lhs Rhs Chr Lhr Rhr Tfl Tfr Tfc Tsl Tsr Tbl Tbr Tbc".split())


def _audio(stream, mi, size):
    mode = mi.get("BitRate_Mode")
    bps = number(mi.get("BitRate")) or number(stream.get("BitRate"))
    peak = number(mi.get("BitRate_Maximum"))
    hz = number(mi.get("SamplingRate")) or number(stream.get("SampleRate"))
    depth = number(mi.get("BitDepth")) or number(stream.get("BitDepth"))
    weight = number(mi.get("StreamSize"))
    extra = mi.get("extra")
    objects = number(mi.get("NumberOfDynamicObjects") or
                     (extra.get("NumberOfDynamicObjects") if isinstance(extra, dict) else None))
    channels = number(mi.get("Channels"))
    layout = str(mi.get("ChannelLayout") or "").split()
    # Only use a complete, explicit layout. 7.1 or a DTS:X flag alone says nothing about height.
    heights = len(_HEIGHT.intersection(layout)) if channels == len(layout) else 0
    fields = [
        _rate("平均码率" if mode == "VBR" else "码率", bps),
        _field("采样率", f"{hz / 1000:g}" if hz else None, "kHz"),
    ]
    if heights:
        fields.append(_field("高度声道", heights, "个"))
    if objects:
        fields.append(_field("动态对象", objects, "个"))
    if heights and "XLL" in str(mi.get("Format_AdditionalFeatures", "")).split():
        fields.append(_field("基础编码", "DTS-HD MA"))
    if not objects and (stream.get("IsLossless") is True or mi.get("Compression_Mode") == "Lossless"
                        or str(stream.get("Codec")).lower() in ("flac", "alac", "pcm", "truehd", "lpcm")):
        fields.append(_field("位深", depth, "bit"))
    if heights:
        fields.append(_field("总声道数", channels, "个"))
    if peak and mode != "CBR":
        fields.append(_rate("峰值码率", peak))
    if "JOC" in str(mi.get("Format_AdditionalFeatures", "")).split():
        fields.append(_field("扩展编码", "JOC"))
    if mode in ("CBR", "VBR"):
        fields.append(_field("码率模式", mode))
    if weight and (not size or weight <= size):
        if weight >= 2**30:
            fields.append(_field("音轨大小", f"{weight / 2**30:.2f}", "GiB"))
        elif weight >= 2**20:
            fields.append(_field("音轨大小", f"{weight / 2**20:.0f}", "MiB"))
        else:
            fields.append(_field("音轨大小", f"{weight / 1024:.1f}", "KiB"))
        if not objects and not heights and size:
            fields.append(_field("文件占比", f"{100 * weight / size:.1f}", "%"))
    duration = number(mi.get("Duration"), integer=False)
    if duration and not objects and not heights:
        minutes, seconds = divmod(round(duration), 60)
        fields.append(_field("时长", f"{minutes // 60}:{minutes % 60:02}:{seconds:02}"))
    return list(filter(None, fields))[:6]


_CODECS = {"avc": "h264", "v_mpeg4/iso/avc": "h264", "h265": "hevc", "mlp fba": "truehd",
           "mlp fba 16-ch": "truehd", "a_truehd": "truehd", "ac-3": "ac3", "e-ac-3": "eac3",
           "dca": "dts", "dts-hd ma": "dts", "dts xll": "dts", "dts xll x": "dts"}


def _codec(value):
    text = str(value or "").strip().lower()
    return _CODECS.get(text, text)


def _matched_tracks(streams, tracks):
    """Resolve one numbering scheme for the file, without changing server indices."""
    indexed = {}
    for track in tracks:
        if not isinstance(track, dict) or track.get("@type") not in ("Audio", "Video"):
            continue
        order = str(track.get("StreamOrder", ""))
        if re.fullmatch(r"[0-9]{1,6}", order):
            key = (track["@type"], int(order))
            indexed[key] = None if key in indexed else track

    if not indexed:
        return {}
    counts = Counter(s["Index"] for s in streams if type(s.get("Index")) is int and s["Index"] >= 0)
    external = sorted(s["Index"] for s in streams if s.get("IsExternal") is True
                      and type(s.get("Index")) is int and s["Index"] >= 0 and counts[s["Index"]] == 1)

    def matches(excluded):
        result = {}
        for s in streams:
            index = s.get("Index")
            if s.get("IsExternal") or type(index) is not int or counts[index] != 1 or not s.get("Codec"):
                continue
            order = index - bisect_left(excluded, index)
            t = indexed.get((s.get("Type"), order))
            if t and _codec(s["Codec"]) in (_codec(t.get("Format")), _codec(t.get("CodecID"))):
                result[index] = t
        return result

    # Jellyfin can number sidecars alongside embedded streams. Never fall back
    # per row: adjacent tracks may have the same codec but different mixes.
    direct = matches([])
    if not external:
        return direct
    embedded = matches(external)
    if embedded.keys() > direct.keys():
        return embedded
    if direct.keys() > embedded.keys():
        return direct
    # Tied or conflicting evidence: only keep unambiguous pairs.
    return {i: t for i, t in direct.items() if embedded.get(i) is t}


def stream_fields(streams, size, tracks=()):
    """Join by container stream index, before grouping or ranking the server's audio rows."""
    matched = _matched_tracks(streams or [], tracks)

    def match(s):
        index = s.get("Index")
        return matched.get(index, {}) if type(index) is int else {}

    video = _primary(streams)
    audio = [s for s in streams or [] if s.get("Type") == "Audio"]
    return {"video": _video(video, match(video)),
            "audio": {str(i): _audio(s, match(s), number(size)) for i, s in enumerate(audio)}}


def stream_key(file_key, streams):
    # A re-scan can fill in the server fields without changing file size or version ID.
    keys = ("Type", "Index", "Codec", "Language", "IsExternal", "IsAttachedPic", "Channels", "Title",
            "BitRate", "SampleRate", "BitDepth", "Width", "Height", "RealFrameRate", "AverageFrameRate",
            "Profile", "AspectRatio", "PixelFormat", "ColorPrimaries", "ColorTransfer", "IsLossless")
    # A sidecar can change the correspondence even if all A/V fields are identical.
    return digest((file_key, [tuple(s.get(k) for k in keys) if s.get("Type") in ("Video", "Audio")
                              else (s.get("Type"), s.get("Index"), s.get("IsExternal")) for s in streams or []]))


_probe_lock = threading.Lock()


def _cache(key, fields=None):
    # Persist display fields only. Never cache the file path, titles or original JSON.
    try:
        directory = Path(Config().get_config_path()) / "cache"
        directory.mkdir(exist_ok=True)
        with closing(sqlite3.connect(directory / "streams.sqlite3", timeout=1)) as db, db:
            db.execute("CREATE TABLE IF NOT EXISTS streams (key TEXT PRIMARY KEY, fields TEXT NOT NULL)")
            if fields is None:
                row = db.execute("SELECT fields FROM streams WHERE key = ?", (key,)).fetchone()
                return json.loads(row[0]) if row else None
            db.execute("INSERT OR REPLACE INTO streams VALUES (?,?)", (key, json.dumps(fields, ensure_ascii=False)))
            db.execute("DELETE FROM streams WHERE rowid <= (SELECT MAX(rowid) FROM streams) - 8192")
    except (OSError, sqlite3.Error, ValueError):
        return None


def probe_fields(kind, remote, streams, size, key):
    """Optional enrichment of just the selected, unchanged file under a configured media root."""
    executable = shutil.which("mediainfo")
    if not executable or not remote:
        return None
    try:
        file = local_video(remote, kind)
        if not file or (size and number(size) != file.stat().st_size):
            return None
        before = fingerprint(file)
        cache_key = digest((2, key, before, Path(executable).stat().st_mtime_ns))
        fields = _cache(cache_key)
        if fields is not None:
            return fields
        if not _probe_lock.acquire(timeout=4):
            return None
        try:
            fields = _cache(cache_key)
            if fields is not None:
                return fields
            result = subprocess.run([executable, "--Output=JSON", "--Internet=No", "--File_TestContinuousFileNames=0",
                                     str(file)], timeout=6, check=True, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            tracks = json.loads(result.stdout)["media"]["track"]
            if not tracks or fingerprint(file) != before:
                return None
            fields = stream_fields(streams, size, tracks)
            _cache(cache_key, fields)
            return fields
        finally:
            _probe_lock.release()
    except (OSError, ValueError, SubtitleError, subprocess.SubprocessError, KeyError, TypeError):
        return None
