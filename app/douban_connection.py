"""Account-bound bridge to the single-container, on-demand Douban browser."""
import hashlib
import os
import re
import threading

from app.movie_tickets import TicketError

_lock = threading.Lock()
_browser = None


def call(owner, action, **fields):
    if os.environ.get("ROW9_DOUBAN_ENABLED", "").lower() not in ("1", "true"):
        if action in ("status", "retire"):
            return {"state": "disabled"}
        raise TicketError("服务端未启用豆瓣扫码连接")

    from app.douban_browser import Browser, Unavailable
    from app.douban_sandbox import PROFILES

    global _browser
    profile = hashlib.sha256(owner.encode()).hexdigest()
    try:
        with _lock:
            if _browser is None:
                if action == "retire" and not (PROFILES / profile).exists():
                    return {"state": "disconnected"}
                _browser = Browser.local()
        result = _browser.handle(dict(fields, owner=profile, action=action))
    except Unavailable as error:
        raise TicketError(str(error), 503) from None
    except OSError:
        raise TicketError("无法访问豆瓣登录目录，请检查服务器权限", 503) from None
    if result["state"] == "error":
        raise TicketError(result.get("message") or "豆瓣连接失败")
    return result


def manage(owner, data):
    if data is None:
        return call(owner, "status")
    action = data.get("action")
    if action == "start" and set(data) == {"action"}:
        return call(owner, action)
    if action in ("poll", "cancel", "disconnect"):
        key = "connection" if action == "disconnect" else "attempt"
        value = data.get(key)
        if set(data) == {"action", key} and isinstance(value, str) and re.fullmatch("[a-f0-9]{32}", value):
            return call(owner, action, **{key: value})
    raise TicketError("无效的豆瓣连接操作", 400)
