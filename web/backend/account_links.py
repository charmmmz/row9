"""Account connections shared by the Web and iOS settings screens."""
from flask import request
from sqlalchemy.exc import SQLAlchemyError

from app import douban_connection, douban_personal
from app.activity import ActivityLog
from app.media.ratings import mdblist_key
from app.movie_tickets import TicketError
from app.viewing_profiles import ViewingProfiles
from app.watch_later import REVOKE_PENDING, revoke_stale
from config import Config
from web.backend import douban_wish, management, studio
from web.security import account_key, is_admin


MEDIA = ("jellyfin", "emby")
# The app may replace a service credential, never the destination or the selected provider.
SERVICES = {
    "mdblist": ("mdblist", "ratings", "ratings.mdblist_api_key"),
    "tmdb": ("tmdbcache", "match", "app.rmt_tmdbkey"),
    "assrt": ("subtitle", "assrt", "subtitle.assrt.token"),
}


def _service(cfg, service):
    section, card_id, field = SERVICES[service]
    card = next(c for c in studio.config_list(section, cfg) if c["id"] == card_id)
    key = mdblist_key(cfg) if service == "mdblist" else studio.read_path(cfg, field)
    # Also invalidate an open form when the target or a legacy MDBList key changes.
    version = studio.revision([card["version"], key, studio.read_path(cfg, "laboratory.tmdb_proxy")
                               if service == "tmdb" else None])
    status = {"configured": bool(key), "version": version}
    if service == "assrt":
        status["active"] = studio.read_path(cfg, "subtitle.server") == "assrt"
    return status, card


def _services():
    cfg = Config().get_config()
    return {name: _service(cfg, name)[0] for name in SERVICES}


def _shared():
    wish = douban_wish.snapshot()
    return {
        "services": _services(),
        "wish": {"configured": not wish["warning"], "enabled": wish["preferences"]["enabled"]},
    }


def _credential(data):
    if not is_admin():
        raise management.ManagementError("仅管理员可修改共享服务", 403)
    name, value = data.get("service"), data.get("value")
    if (set(data) != {"action", "confirm", "service", "value", "version"}
            or not isinstance(name, str) or name not in SERVICES or not isinstance(value, str)
            or not value.strip() or any(c.isspace() for c in value.strip())):
        raise management.ManagementError("请检查服务和密钥")
    section, _, field = SERVICES[name]
    with management._settings_lock:
        status, card = _service(Config().get_config(), name)
        if data["version"] != status["version"]:
            raise management.ManagementError("服务配置已更改，请刷新后重试", 409)
        message = studio.save_config(section, card, {"changes": {field: value.strip()}})
        reply = {"services": _services()}
        if message == studio.RELOAD_WARNING:
            reply["warning"] = message
        return reply


def available():
    return is_admin() or ViewingProfiles().kind in MEDIA


def _viewing(profiles, owner):
    revision = profiles.revision(owner)
    current = profiles.assignments() if is_admin() else {}
    try:
        users = profiles.users() if is_admin() else None
        viewer = profiles.resolve(owner, show_name=True, users=users)
    except Exception:
        # Keep other account controls usable while the media server is offline.
        users = {}
        viewer = profiles.resolve(owner, show_name=True, users=users)
    result = dict(viewer.public(), revision=revision)
    if is_admin():
        occupied = {user for account, user in current.items() if account != owner}
        result["current"] = current.get(owner, "")
        result["choices"] = [dict(id=uid, name=name) for uid, name in users.items() if uid not in occupied]
    return result


def _change_viewing(profiles, owner, data):
    action = data.get("action")
    assign = action == "assign"
    if assign and not is_admin():
        raise management.ManagementError("仅管理员可分配观看账号", 403)
    if profiles.kind not in MEDIA:
        raise management.ManagementError("当前媒体服务器不支持观看账号", 409)
    field = "mediaUser" if assign else "enabled"
    if (action not in ("assign", "history") or set(data) != {"action", "confirm", "revision", field}
            or not isinstance(data["revision"], str) or not data["revision"]
            or (assign and not isinstance(data[field], str)) or (not assign and type(data[field]) is not bool)):
        raise management.ManagementError()
    # Only this login may be targeted. Assigning other users stays in Web user administration.
    try:
        change = profiles.assign if assign else profiles.set_enabled
        previous = change(owner, data[field], expected=data["revision"])
    except ValueError as error:
        raise management.ManagementError(str(error), 409) from None
    return {"saved": True, **after_change(profiles, owner, previous)}


def after_change(profiles, owner, previous):
    """Also clean up when the binding changed in user administration or on an older client."""
    warnings = []
    if previous:
        retired = "watched:" + previous
        try:
            douban_connection.call(retired, "retire")
        except TicketError:
            warnings.append("原绑定已失效，豆瓣登录资料清理未完成。")
        try:
            douban_personal.forget(ActivityLog(profiles.engine), retired)
        except SQLAlchemyError:
            warnings.append("原绑定已失效，个人豆瓣缓存清理未完成。")
    if not revoke_stale(profiles, target=owner):
        warnings.append(REVOKE_PENDING)
    return {"warning": " ".join(warnings)} if warnings else {}


def register(ui, access):
    @ui.route("/api/web/account-links", methods=["GET", "POST"])
    @access(mobile="account-links", mobile_methods=("GET", "POST"))
    def account_links():
        owner = account_key()
        if not owner:
            return {"msg": "请使用个人账号登录"}, 403
        try:
            profiles = ViewingProfiles()
            if request.method == "GET":
                return {"media": _viewing(profiles, owner) if profiles.kind in MEDIA else None,
                        "trakt": management.trakt_status() if is_admin() else None,
                        **(_shared() if is_admin() else {})}
            data = request.json
            if data.get("confirm") is not True:
                raise management.ManagementError("请确认操作范围")
            if data.get("action") == "credential":
                return _credential(data)
            if data.get("action") in ("authorize", "verify", "disconnect"):
                if not is_admin():
                    raise management.ManagementError("仅管理员可管理 Trakt 授权", 403)
                if set(data) != {"action", "confirm"}:
                    raise management.ManagementError()
                reply = management.trakt_authorization(data["action"])
                return {"trakt": management.trakt_status(), "userCode": reply.get("code")}
            return _change_viewing(profiles, owner, data)
        except management.ManagementError as error:
            return {"msg": str(error)}, error.status
        except Exception:
            return {"msg": "无法确认关联账号状态，请刷新后核对"}, 503
