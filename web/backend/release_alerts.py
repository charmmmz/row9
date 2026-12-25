"""Personal release notices, projected from the published calendar without provider requests."""
import json
import re
from collections import Counter
from datetime import timedelta
from functools import lru_cache

from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

import log
from app.db.media_db import MediaDb
from app.db.models import CalendarSnapshot, ReleaseAlertPreference, ReleaseAlertRead, SeriesFollow
from app.digital_release import calendar_day, server_now
from app.mediaserver import MediaServer
from web.backend import calendar_feed

DAYS = 7
PER_DAY = 3


def preferences(engine, owner, changes=None):
    with Session(engine) as db, db.begin():
        if changes:
            kind, enabled = next(iter(changes.items()))
            since = server_now().date().isoformat() if enabled else None
            # Idempotent saves must not move the start of an existing subscription.
            statement = insert(ReleaseAlertPreference).values(ACCOUNT=owner, **{kind: since})
            field = getattr(ReleaseAlertPreference, kind)
            db.execute(statement.on_conflict_do_update(
                index_elements=[ReleaseAlertPreference.ACCOUNT], set_={kind: since},
                where=field.is_(None) if enabled else field.is_not(None)))
        row = db.get(ReleaseAlertPreference, owner)
        return {kind: bool(row and getattr(row, kind)) for kind in ("MOV", "TV")}


@lru_cache(maxsize=2)
def candidates(public, today):
    """Only the first worldwide digital day or season opener, never a regional rerun."""
    start = (today - timedelta(days=DAYS - 1)).isoformat()
    end = today.isoformat()
    picks = {}
    for event in json.loads(public).get("events", []):
        day = calendar_day(event.get("date"))
        if not start <= day <= end:
            continue
        kind, mid, season = event["type"], str(event["tmdbid"]), event.get("season", 0)
        score = event.get("popularity")
        if not re.fullmatch("[1-9][0-9]{0,15}", mid) or type(score) not in (int, float) or score <= 0:
            continue
        if kind == "MOV":
            if (event.get("region") != "GLOBAL" or event.get("name") != "数字发行"
                    or event.get("digital_date") not in (None, "", day)):
                continue
            season = 0
        elif kind != "TV" or event.get("n") != 1 or type(season) is not int or not 1 <= season <= 999:
            continue
        key = f"{kind}:{mid}:{season}"
        if key in picks and picks[key]["date"] <= day:
            continue
        film = {k: event[k] for k in ("title", "year", "image", "backdrop", "original_title") if event.get(k)}
        film.update(key=f"{kind}:{mid}", type=kind, tmdbid=mid, season=season)
        picks[key] = dict(id=key, date=day, film=film, popularity=score)
    return sorted(picks.values(), key=lambda p: (p["date"], p["popularity"], p["id"]), reverse=True)


def _ranked(public, today, prefs):
    # Keep the same daily shortlist after a subscription is confirmed.
    counts = Counter()
    for row in candidates(public, today):
        since = getattr(prefs, row["film"]["type"])
        day = row["date"]
        if since and day >= since and counts[day] < PER_DAY:
            counts[day] += 1
            yield row


def matches(row, query):
    film = row["film"]
    title = " ".join(str(film.get(k, "")) for k in ("title", "original_title", "year"))
    return query.casefold() in title.casefold()


def inbox(engine, owner, library):
    today = server_now().date()
    with Session(engine) as db:
        prefs = db.get(ReleaseAlertPreference, owner)
        if not prefs or not (prefs.MOV or prefs.TV):
            return []
        public = db.query(CalendarSnapshot.PUBLIC).filter_by(LANGUAGE=calendar_feed.language()).scalar()
        if not public:
            return []
        rows = list(_ranked(public, today, prefs))
        if not rows:
            return []
        subscriptions = calendar_feed.subscription_keys(db)
        plans = dict(db.query(SeriesFollow.TMDBID, SeriesFollow.THROUGH).all())
        read = {key for key, in db.query(ReleaseAlertRead.RELEASE).filter_by(ACCOUNT=owner).filter(
            ReleaseAlertRead.RELEASE.in_([r["id"] for r in rows]))}
    movies = {r["film"]["tmdbid"] for r in rows if r["film"]["type"] == "MOV"}
    server = MediaServer().get_type() if library and movies else None
    try:
        owned = MediaDb.calendar_movies(server.value, movies) if server else set()
    except SQLAlchemyError as exc:
        log.warn(f"【热门上线】暂时无法读取电影馆藏：{type(exc).__name__}")
        owned = set()
    result = []
    for row in rows:
        film, day, key = row["film"], row["date"], row["id"]
        mid = film["tmdbid"]
        if key in subscriptions:
            continue
        if film["type"] == "MOV" and mid in owned:
            continue
        if film["type"] == "TV" and mid in plans and film["season"] > plans[mid]:
            continue
        result.append(dict(id=key, date=day, film=film, unread=key not in read))
    return result
