"""Read-only administration checks. No singleton reconfiguration or caller-selected request paths."""
import json
import re
import socket
import ssl
from pathlib import Path
from urllib.parse import urlsplit

import requests

from app.mediaserver.client.jellyfin import Jellyfin
from web.backend.management import ManagementError

# Drafts may keep their configured endpoint, or use the standard port on that
# same service host and base path. Never follow a redirect carrying credentials.
_PORTS = {
    "jellyfin": {8096, 8920}, "emby": {8096, 8920}, "plex": {32400},
    "qbittorrent": {8080}, "transmission": {9091}, "aria2": {6800},
    "jackett": {9117}, "prowlarr": {9696}, "trawl": {8191},
}
_PREFIX = {"qbittorrent": "qb", "transmission": "tr", "aria2": ""}
_TIMEOUT = (3, 5)


def _endpoint(value, port=None):
    if not isinstance(value, str) or not value or re.search(r"[^\w.:\[\]/~-]", value, re.ASCII):
        raise ManagementError("请填写有效的 HTTP 或 HTTPS 服务地址")
    try:
        u = urlsplit(value if "://" in value else "http://" + value)
        number = int(port) if port else u.port or (443 if u.scheme == "https" else 80)
        if (not u.hostname or u.scheme not in ("http", "https") or not 1 <= number <= 65535
                or u.port is not None and port and u.port != number
                or any(part in (".", "..") for part in u.path.split("/")) or "//" in u.path):
            raise ValueError
    except (TypeError, ValueError):
        raise ManagementError("请检查服务地址、路径和端口")
    return u.scheme, u.hostname, number, u.path.rstrip("/")


def _service_url(kind, saved, candidate):
    if kind not in _PORTS:
        raise ManagementError("该服务不支持草稿连接测试")
    host = _PREFIX.get(kind, "") + "host"
    port = _PREFIX[kind] + "port" if kind in _PREFIX else None
    if port and not candidate.get(port):
        raise ManagementError("请填写服务端口")
    target = _endpoint(candidate.get(host), candidate.get(port))
    scheme, name, number, path = target
    if not saved.get(host):
        raise ManagementError("地址格式有效。此服务尚无已登记主机，未发起连接。")
    base = _endpoint(saved[host], saved.get(port))
    if name != base[1] or path != base[3]:
        hint = "只改影片链接，请将新地址填入「Web 外部地址」。" if kind in ("jellyfin", "emby") else ""
        raise ManagementError("主机或路径与已保存的服务不同，未发起连接。" + hint)
    if number != base[2] and number not in _PORTS[kind]:
        ports = "、".join(map(str, sorted(_PORTS[kind] | {base[2]})))
        raise ManagementError(f"此服务仅能测试端口 {ports}，未发起连接。")
    if base[0] == "https" and scheme != "https":
        raise ManagementError("不允许将 HTTPS 连接降级为 HTTP")
    if target != base:
        for key in ("api_key", "token", "secret", "password", "qbpassword", "trpassword"):
            if saved.get(key) and saved[key] == candidate.get(key):
                raise ManagementError("更换连接地址后不能沿用已保存的凭据")
    authority = f"[{name}]" if ":" in name else name
    return f"{scheme}://{authority}:{number}{path}"


def _read(client, method, url, **kwargs):
    with client.request(method, url, timeout=_TIMEOUT, allow_redirects=False, stream=True, **kwargs) as res:
        if 300 <= res.status_code < 400:
            raise ManagementError("服务返回重定向，已停止测试。请核对服务根地址。")
        if res.status_code in (401, 403):
            raise ManagementError("服务拒绝访问，请检查凭据")
        if res.status_code == 409 and "X-Transmission-Session-Id" in res.headers:
            return None, res.headers["X-Transmission-Session-Id"]
        if res.status_code != 200:
            raise ManagementError(f"服务返回 HTTP {res.status_code}，请检查配置")
        data = bytearray()
        for block in res.iter_content(chunk_size=16384):
            data.extend(block)
            if len(data) > 256 * 1024:
                raise ManagementError("服务响应超出连接检查范围")
        return bytes(data), None


def _json(client, method, url, **kwargs):
    raw, _ = _read(client, method, url, **kwargs)
    if raw is None:
        return {}
    try:
        obj = json.loads(raw)
    except (ValueError, UnicodeError):
        return {}
    return obj if isinstance(obj, dict) else {}


def validate_trawl(values):
    host = values.get("trawl.host")
    web = values.get("trawl.web_host")
    token = values.get("trawl.token")
    if not host and (web or token):
        raise ManagementError("请填写 TRAWL 服务地址，或同时清空面板地址和令牌")
    if host and _endpoint(host)[3].endswith(("/dashboard", "/health", "/v1", "/scrape")):
        raise ManagementError("请填写 TRAWL 服务根地址，去掉接口或面板路径")
    if web:
        _endpoint(web)
    if token and not re.fullmatch(r"[!-~]{32,}", token):
        raise ManagementError("请填写至少 32 位的面板令牌，不要包含空格或换行")


def _trawl_status(client, url, token):
    health = _json(client, "GET", url + "/health")
    pool = health.get("pool")
    if (health.get("status") != "ok" or not isinstance(pool, dict)
            or not all(type(pool.get(k)) is int and pool[k] >= 0 for k in ("total", "available", "busy"))
            or pool["available"] + pool["busy"] > pool["total"]):
        raise ManagementError("未读到可用的 TRAWL 浏览器池，请核对服务根地址和启动状态")
    message = (f"TRAWL 连接正常 · 浏览器 {pool['total']} 个，"
               f"空闲 {pool['available']} 个，使用中 {pool['busy']} 个")
    if token:
        # Only the registered server receives the token. Never forward dashboard data or target domains.
        metrics = _json(client, "GET", url + "/dashboard/metrics", params={"minutes": 60},
                        headers={"Authorization": "Bearer " + token})
        if (not all(type(metrics.get(k)) is int and metrics[k] >= 0 for k in ("requests", "failures"))
                or metrics["failures"] > metrics["requests"]):
            raise ManagementError("TRAWL 连接正常，但未读到面板统计，请检查面板设置")
        message += f" · 近 1 小时 {metrics['requests']} 次请求，{metrics['failures']} 次失败"
    return {"message": message}


def _check(client, kind, url, cfg):
    key = cfg.get("api_key")
    if kind in {"jellyfin", "emby", "jackett", "prowlarr"} and not key:
        raise ManagementError("请填写 API Key")
    if kind in {"jellyfin", "emby"}:
        headers = Jellyfin.auth_headers(key) if kind == "jellyfin" else {"X-Emby-Token": key}
        obj = _json(client, "GET", url + "/Items/Counts", headers=headers)
        return "MovieCount" in obj or "SeriesCount" in obj
    if kind == "plex":
        if not cfg.get("token"):
            raise ManagementError("草稿测试需要 Plex 直连地址与 Token，不会登录 Plex 云账号")
        obj = _json(client, "GET", url + "/", headers={"X-Plex-Token": cfg["token"],
                                                        "Accept": "application/json"})
        return bool(obj.get("MediaContainer", {}).get("machineIdentifier"))
    if kind == "qbittorrent":
        if cfg.get("qbusername") or cfg.get("qbpassword"):
            raw, _ = _read(client, "POST", url + "/api/v2/auth/login",
                           data={"username": cfg.get("qbusername"), "password": cfg.get("qbpassword")})
            if raw is None or raw.strip() != b"Ok.":
                raise ManagementError("qBittorrent 拒绝访问，请检查账号和密码")
        raw, _ = _read(client, "GET", url + "/api/v2/app/version")
        return bool(raw and re.match(rb"^v?\d+\.\d+", raw))
    if kind == "transmission":
        endpoint = url + "/transmission/rpc"
        args = {"json": {"method": "session-get"}}
        if cfg.get("trusername"):
            args["auth"] = (cfg["trusername"], cfg.get("trpassword") or "")
        raw, sid = _read(client, "POST", endpoint, **args)
        if sid:
            raw, _ = _read(client, "POST", endpoint, headers={"X-Transmission-Session-Id": sid}, **args)
        return bool(raw and json.loads(raw).get("result") == "success")
    if kind == "aria2":
        params = ["token:" + cfg["secret"]] if cfg.get("secret") else []
        obj = _json(client, "POST", url + "/jsonrpc", json={
            "jsonrpc": "2.0", "id": "check", "method": "aria2.getVersion", "params": params})
        return bool(obj.get("result", {}).get("version"))
    if kind == "prowlarr":
        obj = _json(client, "GET", url + "/api/v1/system/status", headers={"X-Api-Key": key})
        return obj.get("appName") == "Prowlarr" and bool(obj.get("version"))
    if kind == "jackett":
        raw, _ = _read(client, "GET", url + "/api/v2.0/indexers/all/results/torznab/api",
                       params={"t": "caps", "apikey": key})
        return bool(raw and b"<caps" in raw)
    return False


def check_clouddrive(draft):
    from app.mediaserver.client.clouddrive import check_mount

    try:
        check_mount(draft, writable=draft.get("auto_writeback") is True)
    except ValueError as exc:
        raise ManagementError(str(exc)) from exc
    except (OSError, RuntimeError, TypeError) as exc:
        raise ManagementError("无法读取挂载目录，请核对 CloudDrive 挂载状态、容器路径和读取权限") from exc


def service(card, cfg, patch):
    kind = card["id"]
    if kind == "builtin":
        return {"message": "内置索引器只核对参数。站点连接请在站点维护中单独测试。"}
    saved = cfg.get(kind) or {}
    draft = {**saved, **{k.split(".", 1)[1]: v for k, v in patch.items() if k.startswith(kind + ".")}}
    if kind == "clouddrive":
        check_clouddrive(draft)
        if draft.get("auto_writeback") is True:
            return {"message": "挂载目录读写权限检查通过。没有创建文件或触发上传。"}
        return {"message": "挂载目录可读取。没有扫描、写入文件或切换片库。"}
    url = _service_url(kind, saved, draft)
    try:
        with requests.Session() as client:
            client.trust_env = False
            if kind == "trawl":
                return _trawl_status(client, url, draft.get("token"))
            ok = _check(client, kind, url, draft)
    except requests.exceptions.SSLError:
        raise ManagementError("TLS 验证失败，请检查证书和域名")
    except requests.exceptions.Timeout:
        raise ManagementError("连接超时，请检查服务和端口")
    except (requests.exceptions.RequestException, ValueError, TypeError, AttributeError, OSError):
        raise ManagementError("无法连接该服务，请核对地址和配置")
    if not ok:
        raise ManagementError("服务响应与预期不符，请核对地址和凭据")
    if kind in ("jellyfin", "emby"):
        return {"message": f"{card['title']} 后台连接正常，已读取片库统计。未测试网页地址，未保存设置。"}
    if kind == "plex":
        return {"message": "Plex 连接正常。仅测试服务器地址和 Token，未登录云账号或保存设置。"}
    return {"message": card["title"] + " · " + url + " 连接正常。仅检查接口，未保存或切换服务。"}


def network(cfg, patch):
    """Probe a local bind without listening. Do not send HTTP requests to proxy URLs."""
    saved = cfg.get("app") or {}
    draft = {**saved, **{k.split(".", 1)[1]: v for k, v in patch.items()}}
    result = []
    port = draft.get("web_port")
    if port and str(port) != str(saved.get("web_port")):
        try:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", int(port)))
        except OSError:
            raise ManagementError("本机无法绑定此端口，请检查端口占用或权限")
        result.append(f"本机端口 {port} 可绑定")
    else:
        result.append(f"沿用端口 {port}" if port else "沿用默认端口")
    cert, key = draft.get("ssl_cert"), draft.get("ssl_key")
    if cert or key:
        if not cert or not key:
            raise ManagementError("请同时配置证书与私钥")
        try:
            if any(not Path(p).is_file() or Path(p).stat().st_size > 1024 * 1024 for p in (cert, key)):
                raise ValueError
            ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(cert, key, password="")
        except (OSError, ValueError):
            raise ManagementError("无法读取证书或私钥，或二者不匹配")
        result.append("证书与私钥匹配")
    if "app.proxies" in patch and draft.get("proxies"):
        old = (saved.get("proxies") or {}).get("https")
        target = _endpoint(draft["proxies"]["https"])
        if not old or target != _endpoint(old):
            raise ManagementError("新代理仅通过格式校验。只能测试已登记的代理地址，未发起连接。")
    if draft.get("proxies") and draft["proxies"].get("https"):
        _, name, number, _ = _endpoint(draft["proxies"]["https"])
        try:
            with socket.create_connection((name, number), timeout=3):
                result.append("已登记代理端口可达")
        except OSError:
            raise ManagementError("已登记代理端口连接失败")
    else:
        result.append("不使用代理")
    return {"message": " · ".join(result) + "。未测试公网访问，未保存或重启。"}
