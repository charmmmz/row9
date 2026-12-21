"""Measure and shift subtitle cues without interpreting their text."""
import re
from itertools import zip_longest

from app.subtitle_files import SubtitleError


_SRT = re.compile(r"(?m)^([ \t]*)(\d{1,3}:[0-5]\d:[0-5]\d[,.]\d{3})([ \t]*-->[ \t]*)"
                  r"(\d{1,3}:[0-5]\d:[0-5]\d[,.]\d{3})(?=\s|$)")
_ASS = re.compile(r"(?im)^([ \t]*(?:Dialogue|Comment):[^,\r\n]*,[ \t]*)(\d{1,3}:[0-5]\d:[0-5]\d\.\d{2})"
                  r"([ \t]*,[ \t]*)(\d{1,3}:[0-5]\d:[0-5]\d\.\d{2})(?=[ \t]*,)")


def _encoding(content):
    # Single-byte mapping keeps all non-time bytes identical, including legacy Chinese text.
    return ("utf-16-le" if content.startswith(b"\xff\xfe") else
            "utf-16-be" if content.startswith(b"\xfe\xff") else "latin1")


def _milliseconds(value):
    hours, minutes, seconds = value.split(":")
    return (int(hours) * 3600 + int(minutes) * 60 + int(seconds[:2])) * 1000 + int(seconds[3:].ljust(3, "0"))


def _cues(content, ext):
    text = content.decode(_encoding(content)).removeprefix("\ufeff").removeprefix("\xef\xbb\xbf")
    ass = ext in (".ass", ".ssa")
    pattern = _ASS if ass else _SRT
    expected = len(re.findall(r"(?im)^[ \t]*Dialogue:", text)) if ass else text.count("-->")
    count = 0
    for m in pattern.finditer(text):
        if m[1].lstrip().lower().startswith("comment"):
            continue
        start, end = _milliseconds(m[2]), _milliseconds(m[4])
        if end < start:
            raise ValueError("invalid cue duration")
        count += 1
        yield start, end
    if count != expected:
        raise ValueError("incomplete subtitle timestamps")


def compare_times(original, corrected, ext):
    """Compare matching cue boundaries, including edits that cannot be described by one offset."""
    total = changed = resized = 0
    low = high = None
    segments = []
    try:
        for before, after in zip_longest(_cues(original, ext), _cues(corrected, ext)):
            if before is None or after is None:
                return None
            start, end = after[0] - before[0], after[1] - before[1]
            total += 1
            changed += before != after
            resized += start != end
            low = min(start, end) if low is None else min(low, start, end)
            high = max(start, end) if high is None else max(high, start, end)
            # For drift or duration edits, show the range without inventing a fixed shift.
            if segments is None:
                continue
            if start != end:
                segments = None
            elif segments and segments[-1]["offset_ms"] == start:
                segments[-1]["count"] += 1
            elif len(segments) == 12:
                segments = None
            else:
                segments.append(dict(first=total, start_ms=before[0], offset_ms=start, count=1))
    except ValueError:
        return None
    if not total:
        return None
    result = dict(total=total, changed=changed, resized=resized, min_ms=low, max_ms=high)
    if segments and len(segments) > 1:
        result["segments"] = segments
    return result


def sample_times(content, ext):
    """Only cue times, never text or guessed speech boundaries."""
    pattern = _SRT if ext == ".srt" else _ASS
    starts = []
    for match in pattern.finditer(content.decode(_encoding(content))):
        if match[1].lstrip().lower().startswith("comment"):
            continue
        start = _milliseconds(match[2])
        if start not in starts:
            starts.append(start)
        if len(starts) == 3:
            break
    return starts


def shifted(content, ext, offset_ms):
    if type(offset_ms) is not int or not 0 < abs(offset_ms) <= 600000:
        raise SubtitleError("请确认调整幅度，最多提前或延后 10 分钟", 400)
    ass = ext in (".ass", ".ssa")
    if ass and offset_ms % 10:
        raise SubtitleError("ASS 和 SSA 请按 0.01 秒调整", 400)
    encoding = _encoding(content)
    try:
        text = content.decode(encoding)
    except UnicodeDecodeError:
        raise SubtitleError("字幕编码不完整，请更换字幕") from None
    pattern = _ASS if ass else _SRT
    expected = len(re.findall(r"(?im)^[ \t]*(?:Dialogue|Comment):", text)) if ass else text.count("-->")

    def move(value):
        hours, _, seconds = value.split(":")
        digits = 2 if ass else 3
        tick = 10 if ass else 1
        at = _milliseconds(value) + offset_ms
        if at < 0 or at >= (10 if ass else 100) * 3600000:
            raise SubtitleError("调整后的时间超出字幕范围，请减小偏移量")
        h, rem = divmod(at, 3600000)
        m, rem = divmod(rem, 60000)
        sec, ms = divmod(rem, 1000)
        return f"{h:0{len(hours)}d}:{m:02d}:{sec:02d}{seconds[2]}{ms // tick:0{digits}d}"

    result, count = pattern.subn(lambda m: m[1] + move(m[2]) + m[3] + move(m[4]), text)
    if not count or count != expected:
        raise SubtitleError("无法完整识别时间轴，请更换字幕")
    return result.encode(encoding)
