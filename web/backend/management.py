"""Allowlisted settings and operations for the browser UI. Never return raw configuration."""

import hashlib
import html
import json
import os
import re
import shutil
import time
from threading import Lock
from urllib.parse import urlsplit

from flask import g, request
from flask import session as browser_session
from flask_login import current_user
from sqlalchemy import text
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine, _Session
from app.db.models import CONFIGSITE, CONFIGFILTERRULES, CONFIGSYNCPATHS, CUSTOMWORDS
from app.downloader import Downloader
from app.downloader.qbittorrent_storage import download_disks
from app.filter import Filter
from app.helper import DbHelper, MetaHelper, WordsHelper
from app.indexer import Indexer
from app.mediaserver import MediaServer
from app.sites import Sites
from app.utils import SystemUtils
from app.utils.types import IndexerType
from app.viewing_profiles import ViewingProfiles
from config import Config, PT_TRANSFER_INTERVAL
from web.action import WebAction
from web.security import account_key, is_admin, request_user
from version import APP_VERSION

# A dashboard role isn't sufficient to access another group's data.
PERMISSIONS = {
    **dict.fromkeys(("site", "statistics", "brushtask", "sitelist", "userdownloader"), "站点管理"),
    **dict.fromkeys(("downloader", "download_setting", "indexer", "filterrule", "library",
                     "directorysync", "customwords", "subtitle", "notification", "douban", "mdblist"), "系统设置"),
    "tmdbcache": "媒体整理",
    "torrent_remove": "下载管理",
}
ADMIN_ONLY = {"basic", "mediaserver", "users", "trakt", "overview", "activity", "system", "logs", "messages",
              "schedule", "backups"}
CHECKS = {"downloader", "indexer", "mediaserver"}
JOBS = {
    "mediasync": "片库同步", "rssdownload": "RSS 订阅", "subscribe_search_all": "搜索订阅",
    "pttransfer": "下载文件转移", "ptsignin": "站点签到", "douban": "豆瓣同步", "sync": "目录同步",
}
_settings_lock = Lock()
_trakt_sessions = {}


class ManagementError(Exception):
    def __init__(self, message="请求参数无效", status=400):
        super().__init__(message)
        self.status = status


def _allow(section, write):
    if section not in PERMISSIONS and section not in ADMIN_ONLY:
        raise ManagementError("没有此项设置", 404)
    if is_admin():
        return
    if write or section in ADMIN_ONLY or PERMISSIONS[section] not in (current_user.pris or "").split(","):
        raise ManagementError("没有此项管理权限", 403)


def _clean(value):
    """Drop full log messages if they may contain authentication data."""
    s = html.unescape(str(value or ""))
    if re.search(r"(?i)(?:password|passwd|cookie|auth(?:orization)?|secret|passkey|api[_ -]?key|"
                 r"access[_ -]?key|token|bearer|credential|验证码|密钥|密码|令牌|凭据|magnet:)", s):
        return "含敏感字段，内容已隐藏"
    s = re.sub(r"(?i)(?:https?|ftp|wss?)://\S+", "[地址已隐藏]", s)
    s = re.sub(r"(?i)[A-Za-z0-9_+.=-]{30,}", "[已隐藏]", s)
    s = re.sub(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", "[IP]", s)
    return s[:700]


def _host(value):
    try:
        parsed = urlsplit(value if "://" in value else "//" + value)
        return parsed.hostname or ""
    except (ValueError, TypeError):
        return ""


def _row(name, detail="", value="", **extra):
    return {"name": str(name or "未命名"), "detail": str(detail or ""),
            "value": str(value if value is not None else ""), **extra}


def _config(key):
    return Config().get_config(key) or {}


def _paths():
    media = _config("media")
    for key, name in (("movie_path", "电影"), ("tv_path", "剧集"), ("anime_path", "动漫")):
        paths = media.get(key)
        for path in paths if isinstance(paths, list) else [paths]:
            if path and isinstance(path, str):
                yield name, path


def _volumes():
    # Equal capacities can belong to different partitions. Conversely a single
    # partition may be mounted under multiple library directories.
    items = {}
    unavailable = []
    for name, path in _paths():
        try:
            device = os.stat(path).st_dev
            if device not in items:
                usage = shutil.disk_usage(path)
                items[device] = {"path": path, "total": usage.total, "used": usage.used,
                                 "free": usage.free, "kinds": []}
            if name not in items[device]["kinds"]:
                items[device]["kinds"].append(name)
        except OSError:
            unavailable.append(path)
    return list(items.values()), unavailable


def _overview():
    disks, missing = _volumes()
    try:
        counts = WebAction.get_library_mediacount()
    except Exception:
        counts = {}
    sync = _sync_status()
    return {
        "counts": {k: counts.get(k) for k in ("Movie", "Series", "Episodes", "User")},
        "disks": disks, "unavailable": missing,
        "services": [
            _row(_label(_config("media").get("media_server") or "emby"),
                 "最近同步 " + str(sync.get("time") or "暂无记录"), "媒体服务器", target="mediaserver"),
            _row(_label(_config("pt").get("pt_client") or "默认下载器"), "共享队列", "下载管理", target="queue"),
            _row(_label(_config("pt").get("search_indexer") or "索引器"), "资源搜索", "连接测试", target="indexer"),
        ],
        "container": SystemUtils.is_docker(),
    }


def _sync_status():
    try:
        return MediaServer().get_mediasync_status() or {}
    except Exception:
        return {"time": "暂时无法读取"}


def _label(value):
    return {"qbittorrent": "qBittorrent", "transmission": "Transmission", "builtin": "内置索引器",
            "jackett": "Jackett", "prowlarr": "Prowlarr", "jellyfin": "Jellyfin", "plex": "Plex",
            "emby": "Emby"}.get(value.lower(), value)


def _storage():
    response = WebAction().action("qbittorrent_storage", {})
    if response.get("code") != 0:
        return {"unavailable": True}
    return {"active": response["active"], "version": _version(response["path"]),
            "disks": [{"name": d["name"], "free": d.get("free_bytes")} for d in response["disks"]]}


def _services():
    from app.scheduler import Scheduler
    pt = _config("pt")
    every = _config("media").get("mediasync_interval") or 0
    schedule = Scheduler().SCHEDULER
    next_run = {}
    if schedule and schedule.running:
        for job in schedule.get_jobs():
            date = getattr(job, "next_run_time", None)
            if date:
                next_run.setdefault(job.func.__name__, date.strftime("%m-%d %H:%M"))

    def interval(value, unit="小时", low=1):
        try:
            n = int(float(value or 0))
        except (ValueError, TypeError):
            return "未设置"
        return f"每 {max(n, low)} {unit}" if n else "未设置"
    data = {
        "interval": every,
        "rows": [
            _row(JOBS["mediasync"], interval(every), id="mediasync"),
            _row(JOBS["rssdownload"], interval(pt.get("pt_check_interval"), "秒", 300), id="rssdownload"),
            _row(JOBS["subscribe_search_all"], interval(pt.get("search_rss_interval"), low=6),
                 id="subscribe_search_all"),
            _row(JOBS["pttransfer"], interval(PT_TRANSFER_INTERVAL if pt.get("pt_monitor") else 0, "秒"),
                 id="pttransfer"),
            _row(JOBS["ptsignin"], pt.get("ptsignin_cron") or "未设置", id="ptsignin"),
            _row(JOBS["douban"], interval(_config("douban").get("interval")), id="douban"),
            _row(JOBS["sync"], "已启用的监控目录", id="sync"),
        ],
    }
    names = {"mediasync": "sync_mediaserver", "pttransfer": "transfer",
             "ptsignin": "signin", "douban": "sync", "sync": "transfer_mon_files"}
    for row in data["rows"]:
        item = row["id"]
        when = next_run.get(names.get(item, item))
        if when and item != "sync":
            row["detail"] += " · 下次 " + when
    return data


def _users():
    profiles = ViewingProfiles()
    assignments = profiles.assignments()
    users = [(current_user.account_key, current_user.username, "管理员")]
    users.extend((u.ACCOUNT_KEY, u.NAME, u.PRIS) for u in DbHelper().get_users() if u.ACCOUNT_KEY)
    return {"kind": profiles.kind, "server": profiles.server, "choices": profiles.users(),
            "rows": [_row(name, rights or "未授权", assignments.get(key, ""), id=key)
                     for key, name, rights in users]}


def _version(*values):
    return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()[:24]


def _site_row(s):
    uses = s.INCLUDE or ""
    enabled = "D" in uses and bool(s.RSSURL)
    return _row(s.NAME, _host(s.SIGNURL or s.RSSURL or ""), "订阅中" if enabled else "未订阅",
                id=s.ID, enabled=enabled, priority=s.PRI or "0", hasFeed=bool(s.RSSURL),
                version=_version(s.NAME, s.PRI, s.INCLUDE, bool(s.RSSURL)))


def _rule_row(r, group):
    return _row(r.ROLE_NAME, group, "优先级 " + str(r.PRIORITY or 0), id=r.ID,
                priority=r.PRIORITY or "0", group=r.GROUP_ID, include=r.INCLUDE or "", exclude=r.EXCLUDE or "",
                version=_version(r.GROUP_ID, r.ROLE_NAME, r.PRIORITY, r.INCLUDE, r.EXCLUDE))


def _catalog(db, section):
    if section == "site":
        return {"rows": [_site_row(s) for s in db.query(CONFIGSITE).order_by(CONFIGSITE.ID)]}
    if section == "filterrule":
        groups = Filter().get_rule_groups()
        labels = {str(g["id"]): g["name"] for g in groups}
        return {"groups": [{"id": str(g["id"]), "name": g["name"], "default": g["default"] == "Y"}
                           for g in groups],
                "rows": [_rule_row(r, labels.get(str(r.GROUP_ID), "")) for r in db.query(CONFIGFILTERRULES)]}
    if section == "customwords":
        return {"rows": [_row(w.REPLACED or w.FRONT or w.HELP, w.REPLACE or w.BACK or "",
                              "已启用" if w.ENABLED else "已停用", id=w.ID, enabled=bool(w.ENABLED),
                              version=_version(w.REPLACED, w.REPLACE, w.ENABLED, w.GROUP_ID))
                         for w in db.query(CUSTOMWORDS).order_by(CUSTOMWORDS.ID)]}
    modes = {"link": "硬链接", "copy": "复制", "move": "移动", "softlink": "软链接"}
    return {"rows": [_row(d.SOURCE, d.DEST or "按媒体库配置", modes.get(d.MODE, d.MODE),
                          id=d.ID, enabled=bool(d.ENABLED),
                          rename=bool(d.RENAME), version=_version(d.SOURCE, d.DEST, d.MODE, d.ENABLED, d.RENAME))
                     for d in db.query(CONFIGSYNCPATHS).order_by(CONFIGSYNCPATHS.ID)]}


def _resource_list():
    from web.backend.site_actions import listing
    return listing(request.args.get("site",""),min(500,max(0,request.args.get("page",0,type=int))),
                   request.args.get("q","")[:120])


def _read(section):
    if section == "system":
        return {"version": APP_VERSION, "platform": SystemUtils.get_system().value,
                "restart": SystemUtils.is_docker() or SystemUtils.is_synology()}
    if section == "overview":
        return _overview()
    if section == "logs":
        with log.lock:
            entries = list(log.LOG_QUEUE)
        return {"rows": [_row(_clean(r.get("source")), _clean(r.get("text")), r.get("time"),
                              level=r.get("level")) for r in reversed(entries)]}
    if section == "activity":
        return {"rows": [_row("播放" if r.get("type") == "PL" else "登录", _clean(r.get("event")), r.get("date"))
                         for r in WebAction.get_library_playhistory().get("result") or []
                         if r.get("type") in ("PL", "LG")]}
    if section == "messages":
        from app.message.message_center import MessageCenter
        entries = MessageCenter().get_system_messages(num=50)
        return {"rows": [_row(_clean(r.get("title")), _clean(re.sub("<[^>]+>", "", r.get("content") or "")),
                              r.get("time"), level=r.get("level")) for r in entries]}
    if section == "schedule":
        return _services()
    if section == "backups":
        from web.backend.management_backup import archives, pending
        return {"rows": archives(), 'scheduled':pending().is_file()}
    if section == "users":
        return _users()
    if section in ("site", "filterrule", "customwords", "directorysync"):
        with Session(_Engine) as db:
            return _catalog(db, section)
    if section == "statistics":
        from web.backend.site_actions import history
        return history()
    if section == "sitelist":
        return _resource_list()
    if section == "brushtask":
        return {"rows": [_row(t.NAME, f"已下载 {t.DOWNLOAD_COUNT or 0} 个任务 · {t.DOWNLOADER or '默认下载器'}",
                              "已启用" if t.STATE == "Y" else "已停用")
                         for t in DbHelper().get_brushtasks()]}
    if section == "userdownloader":
        return {"rows": [_row(r.NAME, r.TYPE) for r in DbHelper().get_user_downloaders()]}
    if section == "torrent_remove":
        return {"rows": [_row(t.NAME, t.DOWNLOADER or "默认下载器", "启用" if t.ENABLED else "停用")
                         for t in DbHelper().get_torrent_remove_tasks()]}
    if section == "download_setting":
        dl = Downloader()
        default = str(dl.get_default_download_setting())
        return {"rows": [_row(d["name"], _label(d.get("downloader") or dl.get_default_client_type().value),
                              "默认" if str(k) == default else "", id=str(k), enabled=str(k) == default)
                         for k, d in dl.get_download_setting().items()]}
    if section == "library":
        rows = []
        for name, path in _paths():
            usable = os.path.isdir(path) and os.access(path, os.R_OK | os.X_OK)
            value = "可写" if usable and os.access(path, os.W_OK) else "只读" if usable else "不可用"
            rows.append(_row(name, path, value))
        return {"rows": rows}
    if section == "indexer":
        kind = Indexer().get_client_type()
        return {"rows": [_row("内置索引器" if kind == IndexerType.BUILTIN else
                              kind.value if kind else "未选择索引器", "当前索引器")]}
    if section == "downloader":
        dl = Downloader()
        rows = [_row(_label(dl.get_default_client_type().value), "默认下载器")]
        rows += [_row("下载目录", path) for path in sorted(set(dl.get_download_dirs() or [])) if path]
        if (is_admin() and _config("pt").get("pt_client") == "qbittorrent" and download_disks(Config().get_config())):
            return {"rows": rows, "storage": _storage()}
        return {"rows": rows}
    if section == "mediaserver":
        server = MediaServer()
        kind = server.get_type()
        data = _sync_status()
        return {"rows": [_row(kind.value if kind else "未配置", "最近同步", data.get("time") or "暂无记录")]}
    if section == "tmdbcache":
        from web.backend.management_cache import listing
        return listing(MetaHelper(), request.args.get("q", "")[:100], is_admin())
    if section == "notification":
        return {"rows": [_row(m.NAME, m.TYPE, "已启用" if m.ENABLED else "已停用", id=m.ID)
                         for m in DbHelper().get_message_client()]}
    if section == "trakt":
        state = trakt_status()
        label = "已授权" if state["connected"] else "需重新授权" if state["partial"] else "未授权"
        return {"rows": [_row("Trakt", "设备授权", label)], **state}
    if section == "subtitle":
        cfg = _config("subtitle")
        return {"rows": [_row("字幕服务", "当前渠道", cfg.get("server") or "未设置"),
                         _row("Assrt", "访问凭据", "已配置" if (cfg.get("assrt") or {}).get("token") else "未配置")]}
    if section == "douban":
        value = _config("douban").get("interval")
        return {"rows": [_row("豆瓣同步", "检查间隔", f"{value} 小时" if value else "未设置")]}
    if section == "mdblist":
        from app.media.ratings import mdblist_key
        configured = mdblist_key({key: _config(key) for key in ("ratings", "mdblist", "app")})
        return {"rows": [_row("MDBList", "评分来源", "已配置" if configured else "未配置")]}
    return {"rows": []}


def _positive(value):
    if type(value) is not int or not 0 < value < 2**63:
        raise ManagementError()
    return value


def _text(data, key, n=240, required=True):
    value = data.get(key)
    if not isinstance(value, str) or len(value) > n or (required and not value.strip()):
        raise ManagementError("请检查输入内容")
    return value.strip()


def _assert_done(result):
    if result.get("code") != 0:
        raise ManagementError("服务未能完成操作，请核对配置后重试", 503)


def _bulk_update(section, body):
    """Recheck each selected record and commit the whole batch or none of it."""
    selected = body.get("rows")
    if (not isinstance(selected, list) or not 1 <= len(selected) <= 500
            or not all(isinstance(item, dict) for item in selected)):
        raise ManagementError("请选择 1 至 500 项")
    versions = {_positive(row.get("id")): row.get("version") for row in selected}
    if len(versions) != len(selected):
        raise ManagementError("所选项目重复")
    model = {"site": CONFIGSITE, "filterrule": CONFIGFILTERRULES,
             "customwords": CUSTOMWORDS, "directorysync": CONFIGSYNCPATHS}[section]
    enabled = body.get("enabled")
    priority = body.get("priority")
    if section in ("site", "filterrule") and priority is not None:
        if type(priority) is not int or not 0 <= priority <= 99:
            raise ManagementError("优先级需为 0 到 99 的整数")
    elif section == "filterrule" or type(enabled) is not bool:
        raise ManagementError()
    elif section == "directorysync" and len(versions) != 1:
        raise ManagementError()
    with Session(_Engine) as db, db.begin():
        db.execute(text("BEGIN IMMEDIATE"))
        current = {r["id"]: r["version"] for r in _catalog(db, section)["rows"]}
        if any(i not in current or current[i] != v for i, v in versions.items()):
            raise ManagementError("所选记录已变化，请刷新后重新选择", 409)
        for item in db.query(model).filter(model.ID.in_(list(versions))):
            if section == "site":
                if priority is not None:
                    item.PRI = str(priority)
                else:
                    if enabled and not item.RSSURL:
                        raise ManagementError("存在未配置 RSS 地址的站点，请先完善站点设置")
                    uses = (item.INCLUDE or "").replace("D", "")
                    item.INCLUDE = uses + ("D" if enabled else "")
            elif section == "filterrule":
                item.PRIORITY = str(priority)
                if "include" in body or "exclude" in body:
                    if len(selected) != 1:
                        raise ManagementError()
                    for field in ("include", "exclude"):
                        pattern = _text(body, field, n=4096, required=False)
                        for line in pattern.splitlines():
                            try:
                                re.compile(line)
                            except (re.error, OverflowError):
                                raise ManagementError("请检查规则中的正则表达式")
                        setattr(item, field.upper(), pattern)
            elif section == "directorysync":
                if enabled:
                    if not os.path.isdir(item.SOURCE):
                        raise ManagementError("来源目录不存在")
                    if db.query(model.ID).filter(model.SOURCE == item.SOURCE, model.ID != item.ID,
                                                 model.ENABLED == 1).first():
                        raise ManagementError("相同来源已有监控，请先停用原规则")
                item.ENABLED = int(enabled)
            else:
                item.ENABLED = int(enabled)
    try:
        # The singleton services below read through a thread-local ORM session.
        # Reusing objects loaded before the isolated transaction returns stale
        # priorities and monitoring states even after init_config().
        if _Session.registry.has() and _Session().get_bind() is _Engine:
            _Session.remove()
        if section == "site":
            Sites().init_config()
        elif section == "filterrule":
            Filter().init_config()
        elif section == "directorysync":
            from app.sync import Sync, restart_monitor
            Sync().init_config()
            restart_monitor()
        else:
            WordsHelper().init_config()
    except Exception as exc:
        raise ManagementError("已保存，但服务重载失败，请核对运行日志", 503) from exc
    return {"message": f"已更新 {len(selected)} 项"}


def _test(section, data):
    if section in CHECKS:
        if section == "mediaserver":
            client = MediaServer().server
        elif section == "downloader":
            client = Downloader().default_client
        else:
            if Indexer().get_client_type() == IndexerType.BUILTIN:
                return {"message": "当前使用内置索引器，请在站点维护中逐一检查连接"}
            client = Indexer().get_client()
        if not client or not client.get_status():
            raise ManagementError("连接失败，请核对已保存的服务设置", 503)
        return {"message": "连接正常"}
    if section == "site":
        sid = _positive(data.get("id"))
        if not Sites().get_sites(siteid=sid):
            raise ManagementError("站点不存在")
        ok, _, duration = Sites().test_connection(sid)
        if not ok:
            raise ManagementError("连接失败，请检查站点设置", 503)
        return {"message": "连接正常 · " + str(duration) + " ms"}
    if section == "notification":
        clients = DbHelper().get_message_client(cid=_positive(data.get("id")))
        if not clients:
            raise ManagementError("通知渠道不存在")
        channel = clients[0]
        _assert_done(WebAction().action("test_message_client", {"type": channel.TYPE, "config": channel.CONFIG}))
        return {"message": "测试通过"}
    if section == "filterrule":
        group = _text(data, "group", 18)
        if not group.isdigit() or not Filter().get_rule_groups(groupid=group):
            raise ManagementError("请先选取过滤规则组")
        size = data.get("size")
        if type(size) not in (float, int) or not 0 <= size <= 100000:
            raise ManagementError("请填写有效大小")
        result = WebAction().action("rule_test", {"title": _text(data, "title"),
                                                   "size": size, "rulegroup": group})
        _assert_done(result)
        return {"message": result["text"] + (f" · 优先级 {result['order']}" if result["flag"] else "")}
    if section == "customwords":
        result = WebAction().action("name_test", {"name": _text(data, "title")})
        _assert_done(result)
        info = result.get("data") or {}
        return {"message": " · ".join(str(info[k]) for k in ("name", "year", "season_episode", "pix")
                                     if info.get(k)) or "未识别"}
    raise ManagementError()


def trakt_status():
    value = _config("trakt")
    access, refresh = bool(value.get("access_token")), bool(value.get("refresh_token"))
    return dict(configured=bool(value.get("client_id")), connected=access and refresh, partial=access != refresh)


def trakt_authorization(action):
    # Only the short user verification code belongs in the browser. The
    # device credential stays in this process for the lifetime of the request flow.
    if hasattr(g, "api_user"):
        # Bind the flow to the authenticated native session, including after token renewal.
        scope = getattr(request_user(), "mobile_session_id", None) or request.headers.get("Authorization")
        channel = "mobile"
    else:
        scope = browser_session.get("_ui_csrf")
        channel = "web"
    if not is_admin() or not scope or not account_key():
        raise ManagementError("仅管理员可管理 Trakt 授权", 403)
    key = (channel, account_key(), hashlib.sha256(scope.encode()).digest())
    if action == "authorize":
        client = _config("trakt").get("client_id")
        if not client:
            raise ManagementError("请先在 Web 管理与设置中配置 Trakt 客户端")
        response = WebAction().action("trakt_device_code", {})
        _assert_done(response)
        auth = response["data"]
        with _settings_lock:
            _trakt_sessions.clear()
            _trakt_sessions[key] = (auth["device_code"], time.monotonic() + int(auth.get("expires_in") or 600), client)
        return {"message": "请在 Trakt 输入设备码，然后返回此处确认", "code": auth["user_code"]}
    if action == "verify":
        with _settings_lock:
            code, expiry, client = _trakt_sessions.get(key, (None, 0, None))
            if not code or time.monotonic() >= expiry or client != _config("trakt").get("client_id"):
                _trakt_sessions.pop(key, None)
                raise ManagementError("请重新获取设备码")
            result = WebAction().action("trakt_device_token", {"device_code": code})
            if result.get("code") != 0:
                raise ManagementError(result.get("retmsg") or "授权未完成", 409)
            _trakt_sessions.pop(key, None)
        return {"message": "Trakt 已授权"}
    if action == "disconnect":
        with _settings_lock:
            _assert_done(WebAction().action("trakt_clear_auth", {}))
            _trakt_sessions.clear()
        return {"message": "已解除 Trakt 授权"}
    raise ManagementError()


def _operate(section, data):
    action = data.get("action")
    if action == "test" and section != "notification":
        return _test(section, data)
    if data.get("confirm") is not True:
        raise ManagementError("请确认操作范围")
    if section == "sitelist" and action == "site-download":
        from web.backend.site_actions import listing

        return listing(_text(data, "site", 100), data.get("page"), data.get("q"), data.get("ids"))
    if section == "statistics" and action == "refresh":
        name = _text(data, "name", 128)
        if not any(r.get("name") == name for r in Sites().get_sites(statistic=True)):
            raise ManagementError("未启用此站统计")
        Sites().get_pt_date(specify_sites=[name], force=True)
        return {"message": "已请求刷新，请核对更新时间"}
    if section == "system" and action == "version":
        from web.backend.web_utils import WebUtils

        upstream, _, ok = WebUtils.get_latest_version()
        if not ok:
            raise ManagementError("无法获取仓库提交信息，请稍后再试", 503)
        return {
            "message": f"当前版本 {APP_VERSION} · main 最新提交 {upstream.split()[-1]}。稳定版以发布页为准。"
        }
    if section == "system" and action == "restart":
        if not (SystemUtils.is_docker() or SystemUtils.is_synology()):
            raise ManagementError("此部署方式请通过服务管理器重启", 409)
        WebAction.restart_server()
        return {"message": "已请求重启，请稍后重新登录并核对运行情况。"}
    if action == "test" and section == "notification":
        return _test(section, data)
    if section in ("site", "filterrule", "customwords", "directorysync") and action == "edit":
        return _bulk_update(section, data)
    if section == "filterrule" and action == "test-draft":
        from web.backend.studio_records import records
        from web.backend.studio_samples import rule

        with Session(_Engine) as db:
            row = db.get(CONFIGFILTERRULES, _positive(data.get("id")))
            if not row or _rule_row(row, "")["version"] != data.get("version"):
                raise ManagementError("规则已变化，请重新选择", 409)
            card = next(c for c in records(db, section) if c["id"] == str(row.ID))
            return rule(db, card, data)
    if section == "downloader" and action == "disk":
        name = _text(data, "disk", 120)
        if name not in download_disks(Config().get_config()):
            raise ManagementError("下载盘配置已变化，请刷新", 409)
        with _settings_lock:
            current = WebAction().action("qbittorrent_storage", {})
            _assert_done(current)
            if _version(current["path"]) != data.get("version"):
                raise ManagementError("当前下载盘已变化，请刷新", 409)
            response = WebAction().action(
                "qbittorrent_storage", {"disk": name, "expected_path": current["path"]}
            )
            if response.get("code") != 0:
                raise ManagementError(_clean(response.get("msg")) or "未能切换下载盘", 409)
        return {"message": "已切换默认下载盘"}
    if section == "download_setting" and action == "default":
        target = _text(data, "id", 20)
        if target not in Downloader().get_download_setting():
            raise ManagementError("下载设置已变化")
        _assert_done(WebAction().action("set_default_download_setting", {"id": target}))
        if str(Downloader().get_default_download_setting()) != target:
            raise ManagementError("下载设置保存失败", 503)
        return {"message": "已更新默认下载设置"}
    if section == "schedule" and action == "run":
        item = _text(data, "id", 30)
        if item not in JOBS:
            raise ManagementError()
        if item == "mediasync":
            _assert_done(WebAction().action("start_mediasync", {}))
        elif WebAction().action("sch", {"item": item}).get("item") != item:
            raise ManagementError("调度未能启动", 503)
        return {"message": f"已提交{JOBS[item]}，请在日志查看结果"}
    if section == "schedule" and action == "interval":
        hours = data.get("hours")
        if type(hours) is not int or not 0 <= hours <= 168:
            raise ManagementError("周期应在 0 至 168 小时之间")
        with _settings_lock:
            if str(_config("media").get("mediasync_interval") or 0) != str(data.get("previous")):
                raise ManagementError("周期已变更，请刷新", 409)
            _assert_done(WebAction().action("update_config", {"media.mediasync_interval": hours}))
        return {"message": "已保存片库同步周期"}
    if section == "tmdbcache" and action in ("modify", "forget", "match-preview", "match-apply"):
        from web.backend.management_cache import update
        return update(MetaHelper(), data)
    if section == "tmdbcache" and action == "clear":
        result = WebAction().action("clear_tmdb_cache", {})
        if result.get("code") != 0 or result.get("msg"):
            raise ManagementError("清理未完成，请检查缓存目录", 503)
        return {"message": "已清理 TMDB 缓存"}
    if section == "trakt":
        return trakt_authorization(action)
    if section == "backups":
        from web.backend.management_backup import create, download, verify

        if action == "create":
            return create()
        if action == "verify":
            return verify(_text(data, "id", 80))
        if action == "prepare":
            from web.backend.management_backup import prepare_restore

            return prepare_restore(_text(data, "id", 80), data.get("checksum"))
        if action == "restore":
            from web.backend.management_backup import schedule

            return schedule(data.get("ticket"))
        if action == "cancel-restore":
            from web.backend.management_backup import pending, _lock

            with _lock:
                pending().unlink(missing_ok=True)
            return {"message": "已撤销恢复"}
        if action == "download":
            return download(_text(data, "id", 80))
    raise ManagementError()


def register(ui, access):
    @ui.post("/api/web/backup-upload")
    @access(binary=True)
    def upload_backup():
        if not is_admin():
            return {"msg": "仅管理员可操作"}, 403
        from web.backend.management_backup import upload

        try:
            return upload(request.stream, request.content_length)
        except ManagementError as exc:
            return {"msg": str(exc)}, exc.status
        except Exception:
            return {"msg": "备份上传失败"}, 400

    @ui.post("/api/web/service-tools")
    @access("服务")
    def service_tools():
        section = request.json.get("section")
        if not isinstance(section, str) or section not in CHECKS:
            return {"msg": "不支持的连接测试"}, 400
        try:
            return _test(section, {})
        except ManagementError as exc:
            return {"msg": str(exc)}, exc.status
        except Exception:
            return {"msg": "服务未响应"}, 503

    @ui.route("/api/web/manage/<section>", methods=["GET", "POST"])
    @access()
    def management(section):
        try:
            write = request.method == "POST"
            if write and section == "sitelist" and request.json.get("action") == "site-download":
                _allow(section, False)
                if not is_admin() and "下载管理" not in (current_user.pris or "").split(","):
                    raise ManagementError("需要下载管理权限", 403)
            else:
                _allow(section, write)
            return _operate(section, request.json) if write else _read(section)
        except ManagementError as exc:
            return {"msg": str(exc)}, exc.status
        except Exception as exc:
            log.warn(f"【管理与设置】{section}：{type(exc).__name__}")
            return {
                "msg": "操作未能确认，请检查服务状态后重试"
                if request.method == "POST"
                else "无法读取该页面，请核对服务状态"
            }, 503
