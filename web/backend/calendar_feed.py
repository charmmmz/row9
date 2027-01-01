"""Generate shared dates offline. Calendar reads only touch local databases."""
import json
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from threading import Thread
from time import time

from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine
from app.db.models import CalendarReminder, CalendarSnapshot, RSSMOVIES, RSSTVS
from app.digital_release import calendar_day, first_digital_release, server_now
from app.media import Media
from app.media.tmdb_cache import image_url
from app.media.tmdb_locale import display_language, using_language
from app.media.upnext import UP_NEXT_REGIONS
from app.utils.types import MediaType
from web.backend.account_options import active_languages

RELEASES = {"3": "影院上映", "4": "数字发行", "5": "实体发行"}
DETAIL_RELEASES = {**RELEASES, "1": "首映", "2": "限定上映", "6": "电视播出"}


def language():
    return display_language()


def window(month):
    start = date.fromisoformat(month + "-01")
    if start.strftime("%Y-%m") != month or not 1900 <= start.year <= 2100:
        raise ValueError("invalid month")
    # Include spillover weeks and an upcoming section at the end of the month.
    end = (start + timedelta(days=32)).replace(day=1)
    return (start - timedelta(days=6)).isoformat(), (end + timedelta(days=13)).isoformat()


def _episodes(media, mid, start, end):
    info = media.get_tmdb_info(MediaType.TV, mid, chinese=False)
    if not info:
        raise ValueError("series unavailable")
    # Only seasons intersecting this window, including one which started before it.
    seasons = sorted((calendar_day(s.get("air_date")), s.get("season_number"))
                     for s in info.get("seasons") or [] if type(s.get("season_number")) is int
                     and s.get("season_number") > 0 and calendar_day(s.get("air_date")))
    selected = {n for i, (day, n) in enumerate(seasons) if day <= end and
                (i == len(seasons) - 1 or seasons[i + 1][0] >= start)}
    for field in ("last_episode_to_air", "next_episode_to_air"):
        ep = info.get(field) or {}
        if start <= calendar_day(ep.get("air_date")) <= end and ep.get("season_number"):
            selected.add(ep["season_number"])
            yield ep
    for n in sorted(selected)[-3:]:
        season = media.get_tmdb_tv_season_detail(mid, n)
        if not season or season.get("season_number", n) != n:
            raise ValueError("season unavailable")
        for ep in season.get("episodes") or []:
            if ep.get("season_number") == n:
                yield ep


def movie_dates(payload, *, details=False):
    """One date per market and format, plus the first worldwide date of each format."""
    if not payload or payload.get("results") is None:
        raise ValueError("release data unavailable")
    digital = first_digital_release(payload)
    formats = DETAIL_RELEASES if details else RELEASES
    dates = {}
    for country in payload.get("results") or []:
        region = country.get("iso_3166_1") or ""
        include = re.fullmatch("[A-Z]{2}", region) if details else region in UP_NEXT_REGIONS
        for release in country.get("release_dates") or []:
            kind = str(release.get("type"))
            day = calendar_day(release.get("release_date"))
            if kind not in formats or not day:
                continue
            for market in ("GLOBAL", region) if include else ("GLOBAL",):
                key = market, kind
                dates[key] = min(day, dates.get(key, day))
    return [dict(date=day, season=0, n=0, name=formats[kind], region=region, digital_date=digital)
            for (region, kind), day in dates.items()]


def timeline(dates):
    """Keep all confirmed milestones, including those outside the visible calendar window."""
    result = {}
    for event in dates:
        result.setdefault(event["region"], {})[event["name"]] = event["date"]
    return result


def movie_releases(mid):
    """Use the same cached TMDB response as subscriptions, independent of the calendar window."""
    payload = Media().get_tmdb_movie_release_dates(mid)
    return dict(today=server_now().date().isoformat(), dates=timeline(movie_dates(payload, details=True)))


def _events(media, card, start, end, dates=None):
    mid, kind = str(card["tmdbid"]), card["type"]
    if not mid.isdigit() or not card.get("title"):
        return []
    base = dict(key=f"{kind}:{mid}", type=kind, tmdbid=mid, title=card["title"], popularity=card.get("popularity") or 0,
                year=card.get("year") or "", original_title=card.get("original_title") or "",
                image=image_url(card.get("image")) or "", backdrop=image_url(card.get("backdrop"), preview=True) or "")
    if kind == "MOV":
        if dates is None:
            dates = movie_dates(media.get_tmdb_movie_release_dates(mid, refresh=True))
        releases = timeline(dates)
        return [dict(base, releases=releases, **event) for event in dates if start <= event["date"] <= end]
    items = {}
    for ep in _episodes(media, mid, start, end):
        season, number = ep.get("season_number"), ep.get("episode_number")
        day = calendar_day(ep.get("air_date"))
        if (type(season) is int and 0 < season <= 999 and type(number) is int
                and 0 < number <= 9999 and start <= day <= end):
            items[season, number] = dict(base, date=day, season=season, n=number, spec_episode=number,
                                         name=ep.get("name") or "")
    return list(items.values())


def _candidates(media, start, end):
    # Keep the original digital and TV feeds. A separate cinema/physical query
    # prevents popular theatrical titles from crowding out digital releases.
    for kind, filters in (
        (MediaType.MOVIE, {"with_release_type": "4", "release_date.gte": start, "release_date.lte": end}),
        (MediaType.TV, {"air_date.gte": start, "air_date.lte": end}),
        (MediaType.MOVIE, {"with_release_type": "3|5", "release_date.gte": start, "release_date.lte": end}),
    ):
        yield lambda kind=kind, filters=filters: media.get_tmdb_discover(kind, params={"sort_by": "popularity.desc", **filters}, page=1)


def collect(media, start, end, previous=(), schedules=None):
    sources = [lambda: media.get_tmdb_upcoming_movies(page=1),
               lambda: media.get_tmdb_trending(MediaType.MOVIE, "week", page=1),
               lambda: media.get_tmdb_hot_movies(page=1)]
    cursor = date.fromisoformat(start)
    while cursor.isoformat() <= end:
        stop = min(date.fromisoformat(end), cursor + timedelta(days=30))
        sources.extend(_candidates(media, cursor.isoformat(), stop.isoformat()))
        cursor = stop + timedelta(days=1)
    cards, failed = {}, set()
    partial = False
    for fetch in sources:
        try:
            rows = fetch()
            if not rows:
                partial = True
            for card in (rows or [])[:20]:
                cards[card["type"], str(card["tmdbid"])] = card
        except Exception as exc:
            partial = True
            log.debug(f"【日历】读取热门作品失败：{type(exc).__name__}")

    events = []
    with ThreadPoolExecutor(max_workers=4, thread_name_prefix="calendar_title") as workers:
        events_for_card = using_language(language())(_events)
        tasks = {key: workers.submit(events_for_card, media, c, start, end, (schedules or {}).get(f"MOV:{key[1]}:0"))
                 for key, c in cards.items()}
        for key, task in tasks.items():
            try:
                events.extend(task.result())
            except Exception as exc:
                failed.add(key)
                log.debug(f"【日历】读取排期失败：{type(exc).__name__}")
    if not events:
        raise ValueError("no confirmed public events")
    if partial or failed:
        for event in previous:
            key = event["type"], event["tmdbid"]
            if (key in failed or key not in cards) and start <= event["date"] <= end:
                events.append(event)
    return events, partial or bool(failed)


def subscription_keys(db):
    keys = {f"MOV:{mid}:0" for mid, in db.query(RSSMOVIES.TMDBID) if re.fullmatch(r"[1-9][0-9]{0,15}", mid or "")}
    for mid, season in db.query(RSSTVS.TMDBID, RSSTVS.SEASON):
        match = re.fullmatch(r"S?([0-9]{1,3})", season or "", re.I)
        if match and int(match[1]) and re.fullmatch(r"[1-9][0-9]{0,15}", mid or ""):
            keys.add(f"TV:{mid}:{int(match[1])}")
    return keys


def _schedule(media, key):
    kind, mid, season = key.split(":")
    if kind == "MOV":
        return movie_dates(media.get_tmdb_movie_release_dates(mid, refresh=True))
    season = int(season)
    detail = media.get_tmdb_tv_season_detail(tmdbid=mid, season=season)
    if not detail or detail.get("season_number", season) != season:
        raise ValueError("season unavailable")
    result = {}
    for ep in detail.get("episodes") or []:
        number = ep.get("episode_number")
        if type(number) is int and 1 <= number <= 9999 and ep.get("season_number", season) == season:
            result[number] = dict(n=number, date=calendar_day(ep.get("air_date")), name=ep.get("name") or "")
    return [result[n] for n in sorted(result)]


def _reminder_keys(db):
    """Keep selected titles up to date when they leave the popular list.

    Only the scheduler uses this union. Never expose personal choices as RSS subscriptions.
    """
    keys = set()
    for item, in db.query(CalendarReminder.ITEM).filter_by(EXCLUDED=0).distinct():
        kind, mid, part, _ = item.split(":")
        keys.add(f"{kind}:{mid}:{part if kind == 'TV' else 0}")
    return keys


def refreshing():
    """Poll the shared claim without loading the calendar or calling providers."""
    with Session(_Engine) as db:
        lease = db.query(CalendarSnapshot.LEASE).filter_by(LANGUAGE=language()).scalar()
        return (lease or 0) > time()


def refresh_calendars():
    """Generate at most one snapshot per language, regardless of account count."""
    refresh_calendar()
    for lang in sorted(active_languages() - {language()}):
        with using_language(lang):
            refresh_calendar()


def prepare_calendar(lang):
    """Prime a newly selected language once. Existing snapshots keep their normal schedule."""
    with Session(_Engine) as db:
        if db.get(CalendarSnapshot, lang):
            return
    with using_language(lang):
        refresh_calendar(background=True)


def refresh_calendar(*, manual=False, background=False):
    """Claim before dispatch so manual requests and scheduled jobs cannot overlap."""
    now, lang = server_now(), language()
    day = (now - timedelta(hours=3)).date()
    epoch = int(time())
    lease = epoch + 3600
    with Session(_Engine) as db, db.begin():
        row = db.get(CalendarSnapshot, lang)
        if row and row.LEASE > epoch:
            return
        daily = manual or not row or row.DAY != day.isoformat()
        retry_at = row.RETRY_AT if not daily else 0
        retry = 0 < retry_at <= epoch
        keys = subscription_keys(db) | _reminder_keys(db)
        old = json.loads(row.SCHEDULES) if row and row.SCHEDULES else {}
        failed = set(json.loads(row.FAILED)) & keys if row and row.FAILED else set()
        needed = keys if daily else (keys - old.keys() - failed) | (failed if retry else set())
        stored = json.loads(row.PUBLIC) if row and row.PUBLIC else {}
        public = daily or (retry and stored.get("day") != day.isoformat())
        if not public and not needed and old.keys() <= keys:
            return
        claim = insert(CalendarSnapshot).values(LANGUAGE=lang, LEASE=lease)
        claim = claim.on_conflict_do_update(index_elements=[CalendarSnapshot.LANGUAGE],
                                            set_={"LEASE": lease}, where=CalendarSnapshot.LEASE <= epoch)
        if not db.execute(claim).rowcount:
            return

    def finish(updates):
        with Session(_Engine) as db, db.begin():
            if language() != lang:
                updates.clear()
            db.query(CalendarSnapshot).filter_by(LANGUAGE=lang, LEASE=lease).update({**updates, "LEASE": 0})

    @using_language(lang)
    def run():
        # Never keep a DB transaction open during a provider call.
        updates = {"DAY": day.isoformat()}
        try:
            media = Media()
            schedules = {k: v for k, v in old.items() if k in keys}
            with ThreadPoolExecutor(max_workers=4, thread_name_prefix="calendar_sub") as pool:
                schedule = using_language(lang)(_schedule)
                tasks = {k: pool.submit(schedule, media, k) for k in needed}
                for key, task in tasks.items():
                    try:
                        schedules[key] = task.result()
                        failed.discard(key)
                    except Exception as exc:
                        failed.add(key)
                        log.warn(f"【日历】保留上次订阅排期：{type(exc).__name__}")
            updates["SCHEDULES"] = json.dumps(schedules, ensure_ascii=False)
            updates["FAILED"] = json.dumps(sorted(failed))
            if public:
                start = (day.replace(day=1) - timedelta(days=1)).replace(day=1).isoformat()
                end = (day + timedelta(days=100)).isoformat()
                events, partial = collect(media, start, end, stored.get("events", []),
                                          {k: v for k, v in schedules.items() if k not in failed})
                if not events:
                    raise ValueError("public feed unavailable")
                # Store one copy per movie. Reused events retain their last successful timeline.
                releases = {}
                previous = stored.get("releases", {})
                for event in events:
                    if event["type"] == "MOV":
                        mid = event["tmdbid"]
                        dates = event.pop("releases", None) or previous.get(mid)
                        if dates:
                            releases[mid] = dates
                updates.update(UPDATED=server_now().isoformat(timespec="seconds"),
                               PARTIAL=int(partial), PUBLIC=json.dumps(
                                   dict(day=day.isoformat(), start=start, end=end, events=events, releases=releases),
                                   ensure_ascii=False))
            updates["RETRY_AT"] = retry_at if retry_at > epoch else (epoch + 3600 if failed else 0)
        except Exception as exc:
            log.warn(f"【日历】排期更新未完成，保留上次结果：{type(exc).__name__}")
            updates.update(PARTIAL=1, RETRY_AT=epoch + 3600)
        finally:
            finish(updates)

    if manual or background:
        try:
            Thread(target=run, name="calendar_refresh", daemon=True).start()
        except RuntimeError:
            finish({})
            raise
    else:
        run()


def snapshot(db, *, discover, follow):
    row = db.get(CalendarSnapshot, language())
    saved = json.loads(row.PUBLIC) if row and row.PUBLIC else {}
    schedules = {}
    sub_partial = False
    if follow and row and row.SCHEDULES:
        keys = subscription_keys(db)
        schedules = {k: v for k, v in json.loads(row.SCHEDULES).items() if k in keys}
        sub_partial = bool(keys.intersection(json.loads(row.FAILED or "[]")))
    day = (server_now() - timedelta(hours=3)).date()
    return dict(events=saved.get("events", []) if discover else [], schedules=schedules,
                releases=saved.get("releases", {}) if discover else {},
                start=saved.get("start"), end=saved.get("end"), updated=row.UPDATED if row else None,
                nextUpdate=(day + timedelta(days=1)).isoformat() + "T03:00",
                stale=bool(saved and saved.get("day") != day.isoformat()),
                partial=sub_partial or bool(row and row.PARTIAL and discover),
                pending=not row or (not saved and row.LEASE > time()))


def public_month(month):
    """Existing clients expect only worldwide digital premieres and TV episodes."""
    start, end = window(month)
    with Session(_Engine) as db:
        data = snapshot(db, discover=True, follow=False)
    events = [e for e in data["events"] if start <= e["date"] <= end and
              (e["type"] == "TV" or (e["region"] == "GLOBAL" and e["name"] == "数字发行"))]
    return events, data["partial"], data["pending"]
