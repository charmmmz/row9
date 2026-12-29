"""Discovery projections for the Web UI. Never pass provider parameters through from the client."""
import json
import re
from dataclasses import dataclass
from itertools import zip_longest
from urllib.parse import unquote

from flask import g, request
from sqlalchemy.orm import Session

import log
from app.db.media_db import MediaDb
from app.db.models import DiscoveryOption
from app.film_favorites import BindingChanged, FavoriteShelf, favorite_lock
from app.media import Media
from app.media.for_you import FOR_YOU_DEFAULT_LIMIT, FOR_YOU_MAX_LIMIT
from app.media.library_recommendation import media_timestamp
from app.media.recommendation import regional_chart_params
from app.media.upnext import UP_NEXT_DAY_OPTIONS, UP_NEXT_REGIONS
from app.mediaserver import MediaServer
from app.viewing_profiles import ViewingProfiles
from web.action import WebAction
from web.backend import subtitle_preferences
from web.backend.account_options import localized, put_option as _put
from web.backend.film_detail import _art
from web.security import account_key, is_admin, request_user

SHELVES = ["continue", "festival", "recent", "trending", "because_watched", "high_rated", "saved"]
DEFAULT = {"order": SHELVES, "hidden": [], "density": "standard"}
PROVIDERS = {"tmdb": "TMDB", "douban": "豆瓣", "trakt": "Trakt", "bangumi": "Bangumi"}


@dataclass(frozen=True)
class Chart:
    provider: str
    title: str
    kinds: tuple[str, ...]
    subtype: str = ""
    regional: bool = False

    @property
    def label(self):
        return f"{PROVIDERS[self.provider]} · {self.title}"


# Stable source IDs are shared by bookmarks, the browser catalog and the request allowlist.
BOTH = ("MOV", "TV")
TRENDING = ("all", *BOTH)
MIXABLE = (*BOTH, "all")
SOURCES = {
    "week": Chart("tmdb", "本周趋势", TRENDING),
    "day": Chart("tmdb", "今日趋势", TRENDING),
    "tmdb": Chart("tmdb", "热门", MIXABLE),
    "top-rated": Chart("tmdb", "高分榜", BOTH, "top"),
    "streaming": Chart("tmdb", "流媒体热门", BOTH, regional=True),
    "theaters": Chart("tmdb", "院线热门", ("MOV",), regional=True),
    "now-playing": Chart("tmdb", "正在热映", ("MOV",), "nm"),
    "on-air": Chart("tmdb", "正在播出", ("TV",), "nt"),
    "soon": Chart("tmdb", "即将上映", ("MOV",), "upcoming"),
    "top250": Chart("douban", "电影 Top 250", ("MOV",), "dbtop"),
    "douban": Chart("douban", "热门", MIXABLE),
    "chinese-weekly": Chart("douban", "华语剧集口碑周榜", ("TV",), "dbct"),
    "global-weekly": Chart("douban", "全球剧集口碑周榜", ("TV",), "dbgt"),
    "anime": Chart("douban", "热门动画", ("TV",), "dbdh"),
    "variety": Chart("douban", "热门综艺", ("TV",), "dbzy"),
    "showing": Chart("douban", "正在热映", ("MOV",), "dbom"),
    "douban-soon": Chart("douban", "即将上映", ("MOV",), "dbnm"),
    "trakt-trending": Chart("trakt", "实时热看", BOTH, "trending"),
    "trakt-popular": Chart("trakt", "人气榜", BOTH, "popular"),
    "trakt-watched": Chart("trakt", "本周观看榜", BOTH, "watched"),
    "trakt": Chart("trakt", "个人推荐", MIXABLE),
    "bangumi": Chart("bangumi", "放送表", ("TV",)),
    "upcoming": Chart("tmdb", "上映日历", ("MOV",)),
}


def chart_options(admin):
    return [
        {"id": key, "provider": PROVIDERS[chart.provider], "title": chart.title,
         "kinds": chart.kinds, "regional": chart.regional, "interleave": chart.kinds == MIXABLE}
        for key, chart in SOURCES.items()
        if key != "upcoming" and (admin or chart.provider != "trakt")
    ]


def _layout(data):
    if set(data) != set(DEFAULT):
        return None
    order, hidden = data["order"], data["hidden"]
    if not isinstance(order, list) or not isinstance(hidden, list):
        return None
    if (len(order) != len(SHELVES) or not all(s in order for s in SHELVES)
            or not all(s in SHELVES for s in hidden) or len(hidden) != len(set(hidden))
            or data["density"] not in ("spacious", "standard", "compact")):
        return None
    return data


def _number(key, default):
    text = request.args.get(key, str(default))
    return int(text) if re.fullmatch(r"[0-9]{1,3}", text) else -1


def _library_allowed():
    return "我的媒体库" in (request_user().pris or "").split(",")


def _queue_card(profiles, owner, item_id):
    """Resolve an actual synced title. This never sends a playback event or stores a position."""
    if profiles.kind != "jellyfin" or not profiles.resolve(owner).media_user:
        return None
    rows = MediaDb().film_rows("Jellyfin", ["Movie", "movie", "Series", "series", "show"], item_id=item_id)
    if not rows:
        return None
    row = rows[0]
    return _saved_card({
        "type": "MOV" if row.ITEM_TYPE in ("Movie", "movie") else "TV",
        "title": row.TITLE or row.ORGIN_TITLE, "year": row.YEAR,
        "tmdbid": row.TMDBID if re.fullmatch(r"[1-9][0-9]{0,15}", str(row.TMDBID or "")) else "",
    }, "local:" + item_id)


def _account_layout(db, owner):
    prefs = db.get(DiscoveryOption, (owner, "account", "layout"))
    return json.loads(prefs.VALUE) if prefs else DEFAULT


def saved_movie_keys(owner):
    """Unmatched favorites live locally. Calendar reads must never fetch a media server shelf."""
    if not owner:
        return set()
    profiles = ViewingProfiles()
    revision = profiles.revision(owner)
    with Session(profiles.engine) as db:
        marks = db.query(DiscoveryOption.ITEM).filter_by(ACCOUNT=owner, SCOPE=revision).filter(
            DiscoveryOption.ITEM.like("save:MOV:%"))
        return {item.removeprefix("save:") for item, in marks}


def _preferences(db, owner, revision):
    layout = _account_layout(db, owner)
    marks = db.query(DiscoveryOption).filter_by(ACCOUNT=owner, SCOPE=revision).order_by(DiscoveryOption.UPDATED.desc())
    saved, removed, queue = [], {}, []
    for mark in marks:
        if mark.ITEM.startswith("resume:"):
            removed[mark.ITEM[7:]] = json.loads(mark.VALUE)
        elif mark.ITEM.startswith("save:"):
            saved.append(json.loads(mark.VALUE))
        elif mark.ITEM.startswith("queue:") and _library_allowed():
            queue.append({**json.loads(mark.VALUE), "local": True, "media_server": "jellyfin"})
    return {"layout": layout, "saved": saved, "removed": removed, "revision": revision, "queue": queue}


def _image(url):
    # Only external poster CDNs are allowed. Private server links are re-derived by the film panel.
    url = str(url or "")
    if url.startswith(("/tmdb/image?url=", "/douban/image?url=")):
        url = unquote(url.split("=", 1)[1])
    if re.fullmatch(r"https?://(?:image\.tmdb\.org|[\w.-]+\.doubanio\.com)/[\w./-]{1,512}", url):
        return url
    return ""


def _saved_card(raw, key):
    if not isinstance(raw, dict):
        return None
    title, mid, kind = raw.get("title"), str(raw.get("tmdbid") or ""), raw.get("type", "MOV")
    if not isinstance(title, str) or not title.strip() or len(title) > 350 or kind not in ("MOV", "TV"):
        return None
    if mid and not re.fullmatch(r"(?:BG:|DB:)?[1-9][0-9]{0,15}", mid):
        return None
    saved = {"key": key, "title": title, "type": kind, "tmdbid": mid, "image": _image(raw.get("image")),
             "year": str(raw.get("year") or "")[:4]}
    item_id = key[6:] if key.startswith("local:") else str(raw.get("item_id") or "")
    if re.fullmatch(r"[a-zA-Z0-9-]{1,100}", item_id):
        saved["item_id"] = item_id
        saved["image"] = "/mediaserver/image?item_id=%s&image_type=Primary" % item_id
    return saved


def _update(db, owner, revision, data, profiles, favorites):
    if data.get("revision") != revision:
        return {"msg": "观看账号已变更，请刷新后重试"}, 409
    action = data.get("action")
    if action == "layout":
        layout = data.get("layout")
        if not isinstance(layout, dict) or not _layout(layout):
            return {"msg": "栏目或显示密度无效"}, 400
        _put(db, owner, "account", "layout", layout)
        return
    rows = db.query(DiscoveryOption).filter_by(ACCOUNT=owner, SCOPE=revision)
    if action == "restore":
        rows.filter(DiscoveryOption.ITEM.like("resume:%")).delete(synchronize_session=False)
        return
    key = data.get("key")
    if not isinstance(key, str) or not re.fullmatch(r"(?:local:[\w-]{1,100}|tmdb:\d{1,16}|(?:MOV|TV):(?:BG:|DB:)?\d{1,16})", key):
        return {"msg": "无效的作品"}, 400
    if action in ("queue", "dequeue"):
        if not _library_allowed():
            return {"msg": "需要片库权限"}, 403
        if not re.fullmatch(r"local:[a-zA-Z0-9-]{1,100}", key) or set(data) != {"key", "action", "revision"}:
            return {"msg": "请选择馆藏条目"}, 400
        if action == "dequeue":
            rows.filter_by(ITEM="queue:" + key).delete()
            return
        card = _queue_card(profiles, owner, key[6:])
        if not card:
            return {"msg": "请核对 Jellyfin 观看账号和馆藏条目"}, 422
        _put(db, owner, revision, "queue:" + key, card)
    elif action == "remove" and key.startswith("local:"):
        progress = data.get("progress")
        if type(progress) not in (float, int) or not 0 <= progress <= 100:
            return {"msg": "续播进度无效"}, 400
        _put(db, owner, revision, "resume:" + key, progress)
    elif action == "save":
        card = _saved_card(data.get("card"), key)
        if not card:
            return {"msg": "缺少作品资料"}, 400
        if key.startswith("local:") and not re.fullmatch(r"local:[a-zA-Z0-9-]{1,100}", key):
            return {"msg": "无效的馆藏编号"}, 400
        # Bangumi uses a provider-specific key and intentionally has no TMDB id.
        bangumi = not card["tmdbid"] and re.fullmatch(rf"{card['type']}:BG:[1-9][0-9]{{0,15}}", key)
        if not key.startswith("local:") and not bangumi and key != f"{card['type']}:{card['tmdbid']}":
            return {"msg": "收藏编号与作品不符"}, 400
        if favorites.change(key, True):
            rows.filter_by(ITEM="save:" + key).delete()
        else:
            if favorites.user and re.fullmatch(r"(MOV|TV):[1-9][0-9]{0,15}", key):
                card["pending"] = True
            _put(db, owner, revision, "save:" + key, card)
    elif action == "unsave":
        favorites.change(key, False)
        rows.filter_by(ITEM="save:" + key).delete()
    else:
        return {"msg": "无效的操作"}, 400


def _card(row, source, fallback, *, native=False):
    if not row.get("title"):
        return None
    provider = SOURCES[source].provider
    label = PROVIDERS[provider]
    kind = row.get("type") if row.get("type") in ("MOV", "TV") else fallback
    mid = str(row.get("tmdbid") or row.get("id") or "")
    if not re.fullmatch(r"(?:DB:|BG:)?[1-9]\d{0,15}", mid):
        return None
    if provider == "douban" and not row.get("tmdbid") and mid.isdigit():
        mid = "DB:" + mid
    if provider == "bangumi" and mid.isdigit():
        mid = "BG:" + mid
    card = {key: row.get(key) or "" for key in ("title", "original_title", "year", "overview",
                                                "event_date", "event_type_name", "reason", "weekday")}
    card.update(key=f"{kind}:{mid}", type=kind, tmdbid="" if mid.startswith("BG:") else mid,
                image=_image(row.get("image")), backdrop=_image(row.get("backdrop")), source=label,
                local=bool(row.get("in_library") or str(row.get("fav")) == "2"))
    if row.get("event_id"):
        card["event_id"] = row["event_id"]
    if row.get("vote"):
        card["rating"] = {"label": label, "display": str(row["vote"])}
        if native and provider == "trakt":
            trakt_id = str(row.get("orgid") or "")
            if re.fullmatch(r"[1-9][0-9]{0,15}", trakt_id):
                card["rating"]["trakt_id"] = trakt_id
    return card


def _browse(source, kind, page, region, days, weekday):
    chart = SOURCES[source]
    if source == "upcoming":
        return WebAction.get_up_next({"region": region, "days": days, "limit": 60})
    if source in ("week", "day"):
        return WebAction().get_recommend({"type": "TRENDING", "window": source, "subtype": kind, "page": page})
    if source == "bangumi":
        return WebAction().get_recommend({"type": "TV", "subtype": "bangumi", "page": page,
                                          "week": weekday or None})
    if kind == "all":
        pages = [_browse(source, media_type, page, region, days, weekday) for media_type in BOTH]
        for response in pages:
            if response.get("code") != 0:
                return response
        mixed = zip_longest(*(p.get("Items") or [] for p in pages))
        return {"code": 0, "Items": [item for pair in mixed for item in pair if item],
                "more": any(len(p.get("Items") or []) >= 20 for p in pages)}
    if chart.regional:
        return WebAction().get_recommend({"type": "DISCOVER", "subtype": kind, "page": page,
                                          "params": regional_chart_params(source, region)})
    if chart.provider == "trakt":
        options = {"type": "TRAKT", "subtype": "movie" if kind == "MOV" else "show", "page": page}
        if chart.subtype:
            options["chart"] = chart.subtype
        return WebAction().get_recommend(options)
    subtype = chart.subtype or ("db" if source == "douban" else "") + ("hm" if kind == "MOV" else "ht")
    return WebAction().get_recommend({"type": kind, "subtype": subtype, "page": page})


def _person_profile(pid):
    person = Media().person
    if not person:
        raise ValueError("TMDB unavailable")
    profile = person.details(person_id=pid, append_to_response="")
    if not profile or str(profile.get("id")) != pid:
        raise ValueError("TMDB person mismatch")

    text = profile.get("biography")
    bio = text.strip() if isinstance(text, str) else ""
    return {"id": pid, "biography": bio, "image": _art(profile.get("profile_path"), "w185")}


def _works(pid, kind, page):
    # combined_credits includes directors as well as cast. Keep movie and series identities apart.
    person = Media().person
    if not person:
        raise ValueError("TMDB unavailable")
    data = person.combined_credits(person_id=pid)
    seen, items = set(), []
    for role in ("cast", "crew"):
        for entry in data.get(role) or []:
            media = entry.get("media_type")
            if media not in ("movie", "tv") or media != ("movie" if kind == "MOV" else "tv"):
                continue
            mid = str(entry.get("id") or "")
            name = (entry.get("title") or entry.get("name")
                    or entry.get("original_title") or entry.get("original_name"))
            if not re.fullmatch(r"[1-9]\d{0,15}", mid) or not name or mid in seen:
                continue
            seen.add(mid)
            items.append({
                "key": f"{kind}:{mid}", "tmdbid": mid, "title": name, "type": kind,
                "year": (entry.get("release_date") or entry.get("first_air_date") or "")[:4],
                "image": _art(entry.get("poster_path")), "backdrop": _art(entry.get("backdrop_path"), "w780"),
                "role": entry.get("character") or entry.get("job") or "",
            })
    items.sort(key=lambda f: f["year"], reverse=True)
    return {"items": items[(page-1)*20:page*20], "more": len(items) > page*20}


def _episodes(viewer):
    if not viewer.media_user or viewer.server_type not in ("emby", "jellyfin"):
        return []
    media = MediaServer()
    server = media.get_type().value
    if server.lower() != viewer.server_type:
        return []
    rows = media.server.resume_episodes(viewer.media_user)
    items, seen = [], set()
    for row in rows:
        episode = str(row.get("Id") or "")
        series = str(row.get("SeriesId") or "")
        user = row.get("UserData") or {}
        position, duration = user.get("PlaybackPositionTicks"), row.get("RunTimeTicks")
        season, index = row.get("ParentIndexNumber"), row.get("IndexNumber")
        if (not all(re.fullmatch(r"[a-zA-Z0-9-]{1,100}", value) for value in (episode, series))
                or row.get("Type") != "Episode" or series in seen or user.get("Played")
                or type(position) is not int or type(duration) is not int or not 0 < position < duration
                or type(season) is not int or type(index) is not int or not 0 < season <= 999
                or not 0 < index <= 9999 or not row.get("SeriesName")):
            continue
        # Episode provider ids do not identify the series. Use only a synced exact SeriesId match.
        matches = MediaDb().film_rows(server, ["Series", "series", "show"], item_id=series)
        mid = str(matches[0].TMDBID or "") if matches else ""
        items.append({
            "key": "local:" + episode, "item_id": series, "type": "TV", "local": True,
            "title": row["SeriesName"], "episode": f"S{season:02}E{index:02}", "season": season, "spec_episode": index,
            "tmdbid": mid if re.fullmatch(r"[1-9][0-9]{0,15}", mid) else "",
            "image": "/mediaserver/image?item_id=%s&image_type=Primary" % series,
            "media_server": viewer.server_type, "media_server_url": media.get_web_item_url(episode),
            "last_played_date": user.get("LastPlayedDate") or "",
            "progress_percent": max(0.1, min(round(100 * position / duration, 1), 99.9)),
            "runtime_minutes": round(duration / 600_000_000),
        })
        seen.add(series)
    return items


def add_episode_resume(sections, viewer, limit):
    """Mix the bound viewer's resumable episodes into a copy of the movie shelf."""
    try:
        episodes = _episodes(viewer)
    except Exception as exc:
        log.warn(f"【发现】读取剧集续播失败：{type(exc).__name__}")
        return sections
    if not episodes:
        return sections
    try:
        limit = max(4, min(int(limit or FOR_YOU_DEFAULT_LIMIT), FOR_YOU_MAX_LIMIT))
    except (TypeError, ValueError):
        limit = FOR_YOU_DEFAULT_LIMIT
    movies = next((s.get("items") for s in sections if s["id"] == "continue"), None) or []
    items = sorted([*movies, *episodes], key=lambda row: media_timestamp(row.get("last_played_date")) or 0,
                   reverse=True)
    shelf = {"id": "continue", "title": "继续观看", "subtitle": "", "items": items[:limit]}
    return [shelf, *(s for s in sections if s["id"] != "continue")]


def register(ui, access):
    subtitle_preferences.register(ui, access, _put)

    @ui.get("/api/web/discover/episodes")
    @access("探索")
    def discovery_episodes():
        owner = account_key()
        profiles = ViewingProfiles()
        if not owner or request.args.get("revision") != profiles.revision(owner):
            return {"msg": "观看账号已变更，请刷新后重试"}, 409
        try:
            return {"items": _episodes(profiles.resolve(owner))}
        except Exception as exc:
            log.warn(f"【发现】读取剧集续播失败：{type(exc).__name__}")
            return {"msg": "暂时无法读取剧集续播记录"}, 503

    @access("探索", mobile="discover/layout", mobile_methods=("GET", "POST"))
    def discovery_layout():
        # Layout is account-wide. Do not load Jellyfin favorites or overwrite the Web density.
        owner = account_key()
        profiles = ViewingProfiles()
        with favorite_lock(owner), Session(profiles.engine) as db, db.begin():
            revision = profiles.revision(owner)
            layout = _account_layout(db, owner)
            if request.method == "POST":
                data = request.json
                if data.get("revision") != revision:
                    return {"msg": "观看账号已变更，请刷新后重试"}, 409
                layout = dict(layout, order=data.get("order"), hidden=data.get("hidden"))
                if set(data) != {"order", "hidden", "revision"} or not _layout(layout):
                    return {"msg": "首页栏目设置无效"}, 400
                _put(db, owner, "account", "layout", layout)
            return {"order": layout["order"], "hidden": layout["hidden"], "revision": revision}

    @ui.route("/api/web/discover/preferences", methods=["GET", "POST"])
    @access("探索", mobile="favorites", mobile_methods=("GET", "POST"))
    def discovery_preferences():
        owner = account_key()
        if not owner:
            return {"msg": "请先登录个人账号"}, 401
        profiles = ViewingProfiles()
        revision = profiles.revision(owner)
        mobile = request.endpoint == "ui.companion_discovery_preferences"
        write = request.method == "POST"
        favorite = write and request.json.get("action") in ("save", "unsave")
        if mobile and write and not favorite:
            return {"msg": "无效的收藏操作"}, 400
        changed = {"msg": "观看账号已变更，请刷新后重试"}, 409
        if write and request.json.get("revision") != revision:
            return changed
        with favorite_lock(owner):
            warning = ""
            try:
                shelf = FavoriteShelf(profiles, owner, revision, _library_allowed())
            except BindingChanged:
                return changed
            except Exception as exc:
                log.warn(f"【收藏】无法读取 Jellyfin 收藏：{type(exc).__name__}")
                warning = "暂时无法读取 Jellyfin 收藏，请稍后重试"
                if favorite:
                    return {"msg": warning}, 503
                shelf = FavoriteShelf(profiles, owner, revision, False)
            try:
                with Session(profiles.engine) as db, db.begin():
                    if write:
                        error = _update(db, owner, revision, request.json, profiles, shelf)
                        if error:
                            return error
                    result = _preferences(db, owner, revision)
                    result["saved"] = shelf.merge(db, result["saved"])
                shelf.check()
            except BindingChanged:
                return changed
            except Exception as exc:
                if not favorite:
                    raise
                log.warn(f"【收藏】无法保存收藏：{type(exc).__name__}")
                return {"msg": "收藏未确认，请刷新后重试"}, 503
            if warning:
                result["favorites_error"] = warning
            if mobile:
                return {k: result[k] for k in ("revision", "saved", "favorites_error") if k in result}
            return result

    @ui.post("/api/web/discover/resume")
    @access("探索")
    def discovery_resume():
        owner = account_key()
        if not owner or request.json.get("revision") != ViewingProfiles().revision(owner):
            return {"msg": "观看账号已变更，请重新打开影片"}, 409
        item_id = request.json.get("item_id")
        if not isinstance(item_id, str) or not re.fullmatch(r"[\w-]{1,100}", item_id):
            return {"msg": "无效的电影条目"}, 400
        result = WebAction.add_library_featured_to_continue({"item_id": item_id})
        if result.get("code") != 0:
            return {"msg": result.get("msg") or "Emby 暂时无法加入续播"}, 422
        return {"added": bool(result.get("added")), "already": bool(result.get("already"))}

    @ui.get("/api/web/discover/browse")
    @access("探索", mobile="discover/browse")
    @localized
    def discovery_browse():
        source = request.args.get("source", "week")
        if source not in SOURCES:
            return {"msg": "不支持的来源"}, 400
        chart = SOURCES[source]
        if chart.provider == "trakt" and not is_admin():
            return {"msg": "只有管理员可查看 Trakt 榜单"}, 403
        kind = request.args.get("kind", chart.kinds[0])
        # Previous Web versions always sent MOV for the Bangumi calendar.
        if source == "bangumi" and kind == "MOV":
            kind = "TV"
        page = _number("page", 1)
        region = request.args.get("region", g.tmdb_region)
        # Native discovery also accepts the device's two-letter region, as in mobile/home.
        native = request.endpoint == "ui.companion_discovery_browse"
        native_region = chart.regional and native and re.fullmatch(r"[A-Z]{2}", region)
        days = _number("days", 45)
        weekday = _number("weekday", 0)
        if (kind not in chart.kinds or not 1 <= page <= 500
                or (region not in UP_NEXT_REGIONS and not native_region) or days not in UP_NEXT_DAY_OPTIONS
                or weekday not in range(8)):
            return {"msg": "筛选条件无效"}, 400
        try:
            result = _browse(source, kind, page, region, days, weekday)
            if result.get("code") != 0:
                return {"msg": "来源暂时不可用"}, 503
            items = [_card(row, source, "TV" if kind == "TV" else "MOV", native=native)
                     for row in result.get("Items") or []]
            items = [item for item in items if item]
            if source == "upcoming":
                items.sort(key=lambda t: t.get("event_date", ""))
                return {"items": items[(page-1)*20:page*20], "more": page*20 < len(items),
                        "label": chart.label, "region": region, "days": days}
            max_pages = {"trakt": 5, "top250": 13}.get(source, 500)
            page_size = 30 if source == "bangumi" else 20
            if kind == "all" and chart.kinds == MIXABLE:
                page_size *= 2
            return {"items": items[:page_size] if source == "bangumi" else items,
                    "more": result.get("more", len(result.get("Items") or []) >= page_size) and page < max_pages,
                    "offset": (page - 1) * page_size, "label": chart.label}
        except Exception as exc:
            log.warn(f"【发现】读取 {source} 失败：{type(exc).__name__}")
            return {"msg": "暂时无法读取该来源"}, 503

    @ui.get("/api/web/discover/people/<pid>/profile")
    @access("探索", mobile="discover/people/<pid>/profile")
    @localized
    def discovery_person_profile(pid):
        if not re.fullmatch(r"[1-9][0-9]{0,12}", pid):
            return {"msg": "人物编号无效"}, 400
        try:
            return _person_profile(pid)
        except Exception as exc:
            log.warn(f"【发现】读取演职员简介失败：{type(exc).__name__}")
            return {"msg": "暂时无法读取人物简介"}, 503

    @ui.get("/api/web/discover/people/<pid>")
    @access("探索", mobile="discover/people/<pid>")
    @localized
    def discovery_people(pid):
        page = _number("page", 1)
        kind = request.args.get("kind", "MOV")
        if not re.fullmatch(r"[1-9][0-9]{0,12}", pid) or kind not in ("MOV", "TV") or not 1 <= page <= 500:
            return {"msg": "人物或页码无效"}, 400
        try:
            return _works(pid, kind, page)
        except Exception as exc:
            log.warn(f"【发现】读取演职员作品失败：{type(exc).__name__}")
            return {"msg": "暂时无法读取人物作品"}, 503
