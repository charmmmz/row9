"""Typed, allowlisted fields for Row 9 administration. No arbitrary config paths."""

import hashlib
import hmac
import ipaddress
import json
import os
import re
from copy import deepcopy
from pathlib import Path
from urllib.parse import urlsplit

from flask import request, current_app
from sqlalchemy import text
from sqlalchemy.orm import Session
from werkzeug.security import generate_password_hash

from app.db.main_db import _Engine, _Session
from app.db.models import (
    CONFIGUSERS,
    DiscoveryOption,
    ResourceScorePreference,
    ResourceTitlePreference,
    ViewingProfile,
    WebHome,
)
from config import Config
from web.backend.management import ManagementError, _settings_lock
from web.security import is_admin


def field(key, label, kind="text", options=None, required=False, **extra):
    result = dict(key=key, label=label, kind=kind, required=required, **extra)
    if options is not None:
        result["kind"] = "multi" if kind == "multi" else "select"
        result["options"] = options if isinstance(options, dict) else {x: x for x in options}
    return result


def group(prefix, *rows):
    return [field(prefix + "." + key, label, *rest) for key, label, *rest in rows]


SERVERS = {"jellyfin": "Jellyfin", "emby": "Emby", "plex": "Plex", "clouddrive": "CloudDrive"}
DOWNLOADERS = {"qbittorrent": "qBittorrent", "transmission": "Transmission", "aria2": "Aria2"}
INDEXERS = {"jackett": "Jackett", "prowlarr": "Prowlarr", "builtin": "内置索引器"}
SUBTITLES = {"assrt": "Assrt", "opensubtitles": "OpenSubtitles", "chinesesubfinder": "ChineseSubFinder"}
CHANNELS = {
    "mediaserver": ("media.media_server", SERVERS),
    "indexer": ("pt.search_indexer", INDEXERS),
    "downloader": ("pt.pt_client", DOWNLOADERS),
    "subtitle": ("subtitle.server", SUBTITLES),
}
AUTH = ("api_key", "API Key", "secret")
HOST = ("host", "服务器地址", "url")
WEB_HOST = ("web_host", "Web 外部地址", "url")
PROFILES = {
    "jellyfin": group("jellyfin", HOST, WEB_HOST, AUTH),
    "emby": group("emby", HOST, WEB_HOST, AUTH),
    "clouddrive": group("clouddrive", ("movie_path", "电影挂载目录", "paths"),
                        ("tv_path", "剧集与动漫挂载目录", "paths"),
                        ("auto_writeback", "自动写回 NFO 和图片", "switch")),
    "plex": group(
        "plex",
        HOST,
        ("servername", "服务器名称"),
        ("token", "Token", "secret"),
        ("username", "用户名"),
        ("password", "密码", "secret"),
    ),
    "jackett": group(
        "jackett",
        HOST,
        AUTH,
        ("password", "管理密码", "secret"),
        ("search_threads", "并发线程", "count"),
        ("search_timeout", "超时 · 秒", "count"),
    ),
    "prowlarr": group(
        "prowlarr",
        HOST,
        AUTH,
        ("search_threads", "并发线程", "count"),
        ("search_timeout", "超时 · 秒", "count"),
    ),
    "builtin": group("pt", ("site_search_result_num", "单站结果上限", "count")),
    "qbittorrent": group(
        "qbittorrent",
        ("qbhost", "服务器地址", "host"),
        ("qbport", "端口", "port"),
        ("qbusername", "用户名"),
        ("qbpassword", "密码", "secret"),
        ("auto_management", "自动管理", "switch"),
        ("force_upload", "强制做种", "switch"),
    ),
    "transmission": group(
        "transmission",
        ("trhost", "服务器地址", "host"),
        ("trport", "端口", "port"),
        ("trusername", "用户名"),
        ("trpassword", "密码", "secret"),
    ),
    "aria2": group("aria2", ("host", "地址", "host"), ("port", "端口", "port"), ("secret", "密钥", "secret")),
    "assrt": group("subtitle.assrt", ("token", "API Token", "secret"), ("base_url", "API 地址", "url")),
    "opensubtitles": group("subtitle.opensubtitles", ("enable", "启用 OpenSubtitles", "switch")),
    "chinesesubfinder": group(
        "subtitle.chinesesubfinder",
        HOST,
        AUTH,
        ("local_path", "本地目录", "path"),
        ("remote_path", "远程目录", "path"),
    ),
}
CONFIG = {
    "basic": [
        (
            "network",
            "网络与证书",
            group(
                "app",
                ("web_port", "Web 端口", "port"),
                ("proxies", "出站代理", "proxy"),
                ("ssl_cert", "证书路径", "path"),
                ("ssl_key", "私钥路径", "path"),
                ("user_agent", "User-Agent"),
                ("wallpaper", "壁纸", "text", {"themoviedb": "TMDB", "bing": "Bing"}),
            ),
        ),
        (
            "logs",
            "日志与接口",
            group(
                "app",
                ("logtype", "日志输出", "text", {"console": "控制台", "file": "文件", "server": "日志中心"}),
                ("loglevel", "日志级别", "text", ["DEBUG", "INFO", "WARNING", "ERROR"]),
                ("logpath", "日志路径"),
                ("logserver", "日志中心地址"),
            )
            + [field("security.api_key", "API 密钥", "secret")],
        ),
        (
            "webhook",
            "Webhook 来源",
            [
                field(f"security.{k}_webhook_allow_ip.ipv{v}", f"{n} · IPv{v}", f"ip{v}")
                for k, n in [
                    ("media_server", "媒体服务器"),
                    ("telegram", "Telegram"),
                    ("synology", "Synology"),
                ]
                for v in (4, 6)
            ],
        ),
        (
            "schedule",
            "服务调度",
            group(
                "pt",
                ("ptsignin_cron", "签到时间或 Cron"),
                ("pt_check_interval", "订阅 RSS · 秒", "int"),
                ("search_rss_interval", "订阅搜索 · 小时", "int"),
                ("pt_monitor", "下载完成自动整理", "switch"),
                ("pt_monitor_only", "只管理本应用添加的任务", "switch"),
            )
            + [
                field("media.mediasync_interval", "片库同步 · 小时", "int"),
                field("douban.interval", "豆瓣同步 · 小时", "int"),
            ],
        ),
    ],
    "tmdbcache": [
        (
            "match",
            "匹配与分类",
            group(
                "app",
                ("rmt_tmdbkey", "TMDB API Key", "secret"),
                ("tmdb_domain", "TMDB 域名", "host"),
                ("tmdb_language", "资料语言", "text", ["zh-CN", "zh-TW", "en-US", "ja-JP"]),
                ("rmt_match_mode", "匹配模式", "text", {"strict": "严格", "normal": "普通"}),
            )
            + group("media", ("category", "二级分类策略"), ("nfo_poster", "刮削元数据及图片", "switch")),
        ),
        (
            "metadata",
            "元数据",
            [
                field(f"scraper_nfo.{kind}.{k}", n + " · " + label, "switch")
                for kind, n in (("movie", "电影"), ("tv", "剧集"))
                for k, label in [
                    ("basic", "基本资料"),
                    ("credits", "演职员"),
                    ("credits_chinese", "中文演职员名"),
                    *(
                        [
                            ("season_basic", "季资料"),
                            ("episode_basic", "分集资料"),
                            ("episode_credits", "分集演职员"),
                        ]
                        if kind == "tv"
                        else []
                    ),
                ]
            ],
        ),
        (
            "pictures",
            "图片",
            [
                field(f"scraper_pic.{kind}.{k}", n + " · " + label, "switch")
                for kind, n in (("movie", "电影"), ("tv", "剧集"))
                for k, label in [
                    ("poster", "海报"),
                    ("backdrop", "背景图"),
                    ("background", "背景"),
                    ("logo", "标志"),
                    ("banner", "横幅"),
                    ("thumb", "缩略图"),
                    *(
                        [
                            ("season_poster", "季海报"),
                            ("season_banner", "季横幅"),
                            ("season_thumb", "季缩略图"),
                            ("episode_thumb", "分集缩略图"),
                            ("clearart", "透明图"),
                        ]
                        if kind == "tv"
                        else [("disc", "光盘")]
                    ),
                ]
            ],
        ),
    ],
    "douban": [
        (
            "douban",
            "豆瓣",
            group(
                "douban",
                ("users", "用户 ID · 逗号分隔", "list"),
                ("cookie", "Cookie", "secret"),
                ("days", "同步范围 · 天", "int"),
                ("interval", "同步间隔 · 小时", "int"),
                ("types", "同步列表"),
                ("auto_search", "自动搜索并下载", "switch"),
                ("auto_rss", "自动添加追更", "switch"),
            ),
        )
    ],
    "trakt": [
        (
            "trakt",
            "Trakt",
            group(
                "trakt",
                ("client_id", "Client ID"),
                ("client_secret", "Client Secret", "secret"),
                ("redirect_uri", "回调地址"),
            ),
        )
    ],
    "mdblist": [("ratings", "MDBList", group("ratings", ("mdblist_api_key", "API Key", "secret")))],
    "library": [
        (
            "paths",
            "片库目录",
            group(
                "media",
                ("movie_path", "电影", "paths"),
                ("tv_path", "电视剧", "paths"),
                ("anime_path", "动漫", "paths"),
                ("unknown_path", "未识别", "paths"),
            ),
        ),
        (
            "rename",
            "整理规则",
            group(
                "media",
                ("movie_name_format", "电影重命名格式"),
                ("tv_name_format", "剧集重命名格式"),
                ("min_filesize", "最小文件 · MB", "int"),
                ("ignored_paths", "路径忽略词", "list"),
                ("ignored_files", "文件名忽略词", "list"),
                ("refresh_mediaserver", "实时刷新片库", "switch"),
            )
            + [
                field(
                    "pt.rmt_mode",
                    "默认整理方式",
                    options={"link": "硬链接", "copy": "复制", "softlink": "软链接", "move": "移动"},
                )
            ],
        ),
    ],
}
for section, (key, clients) in CHANNELS.items():
    CONFIG[section] = [
        (service, name, [field(key, "当前服务", options=clients)] + PROFILES[service])
        for service, name in clients.items()
    ]
# TRAWL is a separate service. It cannot be selected as pt.search_indexer.
CONFIG["indexer"].append((
    "trawl", "TRAWL",
    group("trawl", HOST, ("web_host", "面板地址", "url"), ("token", "面板令牌", "secret")),
))


def read_path(cfg, name):
    for part in name.split("."):
        cfg = cfg.get(part) if isinstance(cfg, dict) else None
    return cfg


def assign(cfg, name, value):
    *parts, last = name.split(".")
    for part in parts:
        if cfg.get(part) is None:
            cfg[part] = {}
        if not isinstance(cfg[part], dict):
            raise ManagementError("现有设置结构不兼容")
        cfg = cfg[part]
    cfg[last] = value


def revision(obj):
    data = json.dumps(obj, sort_keys=True, ensure_ascii=False, default=str).encode()
    return hmac.new(str(current_app.secret_key).encode(), data, hashlib.sha256).hexdigest()[:32]


def clean(f, v):
    kind = f["kind"]
    error = ManagementError("请检查「" + f["label"] + "」")
    if f["key"] == "trawl.token" and v is False:
        return None
    if kind == "proxy" and v is False:
        return {}
    if kind == "switch":
        if type(v) != bool:
            raise error
        return v
    if kind == "multi":
        if not isinstance(v, list) or not all(isinstance(x, str) and x in f["options"] for x in v):
            raise error
        return list(dict.fromkeys(v))
    if not isinstance(v, str) or len(v) > 4096 or "\0" in v:
        raise error
    if kind != "secret":
        v = v.strip()
    if not v and (f["required"] or kind in ("secret", "port", "proxy")):
        raise error
    if kind == "select" and v not in f["options"]:
        raise error
    if kind in ("int", "port", "count", "float"):
        if not re.fullmatch(r"\d{1,10}(\.\d{1,4})?" if kind == "float" else r"\d{1,10}", v):
            raise error
        n = float(v) if kind == "float" else int(v)
        if not int(kind in ("port", "count")) <= n <= {"port": 65535, "count": 300}.get(kind, 2**31 - 1):
            raise error
        return n
    if kind in ("path", "paths", "list"):
        items = [x.strip() for x in (v.split(",") if kind == "list" else v.splitlines()) if x.strip()]
        if kind != "list" and any(
            not os.path.isabs(x) or ".." in Path(x).parts or Path(x).parent == Path(x) for x in items
        ):
            raise error
        if kind == "path":
            if len(items) > 1:
                raise error
            return v
        return list(dict.fromkeys(items))
    if kind in ("ip4", "ip6"):
        try:
            if any(
                ipaddress.ip_network(x.strip(), strict=False).version != int(kind[-1]) for x in v.split(",")
            ):
                raise error
        except ValueError:
            raise error
    if v and kind in ("host", "url", "proxy"):
        try:
            u = urlsplit(v if "://" in v else "http://" + v)
            if (
                not u.hostname
                or u.scheme not in ("http", "https")
                or u.username is not None
                or u.query
                or u.fragment
            ):
                raise error
            if re.search(r"[^\w.:\[\]/%~-]", v) or u.port == 0:
                raise error
        except ValueError:
            raise error
        if kind == "proxy":
            return {"http": u.geturl(), "https": u.geturl()}
    return v


def payload(fields, values, identity):
    fields = deepcopy(fields)
    result = {}
    for f in fields:
        k, kind = f["key"], f["kind"]
        v = values.get(k)
        if v is None:
            v = f.get("default")
        if kind in ("secret", "proxy"):
            f["configured"] = bool(v and (not isinstance(v, dict) or any(v.values())))
            v = ""
        elif kind == "switch":
            v = v in (True, 1, "1", "Y", "true")
        elif kind == "multi":
            v = v if isinstance(v, list) else []
        elif isinstance(v, list):
            v = ("\n" if kind == "paths" else ",").join(map(str, v))
        else:
            v = str(v) if v is not None else ""
        result[k] = v
    return dict(fields=fields, values=result, version=revision([identity, values]))


def changes(fields, data, creating=False):
    submitted = data.get("changes")
    if not isinstance(submitted, dict) or set(submitted) - {f["key"] for f in fields}:
        raise ManagementError("提交的设置无效")
    values = {}
    for f in fields:
        k = f["key"]
        if k in submitted:
            values[k] = clean(f, submitted[k])
        elif creating and f.get("required"):
            raise ManagementError("请填写「" + f["label"] + "」")
        elif creating and "default" in f:
            values[k] = f["default"]
    return values


def config_list(section, cfg):
    return [
        dict(
            id=name,
            title=label,
            **payload(fields, {f["key"]: read_path(cfg, f["key"]) for f in fields}, [section, name]),
        )
        for name, label, fields in CONFIG.get(section, [])
    ]


def config_changes(section, card, body):
    patch = changes(card["fields"], body)
    if section in CHANNELS:
        service_key = CHANNELS[section][0]
        if service_key in patch and patch[service_key] != card["id"]:
            raise ManagementError("请先打开要启用的服务")
    if section == "mediaserver" or card["id"] == "trawl":
        host = card["id"] + ".host"
        # Match the viewing profile identity. An unchanged host in a full form
        # submission must not force a credential change for a Web link edit.
        if host in patch and patch[host].rstrip("/") == card["values"][host].strip().rstrip("/"):
            del patch[host]
    moved = any(k.endswith(("host", "port", "base_url")) and not k.endswith("web_host") for k in patch)
    if (section in CHANNELS and moved) or "app.tmdb_domain" in patch:
        for f in card["fields"]:
            if f.get("configured") and f["kind"] == "secret" and f["key"] not in patch:
                if section == "mediaserver" and card["id"] in ("jellyfin", "emby"):
                    raise ManagementError("更换服务器地址需重新填写 API Key。只改影片链接，请保留服务器地址，填写「Web 外部地址」。")
                if card["id"] == "trawl":
                    raise ManagementError("更换 TRAWL 服务地址时，请重新填写或移除面板令牌")
                raise ManagementError("更换地址时需重新填写凭据，避免将原密钥发送到新地址")
    if section == "indexer" and card["id"] == "trawl":
        from web.backend.studio_checks import validate_trawl

        validate_trawl({**card["values"], **patch})
    return patch


def save_config(section, card, body):
    from app.downloader import Downloader
    from app.indexer import Indexer
    from app.mediaserver import MediaServer
    from app.subtitle import Subtitle

    cfg = deepcopy(Config().get_config())
    patch = config_changes(section, card, body)
    if not patch:
        raise ManagementError("没有要提交的修改")
    for k, v in patch.items():
        if k == "douban.types" and v and set(v.split(",")) - {"do", "wish", "collect"}:
            raise ManagementError("豆瓣同步状态无效")
        if k == "pt.ptsignin_cron" and v and not re.fullmatch(r"(?:[01]?\d|2[0-3]):[0-5]\d", v):
            from apscheduler.triggers.cron import CronTrigger

            try:
                CronTrigger.from_crontab(v)
            except ValueError:
                raise ManagementError("请使用 HH:MM 或五段 Cron 表达式")
        if k.endswith("_path") and isinstance(v, list):
            for path in set(v) - set(read_path(cfg, k) or []):
                if not os.path.isdir(path):
                    raise ManagementError("新增目录不存在或不可访问")
        if k in ("app.ssl_cert", "app.ssl_key") and v and not os.path.isfile(v):
            raise ManagementError("找不到指定的证书或私钥")
        assign(cfg, k, v)
    if (section == "mediaserver" and card["id"] == "clouddrive"
            and patch != {"clouddrive.auto_writeback": False}):
        from web.backend.studio_checks import check_clouddrive

        check_clouddrive(cfg.get("clouddrive") or {})
    if section == "trakt" and "trakt.client_id" in patch:
        for k in ("access_token", "refresh_token", "expires_at"):
            cfg["trakt"].pop(k, None)
    if section == "basic" and bool(read_path(cfg, "app.ssl_cert")) != bool(read_path(cfg, "app.ssl_key")):
        raise ManagementError("请同时配置证书与私钥")
    Config().save_config(cfg)
    if section == "indexer" and card["id"] == "trawl":
        if "trawl.host" in patch and read_path(cfg, "trawl.render_proxy.enabled") is True:
            return "TRAWL 设置已保存。请重启 Row 9，让内网渲染代理使用新地址。"
        return "TRAWL 设置已保存。当前索引器和搜索路径保持不变。"
    refresh = {"downloader": Downloader, "indexer": Indexer, "mediaserver": MediaServer, "subtitle": Subtitle}
    if section in refresh:
        try:
            client = refresh[section]()
            if section == "downloader":
                from app.conf import ModuleConf

                client.refresh_client(ModuleConf.DOWNLOADER_DICT[card["id"]])
            client.init_config()
        except Exception:
            return "已保存。服务重载失败，请检查连接并在合适时重启。"
    if section == "mediaserver" and set(patch) == {card["id"] + ".web_host"}:
        return "影片网页链接已更新。后台连接和观看账号绑定未变。"
    if section == "mediaserver" and card["id"] == "clouddrive":
        if patch == {"clouddrive.auto_writeback": False}:
            return "自动写回已关闭。网盘中的已有文件保持不变。"
        active = read_path(cfg, "media.media_server") == "clouddrive"
        return "CloudDrive 设置已保存。" + ("可在片库手动同步。" if active else "")
    return "已保存。系统、调度及后台服务参数可能需要重启后生效。"


RIGHTS = [
    "我的媒体库",
    "探索",
    "资源搜索",
    "订阅管理",
    "下载管理",
    "媒体整理",
    "站点管理",
    "服务",
    "系统设置",
]


def account_list(db):
    users = db.query(CONFIGUSERS).order_by(CONFIGUSERS.ID).all()
    result = []
    for user in [None, *users]:
        if user and not user.ACCOUNT_KEY:
            continue
        fields = (
            [field("name", "用户名", required=True), field("password", "登录密码", "secret", required=True)]
            if not user
            else []
        )
        fields.append(field("rights", "功能权限", "multi", RIGHTS, default=["我的媒体库", "探索"]))
        key = user.ACCOUNT_KEY if user else "new"
        values = {"rights": (user.PRIS or "").split(",") if user and user.PRIS else []} if user else {}
        result.append(
            dict(
                id=key,
                title=user.NAME if user else "新增用户",
                remove=bool(user),
                **payload(fields, values, [key, user.NAME if user else None]),
            )
        )
    return result


def edit_account(db, card, body):
    key = card["id"]
    if key == "new":
        patch = changes(card["fields"], body, True)
        name = patch["name"]
        if (
            not re.fullmatch(r"[\w.@-]{1,64}", name)
            or len(patch["password"]) < 8
            or name.casefold() == str(Config().get_config("app").get("login_user") or "admin").casefold()
            or any(r.NAME.casefold() == name.casefold() for r in db.query(CONFIGUSERS.NAME))
        ):
            raise ManagementError("请使用未占用的用户名和至少 8 位密码")
        db.add(
            CONFIGUSERS(
                NAME=name, PASSWORD=generate_password_hash(patch["password"]), PRIS=",".join(patch["rights"])
            )
        )
        return "已新增账号。默认未绑定观看账号。"
    user = db.query(CONFIGUSERS).filter_by(ACCOUNT_KEY=key).one()
    if body["action"] == "remove":
        for model in (
            WebHome,
            ViewingProfile,
            ResourceTitlePreference,
            ResourceScorePreference,
            DiscoveryOption,
        ):
            db.query(model).filter_by(ACCOUNT=key).delete()
        db.delete(user)
        return "已移除账号，媒体文件已保留。"
    patch = changes(card["fields"], body)
    if "rights" not in patch:
        raise ManagementError("请核对权限")
    required = {"探索", "我的媒体库"}
    if required.issubset((user.PRIS or "").split(",")) and not required.issubset(patch["rights"]):
        from app.watch_later import retire_binding
        retire_binding(db, key)
    user.PRIS = ",".join(patch["rights"])
    return "权限已更新"


def disks(cfg):
    from app.downloader.qbittorrent_storage import download_disks

    items = download_disks(cfg)
    fields = [
        field("name", "磁盘名称", required=True),
        field("qb", "下载器目录", "path", required=True),
        field("nas", "Row 9 目录", "path", required=True),
    ]
    return [dict(id="new", title="新增下载盘", create=True, **payload(fields, {}, list(items)))] + [
        dict(id=revision(k), title=k, remove=True, **payload(fields[1:], v, k)) for k, v in items.items()
    ]


def save_disk(body, card):
    from app.downloader.qbittorrent_storage import download_disks

    cfg = deepcopy(Config().get_config())
    current = download_disks(cfg)
    if not cfg.get("qbittorrent"):
        cfg["qbittorrent"] = {}
    if not cfg["qbittorrent"].get("download_disks"):
        cfg["qbittorrent"]["download_disks"] = {}
    items = cfg["qbittorrent"]["download_disks"]
    if body["action"] == "remove":
        del items[card["title"]]
    else:
        diff = changes(card["fields"], body, card.get("create"))
        key = diff.pop("name", card["title"])
        if card.get("create") and key in items:
            raise ManagementError("磁盘名称重复")
        item = items.setdefault(key, {})
        item.update(diff)
        if any(k != key and v["qb"] == item["qb"] for k, v in current.items()):
            raise ManagementError("下载器目录已配置")
        if not os.path.isdir(item["nas"]) or not os.access(item["nas"], os.W_OK | os.X_OK):
            raise ManagementError("Row 9 目录不存在或不可写")
        if key not in download_disks(cfg):
            raise ManagementError("请核对下载目录")
    Config().save_config(cfg)
    return "映射已保存。已有下载目录与任务未移动。"


def cards_for(section, db):
    from web.backend.studio_records import records

    if section == "users":
        return account_list(db)
    if section == "disks":
        return disks(Config().get_config())
    if section == "downloaddir":
        return directory_cards(Config().get_config())
    return config_list(section, Config().get_config()) or records(db, section)


def transact(section, body):
    from web.backend.studio_records import MODELS, edit, reload_service

    if section not in {*CONFIG, *MODELS, "users", "disks", "downloaddir"}:
        raise ManagementError("未找到设置", 404)
    if section == "groups" and body and body.get("action") in ("import", "import-preview"):
        from web.backend.studio_records import import_rules

        if body.get("confirm") is not True:
            raise ManagementError("请先核对规则组")
        with Session(_Engine) as db, db.begin():
            db.execute(text("BEGIN IMMEDIATE"))
            result = import_rules(db, body)
        if body["action"] == "import":
            reload_service("groups")
        return result
    with Session(_Engine) as db, db.begin():
        if body and body.get("action") in ("save", "remove") and (section in MODELS or section == "users"):
            db.execute(text("BEGIN IMMEDIATE"))
        cards = cards_for(section, db)
        if body is None:
            if section == "douban":
                wish = (Config().get_config("douban") or {}).get("wish_preferences")
                if isinstance(wish, dict):
                    cards[0]["wishEnabled"] = wish.get("enabled") is True
            return {"cards": cards}
        action = body.get("action")
        if action not in ("save", "remove", "preview", "test") or body.get("confirm") is not True:
            raise ManagementError("请先核对本次操作")
        if action == "preview" and section not in ("torrent_remove", "brushtask", "directorysync"):
            raise ManagementError("无效操作")
        card = next((x for x in cards if x["id"] == body.get("id")), None)
        if not card or card["version"] != body.get("version"):
            raise ManagementError("设置已变化，请刷新后重新核对", 409)
        if action == "test":
            if section == "filterrule":
                from web.backend.studio_samples import rule

                return rule(db, card, body)
            patch = config_changes(section, card, body)
            cfg = Config().get_config()
            if section in ("downloader", "mediaserver", "indexer"):
                from web.backend.studio_checks import service

                return service(card, cfg, patch)
            if section == "basic" and card["id"] == "network":
                from web.backend.studio_checks import network

                return network(cfg, patch)
            if section in ("library", "tmdbcache"):
                from web.backend.studio_samples import layout

                return layout(cfg, body, patch)
            raise ManagementError("此设置不支持草稿测试")
        if action == "remove" and not card.get("remove"):
            raise ManagementError("此项不可移除")
        if section == "users":
            msg = edit_account(db, card, body)
        elif section == "disks":
            msg = save_disk(body, card)
        elif section == "downloaddir":
            msg = save_directory(body, card)
        elif section in CONFIG:
            msg = save_config(section, card, body)
        else:
            msg = edit(db, section, card, body)
            if action == "preview":
                return msg
    if _Session.registry.has():
        _Session.remove()
    if section == "users":
        from app.watch_later import REVOKE_PENDING, revoke_stale
        if not revoke_stale():
            msg += " " + REVOKE_PENDING
    if section in MODELS:
        try:
            reload_service(section)
        except Exception:
            msg = "设置已保存，但服务重载失败，请检查运行日志并重启。"
    return {"message": msg}


def register(ui, access):
    @ui.route("/api/web/studio/<section>", methods=["GET", "POST"])
    @access()
    def settings_editor(section):
        if not is_admin():
            return {"msg": "仅管理员可配置共享服务"}, 403
        try:
            with _settings_lock:
                return transact(section, request.json if request.method == "POST" else None)
        except ManagementError as e:
            return {"msg": str(e)}, e.status
        except Exception as e:
            current_app.logger.warning("Row 9 settings %s failed: %s", section, type(e).__name__)
            return {"msg": "未能确认操作结果，请刷新核对配置与连接"}, 503


def directory_cards(cfg):
    rows = cfg.get("downloaddir") or []
    if not isinstance(rows, list):
        raise ManagementError("下载目录配置格式无效，请核对 config.yaml 中的 downloaddir 列表")
    fields = [
        field(
            "type",
            "媒体类型",
            options={"": "全部", "电影": "电影", "电视剧": "电视剧", "动漫": "动漫"},
            default="",
        ),
        field("category", "媒体分类"),
        field("label", "下载分类"),
        field("save_path", "下载器目录", "path", required=True),
        field("container_path", "容器内目录 · 留空使用相同路径", "path"),
    ]
    cards = [dict(id="new", title="新增目录", create=True, **payload(fields, {}, rows))]
    for i, row in enumerate(rows):
        if not isinstance(row, dict):
            continue
        cards.append(
            dict(
                id=str(i),
                title=str(row.get("label") or row.get("save_path") or "目录 " + str(i + 1)),
                remove=True,
                **payload(fields, row, [i, rows]),
            )
        )
    return cards


def save_directory(body, card):
    from app.downloader import Downloader

    cfg = deepcopy(Config().get_config())
    rows = cfg.get("downloaddir") or []
    if body["action"] == "remove":
        del rows[int(card["id"])]
    else:
        new = card.get("create", False)
        patch = changes(card["fields"], body, new)
        item = {} if new else rows[int(card["id"])]
        item.update(patch)
        if new:
            rows.append(item)
        target = item.get("container_path") or item.get("save_path")
        if not target or not os.path.isdir(target) or not os.access(target, os.R_OK | os.X_OK):
            raise ManagementError("容器内目录无法访问")
        if any(
            r != item
            and r.get("save_path") == item.get("save_path")
            and (r.get("container_path") or r.get("save_path")) != target
            for r in rows
        ):
            raise ManagementError("同一下载路径不可映射到不同容器目录")
    cfg["downloaddir"] = rows
    Config().save_config(cfg)
    try:
        Downloader().init_config()
    except Exception:
        return "已保存，下载服务需要重启后生效。"
    return "已更新下载目录，未移动已有文件。"
