"""Account-specific reminders projected from local calendar snapshots."""
import hashlib
import hmac
import json
import re
import secrets
from datetime import datetime, timedelta
from time import time

from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.orm import Session

from app.db.models import CalendarReminder, CalendarSnapshot, CONFIGUSERS, PersonalCalendar, RSSMOVIES, RSSTVS
from app.digital_release import calendar_day, server_now
from app.helper.db_helper import PAUSED
from app.row9_discovery import advertised_url
from config import Config
from web.backend import calendar_feed, icalendar
from web.backend.account_options import read_tmdb_settings
from web.backend.user import User

DISCOVER = "探索"
FOLLOW = "订阅管理"
SCOPES = {"movies": ("MOV", FOLLOW), "shows": ("TV", FOLLOW), "public": ("PUBLIC", DISCOVER)}


def _proof(user, handle):
    # A database selector alone cannot authorize a read. Password changes invalidate old URLs.
    message = f"row9-calendar:{user.account_key}:{handle}".encode()
    return hmac.new(user.password_hash.encode(), message, hashlib.sha256).hexdigest()


def _owner(db, account):
    if account.startswith("admin-"):
        user = User().get(0)
        return user if user and user.account_key == account else None
    row = db.query(CONFIGUSERS).filter_by(ACCOUNT_KEY=account).one_or_none()
    return User.from_record(row) if row else None


def _label(item):
    kind, _, part, number = item.split(":")
    if kind == "MOV":
        return number
    return f"第 {part} 季 · " + (f"第 {number} 集" if number != "0" else "整季")


def _season(item):
    return item.rsplit(":", 1)[0] + ":0" if item.startswith("TV:") else None


def _key(kind, mid, season, air):
    if not re.fullmatch(r"[1-9][0-9]{0,15}", mid) or not calendar_day(air.get("date")):
        return None
    if kind == "MOV" and air.get("name") in calendar_feed.RELEASES.values():
        return f"MOV:{mid}:{air['region']}:{air['name']}"
    if kind == "TV" and season and air.get("n"):
        return f"TV:{mid}:{season}:{air['n']}"


class Schedule:
    """Build a list of valid choices before considering the caller's selection."""

    def __init__(self, db, snapshot, rights, region, reminders):
        self.visible = {}
        self.allowed = {}
        self.groups = {key: set() for key in SCOPES}
        self.cutoff = (server_now().date() - timedelta(days=7)).isoformat()
        self.stamp = 0
        if not snapshot:
            return
        if snapshot.UPDATED:
            self.stamp = int(datetime.fromisoformat(snapshot.UPDATED).timestamp())
        if DISCOVER in rights:
            for row in json.loads(snapshot.PUBLIC or "{}").get("events", []):
                key = _key(row["type"], str(row["tmdbid"]), row.get("season"), row)
                if key:
                    self.visible[key] = (row["date"], row["title"], DISCOVER)
                    if row["type"] == "TV" or row["region"] == region:
                        self.groups["public"].add(key)

        schedules = json.loads(snapshot.SCHEDULES or "{}")
        if FOLLOW in rights:
            for row in db.query(RSSMOVIES.TMDBID, RSSMOVIES.NAME, RSSMOVIES.STATE):
                mid = str(row.TMDBID)
                for air in schedules.get(f"MOV:{mid}:0", []):
                    key = _key("MOV", mid, 0, air)
                    if key:
                        self.visible.setdefault(key, (air["date"], row.NAME or "未命名", FOLLOW))
                        if air["region"] == region and air["name"] == "数字发行" and row.STATE not in PAUSED:
                            self.groups["movies"].add(key)
            for row in db.query(RSSTVS.TMDBID, RSSTVS.NAME, RSSTVS.SEASON, RSSTVS.CURRENT_EP, RSSTVS.STATE):
                match = re.fullmatch("S?([0-9]{1,3})", row.SEASON or "", re.I)
                if not match:
                    continue
                season = int(match[1])
                for air in schedules.get(f"TV:{row.TMDBID}:{season}", []):
                    key = _key("TV", str(row.TMDBID), season, air)
                    if key and air["n"] >= (row.CURRENT_EP or 1):
                        self.visible[key] = (air["date"], row.NAME or "未命名", FOLLOW)
                        if row.STATE not in PAUSED:
                            self.groups["shows"].add(key)

        # A personally tracked season can outlive its public ranking. Do not expose
        # other users' private schedules, even to someone who guesses a TMDB ID.
        self.allowed = dict(self.visible)
        for saved in reminders:
            if saved.EXCLUDED or saved.SOURCE not in rights:
                continue
            kind, mid, part, _ = saved.ITEM.split(":")
            season = int(part) if kind == "TV" else 0
            for air in schedules.get(f"{kind}:{mid}:{season}", []):
                key = _key(kind, mid, season, air)
                if key and (key == saved.ITEM or _season(key) == saved.ITEM):
                    self.allowed[key] = (air["date"], self.visible.get(key, (None, saved.TITLE))[1], saved.SOURCE)

    def automatic(self, options, reminders):
        keys = set()
        for scope in self.groups:
            if options[scope]:
                keys.update(self.groups[scope])
        seasons = {r.ITEM for r in reminders if not r.EXCLUDED and _season(r.ITEM) == r.ITEM}
        if seasons:
            keys.update(key for key in self.allowed if _season(key) in seasons)
        return keys

    def events(self, options, reminders):
        keys = self.automatic(options, reminders)
        for row in reminders:
            if row.EXCLUDED:
                keys.discard(row.ITEM)
            else:
                keys.add(row.ITEM)
        return {key: (day, f"{title} · {_label(key)}")
                for key, (day, title, _) in self.allowed.items() if key in keys and day >= self.cutoff}


def _options(calendar, rights):
    return {key: bool(calendar and permission in rights and getattr(calendar, field))
            for key, (field, permission) in SCOPES.items()}


def _edit(db, calendar, reminders, schedule, rights, data):
    action = data.get("action")
    if set(data) == {"action"} and action in ("link", "revoke"):
        calendar.HANDLE = (calendar.HANDLE or secrets.token_hex(16)) if action == "link" else None
        return
    item = data.get("id")
    if not isinstance(item, str) or len(item) > 100:
        raise ValueError
    row = db.get(CalendarReminder, (calendar.ACCOUNT, item))
    if set(data) == {"action", "id"} and action == "remove":
        if row:
            db.delete(row)
        return
    enabled = data.get("enabled")
    if set(data) != {"action", "id", "enabled"} or type(enabled) is not bool:
        raise ValueError
    if action == "scope" and item in SCOPES:
        field, required = SCOPES[item]
        if required not in rights:
            raise PermissionError
        setattr(calendar, field, int(enabled))
        return
    if action != "set":
        raise ValueError
    target = schedule.visible.get(item)
    season = _season(item) == item
    if season:
        target = next((event for key, event in schedule.visible.items() if _season(key) == item), None)
    if not target:
        raise ValueError
    automatic = item in schedule.automatic(_options(calendar, rights), reminders)
    if enabled == automatic:
        # An idempotent retry must not turn an explicit choice into an automatic one.
        if row and enabled and not row.EXCLUDED:
            return
        if row:
            db.delete(row)
        return
    if not row:
        db.add(CalendarReminder(ACCOUNT=calendar.ACCOUNT, ITEM=item, TITLE=target[1],
                                SOURCE=target[2], EXCLUDED=int(not enabled)))
    else:
        row.EXCLUDED = int(not enabled)


def settings(engine, user, region, data=None):
    owner, rights = user.account_key, set((user.pris or "").split(","))
    with Session(engine) as db, db.begin():
        if data is not None:
            statement = insert(PersonalCalendar).values(ACCOUNT=owner, UPDATED=int(time()))
            db.execute(statement.on_conflict_do_update(index_elements=["ACCOUNT"],
                                                      set_={"UPDATED": statement.excluded.UPDATED}))
        calendar = db.get(PersonalCalendar, owner)
        result = dict(active=bool(calendar and calendar.HANDLE), items=[], included=[],
                      domain=advertised_url((Config().get_config("app") or {}).get("domain")),
                      **_options(calendar, rights))
        if not calendar:
            return result
        rows = db.query(CalendarReminder).filter_by(ACCOUNT=owner)
        reminders = [row for row in rows if row.SOURCE in rights]
        snapshot = db.get(CalendarSnapshot, calendar_feed.language())
        schedule = Schedule(db, snapshot, rights, region, reminders)
        if data is not None:
            _edit(db, calendar, reminders, schedule, rights, data)
            db.flush()
            reminders = [row for row in rows if row.SOURCE in rights]
            result.update(active=bool(calendar.HANDLE), **_options(calendar, rights))
            if data["action"] == "link":
                result["path"] = f"/calendar/{calendar.HANDLE}.{_proof(user, calendar.HANDLE)}.ics"
        result["included"] = sorted(schedule.events(result, reminders))
        result["items"] = [dict(id=row.ITEM, title=row.TITLE, label=_label(row.ITEM), excluded=bool(row.EXCLUDED))
                           for row in sorted(reminders, key=lambda r: (r.TITLE, r.ITEM))]
        return result


def read(engine, token):
    """Resolve the bearer independently of browser cookies and mobile sessions."""
    if not re.fullmatch(r"[0-9a-f]{32}\.[0-9a-f]{64}", token):
        return None
    handle, proof = token.split(".")
    with Session(engine) as db:
        calendar = db.query(PersonalCalendar).filter_by(HANDLE=handle).one_or_none()
        if not calendar:
            return None
        user = _owner(db, calendar.ACCOUNT)
        if not user or not user.password_hash or not hmac.compare_digest(_proof(user, handle), proof):
            return None
        rights = set((user.pris or "").split(","))
        if not rights.intersection({DISCOVER, FOLLOW}):
            return None
        prefs = read_tmdb_settings(db, calendar.ACCOUNT)
        language = prefs["language"] if prefs["language"] != "inherit" else prefs["serverLanguage"]
        snapshot = db.get(CalendarSnapshot, language)
        if not snapshot:
            raise LookupError
        reminders = [r for r in db.query(CalendarReminder).filter_by(ACCOUNT=calendar.ACCOUNT) if r.SOURCE in rights]
        schedule = Schedule(db, snapshot, rights, prefs["region"], reminders)
        events = schedule.events(_options(calendar, rights), reminders)
        return icalendar.render(events, max(calendar.UPDATED, schedule.stamp))
