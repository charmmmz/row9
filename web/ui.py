"""Session-scoped browser views for the Vue interface."""

import hashlib
import json
import re
import secrets
import threading
from copy import deepcopy
from functools import wraps
from pathlib import Path

from flask import Blueprint, abort, current_app, g, redirect, render_template, request, session, url_for
from flask_login import current_user, login_required, logout_user
from itsdangerous import URLSafeTimedSerializer
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

import log
from app import activity_titles, douban_connection, douban_personal, library_search, movie_tickets, watched_movies
from app import row9_discovery
from app.activity import ActivityLog, Task
from app.activity_monitor import control_download, handle_missing, keep_both
from app.db.media_db import MediaDb
from app.db.models import TRANSFERHISTORY
from app.downloader import Downloader
from app.filetransfer import FileTransfer, MoviePreviewError
from app.helper import DbHelper, ProgressHelper, ThreadHelper
from app.helper.assrt import AssrtError
from app.library_specs import video_specs
from app.release_preferences import ReleasePreference
from app.version_specs import release_specs
from app.mediaserver import MediaServer
from app.subscribe import Subscribe
from app.subtitle_files import SubtitleError
from app.utils.types import MediaType
from config import Config
from web import security
from web.action import WebAction, download_feed
from web.backend import following as follow, subscriptions, resource_actions, web_home, studio, douban_wish
from web.backend.account_options import LANGUAGES, TMDB_OPTIONS, localized, tmdb_preferences, tmdb_settings
from web.backend import activity_review, subtitles, download_manager, discover_pages, file_manager, management, watch_later
from web.backend import account_links, calendar_feed, personal_calendar, release_alerts, subscription_settings
from web.backend.library import library_poster, search_shelf, shelf
from app.media.ratings import fetch_douban_ratings, fetch_external_ratings
from web.backend.film_detail import catalog, holdings, inspect_streams, search_release_movies
from web.backend.logo_warmup import ready_logos
from web.backend.film_search import add_library, add_subscriptions, add_task_identity, search_films
from app.viewing_profiles import ViewingProfiles
from app.mobile_playback import playback_sessions
from web.security import account_key, is_admin, login_required as token_required, request_user
from web.backend.companion import download_locations, enrich_results, shelf_spec
from web.backend.download_confirmation import Confirmation, ReviewError, status as download_status

ui = Blueprint("ui", __name__)
DISCOVER = "探索"
LIBRARY = "我的媒体库"
FOLLOW = "订阅管理"
DOWNLOAD = "下载管理"
ORGANIZE = "媒体整理"
SEARCH = "资源搜索"
RELEASE_RIGHTS = {DISCOVER, FOLLOW, SEARCH}
PAGE_PERMISSIONS = {DISCOVER, LIBRARY, FOLLOW, DOWNLOAD, ORGANIZE, SEARCH}
UI_ENTRY_PERMISSIONS = PAGE_PERMISSIONS | {"站点管理", "服务", "系统设置"}
TITLE_DEFAULTS = {"desktop": "release", "mobile": "specs"}
LIBRARY_TYPES = {
    "movie": ["Movie", "movie"],
    "series": ["Series", "series", "show"],
}
PAGE_SIZE = 30


def permissions(user):
    return set((user.pris or "").split(","))


def _watched_access(rights):
    return (LIBRARY in rights and bool(rights & {FOLLOW, DOWNLOAD, ORGANIZE})
            and ViewingProfiles().kind in ("jellyfin", "emby"))


def ui_assets():
    """Only serve a complete bundle, including lazy routes and their assets."""
    root = Path(current_app.static_folder) / "ui"
    try:
        manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
        entry = manifest["src/main.ts"]
        # A partial deployment can leave the shell intact but break a lazy page.
        files = set()
        for chunk in manifest.values():
            for key in ("imports", "dynamicImports"):
                if any(ref not in manifest for ref in chunk.get(key, [])):
                    return None
            files.add(chunk["file"])
            files.update(chunk.get("css", []))
            files.update(chunk.get("assets", []))
        if entry["css"] and all((root / name).is_file() for name in files):
            return entry
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    return None


def _csrf():
    if "_ui_csrf" not in session:
        session["_ui_csrf"] = secrets.token_urlsafe(32)
    return session["_ui_csrf"]


def browser_identity(*, renew=False):
    if renew and session.permanent:
        session.modified = True
    revision = ViewingProfiles().revision(account_key())
    return hashlib.sha256((_csrf() + revision).encode()).hexdigest()


@ui.after_request
def no_store(response):
    response.headers["Cache-Control"] = "private, no-store"
    return response


def unavailable(message, status, detail=""):
    _csrf()
    return render_template("ui.html", bootstrap={}, error=message, detail=detail), status


def index(resource_id=None):
    if resource_id is not None and not web_home.RESOURCE_ID.fullmatch(resource_id):
        abort(404)
    if not current_user.is_authenticated:
        target = web_home.login_target(request.full_path)
        return redirect(url_for("login") if target == "/" else url_for("login", next=target))
    allowed = permissions(current_user)
    if not allowed & UI_ENTRY_PERMISSIONS:
        return unavailable("当前账号没有可访问的页面，请联系管理员分配权限。", 403)
    entry = ui_assets()
    if not entry:
        return unavailable("前端资源不完整", 503,
                           "请检查镜像和静态目录挂载。源码部署请在 frontend 目录执行 npm ci 和 npm run build。")
    identity = browser_identity(renew=True)
    source = "douban" if (Config().get_config("laboratory") or {}).get("use_douban_titles") else "tmdb"
    return render_template(
        "ui.html",
        entry=entry,
        AccountVersion=identity,
        bootstrap={
            "admin": is_admin(),
            "home": web_home.preference(current_user),
            "username": current_user.username,
            "scope": hashlib.sha256(str(account_key()).encode()).hexdigest()[:24],
            "permissions": sorted(allowed),
            "csrf": session["_ui_csrf"],
            "source": source,
            "charts": discover_pages.chart_options(is_admin()) if DISCOVER in allowed else [],
            "logoPreload": True,
            "movieReleases": True,
            "tmdbPreferences": tmdb_preferences(),
            "releaseAlerts": RELEASE_RIGHTS <= allowed,
            "watchedActivity": _watched_access(allowed),
            "movieTickets": _watched_access(allowed),
            "personalDouban": _watched_access(allowed),
            "accountLinks": account_links.available(),
            "releasePreferences": SEARCH in allowed,
            "subtitleCenter": LIBRARY in allowed and ViewingProfiles().kind in ("jellyfin", "emby"),
        },
    )


for page_path in web_home.PAGES:
    ui.add_url_rule(page_path, view_func=index, methods=["GET"])
ui.add_url_rule("/resources/<resource_id>", view_func=index, methods=["GET"])


def access(*required, mobile=None, mobile_methods=("GET",), binary=False):
    def wrap(view):
        # Only explicitly shared routes accept a personal API session. A browser
        # session can never authorize a native write, or vice versa.
        if mobile:
            @token_required
            @wraps(view)
            def native(*args, **kwargs):
                if not account_key():
                    return {"msg": "请使用个人账号登录"}, 401
                if required and not permissions(request_user()).intersection(required):
                    return {"msg": "没有访问权限"}, 403
                if request.method == "POST" and (not request.is_json or not isinstance(request.get_json(silent=True), dict)):
                    return {"msg": "请求格式错误"}, 400
                return view(*args, **kwargs)

            ui.add_url_rule("/api/v1/mobile/companion/" + mobile, "companion_" + view.__name__,
                            native, methods=mobile_methods)

        @wraps(view)
        def check(*args, **kwargs):
            if not current_user.is_authenticated:
                return {"msg": "登录已过期，请重新登录"}, 401
            if required and not permissions(current_user).intersection(required):
                return {"msg": "没有访问权限"}, 403
            if request.method == "POST":
                token = session.get("_ui_csrf")
                supplied = request.headers.get("X-UI-CSRF", "")
                if not token or not supplied.isascii() or not secrets.compare_digest(token, supplied):
                    return {"msg": "会话已更新，请刷新页面"}, 403
                if binary:
                    if request.mimetype != "application/zip":
                        return {"msg": "请选择 ZIP 备份"}, 400
                elif not request.is_json or not isinstance(request.get_json(silent=True), dict):
                    return {"msg": "请求格式错误"}, 400
            return view(*args, **kwargs)

        return check

    return wrap


def result(payload, *keys):
    if payload.get("code") != 0:
        return {"msg": payload.get("msg") or "数据暂时不可用"}, 503
    return {key: payload[key] for key in keys}


discover_pages.register(ui, access)
watch_later.register(ui, access)
resource_actions.register(ui, access, permissions)
web_home.register(ui, access, permissions)
studio.register(ui, access)
douban_wish.register(ui, access)
file_manager.register(ui, access)
subscriptions.register(ui, access, permissions)
management.register(ui, access)
account_links.register(ui, access)


@ui.get("/api/web/account-version")
@access()
def account_version():
    return {"version": browser_identity()}


@ui.post("/logout")
@login_required
def sign_out():
    # Also available on the server-rendered error page when the bundle cannot load.
    token = session.get("_ui_csrf")
    supplied = request.form.get("csrf", "")
    if not token or not supplied.isascii() or not secrets.compare_digest(token, supplied):
        return "会话已更新，请刷新页面", 403
    session.clear()
    logout_user()
    return redirect(url_for("login"), code=303)


@ui.post("/api/web/logout")
@access()
def end_browser_session():
    session.clear()
    logout_user()
    return {"signed_out": True}


@ui.route("/api/web/viewing", methods=["GET", "POST"])
@access()
def viewing():
    profiles = ViewingProfiles()
    owner = account_key()
    if request.method == "POST":
        try:
            previous = profiles.set_enabled(owner, request.json.get("enabled"))
        except ValueError as error:
            return {"msg": str(error)}, 400
    notices = account_links.after_change(profiles, owner, previous) if request.method == "POST" else {}
    return {**profiles.resolve(owner, show_name=True).public(), **notices}


@ui.post("/api/web/viewing/assign")
@access()
def assign_viewing():
    if not is_admin():
        return {"msg": "仅管理员可分配观看账号"}, 403
    profiles = ViewingProfiles()
    if request.json.get("server") != profiles.server:
        return {"msg": "媒体服务器已变更，请刷新页面"}, 409
    target = request.json.get("account")
    if target != account_key() and not any(
        target == row.ACCOUNT_KEY for row in DbHelper().get_users()
    ):
        return {"msg": "用户已变更，请刷新页面"}, 409
    try:
        previous = profiles.assign(target, request.json.get("media_user"))
    except ValueError as error:
        return {"msg": str(error)}, 409
    return {"saved": True, **account_links.after_change(profiles, target, previous)}


@ui.get("/api/web/discover")
@access(DISCOVER)
def discover():
    # Keep the ranking, feedback scope and hidden-item filtering of the existing page.
    data = WebAction.get_for_you({"limit": 10})
    return result(data, "sections", "personalized")


def _playing_film(server, item):
    """Build a detail seed from the bound viewer's session, never from a title search."""
    kind = item.get("Type")
    if kind not in ("Movie", "Episode", None, ""):
        return None
    episode = kind == "Episode"
    item_id = str(item.get("SeriesId" if episode else "Id") or "")
    if not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
        return None
    server_name = server.capitalize()
    # An episode's provider IDs identify that episode, not its parent series.
    providers = item.get("ProviderIds")
    mid = str(providers.get("Tmdb") or "") if kind == "Movie" and isinstance(providers, dict) else ""
    title = item.get("SeriesName" if episode else "Name")
    if not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
        types = LIBRARY_TYPES["series" if episode else "movie"]
        try:
            matches = MediaDb().film_rows(server_name, types, item_id=item_id)
        except SQLAlchemyError:
            matches = []
        if not kind and not matches:
            return None
        mid = str(matches[0].TMDBID or "") if matches else ""
        if matches and not title:
            title = matches[0].TITLE or matches[0].ORGIN_TITLE
    if not isinstance(title, str) or not title.strip():
        return None
    film = {
        "key": "local:" + item_id, "type": "TV" if episode else "MOV", "title": title,
        "item_id": item_id, "local": True, "media_server": server,
        "image": library_poster(None, server_name, item_id),
        "tmdbid": mid if re.fullmatch(r"[1-9][0-9]{0,15}", mid) else "",
    }
    if episode:
        season, number = item.get("ParentIndexNumber"), item.get("IndexNumber")
        if type(season) is int and 0 < season <= 999:
            film["season"] = season
            if type(number) is int and 0 < number <= 9999:
                film.update(episode=f"S{season:02}E{number:02}", spec_episode=number)
    return film


@ui.get("/api/web/discover/playing")
@access(DISCOVER)
def discover_playing():
    if LIBRARY not in permissions(current_user):
        return {"msg": "没有访问权限"}, 403
    viewer = ViewingProfiles().resolve(account_key())
    fields = ("title", "subtitle", "device", "client", "state", "position_seconds", "duration_seconds", "image", "film")
    items = playback_sessions(user_id=viewer.media_user, film_resolver=_playing_film)
    return {"items": [{k: item[k] for k in fields} for item in items]}, 200, {"Cache-Control": "private, no-store"}


@ui.post("/api/web/discover/logos")
@access(DISCOVER, mobile="discover/logos", mobile_methods=("POST",))
@localized
def discovery_logos():
    try:
        paths = ready_logos(request.json.get("items"), library=LIBRARY in permissions(request_user()))
    except ValueError:
        return {"msg": "影片列表格式无效"}, 400
    return {"logos": paths}


@ui.post("/api/web/discover/hide")
@access(DISCOVER)
def hide():
    key, section = request.json.get("key"), request.json.get("section")
    if not isinstance(key, str) or not isinstance(section, str) or len(section) > 64:
        return {"msg": "无效的推荐条目"}, 400
    return result(WebAction.hide_for_you_item({"item_key": key, "section": section}), "undo_token")


@ui.post("/api/web/discover/undo")
@access(DISCOVER)
def undo():
    return result(WebAction.undo_for_you_feedback({"undo_token": request.json.get("token")}))


@ui.route("/api/web/resource-titles", methods=["GET", "POST"])
@access(SEARCH)
def resource_titles():
    owner = account_key()
    if not owner:
        return {"msg": "请重新登录"}, 401
    db = DbHelper()
    if request.method == "GET":
        return {**TITLE_DEFAULTS, **db.resource_titles(owner)}
    layout, mode = request.json.get("layout"), request.json.get("mode")
    if (set(request.json) != {"layout", "mode"} or not isinstance(layout, str)
            or layout not in TITLE_DEFAULTS or mode not in ("release", "specs")):
        return {"msg": "无效的标题显示设置"}, 400
    if not db.set_resource_title(owner, layout, mode):
        return {"msg": "标题设置保存失败"}, 503
    return {"layout": layout, "mode": mode}


@ui.route("/api/web/resource-preferences", methods=["GET", "POST"])
@access(SEARCH, mobile="resource-preferences", mobile_methods=("GET", "POST"))
def resource_preferences():
    owner = account_key()
    if not owner:
        return {"msg": "请重新登录"}, 401
    db = DbHelper()
    if request.method == "POST":
        changes = request.json
        if not isinstance(changes, dict):
            return {"msg": "无效的推荐分设置"}, 400
        if set(changes) == {"release"}:
            try:
                ReleasePreference.parse(changes["release"])
            except ValueError as exc:
                return {"msg": str(exc)}, 400
        elif set(changes) == {"weight"}:
            weight = changes["weight"]
            if type(weight) is not int or weight not in (5, 10, 15, 20):
                return {"msg": "无效的做种权重"}, 400
        elif set(changes) == {"profile"}:
            profile = changes["profile"]
            flags = {"dv", "truehd", "dtsx"}
            if (not isinstance(profile, dict) or set(profile) != flags | {"player", "device"}
                    or profile["player"] not in ("Infuse", "Native Player", "其他播放器")
                    or profile["device"] not in ("Apple TV", "其他设备")
                    or any(type(profile[k]) is not bool for k in flags)):
                return {"msg": "无效的播放设备设置"}, 400
        else:
            return {"msg": "无效的推荐分设置"}, 400
        if not db.set_resource_preferences(owner, changes):
            return {"msg": "推荐分设置保存失败"}, 503
    return db.resource_preferences(owner)


@ui.get("/api/web/search-tasks")
@access(SEARCH, mobile="search-tasks")
def running_search_tasks():
    from app.search_result_scope import running_searches

    owner = account_key()
    if not owner:
        return {"msg": "请重新登录"}, 401
    return {"items": running_searches(owner=owner)}


@ui.route("/api/web/searches", methods=["GET", "POST"])
@access(SEARCH, mobile="searches", mobile_methods=("POST",))
def searches():
    if not account_key():
        return {"msg": "请重新登录"}, 401
    if request.method == "POST":
        name, media_id, kind = (request.json.get(key) for key in ("title", "id", "type"))
        if (not isinstance(name, str) or not 0 < len(name.strip()) <= 250
                or not isinstance(media_id, str) or not re.fullmatch(r"(DB:)?[1-9]\d{0,15}", media_id)
                or kind not in ("MOV", "TV")):
            return {"msg": "影片信息不完整"}, 400
        season, episode = request.json.get("season"), request.json.get("episode")
        word = name.strip()
        if season is not None or episode is not None:
            if (kind != "TV" or type(season) is not int or not 1 <= season <= 999
                    or episode is not None and (type(episode) is not int or not 1 <= episode <= 9999)):
                return {"msg": "季集编号无效"}, 400
            word = re.sub(r"(\s*第\s*[0-9一二三四五六七八九十]+\s*[季集])+$", "", word)
            word += f" 第{season}季" + (f" 第{episode}集" if episode else "")
        task = WebAction().action("search", {
            "async": True, "search_word": word, "tmdbid": media_id, "media_type": kind,
        })
        if task["code"] != 0:
            return {"msg": "暂时无法开始搜索"}, 503
        return {"search_id": task["search_id"]}
    data = WebAction().get_search_history({"page": request.args.get("page", 1, type=int)})
    fields = ("search_id", "title", "search_time", "torrent_count", "site_count")
    return {"page": data["page"], "pages": data["pages"],
            "indexer": _indexer_name(),
            "items": [{**{key: row[key] for key in fields},
                       "keyword": (row.get("search_meta") or {}).get("search_word") or row["title"]}
                      for row in data["result"]]}


def _indexer_name():
    indexer = (Config().get_config("pt") or {}).get("search_indexer", "builtin")
    return {"jackett": "Jackett", "prowlarr": "Prowlarr", "builtin": "内置索引器"}.get(
        str(indexer).lower(), "已配置的索引器")


def _start_resource_search(params):
    task = WebAction().action("search", params)
    if task.get("code") != 0 or not task.get("search_id"):
        return {"msg": "暂时无法开始搜索"}, 503
    return {"search_id": task["search_id"]}


@ui.post("/api/web/searches/release")
@access(SEARCH)
def search_release():
    if not account_key():
        return {"msg": "请重新登录"}, 401
    word = request.json.get("keyword")
    if not isinstance(word, str) or not 0 < len(word.strip()) <= 250 or re.search(r"[\x00-\x1f]", word):
        return {"msg": "请输入片名或发布名，最多 250 字"}, 400
    return _start_resource_search({"search_word": word.strip(), "unident": True,
                                   "filters": {"release_name": True}, "async": True})


@ui.post("/api/web/searches/<search_id>/<operation>")
@access(SEARCH)
def manage_search(search_id, operation):
    from web.backend.resource_search import replay, stop_search, stored_search

    if not account_key():
        return {"msg": "请重新登录"}, 401
    if operation == "stop":
        if stop_search(account_key(), search_id):
            return {"stopped": True}
        return {"msg": "搜索已经结束或无法停止"}, 409
    meta = stored_search(account_key(), search_id)
    if meta is None:
        return {"msg": "搜索记录不存在或已过期"}, 404
    if operation == "repeat":
        params = replay(meta)
        if not params:
            return {"msg": "缺少搜索条件，请重新输入发布名"}, 422
        return _start_resource_search(params)
    if operation == "delete":
        result = WebAction().delete_search_history({"search_id": search_id})
        if result.get("code") != 0:
            return {"msg": "删除失败，请刷新后重试"}, 409
        return {"deleted": True}
    return {"msg": "不支持的操作"}, 400


@ui.get("/api/web/upgrades")
@access(SEARCH)
def upgrades():
    from web.backend.resource_search import upgrade_index

    if not account_key() or LIBRARY not in permissions(current_user):
        return {"msg": "需要资源搜索和片库权限"}, 403
    return {"items": upgrade_index(account_key())}


@ui.get("/api/web/searches/<search_id>")
@access(SEARCH, mobile="searches/<search_id>")
def search_results(search_id):
    if not account_key():
        return {"msg": "请重新登录"}, 401
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", search_id):
        return {"msg": "搜索标识无效"}, 400
    action = WebAction()
    params = {"search_id": search_id}
    state = action.action("search_state", params)
    if state.get("state") == "running":
        from web.backend.resource_search import can_stop

        return {"running": True, "title": state.get("keyword"), "items": [],
                "can_stop": can_stop(account_key(), search_id)}
    if state.get("retcode") == -2:
        return {"running": False, "stopped": True, "items": [], "keyword": state.get("keyword")}
    results = action.get_search_result(params, check_library=False)["result"]
    preference = DbHelper().release_preference(account_key())
    # Keep download URLs, tracker credentials and search parameters on the server.
    fields = ("id", "site", "torrent_name", "spec_title", "respix", "size", "seeders",
              "video_encode", "reseffect", "audio_tags", "downloadvalue",
              "tmdbid", "kind", "restype", "releasegroup")
    rows = []
    for title, media in results.items():
        for episode, groups in media["torrent_dict"]:
            for group in groups.values():
                for version in group["group_torrents"].values():
                    for torrent in version["torrent_list"]:
                        row = {key: torrent[key] for key in fields}
                        row["available"] = bool(torrent.get("enclosure"))
                        row["specs"] = release_specs(row)
                        if preference:
                            row["preference"] = preference.search_priority(row)
                        row["media"] = title if len(results) > 1 else ""
                        row["episode"] = episode if episode not in ("MOV", "TV") else ""
                        rows.append(row)
    first = next(iter(results.values()), {})
    single = len(results) == 1
    meta = first.get("search_meta", {})
    if not rows:
        from web.backend.resource_search import stored_search

        meta = stored_search(account_key(), search_id)
    # Deleted history must not reappear from the asynchronous worker's in-memory status.
    expired = not rows and meta is None and state.get("retcode") != -1
    keyword = None if expired else state.get("keyword") or (meta or {}).get("search_word")
    filters = (meta or {}).get("filters")
    by_name = isinstance(filters, dict) and filters.get("release_name") is True
    return {
        "running": False, "items": rows,
        "title": "资源搜索" if by_name else first.get("title") if single else keyword,
        "year": first.get("year") if single and not by_name else None,
        "backdrop": first.get("backdrop") if single else None,
        "failed": not rows and state.get("retcode") == -1,
        "expired": expired, "keyword": keyword, "by_name": by_name, "indexer": _indexer_name(),
    }


@ui.post("/api/web/downloads/confirm/<operation>")
@access(SEARCH, mobile="downloads/confirm/<operation>", mobile_methods=("POST",))
def confirm_download(operation):
    owner = account_key()
    user = request_user()
    rights = permissions(user)
    if not owner or DOWNLOAD not in rights:
        return {"msg": "没有下载权限"}, 403
    data = request.json
    fields = {"search", "id", "setting", "disk", "method", "rename"}
    try:
        if operation == "status" and set(data) == {"reference"}:
            return download_status(Downloader(), owner, data["reference"])
        if not ((operation == "preview" and set(data) <= fields)
                or (operation == "submit" and set(data) == fields | {"ticket"})):
            return {"msg": "下载确认参数无效"}, 400
        check = Confirmation(Downloader(), owner, ORGANIZE in rights, data)
        if request.endpoint == "ui.companion_confirm_download":
            # Scope the review to this personal session, independent of browser cookies.
            scope = getattr(user, "mobile_session_id", None) or request.headers["Authorization"]
            salt = "mobile-download:" + hashlib.sha256(scope.encode()).hexdigest()
        else:
            salt = "download:" + session["_ui_csrf"]
        signer = URLSafeTimedSerializer(current_app.secret_key, salt=salt)
        if operation == "preview":
            return check.review(signer)
        return check.submit(signer, data["ticket"], user.username)
    except ReviewError as exc:
        return {"msg": str(exc)}, exc.status
    except Exception as exc:
        log.warn(f"【下载确认】{type(exc).__name__}")
        return {"msg": "暂时无法核对下载任务，请检查下载器和目录配置"}, 503


@ui.get("/api/web/suggestions")
@access(SEARCH)
@localized
def suggestions():
    source = request.args.get("source")
    if source not in ("tmdb", "douban"):
        return {"msg": "未知搜索来源"}, 400
    data = WebAction.search_media_suggestions(
        {
            "keyword": request.args.get("q", "").strip()[:120],
            "limit": 8,
            "check_library": LIBRARY in permissions(current_user),
            "searchtype": source,
        }
    )
    return result(data, "result")


@ui.route("/api/web/tmdb-preferences", methods=["GET", "POST"])
@access(mobile="tmdb-preferences", mobile_methods=("GET", "POST"))
def account_tmdb():
    if not account_key():
        return {"msg": "请使用个人账号登录"}, 401
    changes = None
    if request.method == "POST":
        changes = request.json
        if not changes or any(k not in TMDB_OPTIONS or v not in TMDB_OPTIONS[k] for k, v in changes.items()):
            return {"msg": "请选择有效的地区或资料语言"}, 400
    try:
        settings = tmdb_settings(changes)
    except SQLAlchemyError:
        return {"msg": "暂时无法读写 TMDB 设置"}, 503
    if changes and changes.get("language") in LANGUAGES and {DISCOVER, FOLLOW} & permissions(request_user()):
        try:
            calendar_feed.prepare_calendar(settings["language"])
        except (RuntimeError, SQLAlchemyError) as error:
            log.warn(f"【日历】稍后重试生成排期：{type(error).__name__}")
    return settings


@ui.get("/api/v1/mobile/companion/capabilities")
@token_required
def companion_capabilities():
    if not account_key():
        return {"msg": "请使用个人账号登录"}, 401
    allowed = permissions(request_user()) & PAGE_PERMISSIONS
    server = ViewingProfiles().kind
    jellyfin = server == "jellyfin"
    return {"permissions": sorted(allowed), "resourceReview": True, "logoPreload": DISCOVER in allowed,
            "charts": discover_pages.chart_options(is_admin()) if DISCOVER in allowed else [],
            "homeLayout": DISCOVER in allowed, "sharedDownloads": DOWNLOAD in allowed,
            "subtitleManagement": LIBRARY in allowed and server in ("jellyfin", "emby"),
            "subtitleCenter": LIBRARY in allowed and server in ("jellyfin", "emby"),
            "unifiedSearch": True, "streamSpecs": True, "searchTasks": True, "favorites": True,
            "filmography": True, "personProfile": True, "subscriptionSettings": True, "activityTools": True,
            "releaseCalendar": FOLLOW in allowed,
            "movieReleases": True,
            "tmdbPreferences": tmdb_preferences(),
            "releaseAlerts": RELEASE_RIGHTS <= allowed,
            "watchedActivity": _watched_access(allowed),
            "movieTickets": _watched_access(allowed),
            "personalDouban": _watched_access(allowed),
            "accountLinks": account_links.available(),
            "releasePreferences": SEARCH in allowed,
            "calendarSnapshot": bool({FOLLOW, DISCOVER} & allowed),
            "watchableActivity": True, "watchLater": jellyfin, "libraryMetadata": jellyfin and LIBRARY in allowed}


@ui.get("/api/v1/mobile/companion/locations")
@token_required
def companion_locations():
    if not account_key() or not {SEARCH, DOWNLOAD}.issubset(permissions(request_user())):
        return {"msg": "没有下载权限"}, 403
    return download_locations(Downloader())


@ui.get("/api/web/films")
@access(SEARCH, mobile="films")
def films():
    return _online_films(request.endpoint == "ui.companion_films")


@localized
def _online_films(native):
    word, source = request.args.get("q", "").strip(), request.args.get("source")
    page = request.args.get("page", "1")
    if not 0 < len(word) <= 120 or source not in ("tmdb", "douban") or not re.fullmatch(r"[1-9]\d{0,2}", page):
        return {"msg": "请检查片名、搜索来源和页码"}, 400
    try:
        items, more = search_films(word, source, int(page))
    except Exception as err:
        log.warn(f"【影视搜索】读取片单失败：{type(err).__name__}")
        return {"msg": "影视资料暂时不可用，请重试或切换来源"}, 503
    allowed = permissions(request_user())
    unavailable = []
    for permission, load in ((LIBRARY, add_library), (FOLLOW, add_subscriptions)):
        if items and permission in allowed:
            try:
                load(items)
            except Exception as err:
                log.warn(f"【影视搜索】读取{permission}失败：{type(err).__name__}")
                unavailable.append(permission)
    if native and items and allowed.intersection({DOWNLOAD, ORGANIZE, FOLLOW}):
        try:
            enrich_results(items, account_key(), is_admin())
        except Exception as err:
            log.warn(f"【移动搜索】动态暂不可用：{type(err).__name__}")
            unavailable.append("动态")
    return {"items": items, "more": more and int(page) < 999, "unavailable": unavailable}


@ui.get("/api/v1/search/films")
def unified_search():
    # An explicit mobile credential must never fall through to a browser session.
    native = "Authorization" in request.headers
    if native:
        token = request.headers["Authorization"]
        g.api_user = None
        if token.strip() and not security.is_api_key_authorized(token):
            g.api_user = security.token_user(security.extract_authorization_value(token))
    if not account_key():
        return {"msg": "请使用个人账号登录"}, 401
    allowed = permissions(request_user())
    scope = request.args.get("scope", "library")
    if scope not in ("library", "online"):
        return {"msg": "搜索来源无效"}, 400
    if (LIBRARY if scope == "library" else SEARCH) not in allowed:
        return {"msg": "没有访问权限"}, 403
    if scope == "online":
        return _online_films(native)
    server = MediaServer().get_type()
    if not server:
        return {"msg": "请先配置媒体服务器"}, 503
    rows = MediaDb().shelf_rows(server.value, LIBRARY_TYPES["movie"] + LIBRARY_TYPES["series"])
    try:
        return search_shelf(rows, server.value, LIBRARY_TYPES["movie"], request.args, ORGANIZE in allowed)
    except ValueError:
        return {"msg": "请检查搜索条件或搜索配置"}, 400
    except (library_search.SearchUnavailable, OSError):
        return {"msg": "片库搜索暂不可用，请检查搜索引擎配置"}, 503


@ui.get("/api/web/discovery")
def discovery_identity():
    # A random-looking identifier for matching two routes, never a login token.
    identity = row9_discovery.publisher.identity
    if not identity or Config().get_config("app").get("lan_discovery") is not True:
        return {}, 404
    return {"id": identity}, 200, {"Cache-Control": "no-store"}


@ui.route("/api/web/server-access", methods=["GET", "POST"])
@access()
def server_access():
    if not is_admin():
        return {"msg": "仅管理员可设置服务器访问"}, 403
    config = Config()
    if request.method == "POST":
        try:
            cfg = deepcopy(config.get_config())
            app = cfg.setdefault("app", {})
            app.update(row9_discovery.validate_settings(request.json, app))
            config.save_config(cfg)
            row9_discovery.publisher.refresh(app)
        except ValueError as error:
            return {"msg": str(error)}, 400
        except OSError:
            return {"msg": "无法保存服务器设置，请检查配置目录权限"}, 503
    data = row9_discovery.settings(config.get_config("app"))
    return {**data, "publishing": bool(row9_discovery.publisher.identity),
            "preferred": bool(row9_discovery.advertised_url(data["domain"]))}


@ui.route("/api/web/library/search-settings", methods=["GET", "POST"])
@access()
def library_search_settings():
    if not is_admin():
        return {"msg": "仅管理员可设置搜索引擎"}, 403
    try:
        current = library_search.settings()
        if request.method == "GET":
            return library_search.public_settings(current)
        opts = library_search.validate(request.json.get("settings"), current)
        if request.json.get("action") == "test" and opts["engine"] == "meilisearch":
            return {"total": library_search.test_connection(opts)}
        if request.json.get("action") != "save":
            return {"msg": "操作无效"}, 400
        library_search.save_settings(opts)
        return library_search.public_settings(opts)
    except ValueError:
        return {"msg": "请检查配置，修改服务地址或索引时需要重新填写密钥"}, 400
    except library_search.SearchUnavailable:
        return {"msg": "测试失败，请检查地址、索引和搜索密钥"}, 503
    except OSError:
        return {"msg": "无法读写搜索配置"}, 503


@ui.get("/api/web/films/<kind>/<mid>/info")
@access(*PAGE_PERMISSIONS, mobile="films/<kind>/<mid>/info")
@localized
def film_info(kind, mid):
    if kind not in ("MOV", "TV") or not re.fullmatch(r"(DB:)?[1-9][0-9]{0,15}", mid):
        return {"msg": "无效的影片编号"}, 400
    try:
        data = catalog(kind, mid, portraits=request.endpoint == "ui.film_info" or request.args.get("portraits") == "1",
                       logo_only=request.args.get("fields") == "logo")
        if data:
            return data
    except Exception as err:
        log.warn(f"【影片详情】读取资料失败：{type(err).__name__}")
    return {"msg": "暂时无法补充影片资料"}, 503


@ui.get("/api/web/films/MOV/<mid>/releases")
@access(*PAGE_PERMISSIONS, mobile="films/MOV/<mid>/releases")
def film_releases(mid):
    if not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
        return {"msg": "无效的电影编号"}, 400
    try:
        return calendar_feed.movie_releases(mid)
    except Exception as err:
        log.warn(f"【影片详情】读取发行日程失败：{type(err).__name__}")
        return {"msg": "发行日程暂不可用"}, 503


@ui.get("/api/web/films/<kind>/ratings/<imdb_id>")
@access(*PAGE_PERMISSIONS, mobile="films/<kind>/ratings/<imdb_id>")
def film_ratings(kind, imdb_id):
    # Isolate the optional provider's timeout from the catalog, artwork and actions.
    if kind not in ("MOV", "TV") or not re.fullmatch(r"tt[0-9]{7,12}", imdb_id):
        return {"msg": "无效的影片编号"}, 400
    source = request.args.get("source", "mdblist")
    if source not in ("mdblist", "douban"):
        return {"msg": "无效的评分来源"}, 400
    try:
        fetch = fetch_douban_ratings if source == "douban" else fetch_external_ratings
        return {"ratings": fetch(imdb_id, kind)}
    except Exception as err:
        log.warn(f"【影片详情】读取外部评分失败：{type(err).__name__}")
        return {"ratings": []}


@ui.get("/api/web/films/<kind>/<mid>/library")
@access(LIBRARY, mobile="films/<kind>/<mid>/library")
def film_library(kind, mid):
    item = request.args.get("item")
    season = request.args.get("season", "1")
    if (kind not in ("MOV", "TV") or not re.fullmatch(r"[1-9][0-9]{0,2}", season)
            or (item is not None and not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item))
            or not (re.fullmatch(r"[1-9][0-9]{0,15}", mid) or (mid == "local" and item))):
        return {"msg": "无效的馆藏编号或季号"}, 400
    try:
        organize = ORGANIZE in permissions(request_user())
        result = holdings(kind, mid, item, int(season), organize,
                          LIBRARY_TYPES["movie" if kind == "MOV" else "series"],
                          metadata=request.args.get("metadata") == "1", logo_only=request.args.get("fields") == "logo")
        if organize and is_admin() and result.get("server") in ("jellyfin", "emby"):
            result["can_delete_versions"] = True
        return result
    except Exception as err:
        log.warn(f"【影片详情】无法核对馆藏：{type(err).__name__}")
        return {"msg": "无法核对馆藏，请稍后重试"}, 503


@ui.get("/api/web/films/<kind>/<item>/streams")
@access(LIBRARY, mobile="films/<kind>/<item>/streams")
def film_streams(kind, item):
    key = request.args.get("key", "")
    season = request.args.get("season", "0")
    if (kind not in ("MOV", "TV") or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item)
            or not re.fullmatch(r"[a-f0-9]{64}", key)
            or not re.fullmatch("0" if kind == "MOV" else r"[1-9][0-9]{0,2}", season)):
        return {"msg": "无效的文件版本"}, 400
    try:
        types = LIBRARY_TYPES["movie" if kind == "MOV" else "series"]
        details = inspect_streams(kind, item, int(season), key, types)
        return {"key": key, "details": details}
    except Exception as err:
        log.warn(f"【影片详情】无法补充影音参数：{type(err).__name__}")
        return {"key": key, "details": None}


@ui.get("/api/web/films/<kind>/<mid>/subscriptions")
@access(FOLLOW, mobile="films/<kind>/<mid>/subscriptions")
def film_subscriptions(kind, mid):
    if kind not in ("MOV", "TV") or not re.fullmatch(r"(?:DB:)?[1-9][0-9]{0,15}", mid):
        return {"msg": "无效的影片编号"}, 400
    douban = mid.startswith("DB:")
    if douban:
        direct = {"type": kind, "tmdbid": mid}
        add_subscriptions([direct], details=True)
        if direct["subscriptions"]:
            return {"items": direct["subscriptions"], "mid": mid}
        from web.backend.web_utils import WebUtils
        try:
            media = WebUtils.get_mediainfo_from_id(MediaType.TV if kind == "TV" else MediaType.MOVIE, mid)
            resolved = str(getattr(media, "tmdb_id", "") or "")
            if not re.fullmatch(r"[1-9][0-9]{0,15}", resolved):
                return {"items": [], "mid": None}
            mid = resolved
        except Exception:
            return {"msg": "暂时无法核对豆瓣关联的订阅"}, 503
    item = {"type": kind, "tmdbid": mid}
    add_subscriptions([item], details=True)
    return {"items": item["subscriptions"], **({"mid": mid} if douban else {})}


@ui.get("/api/web/films/version/<int:row_id>")
@access(SEARCH)
def film_version(row_id):
    if LIBRARY not in permissions(current_user):
        return {"msg": "没有访问权限"}, 403
    row = MediaDb().get_synced_item(row_id)
    media = MediaServer()
    server = media.get_type()
    if (not row or not server or row.SERVER != server.value or row.SERVER not in ("Jellyfin", "Emby")
            or row.ITEM_TYPE not in LIBRARY_TYPES["movie"] or not re.fullmatch(r"[\w-]+", row.ITEM_ID or "")):
        return {"msg": "片库条目已变更"}, 404
    return video_specs(media.get_iteminfo(row.ITEM_ID) or {})


@ui.route("/api/web/films/<kind>/<mid>/subscription-settings", methods=["GET", "POST"])
@access(SEARCH, mobile="films/<kind>/<mid>/subscription-settings", mobile_methods=("GET", "POST"))
def film_subscription_settings(kind, mid):
    user = request_user()
    allowed = permissions(user)
    if FOLLOW not in allowed:
        return {"msg": "没有订阅管理权限"}, 403
    if kind not in ("MOV", "TV") or not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
        return {"msg": "无效的影片编号"}, 400
    types = LIBRARY_TYPES["movie" if kind == "MOV" else "series"] if LIBRARY in allowed else None
    try:
        if request.method == "GET":
            return subscription_settings.settings(kind, mid, types)
        return subscription_settings.change(kind, mid, request.json, user, types)
    except subscription_settings.Invalid as err:
        return {"msg": str(err)}, 400
    except subscription_settings.Conflict as err:
        return {"msg": str(err)}, 409
    except Exception as err:
        log.warn(f"【订阅】订阅设置暂不可用：{type(err).__name__}")
        return {"msg": "无法核对订阅设置，请稍后重试"}, 503


@ui.post("/api/web/films/subscription")
@access(SEARCH, mobile="films/subscription", mobile_methods=("POST",))
def film_subscription():
    if FOLLOW not in permissions(request_user()):
        return {"msg": "没有订阅管理权限"}, 403
    body = request.json
    mid, kind, operation = (body.get(k) for k in ("id", "type", "operation"))
    if (not isinstance(mid, str) or not re.fullmatch(r"[1-9]\d{0,15}", mid)
            or kind not in ("MOV", "TV") or operation not in ("add", "remove")):
        return {"msg": "无效的订阅请求"}, 400
    db = DbHelper()
    if operation == "remove":
        rid = body.get("subscription")
        if type(rid) is not int or not 0 < rid < 2**63:
            return {"msg": "请选择具体订阅"}, 400
        rows = db.search_subscriptions(kind, [mid])
        if not any(row.ID == rid and (kind == "MOV" or row.SEASON == body.get("season")) for row in rows):
            return {"msg": "订阅已变更，请刷新后重试"}, 409
        delete = db.delete_rss_movie if kind == "MOV" else db.delete_rss_tv
        if delete(rssid=rid) is False:
            return {"msg": "取消订阅失败，请刷新后重试"}, 503
        return {"removed": rid}
    title, season = body.get("title"), body.get("season")
    if (not isinstance(title, str) or not 0 < len(title.strip()) <= 250
            or (kind == "TV" and (type(season) is not int or not 1 <= season <= 999))):
        return {"msg": "请确认影片和季号"}, 400
    code, message, _ = Subscribe().add_rss_subscribe(
        mtype=MediaType.MOVIE if kind == "MOV" else MediaType.TV, name=title.strip(),
        year=None, mediaid=mid, season=season if kind == "TV" else None,
        selection=follow.score_selection(),
    )
    if code:
        return {"msg": message}, 409 if code == 9 else 400
    return {"added": True}, 201


@ui.route("/api/web/library/subtitle-automation", methods=["GET", "POST"])
@access(LIBRARY, mobile="library/subtitle-automation", mobile_methods=("GET", "POST"))
def library_subtitle_automation():
    from app import subtitle_automation

    if not is_admin() or DOWNLOAD not in permissions(request_user()):
        return {"msg": "仅有片库和下载权限的管理员可管理字幕校准"}, 403
    try:
        if request.method == "POST":
            data = request.json
            if set(data) == {"enabled"} and type(data["enabled"]) is bool:
                subtitle_automation.set_enabled(data["enabled"])
            elif (set(data) == {"action", "scope", "confirmed"} and data["action"] == "start"
                  and data["confirmed"] is True and data["scope"] in ("all", "movies", "episodes")):
                subtitle_automation.start(data["scope"])
            elif data == {"action": "stop"}:
                subtitle_automation.stop()
            else:
                return {"msg": "请确认校准范围和操作"}, 400
        return subtitle_automation.status()
    except SubtitleError as error:
        return {"msg": str(error)}, error.status
    except Exception as error:
        log.warn(f"【字幕校准】任务状态不可用：{type(error).__name__}")
        return {"msg": "未能确认校准状态，请刷新后再试"}, 503


@ui.get("/api/web/library/subtitle-center")
@access(LIBRARY, mobile="library/subtitle-center")
def library_subtitle_center():
    from web.backend import subtitle_center
    if not account_key():
        return {"msg": "请使用个人账号登录"}, 401
    try:
        return subtitle_center.read(request.args, LIBRARY_TYPES, DOWNLOAD in permissions(request_user()))
    except SubtitleError as error:
        return {"msg": str(error)}, error.status
    except Exception as error:
        log.warn(f"【字幕管理】读取失败：{type(error).__name__}")
        return {"msg": "未能读取片库字幕，请刷新后重试"}, 503


@ui.post("/api/web/library/versions/<operation>")
@access(LIBRARY, mobile="library/versions/<operation>", mobile_methods=("POST",))
def library_versions(operation):
    from web.backend import version_files
    owner = account_key()
    if not owner or not is_admin() or ORGANIZE not in permissions(request_user()):
        return {"msg": "仅允许有媒体整理权限的管理员删除版本"}, 403
    if request.endpoint == "ui.companion_library_versions":
        signer = _personal_signer("version-delete", owner)
    else:
        signer = URLSafeTimedSerializer(current_app.secret_key, salt=f"version-delete:{owner}:{session['_ui_csrf']}")
    try:
        return version_files.handle(operation, request.json, LIBRARY_TYPES, signer,
                                    download_owner=owner if DOWNLOAD in permissions(request_user()) else None)
    except (SubtitleError, ReviewError) as error:
        return {"msg": str(error)}, error.status
    except PermissionError:
        return {"msg": "请检查片库目录的写入权限"}, 403
    except (OSError, ValueError) as error:
        log.warn(f"【删除版本】文件核对失败：{type(error).__name__}")
        return {"msg": "无法确认文件状态，请刷新片库后重试"}, 409
    except Exception as error:
        log.warn(f"【删除版本】操作失败：{type(error).__name__}")
        return {"msg": "无法核对片库，请稍后重试"}, 503


@ui.post("/api/web/library/subtitles/<operation>")
@access(LIBRARY, mobile="library/subtitles/<operation>", mobile_methods=("POST",))
def library_subtitles(operation):
    owner = account_key()
    if not owner:
        return {"msg": "请使用个人账号登录"}, 401
    rights = permissions(request_user())
    native = request.endpoint == "ui.companion_library_subtitles"
    if native:
        signer = _personal_signer("subtitle", owner)
    else:
        signer = URLSafeTimedSerializer(current_app.secret_key, salt=f"subtitle:{owner}:{session['_ui_csrf']}")
    try:
        from web.backend import subtitle_center
        if operation == "batch":
            result = subtitle_center.batch(request.json, LIBRARY_TYPES, signer, DOWNLOAD in rights)
        else:
            result = subtitles.handle(operation, request.json, LIBRARY_TYPES, signer, DOWNLOAD in rights,
                                      ORGANIZE in rights, exact_item=native or operation == "adjust")
        if operation in ("batch", "save", "sync", "adjust"):
            subtitle_center.changed(request.json["key"])
        return result
    except SubtitleError as error:
        return {"msg": str(error)}, error.status
    except AssrtError:
        return {"msg": "Assrt 请求失败，请检查服务连接、密钥或请求额度"}, 503
    except PermissionError:
        return {"msg": "目录不可写，请核对媒体库权限"}, 403
    except FileExistsError:
        return {"msg": "同名文件已变更，请重新确认"}, 409
    except Exception as error:
        log.warn(f"【片库字幕】{operation} 失败：{type(error).__name__}")
        return {"msg": "未能核对视频文件或字幕服务，请稍后重试"}, 503


@ui.get("/api/web/library/shelf")
@access(LIBRARY)
def library_shelf():
    server = MediaServer().get_type()
    if not server:
        return {"msg": "请先配置媒体服务器"}, 503
    rows = MediaDb().shelf_rows(server.value, LIBRARY_TYPES["movie"] + LIBRARY_TYPES["series"])
    return shelf(rows, server.value, LIBRARY_TYPES["movie"])


@ui.get("/api/web/library")
@access(LIBRARY, mobile="library")
def library():
    page = max(1, request.args.get("page", default=1, type=int))
    kind = request.args.get("type", "all")
    if kind not in ("all", *LIBRARY_TYPES):
        return {"msg": "未知媒体类型"}, 400
    media = MediaServer()
    server_type = media.get_type()
    if not server_type:
        return {"msg": "请先配置媒体服务器"}, 503
    server = server_type.value
    types = LIBRARY_TYPES.get(kind) or LIBRARY_TYPES["movie"] + LIBRARY_TYPES["series"]
    rows, total = MediaDb().list_synced_items(
        server_type=server,
        item_type=types,
        keyword=request.args.get("q", "").strip()[:120],
        sort_by="date_created",
        page=page,
        page_size=PAGE_SIZE,
    )
    items = []
    for row in rows:
        item_id = str(row.ITEM_ID or "")
        safe_id = item_id if re.fullmatch(r"[a-zA-Z0-9-]+", item_id) else ""
        items.append(
            {
                "key": f"library:{row.ID}",
                "title": row.TITLE or row.ORGIN_TITLE or "未命名",
                "original_title": row.ORGIN_TITLE,
                "year": row.YEAR,
                "tmdbid": row.TMDBID,
                "type": "MOV" if row.ITEM_TYPE in LIBRARY_TYPES["movie"] else "TV",
                "local": True,
                "item_id": item_id,
                "media_server": server.lower(),
                "image": library_poster(row, server, safe_id),
                "media_server_url": media.get_web_item_url(item_id) if item_id else "",
                "reason": server if server == "CloudDrive" else row.LIBRARY or server,
                **(shelf_spec(row) if request.endpoint == "ui.companion_library" else {}),
            }
        )
    return {
        "items": items,
        "page": page,
        "total": total,
        "pages": (total + PAGE_SIZE - 1) // PAGE_SIZE,
        "server": server,
    }


@ui.get("/api/web/following/board")
@access(FOLLOW)
def following_board():
    return follow.board()


@ui.get("/api/web/following/agenda/search")
@access(FOLLOW, DISCOVER, mobile="following/agenda/search")
@localized
def search_agenda():
    if SEARCH not in permissions(request_user()):
        return {"msg": "没有搜索权限"}, 403
    word = request.args.get("q", "").strip()
    page = request.args.get("page", "1")
    if not 0 < len(word) <= 120 or not re.fullmatch(r"[1-9][0-9]{0,2}", page):
        return {"msg": "请检查片名和页码"}, 400
    try:
        items, more = search_release_movies(word, int(page))
        return {"items": items, "more": more and int(page) < 999}
    except Exception as err:
        log.warn(f"【日历】搜索电影失败：{type(err).__name__}")
        return {"msg": "暂时无法搜索电影，请稍后重试"}, 503


@ui.route("/api/web/following/agenda/refresh", methods=["GET", "POST"])
@access(FOLLOW, DISCOVER, mobile="following/agenda/refresh", mobile_methods=("GET", "POST"))
@localized
def refresh_agenda():
    if not is_admin():
        return {"msg": "仅管理员可以刷新排期"}, 403
    if request.method == "POST":
        try:
            calendar_feed.refresh_calendar(manual=True)
        except (RuntimeError, SQLAlchemyError):
            return {"msg": "无法启动排期刷新，请稍后重试"}, 503
    return {"refreshing": calendar_feed.refreshing()}


@ui.get("/api/web/following/agenda")
@access(FOLLOW, DISCOVER, mobile="following/agenda")
@localized
def following_agenda():
    rights = permissions(request_user())
    data = follow.agenda(discover=DISCOVER in rights, follow=FOLLOW in rights,
                         history=request.args.get("history") == "1")
    data["canRefresh"] = is_admin()
    data["calendarSync"] = bool(account_key() and request_user().password_hash)
    if LIBRARY in rights:
        ids = {e["tmdbid"] for e in data["events"] if e["type"] == "MOV"}
        server = MediaServer().get_type() if ids else None
        if server:
            try:
                owned = MediaDb.calendar_movies(server.value, ids)
            except SQLAlchemyError as exc:
                log.warn(f"【日历】暂时无法读取入库状态：{type(exc).__name__}")
                owned = set()
            for event in data["events"]:
                if event["type"] == "MOV" and event["tmdbid"] in owned:
                    event["local"] = True
    saved = set()
    if DISCOVER in rights and data["events"]:
        try:
            saved = discover_pages.saved_movie_keys(account_key())
        except SQLAlchemyError as exc:
            log.warn(f"【日历】暂时无法读取收藏：{type(exc).__name__}")
    follow.rank_features(data["events"], saved)
    return data


@ui.route("/api/web/following/reminders", methods=["GET", "POST"])
@access(FOLLOW, DISCOVER, mobile="following/reminders", mobile_methods=("GET", "POST"))
@localized
def calendar_reminders():
    user = request_user()
    if not account_key() or not user.password_hash:
        return {"msg": "请使用个人账号登录"}, 403
    try:
        return personal_calendar.settings(ViewingProfiles().engine, user, g.tmdb_region,
                                          request.json if request.method == "POST" else None)
    except PermissionError:
        return {"msg": "没有此排期的访问权限"}, 403
    except ValueError:
        return {"msg": "日程已变更，请刷新日历后重试"}, 400
    except SQLAlchemyError:
        return {"msg": "暂时无法更新个人日历，请稍后重试"}, 503


@ui.get("/calendar/<token>.ics")
def release_icalendar(token):
    try:
        payload = personal_calendar.read(ViewingProfiles().engine, token)
    except (LookupError, SQLAlchemyError, ValueError):
        return "", 503
    if payload is None:
        return "", 404
    response = current_app.response_class(payload, content_type="text/calendar; charset=utf-8")
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.add_etag()
    return response.make_conditional(request)


@ui.get("/api/web/following/calendar")
@access(FOLLOW, mobile="following/calendar")
def following_calendar():
    try:
        return follow.calendar(request.args.get("month", ""), DISCOVER in permissions(request_user()),
                               history=request.args.get("history") == "1")
    except ValueError:
        return {"msg": "请选择有效的月份"}, 400


@ui.get("/api/web/following/options")
@access(FOLLOW)
def following_options():
    return follow.options()


@ui.get("/api/web/following/schedule/<kind>/<mid>/<int:season>")
@access(FOLLOW)
def following_schedule(kind, mid, season):
    try:
        return follow.schedule(kind, mid, season)
    except follow.InvalidRule as err:
        return {"msg": str(err)}, 400
    except Exception as err:
        log.warn(f"【日历】读取播出日期失败：{type(err).__name__}")
        return {"msg": "暂时无法获取播出日期"}, 503


@ui.post("/api/web/following/change")
@access(FOLLOW)
def following_change():
    if request.json.get("operation") == "add" and SEARCH not in permissions(current_user):
        return {"msg": "没有资源搜索权限"}, 403
    try:
        return follow.change(request.json)
    except follow.InvalidRule as err:
        return {"msg": str(err)}, 400
    except Exception as err:
        log.warn(f"【日历】更新订阅失败：{type(err).__name__}")
        return {"msg": "未能确认更新结果，请刷新后核对"}, 503


@ui.get("/api/web/following")
@access(FOLLOW)
def following():
    items = []
    for kind, read in [("TV", WebAction.get_tv_rss_list), ("MOV", WebAction.get_movie_rss_list)]:
        data = read()
        if data.get("code") != 0:
            return {"msg": "订阅暂时不可用"}, 503
        for key, record in (data.get("result") or {}).items():
            items.append(
                {
                    "key": f"{kind}:{key}",
                    "type": kind,
                    "title": record.get("name") or "未命名",
                    "image": record.get("poster") or record.get("image"),
                    "year": record.get("year"),
                    "tmdbid": record.get("tmdbid"),
                    "season": record.get("season"),
                    "state": record.get("state"),
                    "total": record.get("total"),
                    "lack": record.get("lack"),
                }
            )
    return {"items": items}


def _activity_matches(query, rights):
    """Supplement literal task search before opening the personal activity transaction."""
    if not query or LIBRARY not in rights:
        return [], [], {}
    pending = []
    try:
        opts = library_search.settings()
        if opts["engine"] != "meilisearch":
            return [], [], {}
        server = MediaServer().get_type()
        if not server or server.value != "Jellyfin":
            return [], [], {}
        pending = activity_titles.matching_titles(query, opts["years"])
        rows = MediaDb().shelf_rows(server.value, LIBRARY_TYPES["movie"] + LIBRARY_TYPES["series"],
                                    titles_only=True)
        hits = search_shelf(rows, server.value, LIBRARY_TYPES["movie"], {"q": query, "view": "keys"}, opts=opts)
        keys = [key for key in hits["keys"] if not key.startswith(("MOV:local-", "TV:local-"))]
        return keys, pending, {"fallback": hits["fallback"], "partial": hits["partial"]}
    except Exception as error:
        # A search outage must never hide a task that matches its own saved fields.
        log.warn(f"【动态】片库搜索暂不可用：{type(error).__name__}")
        return [], pending, {"fallback": True}


@ui.route("/api/web/activity/releases", methods=["GET", "POST"])
@access(FOLLOW, mobile="activity/releases", mobile_methods=("GET", "POST"))
def release_preferences():
    owner = account_key()
    if not owner or not RELEASE_RIGHTS <= permissions(request_user()):
        return {"msg": "没有热门上线提醒权限"}, 403
    changes = request.json if request.method == "POST" else None
    if changes is not None and (len(changes) != 1 or not changes.keys() <= {"MOV", "TV"}
                                or type(next(iter(changes.values()))) is not bool):
        return {"msg": "无效的热门上线提醒设置"}, 400
    return release_alerts.preferences(ActivityLog().engine, owner, changes)


@ui.route("/api/web/activity/watched", methods=["GET", "POST"])
@access(LIBRARY, mobile="activity/watched", mobile_methods=("GET", "POST"))
def watched_preferences():
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    enabled = None
    if request.method == "POST":
        if set(request.json) != {"enabled"} or type(request.json["enabled"]) is not bool:
            return {"msg": "无效的观影动态设置"}, 400
        enabled = request.json["enabled"]
    try:
        return watched_movies.preferences(ActivityLog(), account_key(), enabled)
    except ValueError as error:
        return {"msg": str(error)}, 409


@ui.route("/api/web/activity/watched/douban", methods=["GET", "POST"])
@access(LIBRARY, mobile="activity/watched/douban", mobile_methods=("GET", "POST"))
def douban_connection_settings():
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    try:
        with Session(ActivityLog().engine) as db:
            owner = movie_tickets.viewer(db, account_key())
        changes = request.json if request.method == "POST" else None
        status = douban_connection.manage(owner, changes)
        if changes and changes.get("action") == "disconnect" and status["state"] == "disconnected":
            douban_personal.forget(ActivityLog(), owner, changes["connection"])
        return status
    except movie_tickets.TicketError as error:
        return {"msg": str(error)}, error.status


@ui.route("/api/web/activity/watched/douban/library", methods=["GET", "POST"])
@access(LIBRARY, mobile="activity/watched/douban/library", mobile_methods=("GET", "POST"))
def personal_douban_library():
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    try:
        return douban_personal.library(ActivityLog(), account_key(), request.json if request.method == "POST" else None)
    except movie_tickets.TicketError as error:
        return {"msg": str(error)}, error.status


@ui.get("/api/web/activity/watched/douban/library/<int:subject>")
@access(LIBRARY, mobile="activity/watched/douban/library/<int:subject>")
def personal_douban_film(subject):
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    try:
        return douban_personal.resolve(ActivityLog(), account_key(), str(subject))
    except movie_tickets.TicketError as error:
        return {"msg": str(error)}, error.status


@ui.post("/api/web/activity/watched/<int:task_id>/<any(ticket,sync,pull):operation>")
@access(LIBRARY, mobile="activity/watched/<int:task_id>/<any(ticket,sync,pull):operation>", mobile_methods=("POST",))
def movie_ticket(task_id, operation):
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    if not _activity_number(task_id):
        return {"msg": "无效的动态编号"}, 400
    try:
        change = {"ticket": movie_tickets.save, "sync": movie_tickets.sync, "pull": douban_personal.pull}[operation]
        return change(ActivityLog(), account_key(), task_id, request.json)
    except movie_tickets.TicketError as error:
        return {"msg": str(error)}, error.status


@ui.get("/api/web/activity/watched/<int:task_id>/ratings")
@access(LIBRARY, mobile="activity/watched/<int:task_id>/ratings")
@localized
def watched_ratings(task_id):
    if not account_key() or not _watched_access(permissions(request_user())):
        return {"msg": "没有观影动态权限"}, 403
    if not _activity_number(task_id):
        return {"msg": "无效的动态编号"}, 400
    with Session(ActivityLog().engine) as db:
        owner = watched_movies.inbox_owner(db, account_key())
        row = db.query(Task.media).filter_by(id=task_id, owner=owner, state="watched").scalar() if owner else None
    if not row:
        return {"msg": "没有找到这条观影动态"}, 404
    from web.backend.film_detail import watched_ratings as ratings
    return {"ratings": ratings(json.loads(row))}


@ui.get("/api/web/activity")
@access(DOWNLOAD, ORGANIZE, FOLLOW, mobile="activity")
def activity():
    tab = request.args.get("tab", "all")
    before = request.args.get("before")
    item = request.args.get("item")
    film = request.args.get("film")
    if film is not None and not re.fullmatch(r"(MOV|TV):[1-9][0-9]{0,15}", film):
        return {"msg": "无效的影片编号"}, 400
    if item is not None and not re.fullmatch("[1-9][0-9]{0,17}", item):
        return {"msg": "无效的动态编号"}, 400
    if tab not in ("all", "active", "watchable", "watched", "issues", "unread", "completed") or (
        before is not None and not re.fullmatch("[1-9][0-9]{0,17}", before)
    ):
        return {"msg": "无效的动态筛选条件"}, 400
    rights = permissions(request_user())
    # Older clients don't know this stage. Never send it to their timelines or badges.
    watched = (request.args.get("watched") == "1" or tab == "watched") and _watched_access(rights)
    if tab == "watched" and not watched:
        return {"msg": "没有观影动态权限"}, 403
    if tab == "completed" and DOWNLOAD not in rights:
        return {"msg": "没有下载管理权限"}, 403
    count_only = request.args.get("count") == "1"
    query = "" if count_only else request.args.get("q", "").strip()[:120]
    library_keys, pending, notice = _activity_matches(query, rights)
    queue = (bool(query) and tab in ("completed", "issues") and request.args.get("queue") == "1"
             and {DOWNLOAD, LIBRARY, SEARCH} <= rights)
    store = ActivityLog()
    result = store.inbox(
        account_key(), is_admin(), tab=tab, before=int(before) if before else None,
        limit=8 if tab == "completed" else 50,
        query=query, film_keys=library_keys + pending, queue=queue, count_only=count_only,
        files=ORGANIZE in rights, item_id=int(item) if item else None, downloads=DOWNLOAD in rights,
        plans=DOWNLOAD in rights and bool(film or item), library=LIBRARY in rights,
        film=film.split(":") if film else None, watched=watched,
        oldest=tab == "watched" and request.args.get("oldest") == "1",
        history=bool(film and request.args.get("history") == "1" and tab == "all"
                     and not (before or item or query or count_only)),
    )
    # Older transfers may have a library identity without a personal task.
    # Pending titles are private: only the scoped inbox may contribute those IDs.
    if queue:
        result["queueKeys"] = sorted(set(library_keys).union(result.get("queueKeys", ())))
    if request.args.get("alerts") == "1" and RELEASE_RIGHTS <= rights and account_key() and not film:
        alerts = release_alerts.inbox(store.engine, account_key(), LIBRARY in rights)
        unread = [row["id"] for row in alerts if row["unread"]]
        result["unread"] += len(unread)
        if not count_only and not item:
            result["releaseUnread"] = unread
            if tab in ("all", "unread") and not before:
                result["releases"] = [r for r in alerts if (tab == "all" or r["unread"])
                                      and (not query or release_alerts.matches(r, query))]
    return {**result, **notice}


def _activity_number(value):
    return type(value) is int and 0 < value < 2**63


@ui.post("/api/web/activity/read")
@access(DOWNLOAD, ORGANIZE, FOLLOW, mobile="activity/read", mobile_methods=("POST",))
def activity_read():
    op, rid, revision, batch = (request.json.get(k) for k in ("operation", "id", "revision", "batch"))
    keys = request.json.get("releases", [])
    rights = permissions(request_user())
    if (not isinstance(keys, list) or len(keys) > release_alerts.DAYS * release_alerts.PER_DAY
            or not all(isinstance(k, str) and re.fullmatch(r"(?:TV|MOV):[1-9][0-9]{0,15}:[0-9]{1,3}", k) for k in keys)):
        return {"msg": "无效的提醒编号"}, 400
    if keys and (not account_key() or not RELEASE_RIGHTS <= rights or op not in ("release", "all")):
        return {"msg": "没有操作权限"}, 403
    if op == "release":
        valid = len(keys) == 1
    elif op == "undo":
        valid = isinstance(batch, str) and re.fullmatch("[a-f0-9]{32}", batch)
    elif op == "all":
        valid = _activity_number(revision) or (bool(keys) and type(revision) is int and revision == 0)
    else:
        valid = op in ("read", "unread") and _activity_number(revision) and _activity_number(rid)
    if not valid:
        return {"msg": "无效的已读操作"}, 400
    store = ActivityLog()
    if keys:
        visible = {r["id"] for r in release_alerts.inbox(store.engine, account_key(), LIBRARY in rights)}
        keys = visible.intersection(keys)
    saved = store.mark(account_key(), is_admin(), op, revision, rid, batch,
                       directory=ORGANIZE in rights, downloads=DOWNLOAD in rights, releases=keys,
                       watched=request.json.get("watched") is True and _watched_access(rights))
    return saved if saved else ({"msg": "动态已更新，请重新查看"}, 409)


_activity_sync = threading.Lock()


def _sync_activity(include_specs=False, export_mount=None):
    try:
        if export_mount is not None:
            MediaServer().sync_mediaserver(include_specs=include_specs, export_mount=export_mount)
        else:
            MediaServer().sync_mediaserver(include_specs=include_specs)
    finally:
        _activity_sync.release()


def _start_sync(include_specs, export_mount=None):
    if _activity_sync.acquire(blocking=False):
        try:
            ThreadHelper().start_thread(_sync_activity, (include_specs, export_mount))
            return True
        except Exception:
            _activity_sync.release()
            raise
    return False


@ui.route("/api/web/library/sync", methods=["GET", "POST"])
@access(LIBRARY)
def library_sync():
    media = MediaServer()
    server = media.get_type()
    if not server:
        return {"msg": "请先配置媒体服务器"}, 503
    progress = ProgressHelper().get_process("mediasync") or {}
    if request.method == "POST":
        if request.json.get("export_missing") is True:
            if not is_admin():
                return {"msg": "仅管理员可以写入挂载目录"}, 403
            if server.value != "CloudDrive" or not media.server:
                return {"msg": "请重新核对当前片库来源"}, 409
            if progress.get("enable") or not _start_sync(True, media.server):
                return {"msg": "已有同步正在进行，请在完成后重新确认写入"}, 409
        elif not progress.get("enable"):
            _start_sync(True)
        return {"submitted": True}, 202
    # The raw progress message can include internal URLs or an exception.
    running = bool(progress.get("enable") or _activity_sync.locked())
    value = progress.get("value", 0) if progress.get("enable") or not running else 0
    state = "running" if running else "idle" if not progress else "done" if value == 100 else "failed"
    result = {"state": state, "percent": value, "time": media.get_mediasync_status().get("time")}
    if server.value == "CloudDrive" and is_admin() and media.server:
        result["auto_writeback"] = media.server.auto_writeback
        if state == "done":
            result["export"] = media.server.last_export
    return result


@ui.post("/api/web/activity/action")
@access(DOWNLOAD, ORGANIZE, LIBRARY, mobile="activity/action", mobile_methods=("POST",))
def activity_action():
    op, rid, revision = (request.json.get(k) for k in ("operation", "id", "revision"))
    download_actions = ("pause", "resume", "handle-missing")
    if op not in download_actions + ("organize", "keep", "sync") or not all(
        _activity_number(n) for n in (rid, revision)
    ):
        return {"msg": "无效的任务操作"}, 400
    required = DOWNLOAD if op in download_actions else LIBRARY if op == "sync" else ORGANIZE
    if required not in permissions(request_user()):
        return {"msg": "没有操作权限"}, 403
    store = ActivityLog()
    with Session(store.engine) as db:
        task = store.scope(db, account_key(), is_admin(), directory=ORGANIZE in permissions(request_user())).filter(
            Task.id == rid, Task.latest == revision).first()
    if task is None:
        return {"msg": "任务已变更，请刷新动态"}, 409
    try:
        if op == "handle-missing" and task.state == "missing":
            if handle_missing(store, task, Downloader()):
                return {"saved": True}
            return {"msg": "任务状态已变化，请刷新动态并核对下载队列"}, 409
        if op == "sync" and task.state == "sorted":
            _start_sync(False)
            return {"submitted": True}, 202
        if op == "keep" and keep_both(store, task):
            return {"saved": True}
        if op == "organize" and task.state == "complete":
            if Downloader().transfer(activity=task):
                return {"submitted": True}, 202
            return {"msg": "请在下载管理核对任务、监控目录和整理方式"}, 409
        if op in ("pause", "resume") and task.client:
            if control_download(task, Downloader().activity_client(task.client), op):
                return {"submitted": True}, 202
    except Exception as exc:
        log.warn(f"【动态】操作失败：{type(exc).__name__}")
        if op == "handle-missing" and isinstance(exc, ConnectionError):
            return {"msg": "暂时无法核对下载队列，请稍后重试"}, 503
        return {"msg": "暂时无法执行，请检查服务或文件状态"}, 503
    return {"msg": "任务或文件已变化，请刷新动态"}, 409


@ui.post("/api/web/activity/identify")
@access(DOWNLOAD, mobile="activity/identify", mobile_methods=("POST",))
def identify_torrent():
    from app.torrent_metadata import confirm_metadata

    owner = account_key()
    if not owner:
        return {"msg": "请使用个人账号登录"}, 401
    rid, revision, kind, mid = (request.json.get(key) for key in ("id", "revision", "type", "tmdbid"))
    if (not _activity_number(rid) or not _activity_number(revision) or kind not in ("MOV", "TV")
            or not isinstance(mid, str) or not re.fullmatch(r"[1-9][0-9]{0,15}", mid)):
        return {"msg": "请核对影片类型和 TMDB 编号"}, 400
    try:
        if confirm_metadata(ActivityLog(), Downloader(), owner, is_admin(), rid, revision, kind, mid):
            return {"saved": True}
        return {"msg": "任务或文件已变化，请刷新动态"}, 409
    except Exception as exc:
        log.warn(f"【下载识别】核对任务失败：{type(exc).__name__}")
        return {"msg": "无法核对下载器或影片资料，请检查编号后重试"}, 503


def _personal_signer(purpose, owner):
    scope = getattr(request_user(), "mobile_session_id", None) or request.headers["Authorization"]
    digest = hashlib.sha256(scope.encode()).hexdigest()
    return URLSafeTimedSerializer(current_app.secret_key, salt=f"mobile-{purpose}:{owner}:{digest}")


@ui.post("/api/web/activity/review/<operation>")
@access(ORGANIZE, mobile="activity/review/<operation>", mobile_methods=("POST",))
def review_activity(operation):
    owner = account_key()
    if not owner:
        return {"msg": "请使用个人账号登录"}, 401
    if request.endpoint == "ui.companion_review_activity":
        signer = _personal_signer("activity-review", owner)
    else:
        signer = URLSafeTimedSerializer(current_app.secret_key, salt=f"activity-review:{owner}:{session['_ui_csrf']}")
    try:
        return activity_review.handle(ActivityLog(), owner, is_admin(), signer, operation, request.json,
                                      SEARCH in permissions(request_user()))
    except ReviewError as exc:
        return {"msg": str(exc)}, exc.status
    except MoviePreviewError as exc:
        return {"msg": str(exc)}, 422
    except PermissionError:
        return {"msg": "无法访问文件，请核对目录权限"}, 403
    except (OSError, ValueError):
        return {"msg": "文件或目录已变化，请重新核对"}, 409
    except Exception as exc:
        log.warn(f"【动态】核对文件失败 {type(exc).__name__}")
        return {"msg": "暂时无法核对文件，请稍后重试"}, 503


@ui.get("/api/web/activity/unmatched")
@access(ORGANIZE, mobile="activity/unmatched")
def activity_unmatched():
    # Linked files already have a scoped task, possibly on another page or account.
    if not is_admin():
        return {"items": []}
    rows = WebAction().get_unknown_list()["items"]
    if rows:
        with Session(ActivityLog().engine) as db:
            linked = {json.loads(media).get("_unknown") for (media,) in db.query(Task.media).filter(
                Task.state.in_(("identify", "conflict", "copying")))}
        rows = [row for row in rows if row["id"] not in linked]
    return {"items": rows}


@ui.get("/api/web/unknown")
@access(ORGANIZE)
def unknown():
    return result(WebAction().get_unknown_list(), "items")


@ui.get("/api/web/unknown/count")
@access(ORGANIZE)
def unknown_count():
    return {"count": DbHelper().count_transfer_unknown_paths()}


@ui.get("/api/web/history")
@access(ORGANIZE)
def history():
    page = max(1, min(100000, request.args.get("page", 1, type=int)))
    total, rows = DbHelper().get_transfer_history(request.args.get("q", "").strip()[:100], page, 20)
    return {
        "total": total, "page": page, "more": page * 20 < total,
        "items": [
            {
                "id": row.ID,
                "title": row.TITLE,
                "year": row.YEAR,
                "episode": row.SEASON_EPISODE,
                "filename": row.DEST_FILENAME or row.SOURCE_FILENAME,
                "mode": row.MODE,
                "date": row.DATE,
            }
            for row in rows
        ]
    }


@ui.post("/api/web/history/remove")
@access(ORGANIZE)
def forget_organization():
    if not is_admin():
        return {"msg": "仅管理员可移除共享记录"}, 403
    key = request.json.get("id")
    if type(key) is not int or not 0 < key < 2**63:
        return {"msg": "记录无效"}, 400
    with ActivityLog().writer() as db:
        row = db.get(TRANSFERHISTORY, key)
        if not row or row.DATE != request.json.get("date") or (
                row.DEST_FILENAME or row.SOURCE_FILENAME) != request.json.get("filename"):
            return {"msg": "记录已变更，请刷新"}, 409
        db.delete(row)
    return {"removed": True}


def _preview_signer():
    return URLSafeTimedSerializer(current_app.secret_key, salt="organize:" + session["_ui_csrf"])


def _movie_plan(record, tmdb):
    result = FileTransfer().preview_movie_destination(record["path"], record["to"], tmdb)
    # Keep paths and file metadata out of the signed preview token.
    snapshot = json.dumps([current_user.id, record, result], sort_keys=True).encode()
    result.pop("identity")
    return result, hashlib.sha256(snapshot).hexdigest()


@ui.post("/api/web/unknown/preview")
@access(ORGANIZE)
def preview():
    if SEARCH not in permissions(current_user):
        return {"msg": "没有影片搜索权限"}, 403
    record_id = request.json.get("id")
    tmdb = str(request.json.get("tmdbid", ""))
    if type(record_id) is not int or not 0 < record_id < 2**63 or not re.fullmatch("[1-9][0-9]{0,9}", tmdb):
        return {"msg": "请选择一条记录和一部电影"}, 400
    rows = DbHelper().get_unknown_path_by_id(record_id)
    if not rows or rows[0].STATE != "N" or not rows[0].PATH:
        return {"msg": "这条记录已处理或已移除，请刷新列表"}, 409
    row = rows[0]
    record = {
        "id": row.ID,
        "path": row.PATH.replace("\\", "/"),
        "to": (row.DEST or "").replace("\\", "/"),
        "sync_mode": row.MODE or "",
    }
    if any(record[key] != request.json.get(key) for key in ("path", "to", "sync_mode")):
        return {"msg": "记录已经变更，请刷新列表"}, 409
    try:
        data, digest = _movie_plan(record, tmdb)
    except MoviePreviewError as exc:
        return {"msg": str(exc)}, 422
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError):
        return {"msg": "暂时无法预览，请检查文件和 TMDB 连接"}, 503
    if not data["conflict"]:
        data["ticket"] = _preview_signer().dumps([record_id, tmdb, digest])
    return data


@ui.get("/api/web/downloads/manager")
@access(DOWNLOAD, mobile="downloads/manager")
def download_manager_list():
    if not account_key():
        return {"msg": "请重新登录"}, 401
    try:
        rights = permissions(request_user())
        mobile = request.endpoint == "ui.companion_download_manager_list"
        seeds = mobile and request.args.get("view") == "seed"
        page = request.args.get("page", 1, type=int)
        if mobile and (request.args.get("view", "queue") not in ("queue", "seed") or not 1 <= page <= 10000):
            return {"msg": "无效的下载视图或页码"}, 400
        return download_manager.queue(Downloader(), request.args.get("client"), account_key(), is_admin(),
                                      SEARCH in rights, transfers_only=mobile and not seeds,
                                      seed_page=page if seeds else None)
    except ReviewError as error:
        return {"msg": str(error)}, error.status
    except Exception as error:
        log.warn(f"【下载管理】队列读取失败：{type(error).__name__}")
        return {"msg": "暂时无法连接下载器"}, 503


@ui.get("/api/web/downloads/history")
@access(DOWNLOAD, mobile="downloads/history")
def download_manager_history():
    include_media = {LIBRARY, SEARCH} <= permissions(request_user())
    if request.args.get("scope") == "tasks":
        if not account_key():
            return {"msg": "请重新登录"}, 401
        before = request.args.get("before")
        if before is not None and not re.fullmatch(r"[1-9][0-9]{0,17}", before):
            return {"msg": "无效的任务编号"}, 400
        return download_manager.task_history(ActivityLog(), account_key(), is_admin(), int(before) if before else None,
                                             include_media=include_media)
    page = max(1, min(10000, request.args.get("page", 1, type=int)))
    rows = DbHelper().get_download_history(page=page, num=30)
    return {"items": [{"id": str(r.ID), "title": r.TITLE, "name": r.TORRENT or r.TITLE,
                       **download_manager.history_identity(r.TYPE, r.TMDBID, include_media),
                       "year": r.YEAR, "date": r.DATE, "site": r.SITE, "image": r.POSTER}
                      for r in rows], "more": len(rows) == 30}


@ui.post("/api/web/downloads/manager/<operation>")
@access(DOWNLOAD, mobile="downloads/manager/<operation>", mobile_methods=("POST",))
def download_manager_operation(operation):
    owner = account_key()
    if not owner:
        return {"msg": "请重新登录"}, 401
    if request.endpoint == "ui.companion_download_manager_operation":
        if (operation not in ("pause", "resume", "retry", "review-remove", "remove", "choices", "review-add", "add")
                and operation not in download_manager.QUEUE_CONTROLS):
            return {"msg": "不支持此下载操作"}, 400
        if operation == "add" and not request.json.get("ticket"):
            return {"msg": "请先预览并确认下载任务"}, 400
        if operation in ("review-remove", "remove") and request.json.get("erase") is not False:
            return {"msg": "移动端移除任务时必须保留文件"}, 400
        signer = _personal_signer("download-manager", owner)
    else:
        signer = URLSafeTimedSerializer(current_app.secret_key, salt="download-manager:" + session["_ui_csrf"])
    try:
        if operation in ("choices", "review-add", "add"):
            return download_manager.add(Downloader(), owner, ORGANIZE in permissions(request_user()),
                                        operation, request.json, signer)
        return download_manager.operate(Downloader(), owner, operation, request.json, signer)
    except ReviewError as error:
        return {"msg": str(error)}, error.status
    except Exception as error:
        log.warn(f"【下载管理】未能确认操作：{type(error).__name__}")
        return {"msg": "未能确认操作结果，请先核对下载器"}, 503


@ui.get("/api/web/downloads")
@access(DOWNLOAD)
def downloads():
    include_media = request.args.get("media") == "1"
    if include_media and SEARCH not in permissions(current_user):
        return {"msg": "没有资源搜索权限"}, 403
    data = WebAction.get_download_progress({"cursor": request.args.get("cursor")})
    if data.get("code") == 0:
        fields = (
            "id",
            "name",
            "progress",
            "state",
            "download_speed",
            "upload_speed",
            "eta_text",
            "noprogress",
            "nomenu",
        )
        data["changed"] = [{k: row[k] for k in (*fields, "_digest") if k in row} for row in data["changed"]]
        if include_media:
            try:
                add_task_identity(data["changed"])
            except Exception as err:
                log.warn(f"【影视搜索】下载关联失败：{type(err).__name__}")
                return {"msg": "无法关联下载任务"}, 503
        for item in data["changed"]:
            item.pop("_digest", None)
    return result(data, "cursor", "reset", "changed", "removed")


@ui.post("/api/web/downloads/display")
@access(DOWNLOAD)
def download_display():
    ids = request.json.get("ids")
    if not isinstance(ids, list) or len(ids) > 12 or not all(isinstance(i, str) for i in ids):
        return {"msg": "一次最多可读取 12 个任务"}, 400
    return result(WebAction().get_download_display({"ids": ids}), "result")


@ui.post("/api/web/downloads/control")
@access(DOWNLOAD)
def control():
    task_id, operation = request.json.get("id"), request.json.get("operation")
    if (
        not isinstance(task_id, str)
        or not re.fullmatch(r"[\w-]{1,128}", task_id)
        or task_id.lower() == "all"
        or operation not in ("pause", "resume")
    ):
        return {"msg": "请选择一个有效任务"}, 400
    tasks = download_feed.tasks([task_id])
    if (
        not tasks
        or tasks[0].get("nomenu")
        or tasks[0].get("name") != request.json.get("name")
        or (tasks[0].get("state") == "Stoped") != (operation == "resume")
    ):
        return {"msg": "任务已变更，请刷新队列"}, 409
    downloader = Downloader()
    send = downloader.start_torrents if operation == "resume" else downloader.stop_torrents
    if send(ids=task_id) is False:
        return {"msg": "下载器未能执行操作"}, 503
    return {"submitted": True}, 202
