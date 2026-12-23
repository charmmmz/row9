"""Technical metadata shared by the shelf index and live file inspector."""

import hashlib
import json
import re
from collections import defaultdict

from app.stream_audio import audio_marks, audio_specs, bitrate_text, display_label, number
from app.version_specs import depth_hint, dynamic_range, medium, pixels, resolution_hint, video_codec


def resolution(value):
    return _normalize_resolution(resolution_hint(value or ""))


def _normalize_resolution(size):
    size = size.lower()
    return {"2160p": "4K", "4k": "4K", "4320p": "8K", "8k": "8K"}.get(size, size)


def _video_resolution(video):
    labels = re.findall(r"(?i)(?<![a-z0-9])(8k|4k|[1-9]\d{2,3}[pi])(?![a-z0-9])", display_label(video))
    if labels:
        return _normalize_resolution(labels[-1]), "server"
    # Without a server label, tolerate a small crop on either axis of a standard frame.
    width, height = (number(video.get(k)) or 0 for k in ("Width", "Height"))
    for w, h, label in ((7680, 4320, "8K"), (3840, 2160, "4K"), (1920, 1080, "1080p"), (1280, 720, "720p")):
        if width >= w - 16 or height >= h - 16:
            return ("1080i" if label == "1080p" and video.get("IsInterlaced") is True else label), "dimensions"
    return "", ""


def verified_resolution(spec):
    """Ignore filename guesses when comparing an existing copy with a new one."""
    if spec.get("basis") == "server" and (
            "resolution" not in (spec.get("inferred") or []) or spec.get("measured")):
        return spec.get("resolution")
    return None


def synced_specs(row):
    """Read existing snapshots without rewriting the index or probing media files."""
    specs = json.loads(getattr(row, "SHELF_SPECS", None) or "[]")
    for spec in specs:
        if not isinstance(spec, dict) or "audio" in (spec.get("inferred") or []):
            continue
        # Older snapshots stored the playback default's marks alongside both labels.
        # Replace the pair even if the best track has no corresponding logo.
        best, default = spec.get("best_audio"), spec.get("default_audio")
        label = best or default
        has_mark = spec.get("sound") or spec.get("carrier")
        if isinstance(label, str) and (not has_mark or (default and best != default)):
            spec["sound"], spec["carrier"] = audio_marks(label.split(" · "))
    return specs


def synced_movie_spec(row):
    """Use the first version on the shelf, falling back to the filename before the first scan."""
    specs = synced_specs(row)
    return specs[0] if specs else source_specs({}, None, row.PATH)


def video_specs(info):
    """Keep only the primary video's display values, never UserData or stream URLs."""
    from app.activity import display_media_size
    source = next(iter(info.get("MediaSources") or []), {})
    streams = source.get("MediaStreams")
    if streams is None and len(info.get("MediaSources") or []) <= 1:
        streams = info.get("MediaStreams")
    path = source.get("Path") or (info.get("Path") if len(info.get("MediaSources") or []) <= 1 else "")
    fields = _video(_primary(streams), _filename(path))
    return {"resolution": fields["resolution"], "codec": fields["codec"],
            "size": display_media_size(source.get("Size") or info.get("Size"))}


def _filename(path):
    return re.split(r"[/\\]", path or "")[-1] if not re.search(r"://|[?#]", path or "") else ""


def _primary(streams):
    return next((s for s in streams or [] if s.get("Type") == "Video" and not s.get("IsExternal")
                 and not s.get("IsAttachedPic")), {})


def _video(video, name):
    resolution_value, origin = _video_resolution(video)
    label = display_label(video)
    codec = str(video.get("Codec") or "").upper()
    if not re.fullmatch(r"[A-Z0-9._-]{1,24}", codec) or codec in ("UNKNOWN", "NONE", "UND"):
        codec = video_codec(label)
    depth = number(video.get("BitDepth")) or depth_hint(label)
    hdr = dynamic_range(video_range(video)) or dynamic_range(label)
    inferred = []
    if origin == "dimensions":
        inferred.append("resolution")

    def fallback(key, value, guess):
        if not value and guess:
            inferred.append(key)
            return guess
        return value

    res = fallback("resolution", resolution_value, resolution(name))
    hdr = fallback("range", hdr, dynamic_range(name))
    codec = fallback("codec", codec, video_codec(name))
    depth = fallback("bit_depth", depth, depth_hint(name))
    width, height = number(video.get("Width")), number(video.get("Height"))
    rate = number(video.get("BitRate"))
    fps = number(video.get("RealFrameRate"), integer=False) or number(video.get("AverageFrameRate"), integer=False)
    details = [f"{width} × {height}" if width and height else "", f"{depth} bit" if depth else "",
               f"{fps:g} fps" if fps else "", bitrate_text(rate)]
    return {"resolution": res, "codec": codec, "range": hdr, "bit_depth": depth, "width": width,
            "height": height, "video_bitrate": rate, "frame_rate": fps, "inferred": inferred,
            "video_detail": " · ".join(filter(None, details))}


def _words(stream):
    return " ".join(str(stream.get(k) or "") for k in ("Codec", "Profile", "Title", "DisplayTitle", "Language"))


def chinese_subtitles(subtitles):
    """True for a Chinese track, False for known absence, None for uncertain language."""
    unknown = False
    for track in subtitles:
        lang = str(track.get("Language") or "").strip().lower().replace("_", "-")
        primary = lang.split("-")[0]
        if primary in ("zh", "zho", "chi", "chs", "cht", "cmn", "yue"):
            return True
        if re.fullmatch(r"[a-z]{2,3}(-[a-z0-9]+)*", lang) and primary not in ("und", "mul", "mis"):
            continue
        if re.search(r"(?i)中文|中字|简中|繁中|簡中|简体|繁体|簡體|繁體|汉语|漢語|"
                     r"(?<![a-z])(zh|zho|chi|chs|cht|hans|hant|chinese|cmn|yue)(?![a-z])", _words(track)):
            return True
        unknown = True
    return None if unknown else False


def video_range(video):
    for key in ("VideoRangeType", "VideoRange"):
        value = str(video.get(key) or "")
        if dynamic_range(value):
            return value
    return ""


def source_specs(source, streams, path):
    """Whitelisted version data. Keep the source's own streams together."""
    from app.activity import display_media_size
    if streams is None:
        streams = source.get("MediaStreams")
    name = _filename(path or source.get("Path"))
    video = _video(_primary(streams), name)
    audios = [s for s in streams or [] if s.get("Type") == "Audio"]
    subtitles = [s for s in streams or [] if s.get("Type") == "Subtitle"]
    audio = audio_specs(source, audios, name)
    effect = video["range"]
    source_type = medium(name, pixels(video["resolution"]))
    enhanced = bool(re.search(r"(?i)imax[ ._-]*enhanced", name))
    for field, guessed in (("source", source_type), ("enhanced", enhanced), ("audio", not audios and audio["sound"])):
        if guessed:
            video["inferred"].append(field)
    labels = {"resolution": "分辨率", "codec": "视频编码", "range": "动态范围", "bit_depth": "位深",
              "source": "片源", "enhanced": "IMAX Enhanced", "audio": "音频格式"}
    return {
        "inference_note": "、".join(labels[key] for key in video["inferred"]),
        **video, **audio, "size": display_media_size(source.get("Size")),
        "basis": "server" if streams else "filename" if video["inferred"] else "unknown",
        "effect": "vision" if effect.startswith("DV") else
                  {"HDR10+": "plus", "HDR10": "hdr", "SDR": "sdr"}.get(effect, ""),
        "chinese": chinese_subtitles(subtitles) if streams else None, "enhanced": enhanced,
        "medium": source_type,
        "source": {"UHD Remux": "原盘封装", "Remux": "原盘封装", "UHD Blu-ray": "蓝光",
                   "Blu-ray": "蓝光", "BDRip": "蓝光"}.get(source_type, source_type),
    }


# Do not persist track descriptions, raw stream data, filenames or paths.
_SHELF_FIELDS = ("resolution", "codec", "size", "effect", "sound", "carrier", "chinese", "enhanced",
                 "source", "lossless_surround", "default_audio", "best_audio", "basis", "inferred")


def file_match(path):
    """Match the parent and filename across different mounts without storing source paths."""
    if not isinstance(path, str) or re.search(r"://|[?#]", path):
        return None
    parts = path.replace("\\", "/").rstrip("/").rsplit("/", 2)
    if len(parts) != 3 or not all(parts[-2:]):
        return None
    return hashlib.sha256("/".join(parts[-2:]).encode()).hexdigest()


def _source_summaries(item, require_tracks=False):
    sources = item.get("MediaSources") or [item]
    for source in sources:
        streams = source.get("MediaStreams")
        if streams is None and len(sources) == 1:
            streams = item.get("MediaStreams")
        if require_tracks:
            # A new item can have a path and even a video stream before the audio
            # is available. Do not persist guesses or a partial set of versions.
            audio = [s for s in streams or [] if s.get("Type") == "Audio"]
            video = _primary(streams)
            if not _video_resolution(video)[0] or not audio or any(
                    str(s.get("Codec") or "").strip().lower() in ("", "unknown", "none", "und")
                    for s in audio):
                return
        path = source.get("Path") or (item.get("Path") if len(sources) == 1 else "")
        details = source_specs(source, streams, path)
        summary = {k: details[k] for k in _SHELF_FIELDS}
        summary["file_match"] = file_match(path)
        if "resolution" in details["inferred"]:
            summary["measured"] = bool(_video_resolution(_primary(streams))[0])
        yield summary


def filename_summary(file):
    """Index a mounted file's name and length without opening its contents."""
    return next(_source_summaries({"Path": file["Path"], "Size": file["Size"]}))


def movie_spec_batches(targets, fetch):
    """Yield completed movies by batch. Missing or unprobed IDs remain pending."""
    ids = [key for key in targets if re.fullmatch(r"[a-zA-Z0-9-]{1,128}", key)]
    for offset in range(0, len(ids), 40):
        result = {}
        batch = ids[offset:offset + 40]
        data = fetch({
            "Ids": ",".join(batch), "IncludeItemTypes": "Movie", "Limit": len(batch),
            "EnableImages": False, "EnableUserData": False, "IsMissing": False,
            "Fields": "Path,DateCreated,Etag,MediaSources,MediaStreams",
        })
        for item in data["Items"]:
            key = item.get("Id")
            if (key not in batch or item.get("Type") != "Movie" or item.get("IsMissing")
                    or item.get("LocationType") == "Virtual"):
                continue
            target = targets[key]
            if ((target.PATH and item.get("Path") != target.PATH)
                    or (target.DATE_CREATED and item.get("DateCreated") != target.DATE_CREATED)):
                continue
            specs = [dict(s, season=0, episode=0) for s in _source_summaries(item, require_tracks=True)]
            if len(specs) == len(item.get("MediaSources") or [item]):
                result[key] = (json.dumps(specs, ensure_ascii=False, separators=(",", ":")), item.get("Etag"))
        if result:
            yield result


def index_tracks(snapshot, fetch, progress):
    """Page streams separately from discovery; only persist the whitelisted summary."""
    from app.subtitle_index import revision
    revisions = {}
    versions = defaultdict(list)
    seen = set()
    expected = None
    offset = 0
    while True:
        data = fetch({
            "Recursive": True, "IncludeItemTypes": "Movie,Episode", "IsMissing": False,
            "EnableImages": False, "EnableUserData": False, "EnableTotalRecordCount": True,
            "Fields": "Path,MediaSources,MediaStreams", "StartIndex": offset, "Limit": 100,
            "SortBy": "SortName,DateCreated", "SortOrder": "Ascending",
        })
        items, total = data.get("Items"), data.get("TotalRecordCount")
        if (not isinstance(items, list) or type(total) is not int or (not items and offset < total)
                or offset + len(items) > total or (expected is not None and expected != total)):
            raise ValueError("规格列表不完整")
        expected = total
        for item in items:
            if not item.get("Id") or item["Id"] in seen:
                raise ValueError("规格分页重复或缺少编号")
            seen.add(item["Id"])
            tv = item.get("Type") == "Episode"
            key = str(item.get("SeriesId" if tv else "Id") or "")
            row = snapshot.get(key)
            if (not row or row["type"] != ("Series" if tv else "Movie")
                    or item.get("IsMissing") or item.get("LocationType") == "Virtual"):
                continue
            season, episode = (item.get("ParentIndexNumber"), item.get("IndexNumber")) if tv else (0, 0)
            end = (item.get("IndexNumberEnd") or episode) if tv else 0
            if tv and not (type(season) is int and 1 <= season <= 999
                           and type(episode) is int and type(end) is int and 1 <= episode <= end <= 9999
                           and end - episode <= 500):
                continue
            revisions[str(item["Id"])] = revision(item)
            for spec in _source_summaries(item):
                for number in range(episode, end + 1):
                    versions[key].append({**spec, "season": season, "episode": number})
        offset += len(items)
        progress.update(ptype="mediasync", value=60 + round(39 * offset / max(total, 1), 1),
                        text=f"正在核对影音规格 {offset} / {total}")
        if offset >= total:
            break
    for key, row in snapshot.items():
        row["shelf_specs"] = json.dumps(versions[key], ensure_ascii=False, separators=(",", ":"))
    return revisions
