"""Advanced shared subscriptions. A preview never fetches a feed or runs a downloader."""

import json
import re
from urllib.parse import urlsplit

from flask import request
from lxml import etree
from sqlalchemy import text
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine
from app.douban_wish import edited_rule, stored_rule
from web.backend import feed_formats
from app.db.models import (
    DOWNLOADSETTING,
    CONFIGFILTERGROUP,
    CONFIGRSSPARSER,
    CONFIGUSERRSS,
    RSSHISTORY,
    RSSTVEPISODES,
)
from app.media.meta import MetaInfo
from app.helper.db_helper import PAUSED, record_subscription
from app.rsschecker import RssChecker
from app.subscribe import Subscribe
from app.subscription_filters import subscription_revision
from app.utils.types import MediaType
from web.backend import following
from web.security import account_key, is_admin, request_user
from web.backend import subscription_drafts


def terms(value):
    if not isinstance(value, str) or len(value) > 120:
        raise ValueError()
    return "|".join(re.escape(w.strip()) for w in value.split("|") if w.strip())


def display(value):
    return re.sub(r"\\(.)", r"\1", value or "")


def string(data, key, length=120):
    value = data.get(key, "")
    if not isinstance(value, str) or len(value) > length or any(ord(c) < 32 for c in value):
        raise ValueError()
    return value.strip()


def _literal(value):
    raw = value or ""
    return (len(raw) <= 120 and following.condition_text(display(raw))
            and terms(display(raw)) == raw)


def _editable(row):
    return following.condition_text(row.KEYWORD or "") and _literal(row.FILTER_EXCLUDE)


def _parser_summary(parser):
    item = feed_formats.describe(parser)
    if not following.condition_text(item["title"]):
        item["title"] = "解析器 " + str(parser.ID)
        item["editable"] = False
    if item["editable"]:
        return item
    # Unsupported mappings may contain literal URLs or parameters instead of a field name.
    return {key: item[key] for key in ("id", "title", "revision", "configured", "editable")}


def read(db, tab):
    if tab == "history":
        name = string(request.args, "q")
        page = max(1, min(100000, int(request.args.get("page", 1))))
        query = db.query(RSSHISTORY)
        if name:
            query = query.filter(RSSHISTORY.NAME.contains(name, autoescape=True))
        rows = query.order_by(RSSHISTORY.ID.desc()).offset(30 * (page - 1)).limit(31).all()
        return {
            "more": len(rows) > 30,
            "items": [
                dict(
                    id=r.ID,
                    title=r.NAME,
                    time=r.FINISH_TIME,
                    year=r.YEAR,
                    seasonLabel=r.SEASON,
                    revision=subscription_revision(r),
                )
                for r in rows[:30]
            ],
        }
    if tab == "feeds":
        formats = [_parser_summary(p) for p in db.query(CONFIGRSSPARSER)]
        parsers = {str(p["id"]): p["title"] for p in formats}
        schemes = {str(s.ID): s.NAME if following.condition_text(s.NAME) else f"下载方案 {s.ID}"
                   for s in db.query(DOWNLOADSETTING)}
        items = []
        for r in db.query(CONFIGUSERRSS).order_by(CONFIGUSERRSS.ID.desc()):
            editable = (
                r.USES in ("R", "D")
                and r.PARSER in parsers
                and following.condition_text(r.NAME)
                and (not r.DOWNLOAD_SETTING or str(r.DOWNLOAD_SETTING) in schemes)
                and all(_literal(v) for v in (r.INCLUDE, r.EXCLUDE))
            )
            items.append(
                dict(
                    id=r.ID,
                    title=r.NAME if following.condition_text(r.NAME) else f"订阅源 {r.ID}",
                    interval=r.INTERVAL if str(r.INTERVAL or "").isdigit() else None,
                    enabled=r.STATE == "Y",
                    revision=subscription_revision(r),
                    editable=editable,
                    parser=r.PARSER if r.PARSER in parsers else "",
                    uses=r.USES if r.USES in ("R", "D") else "",
                    scheme=r.DOWNLOAD_SETTING if str(r.DOWNLOAD_SETTING) in schemes else "",
                    include=display(r.INCLUDE) if editable else "",
                    exclude=display(r.EXCLUDE) if editable else "",
                )
            )
        return {
            "items": items,
            "parsers": parsers,
            "formats": formats,
            "schemes": schemes,
        }
    if tab != "rules":
        raise ValueError()
    items = []
    for kind, model in following.MODELS.items():
        for r in db.query(model).order_by(model.ID.desc()):
            base = following._item(kind, r)
            # The simple editor only round-trips literal terms separated by |.
            if not base["rules"] or not _editable(r):
                base["rules"] = None
                items.append(dict(**base, id=r.ID))
                continue
            items.append(
                dict(
                    **base,
                    id=r.ID,
                    keyword=r.KEYWORD or "",
                    upgrade=r.OVER_EDITION == 1 or (stored_rule(r.WISH_RULE) or {}).get("library") == "upgrade",
                    quality=r.FILTER_PIX or "",
                    **({"selection": base["rules"]["selection"]} if "selection" in base["rules"] else {}),
                    include=r.FILTER_INCLUDE or "",
                    exclude=display(r.FILTER_EXCLUDE),
                    group=r.FILTER_RULE or 0,
                    first=getattr(r, "CURRENT_EP", None),
                    last=getattr(r, "TOTAL_EP", None),
                )
            )
    return {
        "items": items,
        "qualities": list(following.FILTERS["pix"]),
        "selection": following.selection_options(),
        "groups": {str(g.ID): g.GROUP_NAME for g in db.query(CONFIGFILTERGROUP)},
    }


def mapping(mode):
    if mode not in ("link", "enclosure"):
        raise ValueError()
    field = "./link/text()" if mode == "link" else "./enclosure/@url"
    return {
        "list": "//channel/item",
        "item": {
            "title": {"path": "./title/text()"},
            "link": {"path": "./link/text()"},
            "enclosure": {"path": field},
        },
    }


def preview(data):
    raw = data.get("sample")
    if not isinstance(raw, str) or len(raw) > 64000 or re.search(r"<!DOCTYPE|<!ENTITY|\x00", raw, re.I):
        return {"msg": "请粘贴不含 DTD 和实体声明的 RSS 样本，最多 64000 字符"}, 400
    fmt = feed_formats.build(data)
    if data.get("mode") == "json":
        return feed_formats.sample(raw, fmt)
    try:
        root = etree.fromstring(
            raw.encode(),
            parser=etree.XMLParser(resolve_entities=False, load_dtd=False, no_network=True, encoding="utf-8"),
        )
    except etree.XMLSyntaxError:
        return {"msg": "无法读取 XML，请核对样本"}, 400
    results = []
    for item in root.xpath(fmt["list"])[:20]:
        row = {k: next(iter(item.xpath(attr["path"])), "") for k, attr in fmt["item"].items()}
        results.append({"title": str(row["title"])[:240], "linked": bool(row["enclosure"])})
    return {"items": results}


def update_feed(db, data, row, action):
    if action == "toggle":
        row.STATE = "N" if row.STATE == "Y" else "Y"
        return
    parser = string(data, "parser", 20)
    name = string(data, "title")
    url = string(data, "url", 4096)
    interval = data.get("interval")
    if not name or not following.condition_text(name) or type(interval) is not int or not 5 <= interval <= 10080:
        raise ValueError()
    if url or not row:
        address = urlsplit(url)
        if (
            address.scheme not in ("http", "https")
            or not address.hostname
            or address.username is not None
            or address.fragment
            or "\\" in url
            or re.search(r"\s", url)
        ):
            raise ValueError()
    if row and (row.USES not in ("R", "D") or not following.condition_text(row.NAME)
                or not str(row.PARSER or "").isdigit()
                or not db.get(CONFIGRSSPARSER, int(row.PARSER))
                or row.DOWNLOAD_SETTING and not db.get(DOWNLOADSETTING, row.DOWNLOAD_SETTING)
                or not all(_literal(v) for v in (row.INCLUDE, row.EXCLUDE))):
        raise ValueError()
    if not all(following.condition_text(data.get(k, "")) for k in ("include", "exclude")):
        raise ValueError()
    selected = db.get(CONFIGRSSPARSER, int(parser)) if parser.isdigit() else None
    if not selected:
        raise ValueError()
    if selected.PARAMS and "{" in selected.PARAMS and (url or not row or row.PARSER != parser):
        raise ValueError()
    uses = data.get("uses", row.USES if row else "R")
    scheme = str(data.get("scheme", row.DOWNLOAD_SETTING if row else "") or "")
    if uses not in ("R", "D") or scheme and not (scheme.isdigit() and db.get(DOWNLOADSETTING, int(scheme))):
        raise ValueError()
    if row and row.STATE == "Y" and (uses != row.USES or row.PARSER != parser or url):
        raise ValueError()
    if not row:
        row = CONFIGUSERRSS(STATE="N", USES="R", PROCESS_COUNT="0")
        db.add(row)
    if url:
        row.ADDRESS = url
    row.USES, row.DOWNLOAD_SETTING = uses, scheme
    row.NAME, row.PARSER, row.INTERVAL = name, str(selected.ID), str(interval)
    row.INCLUDE, row.EXCLUDE = terms(data.get("include", "")), terms(data.get("exclude", ""))


def rules(data):
    following.check_selection(data)
    kind = data.get("type")
    keyword, word, quality = string(data, "keyword"), string(data, "include", 40), string(data, "quality")
    upgrade, group = data.get("upgrade"), data.get("group")
    if (
        kind not in ("MOV", "TV")
        or not all(following.condition_text(v) for v in (keyword, word, data.get("exclude", "")))
        or type(upgrade) is not bool
        or type(group) is not int
        or quality
        and quality not in following.FILTERS["pix"]
    ):
        raise ValueError()
    if group and group != -1:
        with Session(_Engine) as db:
            if not db.get(CONFIGFILTERGROUP, group):
                raise ValueError()
    values = dict(
        filter_include=word or None,
        filter_exclude=terms(string(data, "exclude")) or None,
        filter_pix=quality or None,
        over_edition=upgrade,
        filter_rule=group or None,
        keyword=keyword or None,
    )
    if "selection" in data:
        values["selection"] = data["selection"]
    if kind == "TV":
        start, end = data.get("first") or None, data.get("last") or None
        if any(v is not None and (type(v) is not int or not 1 <= v <= 9999) for v in (start, end)):
            raise ValueError()
        if start and (not end or start > end):
            raise ValueError()
        values.update(total_ep=end, current_ep=start)
    return values


def change(data, action, permissions):
    if action in ("clone-preview", "clone", "drop-draft", "save-draft"):
        if not account_key():
            return {"msg": "请重新登录"}, 401
        with Session(_Engine) as db, db.begin():
            db.execute(text("BEGIN IMMEDIATE" if action != "clone-preview" else "BEGIN"))
            return subscription_drafts.change(db, account_key(), action, data)
    if action not in (
        "edit",
        "add",
        "feed",
        "toggle",
        "parser",
        "remove-parser",
        "preview",
        "delete",
        "test",
    ):
        raise ValueError()
    if action in ("feed", "toggle", "parser", "remove-parser", "preview", "delete") and not is_admin():
        return {"msg": "仅管理员可修改订阅源或清理历史"}, 403
    if action == "preview":
        return preview(data)
    if action == "test":
        title = string(data, "sample", 500)
        inc = string(data, "include")
        pattern = terms(inc) if data.get("custom") else re.escape(inc)
        exclude = terms(string(data, "exclude"))
        quality = string(data, "quality")
        if not title or quality and quality not in following.FILTERS["pix"]:
            raise ValueError()
        if exclude and re.search(exclude, title, re.I):
            return {"result": "命中排除词"}
        if not re.search(pattern, title, re.I):
            return {"result": "缺少包含词"}
        if quality and not re.search(
            following.FILTERS["pix"][quality], MetaInfo(title=title).resource_pix or "", re.I
        ):
            return {"result": "分辨率不符"}
        return {"result": "符合关键词与分辨率条件"}
    values = rules(data) if action in ("edit", "add") else {}
    if action == "add":
        if "资源搜索" not in permissions(request_user()):
            return {"msg": "没有资源搜索权限"}, 403
        mid, title = string(data, "tmdbid", 16), string(data, "title", 250)
        tv, season = data["type"] == "TV", data.get("season")
        if (
            not re.fullmatch(r"[1-9][0-9]{0,15}", mid)
            or not title
            or tv
            and (type(season) is not int or not 1 <= season <= 999)
        ):
            raise ValueError()
        code, msg, _ = Subscribe().add_rss_subscribe(
            mtype=MediaType.TV if tv else MediaType.MOVIE,
            name=title,
            mediaid=mid,
            season=season if tv else None,
            year=None,
            **values,
        )
        if code:
            return {"msg": msg}, 409 if code == 9 else 400
        return {"ok": True}, 201

    with Session(_Engine) as db, db.begin():
        db.execute(text("BEGIN IMMEDIATE"))
        row, rid = None, data.get("id")
        if action in ("delete", "edit", "toggle") or (action == "feed" and rid is not None):
            if type(rid) is not int or not 0 < rid < 2**63:
                raise ValueError()
            model = (
                following.MODELS[data["type"]]
                if action == "edit"
                else RSSHISTORY
                if action == "delete"
                else CONFIGUSERRSS
            )
            row = db.get(model, rid)
            if not row or subscription_revision(row) != data.get("revision"):
                return {"msg": "记录已变更，请重新打开后核对"}, 409
        if action == "delete":
            db.delete(row)
        elif action == "edit":
            if row.STATE not in ("D", "R", *PAUSED):
                return {"msg": "订阅正在执行或已结束，请刷新后重试"}, 409
            if not following._item(data["type"], row)["rules"] or not _editable(row):
                return {"msg": "订阅条件只读，请重新打开核对后复制为个人草稿。"}, 409
            if data["type"] == "TV" and (row.CURRENT_EP, row.TOTAL_EP) != (
                values["current_ep"],
                values["total_ep"],
            ):
                # Both the scheduled search and the RSS worker consult TOTAL and the cached
                # missing episodes. A change to the range invalidates that cache.
                row.TOTAL = values["total_ep"] or row.TOTAL
                if row.TOTAL:
                    row.LACK = max(0, row.TOTAL - (values["current_ep"] or 1) + 1)
                db.query(RSSTVEPISODES).filter_by(RSSID=str(row.ID)).delete()
            if row.WISH_RULE is not None:
                row.WISH_RULE = edited_rule(row, values["filter_pix"], values["over_edition"])
                if row.WISH_RULE is not None:
                    values["over_edition"] = False
            for key, value in values.items():
                setattr(row, key.upper(), json.dumps(value) if key == "selection" else value)
            record_subscription(db, row, "edit")
        elif action in ("parser", "remove-parser"):
            failure = feed_formats.write(db, data, action == "remove-parser")
            if failure:
                db.rollback()
                return failure
        else:
            update_feed(db, data, row, action)
    if action in ("parser", "remove-parser", "feed", "toggle"):
        try:
            RssChecker().init_config()
        except Exception as err:
            log.warn(f"【追更】重载订阅源失败 {type(err).__name__}")
            return {"msg": "已保存，但定时任务未能重载，请核对服务状态"}, 503
    return {"ok": True}


def register(ui, access, permissions):
    @ui.route("/api/web/subscriptions/<action>", methods=["GET", "POST"])
    @access("订阅管理")
    def advanced_subscriptions(action):
        try:
            if request.method == "POST":
                return change(request.json, action, permissions)
            if action == "feeds" and not is_admin():
                return {"msg": "需要管理员权限"}, 403
            with Session(_Engine) as db:
                if action == "drafts":
                    if not account_key():
                        return {"msg": "请重新登录"}, 401
                    return subscription_drafts.read(db, account_key())
                return read(db, action)
        except (ValueError, TypeError, OverflowError):
            return {"msg": "请核对名称、来源、规则和集数范围"}, 400
        except Exception as err:
            log.warn(f"【追更】高级订阅操作未确认 {type(err).__name__}")
            return {"msg": "订阅服务暂时不可用，请刷新核对"}, 503
