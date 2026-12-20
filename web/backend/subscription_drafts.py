"""Private, inert copies of shared subscription conditions. Never create a scheduler row."""
import json

from app.db.models import CONFIGFILTERGROUP, SYSTEMDICT
from app.subscription_filters import normalize_filter_values, subscription_revision
from app.subscription_selection import stored_selection, valid_selection
from web.backend import following

KIND = "row9-subscription-draft"
OMISSIONS = {
    "发布组限制", "音轨限制", "发布优先级", "模糊匹配", "自定义目录", "下载方案",
    "订阅站点中的非标准项", "搜索站点中的非标准项", "非标准片源", "非标准分辨率",
    "自定义搜索词", "包含词", "排除表达式", "失效规则组", "集数范围", "其他附加条件",
}


def _rows(db, owner):
    return db.query(SYSTEMDICT).filter_by(TYPE=KIND, KEY=owner)


def read(db, owner):
    items = []
    for row in _rows(db, owner).order_by(SYSTEMDICT.ID.desc()):
        saved = following._decode(row.VALUE, dict)
        if not saved or saved.get("type") not in ("MOV", "TV"):
            continue
        # Drafts can outlive the editor version that wrote them. Send only known fields.
        item = {k: saved.get(k) for k in ("title", "type", "tmdbid", "year", "season", "image",
                                          "first", "last", "group", "quality", "upgrade")}
        if valid_selection(saved.get("selection")):
            item["selection"] = saved["selection"]
        for key in ("rss", "search"):
            item[key] = following._safe_sites(saved[key]) if isinstance(saved.get(key), list) else []
        item["source"] = [s for s in normalize_filter_values(saved.get("source"))
                          if s in following.FILTERS["restype"]]
        skipped = saved.get("omitted")
        item["omitted"] = list(dict.fromkeys(
            v if isinstance(v, str) and v in OMISSIONS else "附加条件"
            for v in (skipped if isinstance(skipped, list) else [])
        ))
        for key in ("keyword", "include", "exclude"):
            item[key] = saved[key] if following.condition_text(saved.get(key)) else ""
        items.append({**item, "id": row.ID, "revision": subscription_revision(row), "enabled": False, "state": "P"})
    return {
        "items": items, "qualities": list(following.FILTERS["pix"]),
        "selection": following.selection_options(),
        "groups": {str(g.ID): g.GROUP_NAME for g in db.query(CONFIGFILTERGROUP)},
    }


def compatible(db, kind, row):
    from web.backend.subscriptions import display, terms

    item = following._identity(kind, row)
    item.pop("key")
    omitted = []
    extra = following._decode(row.DESC, dict) or {}
    if "{" in (row.DESC or "") and not extra:
        omitted.append("附加条件")

    def field(key):
        value = getattr(row, key.upper())
        legacy = extra.pop(key, None)
        if value not in (None, ""):
            return value
        return legacy

    for key, label in (
        ("filter_team", "发布组限制"), ("filter_audio", "音轨限制"), ("filter_order", "发布优先级"),
        ("fuzzy_match", "模糊匹配"), ("save_path", "自定义目录"), ("download_setting", "下载方案")
    ):
        if field(key) not in (None, "", 0, "0"):
            omitted.append(label)
    for key, label in (("rss", "订阅站点"), ("search", "搜索站点")):
        raw = field(key + "_sites") or []
        names = following._decode(raw, list) if isinstance(raw, str) else raw
        item[key] = following._safe_sites(names) if isinstance(names, list) else []
        if names != item[key]:
            omitted.append(label + "中的非标准项")
    sources = normalize_filter_values(field("filter_restype"))
    item["source"] = [s for s in sources if s in following.FILTERS["restype"]]
    if len(item["source"]) != len(sources):
        omitted.append("非标准片源")
    quality = field("filter_pix")
    if quality and (not isinstance(quality, str) or quality not in following.FILTERS["pix"]):
        omitted.append("非标准分辨率")
        quality = ""
    item["quality"] = quality or ""
    if selection := stored_selection(row.SELECTION):
        item["selection"] = selection
    for name, key, label, limit in (
        ("keyword", "keyword", "自定义搜索词", 120), ("include", "filter_include", "包含词", 40),
        ("exclude", "filter_exclude", "排除表达式", 120),
    ):
        raw = field(key) or ""
        if (not following.condition_text(raw, limit) or not following.condition_text(display(raw), limit)
                or (name == "exclude" and terms(display(raw)) != raw)):
            omitted.append(label)
            raw = ""
        item[name] = display(raw) if name == "exclude" else raw
    group = field("filter_rule")
    if group and not (type(group) is int and (group == -1 or db.get(CONFIGFILTERGROUP, group))):
        group = 0
        omitted.append("失效规则组")
    item["group"] = group or 0
    item["upgrade"] = field("over_edition") in (1, "1")
    if kind == "TV":
        first, last = row.CURRENT_EP, row.TOTAL_EP
        if (first and not last or last and not 1 <= (first or 1) <= last <= 9999):
            omitted.append("集数范围")
        else:
            item.update(first=first, last=last)
    if extra:
        omitted.append("其他附加条件")
    item["omitted"] = omitted
    return item


def change(db, owner, action, data):
    from web.backend.subscriptions import rules

    rid, kind = data.get("id"), data.get("type")
    if kind not in ("MOV", "TV") or type(rid) is not int or not 0 < rid < 2**63:
        raise ValueError()
    revision = data.get("revision")
    if action in ("clone-preview", "clone"):
        source = db.get(following.MODELS[kind], rid)
        if not source or subscription_revision(source) != revision:
            return {"msg": "原订阅已变化，请重新打开核对"}, 409
        item = compatible(db, kind, source)
        if action == "clone-preview":
            return {"item": item}
        identity = f"{kind}:{rid}:{revision}"
        copy = _rows(db, owner).filter_by(NOTE=identity).first()
        if not copy:
            copy = SYSTEMDICT(TYPE=KIND, KEY=owner, NOTE=identity, VALUE=json.dumps(item, ensure_ascii=False))
            db.add(copy)
            db.flush()
        return {"id": copy.ID, "enabled": False}
    row = _rows(db, owner).filter_by(ID=rid).first()
    if not row or subscription_revision(row) != revision:
        return {"msg": "草稿已变更或已删除，请刷新核对"}, 409
    if action == "drop-draft":
        db.delete(row)
        return {"ok": True}
    item = json.loads(row.VALUE)
    if item["type"] != kind or action != "save-draft":
        raise ValueError()
    values = rules(data)
    if "selection" in values:
        item["selection"] = values["selection"]
    item.update(quality=values["filter_pix"] or "", keyword=values["keyword"] or "",
                include=values["filter_include"] or "", exclude=data.get("exclude", "").strip(),
                group=values["filter_rule"] or 0, upgrade=values["over_edition"])
    if kind == "TV":
        item.update(first=values["current_ep"], last=values["total_ep"])
    row.VALUE = json.dumps(item, ensure_ascii=False)
    return {"ok": True, "enabled": False}
