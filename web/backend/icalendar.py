"""Read-only all-day release calendars (RFC 5545)."""
import hashlib
import re
from datetime import date, datetime, timedelta, timezone


def _escape(text):
    text = re.sub(r"[\x00-\x1f\x7f]+", " ", text)
    return re.sub(r"([\\,;])", r"\\\1", text)


def _fold(line):
    # Continuation lines include the leading space in the 75-octet budget.
    current = bytearray()
    for char in line:
        raw = char.encode()
        if len(current) + len(raw) > 75:
            yield current.decode()
            current = bytearray(b" ")
        current.extend(raw)
    yield current.decode()


def render(events, updated):
    stamp = datetime.fromtimestamp(updated, timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Row 9//Release calendar//ZH",
             "CALSCALE:GREGORIAN", "X-WR-CALNAME:Row 9 · 影视提醒", "X-PUBLISHED-TTL:PT1H"]
    for key, (day, title) in sorted(events.items(), key=lambda item: (item[1][0], item[0])):
        start = date.fromisoformat(day)
        # Identity excludes the release date, title, language and subscription URL.
        uid = hashlib.sha256(key.encode()).hexdigest()[:32]
        summary = _escape(title)
        lines.extend(["BEGIN:VEVENT", f"UID:{uid}@row9", f"DTSTAMP:{stamp}", f"LAST-MODIFIED:{stamp}",
                      f"DTSTART;VALUE=DATE:{start:%Y%m%d}", f"DTEND;VALUE=DATE:{start + timedelta(days=1):%Y%m%d}",
                      "TRANSP:TRANSPARENT", f"SUMMARY:{summary}", "BEGIN:VALARM", "ACTION:DISPLAY",
                      "TRIGGER:-PT6H", f"DESCRIPTION:{summary}", "END:VALARM", "END:VEVENT"])
    lines.extend(["END:VCALENDAR", ""])
    return "\r\n".join(part for line in lines for part in _fold(line))
