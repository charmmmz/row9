"""Shared season schedules and rules. Never return account or downloader settings."""
import json
import re
from datetime import date

from sqlalchemy import text
from sqlalchemy.orm import Session

from app.conf import ModuleConf
from app.digital_release import server_day
from app.douban_wish import edited_rule
from app.db.main_db import _Engine
from app.db.models import RSSHISTORY, RSSMOVIES, RSSTVS, RSSTVEPISODES, SubscriptionEvent, DigitalReleaseSearch
from app.helper.db_helper import DbHelper, PAUSED, record_subscription
from app.indexer import Indexer
from app.media import Media
from app.media.tmdb_cache import image_url
from app.sites import Sites
from app.subscribe import Subscribe
from app.subscription_filters import normalize_filter_values, serialize_filter_values, subscription_revision
from app.subscription_selection import DEFAULT_WEIGHT, WEIGHTS, stored_selection, valid_selection
from app.utils.types import MediaType
from config import Config
from web.action import WebAction
from web.backend import calendar_feed
from web.security import account_key

MODELS = {"TV": RSSTVS, "MOV": RSSMOVIES}
FILTERS = ModuleConf.TORRENT_SEARCH_PARAMS


class InvalidRule(ValueError):
    pass


def condition_text(value, limit=120):
    """Exclude endpoints, credentials and paths from readable matching conditions."""
    return (isinstance(value, str) and len(value) <= limit and
            not re.search(r"(?i)[\x00-\x1f]|://|(?:^|\s)(?:/|~/|[a-z]:[\\/])\S+|"
                          r"(?:passkey|password|cookie|api[-_ ]?key|authorization|token|secret)\s*[:=]", value))


def _safe_sites(names):
    return list(dict.fromkeys(name for name in names if condition_text(name)
                              and re.fullmatch(r"[^/?#@\\&=\x00-\x1f]{1,100}", name)))


def score_selection():
    owner = account_key()
    weight = DbHelper().resource_preferences(owner)["weight"] if owner else DEFAULT_WEIGHT
    return {"mode": "score", "weight": weight if weight in WEIGHTS else DEFAULT_WEIGHT}


def selection_options():
    order = Config().get_config("pt").get("download_order")
    return {"order": "seeder" if order == "seeder" else "site", "weight": score_selection()["weight"]}


def check_selection(data):
    if "selection" in data and not valid_selection(data["selection"]):
        raise InvalidRule("请选择有效的资源选择策略")


def options():
    return {"rss": _safe_sites(Sites().get_site_names(rss=True)),
            "search": _safe_sites(Indexer().get_indexer_names()),
            "quality": list(FILTERS["pix"]), "source": list(FILTERS["restype"]),
            "selection": selection_options()}


def _decode(value, expected):
    try:
        parsed = json.loads(value or "")
        if isinstance(parsed, expected):
            return parsed
    except (TypeError, ValueError):
        pass
    return None


def _identity(kind, row):
    match = re.fullmatch(r"S?([0-9]{1,3})", getattr(row, "SEASON", "") or "", re.I)
    season = int(match[1]) if match and kind == "TV" else 0
    mid = str(row.TMDBID or "")
    if not re.fullmatch(r"(?:DB:)?[1-9][0-9]{0,15}", mid):
        mid = ""
    note = _decode(getattr(row, "NOTE", ""), dict) or {}
    poster = note.get("poster") or row.IMAGE or ""
    if not isinstance(poster, str) or not re.fullmatch(
            r"https?://(?:image\.tmdb\.org|[\w.-]+\.doubanio\.com)/[^?#]+", poster):
        poster = ""
    return {"key": f"{kind}:{row.ID}", "type": kind, "tmdbid": mid, "season": season,
            "title": row.NAME or "未命名", "year": row.YEAR, "image": poster,
            "backdrop": image_url(row.IMAGE, preview=True) or ""}


def _item(kind, row):
    rss = _decode(row.RSS_SITES or "[]", list)
    search = _decode(row.SEARCH_SITES or "[]", list)
    rules = {"quality": row.FILTER_PIX or "", "source": normalize_filter_values(row.FILTER_RESTYPE),
             "rss": _safe_sites(rss or []), "search": _safe_sites(search or []), "word": row.FILTER_INCLUDE or ""}
    if selection := stored_selection(row.SELECTION):
        rules["selection"] = selection
    editable = ("{" not in (row.DESC or "") and rss == rules["rss"] and search == rules["search"]
                and condition_text(rules["word"], 40)
                and (not row.FILTER_PIX or row.FILTER_PIX in FILTERS["pix"])
                and all(name in FILTERS["restype"] for name in rules["source"]))
    return {**_identity(kind, row), "rid": row.ID, "revision": subscription_revision(row),
            "state": "P" if row.STATE in PAUSED else row.STATE, "rules": rules if editable else None,
            "total": getattr(row, "TOTAL_EP", None) or getattr(row, "TOTAL", None),
            "start": getattr(row, "CURRENT_EP", None) or 1}


def board():
    with Session(_Engine) as db:
        items = [_item(kind, row) for kind, model in MODELS.items()
                 for row in db.query(model).order_by(model.ID.desc())]
        records = _history(db)
    return {"items": items, "history": records, "today": server_day()}


def _history(db):
    records = [{**_identity(r.TYPE, r), "key": f"log:{r.ID}", "action": r.ACTION, "time": r.CREATED}
               for r in db.query(SubscriptionEvent).order_by(SubscriptionEvent.ID.desc()).limit(100)]
    days = {r["time"][:10] for r in records if r["action"] == "digital_search"}
    if days:
        results = {(r.TMDBID, r.DAY): r.STATUS for r in db.query(DigitalReleaseSearch)
                   .filter(DigitalReleaseSearch.DAY.in_(days))}
        for record in records:
            if record["action"] == "digital_search":
                record["status"] = results.get((record["tmdbid"], record["time"][:10]))
    records.extend({**_identity(r.TYPE, r), "key": f"done:{r.ID}", "action": "finished",
                    "time": r.FINISH_TIME or ""} for r in db.query(RSSHISTORY).filter(
                        RSSHISTORY.TYPE.in_(list(MODELS))).order_by(RSSHISTORY.ID.desc()).limit(100))
    return sorted(records, key=lambda r: r["time"], reverse=True)[:100]


def agenda(*, discover, follow, history=False):
    """The rolling snapshot serves month, week and upcoming views in a single local read."""
    with Session(_Engine) as db:
        data = calendar_feed.snapshot(db, discover=discover, follow=follow)
        data.update(today=server_day(), history=_history(db) if follow and history else [], searches=[])
        if not follow:
            return data
        data["searches"] = [{"tmdbid": row.TMDBID, "date": row.DAY, "status": row.STATUS}
                            for row in db.query(DigitalReleaseSearch).filter(
                                DigitalReleaseSearch.DAY.between(data["start"] or data["today"],
                                                                 data["end"] or data["today"]))]
        # Use the current subscription identity, including titles outside the public candidate pool.
        # Keep only the global digital milestone in the season data used for missing-file checks.
        movies = {str(row.TMDBID): row for row in db.query(RSSMOVIES)}
        published = {(e["tmdbid"], e["region"], e["name"], e["date"]) for e in data["events"] if e["type"] == "MOV"}
        for mid, row in movies.items():
            key = f"MOV:{mid}:0"
            if key not in data["schedules"]:
                continue
            dates = data["schedules"][key]
            data["releases"].setdefault(mid, calendar_feed.timeline(dates))
            work = _identity("MOV", row)
            data["schedules"][key] = [e for e in dates if e["region"] == "GLOBAL" and e["name"] == "数字发行"]
            data["events"].extend({**work, "key": f"MOV:{mid}", **e} for e in dates
                                  if (mid, e["region"], e["name"], e["date"]) not in published)
        for event in data["events"]:
            movie = movies.get(event["tmdbid"]) if event["type"] == "MOV" else None
            if movie and movie.STATE not in PAUSED:
                event["subscribed"] = True
        return data


def rank_features(events, saved):
    """Rank after applying account permissions. Clients filter first and take the lowest visible rank."""
    def order(event):
        tier = 3
        if event["type"] == "MOV" and not event.get("local"):
            if event.get("subscribed"):
                tier = 0
            elif event["key"] in saved:
                tier = 1
            elif event["name"] == "数字发行":
                tier = 2
        return (tier, -event.get("popularity", 0), event["key"], event.get("season", 0),
                event["n"], event.get("name", ""), event.get("region", ""), event["date"])

    for index, event in enumerate(sorted((e for e in events if e.get("backdrop")), key=order)):
        event["feature_rank"] = index


def calendar(month, discover, *, history=False):
    start, end = calendar_feed.window(month)
    events, partial, pending = calendar_feed.public_month(month) if discover else ([], False, False)
    with Session(_Engine) as db:
        searches = [{"tmdbid": row.TMDBID, "date": row.DAY, "status": row.STATUS}
                    for row in db.query(DigitalReleaseSearch).filter(DigitalReleaseSearch.DAY.between(start, end))]
        return {"events": events, "partial": partial, "pending": pending, "searches": searches,
                "history": _history(db) if history else [], "today": server_day()}


def _day(value):
    try:
        return date.fromisoformat(value).isoformat()
    except (TypeError, ValueError):
        return ""


def schedule(kind, mid, season):
    if kind == "MOV" and season == 0 and re.fullmatch(r"(DB:)?[1-9][0-9]{0,15}", mid):
        result = WebAction().action("movie_calendar_data", {"id": mid})
        return {"episodes": [{"n": 0, "date": _day(result.get("start")), "name": result.get("release_type") or "上映"}]}
    if kind != "TV" or not 1 <= season <= 999 or not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
        raise InvalidRule("请选择有效的作品和季号")
    detail = Media().get_tmdb_tv_season_detail(tmdbid=mid, season=season)
    if not detail or detail.get("season_number", season) != season:
        raise RuntimeError("season unavailable")
    episodes = {}
    for item in detail.get("episodes") or []:
        number = item.get("episode_number")
        if type(number) is int and 1 <= number <= 9999 and item.get("season_number", season) == season:
            episodes[number] = {"n": number, "date": _day(item.get("air_date")), "name": item.get("name") or ""}
    return {"episodes": [episodes[n] for n in sorted(episodes)]}


def _rules(data):
    if not isinstance(data, dict) or set(data) - {"selection"} != {"quality", "word", "rss", "search", "source"}:
        raise InvalidRule("请核对订阅条件")
    check_selection(data)
    word, quality = data["word"], data["quality"]
    if (not condition_text(word, 40) or not isinstance(quality, str)
            or quality and quality not in FILTERS["pix"]):
        raise InvalidRule("请核对分辨率和关键词")
    choices = options()
    for field in ("source", "rss", "search"):
        values = data[field]
        if (not isinstance(values, list) or len(values) > len(choices[field])
                or any(v not in choices[field] for v in values) or len(set(values)) != len(values)):
            raise InvalidRule("站点或片源不可用，请重新选择")
    return {"rss_sites": data["rss"], "search_sites": data["search"], "filter_restype": data["source"],
            "selection": data.get("selection"),
            "filter_pix": quality or None, "filter_include": word.strip() or None}


def change(body):
    kind, op = body.get("type"), body.get("operation")
    if kind not in ("TV", "MOV") or op not in ("add", "edit", "pause", "resume", "cancel"):
        raise InvalidRule("无效的订阅操作")
    rules = _rules(body.get("rules")) if op in ("edit", "add") else {}
    if op == "add":
        title, mid, season = (body.get(k) for k in ("title", "tmdbid", "season"))
        if (not isinstance(mid, str) or not re.fullmatch("[1-9][0-9]{0,15}", mid)
                or not isinstance(title, str) or not 0 < len(title.strip()) <= 250
                or type(season) is not int or not (1 <= season <= 999 if kind == "TV" else season == 0)):
            raise InvalidRule("请确认影片和季号")
        code, msg, _ = Subscribe().add_rss_subscribe(
            mtype=MediaType.TV if kind == "TV" else MediaType.MOVIE, name=title.strip(),
            mediaid=mid, year=None, season=season or None, **rules)
        if code:
            return {"msg": msg}, 409 if code == 9 else 400
        return {"added": True}, 201

    rid = body.get("rid")
    if type(rid) is not int or not 0 < rid < 2**63:
        raise InvalidRule("请选择具体订阅")
    with Session(_Engine) as db, db.begin():
        db.execute(text("BEGIN IMMEDIATE"))
        row = db.get(MODELS[kind], rid)
        if not row or body.get("revision") != subscription_revision(row):
            return {"msg": "订阅已变更，请重新打开后核对"}, 409
        if row.STATE not in ("D", "R", *PAUSED):
            return {"msg": "订阅正在执行或已结束，请稍后刷新"}, 409
        if op == "cancel":
            if kind == "TV":
                db.query(RSSTVEPISODES).filter_by(RSSID=str(rid)).delete()
            db.delete(row)
        elif op == "edit":
            if _item(kind, row)["rules"] is None:
                raise InvalidRule("这条订阅包含只读条件，请重新打开核对后复制为个人草稿。")
            row.FILTER_INCLUDE = rules["filter_include"]
            if rules["selection"] is not None:
                row.SELECTION = json.dumps(rules["selection"])
            row.WISH_RULE = edited_rule(row, rules["filter_pix"])
            row.FILTER_PIX = rules["filter_pix"]
            row.FILTER_RESTYPE = serialize_filter_values(rules["filter_restype"])
            row.RSS_SITES = json.dumps(rules["rss_sites"])
            row.SEARCH_SITES = json.dumps(rules["search_sites"])
        elif op == "pause" and row.STATE not in PAUSED:
            row.STATE = "P" if row.STATE == "R" else "Q"
        elif op == "resume" and row.STATE in PAUSED:
            row.STATE = PAUSED[row.STATE]
        else:
            raise InvalidRule("订阅状态不允许此操作")
        record_subscription(db, row, op)
    return {"ok": True}, 200
