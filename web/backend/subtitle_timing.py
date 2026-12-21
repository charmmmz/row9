"""Bridge the per-file subtitle API to the optional local timing queue."""

import math
import re
from functools import lru_cache
from pathlib import Path

import log
from app.library_specs import chinese_subtitles
from app.subtitle_files import SubtitleError, fingerprint
from app.subtitle_offset import compare_times


def engine():
    try:
        from app import subtitle_sync
        return subtitle_sync if subtitle_sync.available() else None
    except ImportError:
        return None
    except Exception as error:
        log.warn(f"【字幕校准】引擎暂不可用：{type(error).__name__}")
        return None


def supported(language, extension):
    return (extension.lower() in (".srt", ".ass", ".ssa")
            and chinese_subtitles([{"Language": language}]) is True)


def _public(result, video):
    """Never forward engine paths, command lines or diagnostics."""
    if not isinstance(result, dict) or result.get("state") not in (
            "queued", "running", "aligned", "synced", "review", "failed", "stopping", "stopped"):
        return None
    data = {"state": result["state"]}
    offset = result.get("offset_ms")
    if type(offset) is int and abs(offset) < 2**53:
        data["offset_ms"] = offset
    confidence = result.get("confidence")
    if type(confidence) in (float, int) and 0 <= confidence <= 1 and math.isfinite(confidence):
        data["confidence"] = confidence
    output = result.get("output")
    if (isinstance(output, str) and output.startswith(video.stem + ".")
            and not re.search(r"[/\\\x00-\x1f]", output)):
        data["output"] = output
    return data


@lru_cache(maxsize=128)
def _adjustment(source, source_key, output, output_key):
    # Cache numbers only. Both fingerprints change on replacement or in-place edits.
    from app.subtitle_sync import _only_times_changed, _read
    original, corrected = _read(source), _read(output)
    if fingerprint(source) != source_key or fingerprint(output) != output_key:
        return None
    if not _only_times_changed(original, corrected):
        return None
    return compare_times(original, corrected, source.suffix.lower())


def describe(backend, video, tracks, disk, scope, signer):
    """Only a verified sibling on disk is actionable. Media server paths are display data."""
    sources = {}
    for track in tracks:
        record = disk.get(track["file"]) if track["external"] else None
        if not record:
            continue
        subtitle = Path(record["path"])
        suffix = subtitle.stem[len(video.stem):].lower().split(".")
        if "校时版" in suffix:
            track["synced_copy"] = True
            continue
        if not backend or subtitle.parent != video.parent or not supported(track["language"], subtitle.suffix):
            continue
        try:
            key = fingerprint(subtitle)
            current = _public(backend.status(video, subtitle), video)
        except (OSError, SubtitleError):
            continue
        except Exception as error:
            log.warn(f"【字幕校准】状态读取失败：{type(error).__name__}")
            continue
        sources[key] = (subtitle, current)
        if current:
            track["sync"] = current
            # Only inspect a verified pair on the per-file screen. The library scan
            # and timing worker never need to read old captions to populate history.
            copy = disk.get(current.get("output"))
            if current["state"] == "synced" and copy:
                output = Path(copy["path"])
                try:
                    if output.parent == video.parent and output.name == current["output"]:
                        change = _adjustment(subtitle, key, output, fingerprint(output))
                        if change:
                            current["adjustment"] = change
                except (OSError, ValueError, SubtitleError):
                    pass
        if signer and (not current or current["state"] in ("failed", "review", "stopped")):
            track["sync_ticket"] = signer.dumps({"scope": scope, "action": "sync", "source": key})
            if current and current["state"] == "review":
                from app.subtitle_sync import _read
                from app.subtitle_offset import sample_times
                try:
                    track["cue_ms"] = sample_times(_read(subtitle), subtitle.suffix.lower())
                except (OSError, ValueError, SubtitleError):
                    pass
    return sources


def enqueue(backend, video, subtitle, item_id, server):
    # The download is already committed. A failed enqueue must never invite a second write.
    if backend:
        try:
            result = backend.submit(video, subtitle, item_id=item_id, server=server)
            return _public(result, video) or {"state": "failed"}
        except Exception as error:
            log.warn(f"【字幕校准】未能提交：{type(error).__name__}")
    return {"state": "failed"}
