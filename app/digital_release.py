"""TMDB calendar days are local date labels, not instants to shift between time zones."""
from datetime import date, datetime
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from config import Config


def server_now():
    """Use the scheduler's local day even if the host and process use different time zones."""
    try:
        zone = Config().get_timezone()
        return datetime.now(ZoneInfo(zone) if zone else None)
    except (ValueError, ZoneInfoNotFoundError):
        return datetime.now()


def server_day():
    return server_now().date().isoformat()


def calendar_day(value):
    if not isinstance(value, str):
        return ""
    raw = value.split("T", 1)[0]
    try:
        day = date.fromisoformat(raw)
    except ValueError:
        return ""
    return raw if day.isoformat() == raw else ""


def first_digital_release(payload):
    def field(obj, key):
        return obj.get(key) if isinstance(obj, dict) else getattr(obj, key, None)

    days = []
    for country in field(payload, "results") or []:
        for release in field(country, "release_dates") or []:
            if field(release, "type") in (4, "4"):
                if day := calendar_day(field(release, "release_date")):
                    days.append(day)
    return min(days, default="")
