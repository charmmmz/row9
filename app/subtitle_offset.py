"""User-confirmed constant shifts. Edit only cue boundaries, preserving payload and encoding."""
import re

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
