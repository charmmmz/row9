"""Companion subscription editor. Metadata is resolved before the short, atomic SQLite write."""
import json
import re

from sqlalchemy import text
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine
from app.db.models import RSSHISTORY, RSSTVEPISODES, SeriesFollow
from app.helper.db_helper import PAUSED, record_subscription
from app.release_preferences import preference_for
from app.subscribe import Subscribe
from app.subscription_filters import normalize_filter_values, serialize_filter_values, subscription_revision
from app.utils.types import MediaType
from web.backend import following
from web.backend.film_detail import subscription_inventory
from web.backend.user import User
from web.backend.web_utils import WebUtils

Invalid = following.InvalidRule


class Conflict(Exception):
    pass


def _options():
    return {**following.options(), "audio": list(following.FILTERS["audio"])}


def _rules(data, options):
    required = {"quality", "word", "team", "source", "audio", "rss", "search"}
    if not isinstance(data, dict) or set(data) - {"selection"} != required:
        raise Invalid("请核对订阅条件")
    following.check_selection(data)
    if not following.condition_text(data["word"], 40) or not following.condition_text(data["team"], 40):
        raise Invalid("请核对发布组和关键词")
    if not isinstance(data["quality"], str) or data["quality"] and data["quality"] not in options["quality"]:
        raise Invalid("分辨率不可用")
    for field in ("source", "audio", "rss", "search"):
        values = data[field]
        if (not isinstance(values, list) or len(values) > len(options[field])
                or any(not isinstance(v, str) or v not in options[field] for v in values)
                or len(set(values)) != len(values)):
            raise Invalid("站点、片源或音轨不可用，请重新选择")
    return data


def _stored(kind, row, options):
    base = following._item(kind, row)["rules"]
    if not base or row.FUZZY_MATCH or row.WISH_RULE is not None:
        return None
    # Only round-trip literal team names. Preserve custom expressions and imported rules.
    raw = row.FILTER_TEAM or ""
    team = re.sub(r"\\(.)", r"\1", raw)
    if re.escape(team) != raw:
        return None
    try:
        return _rules({**base, "team": team, "audio": normalize_filter_values(row.FILTER_AUDIO)}, options)
    except Invalid:
        return None


def _metadata(kind, mid):
    media = WebUtils.get_mediainfo_from_id(MediaType.TV if kind == "TV" else MediaType.MOVIE, mid)
    if (not media or not media.title or not media.tmdb_info or str(media.tmdb_id) != mid
            or (media.type == MediaType.MOVIE) != (kind == "MOV")):
        raise RuntimeError("metadata unavailable")
    totals = {}
    if kind == "TV":
        for season in media.tmdb_info.get("seasons") or []:
            n, total = season.get("season_number"), season.get("episode_count")
            if type(n) is int and 1 <= n <= 999:
                totals[n] = total if type(total) is int and 1 <= total <= 9999 else 0
        if not totals:
            raise RuntimeError("season list unavailable")
    return media, totals


def _inventory(kind, mid, library_types):
    if library_types is not None:
        try:
            return subscription_inventory(kind, mid, library_types)
        except Exception as exc:
            log.warn(f"【订阅】无法核对馆藏：{type(exc).__name__}")
    return None


def _number(kind, row):
    return following._identity(kind, row)["season"]


def settings(kind, mid, library_types):
    media, totals = _metadata(kind, mid)
    inventory = _inventory(kind, mid, library_types)
    options = _options()
    entries = []
    with Session(_Engine) as db:
        owner = following.account_key()
        preference = preference_for(db, owner)
        if preference and preference.four_k_atmos:
            options["fourKAtmos"] = True
        for row in db.query(following.MODELS[kind]).filter_by(TMDBID=mid):
            number = _number(kind, row)
            if kind == "TV" and not number:
                continue
            rules = _stored(kind, row, options)
            entries.append(dict(number=number, id=row.ID, revision=subscription_revision(row),
                                **({"fourKAtmos": row.ACTIVITY_OWNER == owner} if options.get("fourKAtmos") else {}),
                                start=getattr(row, "CURRENT_EP", None) or 1,
                                limit=getattr(row, "TOTAL_EP", None), upgrade=bool(row.OVER_EDITION),
                                rules=rules, busy=row.STATE not in ("D", "R", *PAUSED)))
        future = db.get(SeriesFollow, mid) if kind == "TV" else None
        revision = subscription_revision(future) if future else ""
    seasons = [dict(number=n, total=count, owned=None if inventory is None else
                    sorted(e for e in inventory.get(n, ()) if e <= count)) for n, count in sorted(totals.items())]
    return dict(options=options, entries=entries, seasons=seasons, future=revision,
                movieOwned=inventory if kind == "MOV" else None)


def _apply(row, rules, upgrade, *, reset_order=True):
    if "selection" in rules:
        row.SELECTION = json.dumps(rules["selection"])
    row.FILTER_PIX = rules["quality"] or None
    row.FILTER_RESTYPE = serialize_filter_values(rules["source"])
    row.FILTER_AUDIO = serialize_filter_values(rules["audio"])
    row.RSS_SITES = json.dumps(rules["rss"], ensure_ascii=False)
    row.SEARCH_SITES = json.dumps(rules["search"], ensure_ascii=False)
    row.FILTER_TEAM = re.escape(rules["team"].strip()) or None
    row.FILTER_INCLUDE = rules["word"].strip() or None
    row.OVER_EDITION = int(upgrade)
    if reset_order:
        row.FILTER_ORDER = None


def _range(row, total, start):
    row.CURRENT_EP = start if start > 1 else None
    row.TOTAL = total
    row.LACK = total - start + 1


def _insert(db, kind, media, owner, rules, number, start, upgrade, total):
    model = following.MODELS[kind]
    query = db.query(model).filter_by(NAME=media.title, YEAR=str(media.year))
    if number:
        query = query.filter_by(SEASON=f"S{number:02d}")
    if query.first():
        raise Conflict("已有同名订阅，请重新核对")
    row = model(ACTIVITY_OWNER=owner, NAME=media.title, YEAR=media.year, TMDBID=str(media.tmdb_id),
                IMAGE=media.get_message_image(), NOTE=Subscribe.gen_rss_note(media),
                DESC=(media.overview or "").replace("{", "｛"), STATE="D", FUZZY_MATCH=0, DOWNLOAD_SETTING=-1)
    if number:
        row.SEASON = f"S{number:02d}"
        _range(row, total, start)
    _apply(row, rules, upgrade)
    db.add(row)
    record_subscription(db, row, "added")


def _current(db, kind, mid, item):
    rid = item.get("id")
    if type(rid) is not int or not 0 < rid < 2**63:
        raise Invalid("请选择具体订阅")
    row = db.get(following.MODELS[kind], rid)
    if (not row or row.TMDBID != mid or _number(kind, row) != item["number"]
            or subscription_revision(row) != item.get("revision") or row.STATE not in ("D", "R", *PAUSED)):
        raise Conflict("订阅已变更或正在执行，请重新打开")
    return row


def _future(db, mid, change, totals, rules, user):
    if not isinstance(change, dict) or type(change.get("enabled")) is not bool:
        raise Invalid("请核对新季订阅")
    current = db.get(SeriesFollow, mid)
    if change.get("revision") != (subscription_revision(current) if current else ""):
        raise Conflict("新季订阅已变更，请重新打开")
    if change["enabled"]:
        if current:
            raise Conflict("已启用新季订阅")
        db.add(SeriesFollow(TMDBID=mid, OWNER=user.account_key, USER_ID=user.id,
                            THROUGH=max((n for n, total in totals.items() if total), default=0),
                            RULES=json.dumps(rules, ensure_ascii=False)))
    elif current:
        db.delete(current)


def change(kind, mid, data, user, library_types):
    op, items = data.get("operation"), data.get("items")
    if (op not in ("add", "edit", "cancel") or not isinstance(items, list)
            or len(items) > 999 or (op != "add" and len(items) != 1)
            or (not items and "future" not in data)
            or ("future" in data and (kind != "TV" or op == "cancel"))):
        raise Invalid("请核对订阅操作")
    numbers = set()
    for item in items:
        n = item.get("number") if isinstance(item, dict) else None
        if type(n) is not int or n in numbers or not (1 <= n <= 999 if kind == "TV" else n == 0):
            raise Invalid("请选择有效的季")
        numbers.add(n)
    if op == "cancel":
        with Session(_Engine) as db, db.begin():
            db.execute(text("BEGIN IMMEDIATE"))
            row = _current(db, kind, mid, items[0])
            if kind == "TV":
                db.query(RSSTVEPISODES).filter_by(RSSID=str(row.ID)).delete()
            record_subscription(db, row, "cancel")
            db.delete(row)
        return {"saved": True}

    options = _options()
    rules = _rules(data.get("rules"), options)
    media, totals = _metadata(kind, mid)
    for item in items:
        start, upgrade = item.get("start"), item.get("upgrade")
        if (type(upgrade) is not bool or type(start) is not int
                or not 1 <= start <= totals.get(item["number"], 1 if kind == "MOV" else 0)):
            raise Invalid("请核对季号和起始集")
    owned = _inventory(kind, mid, library_types) if any(item["upgrade"] for item in items) else None
    with Session(_Engine) as db, db.begin():
        db.execute(text("BEGIN IMMEDIATE"))
        if op == "add" and any(_number(kind, r) in numbers for r in db.query(following.MODELS[kind]).filter_by(TMDBID=mid)):
            raise Conflict("所选内容已有订阅，请重新打开")
        for item in items:
            n, start, upgrade = item["number"], item["start"], item["upgrade"]
            row = _current(db, kind, mid, item) if op == "edit" else None
            if upgrade and not (row and row.OVER_EDITION and (getattr(row, "CURRENT_EP", None) or 1) == start):
                if not owned or n and not any(start <= e <= totals[n] for e in owned.get(n, ())):
                    raise Conflict("无法确认可洗版的馆藏，请重新核对")
            if row is None:
                _insert(db, kind, media, user.account_key, rules, n, start, upgrade, totals.get(n))
                continue
            previous = _stored(kind, row, options)
            if previous is None:
                raise Conflict("该订阅包含其他规则，请在原入口编辑")
            # A change of ordering alone must not reopen an already matched upgrade tier.
            only_order = (bool(row.OVER_EDITION) == upgrade
                          and (getattr(row, "CURRENT_EP", None) or 1) == start
                          and dict(previous, selection=None) == dict(rules, selection=None))
            if n:
                total = row.TOTAL_EP or totals[n]
                if start > total:
                    raise Invalid("起始集超出订阅范围")
                if (row.CURRENT_EP or 1) != start or bool(row.OVER_EDITION) != upgrade or row.TOTAL != total:
                    _range(row, total, start)
                    db.query(RSSTVEPISODES).filter_by(RSSID=str(row.ID)).delete()
            _apply(row, rules, upgrade, reset_order=not only_order)
            if row.STATE not in PAUSED:
                row.STATE = "D"
            record_subscription(db, row, "edit")
        if "future" in data:
            _future(db, mid, data["future"], totals, rules, user)
    return {"saved": True}


def refresh_new_seasons():
    """A completed, cancelled or already subscribed season must never be re-added."""
    with Session(_Engine, expire_on_commit=False) as db:
        plans = db.query(SeriesFollow).all()
    for plan in plans:
        try:
            user = User().get(plan.USER_ID)
            if (not user or user.account_key != plan.OWNER
                    or not {"订阅管理", "资源搜索"}.issubset((user.pris or "").split(","))):
                continue
            media, totals = _metadata("TV", plan.TMDBID)
            new = sorted(n for n, total in totals.items() if total and n > plan.THROUGH)
            if not new:
                continue
            rules = _rules(json.loads(plan.RULES), _options())
            with Session(_Engine) as db, db.begin():
                db.execute(text("BEGIN IMMEDIATE"))
                current = db.get(SeriesFollow, plan.TMDBID)
                if not current or subscription_revision(current) != subscription_revision(plan):
                    continue
                existing = {_number("TV", row) for row in db.query(following.MODELS["TV"]).filter_by(TMDBID=plan.TMDBID)}
                existing.update(_number("TV", row) for row in db.query(RSSHISTORY).filter_by(TYPE="TV", TMDBID=plan.TMDBID))
                for n in new:
                    if n not in existing:
                        _insert(db, "TV", media, plan.OWNER, rules, n, 1, False, totals[n])
                current.THROUGH = max(new)
        except Exception as exc:
            log.warn(f"【订阅】新季检查稍后重试：{type(exc).__name__}")
