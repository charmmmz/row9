"""Fetch cast data outside discovery requests. Only keep IDs, names and roles."""

import hashlib
import json
import os
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import NamedTemporaryFile

import log
from app.utils import RequestUtils
from config import Config


_worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix="lineup-credits")
_running = set()
_lock = threading.Lock()


def _fetch(client, user_id, ids):
    params = {
        "IncludeItemTypes": "Movie", "Recursive": True, "Fields": "People",
        "EnableImages": False, "EnableUserData": False, "EnableTotalRecordCount": False,
    }
    if client.schema == "jellyfin":
        path = "Users/%s/Items" % user_id
        request = RequestUtils(headers=client.auth_headers(client._apikey), timeout=8)
    elif client.schema == "emby":
        path = "emby/Users/%s/Items" % user_id
        params["api_key"] = client._apikey
        request = RequestUtils(timeout=8)
    else:
        return {}

    result = {}
    for offset in range(0, len(ids), 75):
        batch = ids[offset:offset + 75]
        response = request.get_res(client._host + path, params=dict(params, Ids=",".join(batch)),
                                   allow_redirects=False)
        if response is None or response.status_code != 200:
            break
        for item in response.json().get("Items") or []:
            key = str(item.get("Id"))
            if key not in batch:
                continue
            people = item.get("People") or []
            result[key] = [
                {"Id": str(p["Id"]), "Type": role, "Name": p["Name"]}
                for role, limit in (("Director", 3), ("Actor", 5))
                for p in [p for p in people if p.get("Type") == role and p.get("Id") and p.get("Name")][:limit]
            ]
    return result


def _refresh(client, user_id, ids, credits, path):
    temporary = None
    try:
        updates = _fetch(client, user_id, ids)
        if not updates:
            return
        credits.update(updates)
        path.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as tmp:
            temporary = Path(tmp.name)
            json.dump(credits, tmp, separators=(",", ":"))
        os.replace(temporary, path)
    except Exception as error:
        log.warn("【片库精选】演职员缓存更新失败：%s" % type(error).__name__)
    finally:
        with _lock:
            _running.discard(path)
        if temporary:
            temporary.unlink(missing_ok=True)


def cached_credits(client, user_id, scope, item_ids):
    if not re.fullmatch(r"[A-Za-z0-9-]+", user_id or ""):
        return {}
    key = hashlib.sha256(scope.encode()).hexdigest()
    path = Path(Config().get_config_path()) / "cache" / "lineup" / (key + ".json")
    ids = list(dict.fromkeys(str(k) for k in item_ids if re.fullmatch(r"[A-Za-z0-9-]+", str(k))))
    try:
        refresh = time.time() - path.stat().st_mtime >= 14 * 86400
        cached = json.loads(path.read_bytes())
        current = {k: cached[k] for k in ids if isinstance(cached, dict) and isinstance(cached.get(k), list)}
    except (OSError, ValueError):
        refresh, current = True, {}
    missing = ids if refresh else [k for k in ids if k not in current]
    with _lock:
        if not missing or path in _running:
            return current
        _running.add(path)
    _worker.submit(_refresh, client, user_id, missing, current.copy(), path)
    return current
