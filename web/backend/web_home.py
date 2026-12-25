"""User-scoped launch preferences. Never treat a user-supplied path as a redirect."""

import re
from urllib.parse import parse_qsl, urlencode

from flask import request
from flask_login import current_user
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from app.db.main_db import _Engine
from app.db.models import WebHome
from web.security import account_key

DESTINATIONS = {
    "discover": {"探索"},
    "following": {"订阅管理", "探索"},
    "library": {"我的媒体库"},
    "activity": {"媒体整理", "下载管理", "订阅管理"},
    "manage": {"站点管理", "系统设置", "服务", "下载管理", "媒体整理"},
    "resources": {"资源搜索"},
    "profile": set(),
    "default": set(),
}


# Only the browser's page paths may serve the shell or receive a login redirect.
PAGES = (
    "/", "/discover", "/following", "/library", "/activity", "/activity/issues",
    "/downloads", "/search", "/resources", "/settings", "/manage", "/operations",
    "/files", "/subscriptions", "/upgrade", "/library/subtitles",
)
RESOURCE_ID = re.compile(r"[A-Za-z0-9_-]{1,128}")
# Carry navigation state, never credentials or operation tickets, through the login form.
PAGE_PARAMS = frozenset((
    "added", "calendar", "checked", "client", "customize", "days", "detail", "edit", "editor",
    "episode", "film", "filter", "focus", "from", "group", "history", "id", "ids", "issues",
    "item", "key", "kind", "list", "origin", "page", "pick", "q", "region", "review", "revision",
    "revisions", "season", "section", "source", "status", "subtitles", "tab", "task", "via",
    "view", "weekday", "wish",
))


def login_target(raw):
    path, _, query = raw.partition("?")
    if path not in PAGES and not (
        path.startswith("/resources/") and RESOURCE_ID.fullmatch(path.removeprefix("/resources/"))
    ):
        return "/"
    params = urlencode([(k, v) for k, v in parse_qsl(query, keep_blank_values=True) if k in PAGE_PARAMS])
    return path + ("?" + params if params else "")


def valid_home(name, rights):
    return (
        isinstance(name, str)
        and name in DESTINATIONS
        and (not DESTINATIONS[name] or bool(DESTINATIONS[name] & rights))
    )


def preference(user):
    owner = getattr(user, "account_key", None)
    if not owner:
        return "default"
    try:
        with Session(_Engine) as db:
            item = db.get(WebHome, owner)
            if item and valid_home(item.DESTINATION, set((user.pris or "").split(","))):
                return item.DESTINATION
    except OperationalError:
        # Use the first permitted page until the preferences table is available.
        pass
    return "default"


def register(ui, access, permissions):
    @ui.route("/api/web/home", methods=["GET", "POST"])
    @access()
    def web_home():
        owner = account_key()
        if not owner:
            return {"msg": "请重新登录"}, 401
        if request.method == "GET":
            return {"home": preference(current_user)}
        choice = request.json.get("home")
        if not valid_home(choice, permissions(current_user)):
            return {"msg": "该账号无法打开所选页面"}, 400
        with Session(_Engine) as db, db.begin():
            db.merge(WebHome(ACCOUNT=owner, DESTINATION=choice))
        return {"home": choice}
