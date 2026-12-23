"""A bounded, language-specific TMDB calendar. Never cache account or library state here."""
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from threading import Lock
from time import monotonic

import log
from app.digital_release import calendar_day, first_digital_release
from app.media import Media
from app.media.tmdb_cache import image_url
from app.utils.types import MediaType
from config import Config

_pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="calendar")
_lock = Lock()
_cache = {}
_pending = set()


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
        if season and season.get("season_number", n) == n:
            for ep in season.get("episodes") or []:
                if ep.get("season_number") == n:
                    yield ep


def _events(media, card, start, end):
    mid, kind = str(card["tmdbid"]), card["type"]
    if not mid.isdigit() or not card.get("title"):
        return []
    base = dict(key=f"{kind}:{mid}", type=kind, tmdbid=mid, title=card["title"],
                year=card.get("year") or "", original_title=card.get("original_title") or "",
                image=image_url(card.get("image")) or "", backdrop=image_url(card.get("backdrop"), preview=True) or "")
    if kind == "MOV":
        payload = media.get_tmdb_movie_release_dates(mid)
        if not payload:
            raise ValueError("release data unavailable")
        day = first_digital_release(payload)
        return [dict(base, date=day, season=0, n=0, name="数字发行")] if start <= day <= end else []
    items = {}
    for ep in _episodes(media, mid, start, end):
        season, number = ep.get("season_number"), ep.get("episode_number")
        day = calendar_day(ep.get("air_date"))
        if (type(season) is int and 0 < season <= 999 and type(number) is int
                and 0 < number <= 9999 and start <= day <= end):
            items[season, number] = dict(base, date=day, season=season, n=number, spec_episode=number,
                                         name=ep.get("name") or "")
    return list(items.values())


def collect(media, start, end):
    """Popular candidates only. Clients always merge their complete subscription schedules."""
    cards = {}
    partial = False
    for kind, filters in (
        (MediaType.MOVIE, {"with_release_type": "4", "release_date.gte": start, "release_date.lte": end}),
        (MediaType.TV, {"air_date.gte": start, "air_date.lte": end}),
    ):
        try:
            rows = media.get_tmdb_discover(kind, params={"sort_by": "popularity.desc", **filters}, page=1)
        except Exception as exc:
            log.debug(f"【日历】读取热门作品失败：{type(exc).__name__}")
            rows = []
        if not rows:
            partial = True
        for card in (rows or [])[:20]:
            cards[kind, card["tmdbid"]] = card

    events = []
    with ThreadPoolExecutor(max_workers=4, thread_name_prefix="calendar_title") as workers:
        tasks = [workers.submit(_events, media, c, start, end) for c in cards.values()]
        for task in tasks:
            try:
                events.extend(task.result())
            except Exception as exc:
                partial = True
                log.debug(f"【日历】读取排期失败：{type(exc).__name__}")
    return events, partial


def _refresh(key):
    try:
        events, partial = collect(Media(), *window(key[0]))
    except Exception as exc:
        log.warn(f"【日历】读取公开排期失败：{type(exc).__name__}")
        events, partial = [], True
    with _lock:
        _pending.discard(key)
        if partial and not events and key in _cache:
            events = _cache[key][0]
        _cache[key] = events, partial, monotonic() + (300 if partial else 6 * 3600)
        if len(_cache) > 12:
            del _cache[next(iter(_cache))]


def public_month(month):
    key = (month, Config().get_config("app").get("tmdb_language") or "zh-CN")
    with _lock:
        events, partial, expires = _cache.get(key, ([], False, 0))
        if expires <= monotonic() and key not in _pending:
            if len(_pending) >= 3:
                return events, partial, True
            _pending.add(key)
            _pool.submit(_refresh, key)
        return events, partial, key in _pending
