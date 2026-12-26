"""Download manager. Shared downloader state is separate from personal activity."""

import base64
import hashlib
import json
import os
import re
import time
from pathlib import PurePosixPath
from threading import Lock
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from itsdangerous import BadData
from qbittorrentapi.exceptions import HTTP409Error
from sqlalchemy.orm import Session

from app.activity import ACTIVE, ISSUES, ActivityLog, Task, delivery_plan, apply_hash_media, torrent_digest, _image
from app.confirmed_download import managed_path
from app.db.models import DownloadOrder, DOWNLOADMEDIAIDENTITY
from app.download_media_identity import tmdb_key
from app.download_state import torrent_state
from app.search_audio import get_search_audio_tags
from app.subscription_queue import restore_removed
from app.utils.types import DownloaderType, MediaType
from app.version_specs import release_specs
from config import Config, PT_TAG
from web.backend.download_confirmation import ReviewError, _locations, _profiles, fingerprint

QB, TR = DownloaderType.QB, DownloaderType.TR
LABELS = {QB: "qBittorrent", TR: "Transmission"}
_MOVES = {
    "priority-top": ("torrents_top_priority", "queue_top"),
    "priority-up": ("torrents_increase_priority", "queue_up"),
    "priority-down": ("torrents_decrease_priority", "queue_down"),
    "priority-bottom": ("torrents_bottom_priority", "queue_bottom"),
}
QUEUE_CONTROLS = frozenset(_MOVES) | {"force-start", "cancel-force", "start-now"}
_lock = Lock()
_cache = {}


def clients(dl):
    default = dl.get_default_client_type()
    kinds = [default] if default else []
    for kind, section, host in ((QB, "qbittorrent", "qbhost"), (TR, "transmission", "trhost")):
        if kind not in kinds and (Config().get_config(section) or {}).get(host):
            kinds.append(kind)
    return kinds


def choose(dl, name):
    available = clients(dl)
    if not available:
        raise ReviewError("请先配置下载器", 422)
    kind = next((k for k in available if k.value == name), None) if name else available[0]
    if not kind:
        raise ReviewError("下载器已变更，请刷新页面")
    client = dl.activity_client(kind.value)
    if not client:
        raise ReviewError("下载器未连接", 503)
    return kind, client


def _failure(code, row):
    # Downloader errors can contain credentials, tracker URLs and absolute paths.
    message = str(row.get("errorString") or "").lower()
    if code == "missingFiles" or "no such file" in message:
        return "找不到下载文件，请检查挂载和保存位置。", False
    if any(x in message for x in ("no space", "disk full", "空间不足")):
        return "磁盘空间不足，释放空间后可重试。", True
    if "permission denied" in message or "read-only" in message:
        return "无法写入下载目录，请检查目录权限。", True
    return "下载器报告本地错误，请检查磁盘及写入权限。", True


def _queue_options(qb, raw, state, complete):
    # qBittorrent uses 1-based priorities, Transmission uses 0-based positions.
    position = raw.get("priority" if qb else "queuePosition")
    if type(position) is not int or position < (1 if qb else 0) or complete:
        position = None
    elif not qb:
        position += 1
    forced = qb and (raw.get("force_start") is True or raw.get("state") in ("forcedDL", "forcedMetaDL"))
    controls = []
    if not complete and state not in ("Checking", "Error"):
        if qb:
            controls.append("cancel-force" if forced else "force-start")
        elif state in ("Queued", "Stoped"):
            controls.append("start-now")
        if position is not None:
            if position > 1:
                controls.extend(("priority-top", "priority-up"))
            controls.extend(("priority-down", "priority-bottom"))
    return dict(queuePosition=position, forced=forced, controls=controls)


def normalize(kind, t):
    qb = kind == QB
    digest = str(t.get("hash" if qb else "hashString") or "").lower()
    if not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", digest):
        return None
    status = torrent_state(t, qb=qb)
    state, complete = status.state, status.complete
    failure, retry = "", False
    if state == "Error":
        failure, retry = _failure(t.get("state" if qb else "status"), t)
    directory = t.get("save_path" if qb else "downloadDir") or ""
    added = int(t.get("added_on" if qb else "addedDate") or 0)
    return dict(
        id=digest,
        name=t.get("name") or digest,
        state=state,
        failure=failure,
        retry=retry and not complete,
        noprogress=status.metadata or (not complete and not status.fraction and not t.get("size" if qb else "totalSize")),
        complete=complete,
        client=kind.value,
        progress=status.percent,
        added=added,
        size=int(t.get("size" if qb else "totalSize") or 0),
        down=int(t.get("dlspeed" if qb else "rateDownload") or 0),
        up=int(t.get("upspeed" if qb else "rateUpload") or 0),
        uploaded=int(t.get("uploaded" if qb else "uploadedEver") or 0),
        ratio=round(float(t.get("ratio" if qb else "uploadRatio") or 0), 2),
        seeds=t.get("num_seeds" if qb else "peersSendingToUs"),
        peers=t.get("num_leechs" if qb else "peersGettingFromUs"),
        eta=t.get("eta"),
        finished=t.get("completion_on" if qb else "doneDate"),
        identity=fingerprint(kind.value, digest, added, t.get("name"), directory),
        # Transmission's mobile push monitor keys progress by the numeric RPC id.
        # All management commands must still use the verified digest and fingerprint.
        _tracking_id=str(t.get("id") if not qb and t.get("id") is not None else digest),
        _dir=directory,
        **_queue_options(qb, t, state, complete),
    )


def read_client(dl, kind, client, *, fresh=False):
    # No user data is ever cached. A control operation always bypasses the snapshot.
    if kind not in LABELS:
        return [
            dict(id=str(t["id"]), client=kind.value, name=t.get("name") or "未命名任务",
                 state="Downloading", complete=False, nomenu=True, noprogress=True)
            for t in dl.get_web_download_progress() if t.get("id")
        ]
    tag = [PT_TAG] if (Config().get_config("pt") or {}).get("pt_monitor_only") else None
    with _lock:
        cached = _cache.get(kind)
        if (
            not fresh
            and cached
            and cached[0] is client
            and cached[1] == tag
            and time.monotonic() - cached[2] < 1.8
        ):
            return cached[3]
        raw, failed = client.get_torrents(tag=tag)
        if failed:
            raise ReviewError("下载器连接中断", 503)
        rows = [item for t in raw if (item := normalize(kind, t))]
        # Both clients show release claims, never streams from another file in the library.
        for row in rows:
            if not row["complete"]:
                title = row["name"]
                row["specs"] = release_specs({"torrent_name": title, "audio_tags": get_search_audio_tags(title)})
        _cache[kind] = client, tag, time.monotonic(), rows
        return rows


def associations(store, owner, admin, kind, rows, include_media):
    ids = {r["id"]: r for r in rows}
    keys = list(ids)
    result = {}
    with Session(store.engine) as db:
        for i in range(0, len(keys), 400):
            query = (
                store.scope(db, owner, admin)
                .outerjoin(DownloadOrder, DownloadOrder.task_id == Task.id)
                .add_entity(DownloadOrder)
                .filter(Task.client == kind.value, Task.digest.in_(keys[i : i + 400]))
                .order_by(Task.created.desc())
            )
            for task, order in query:
                r = ids[task.digest]
                if task.digest in result or not r.get("added") or abs(r["added"] - task.created) > 120:
                    continue
                media = json.loads(task.media)
                result[task.digest] = dict(
                    activity=task.id,
                    plan=delivery_plan(order, media, False),
                    issue=task.state in ISSUES,
                    stage=task.state,
                    delivery=media.get("delivery"),
                    title=media.get("title"),
                    image=media.get("image"),
                    backdrop=media.get("backdrop"),
                    year=media.get("year"),
                    episode=media.get("episode"),
                    resolution=media.get("resolution"),
                )
                if include_media and (key := tmdb_key(media.get("type"), media.get("tmdbid"))):
                    result[task.digest].update(type=key[0], tmdbid=key[1])
            if include_media:
                missing = [key for key in keys[i : i + 400] if key not in result]
                if not missing:
                    continue
                # Earlier downloads may have media metadata but no personal activity record.
                # A matching title is insufficient to attach an identity.
                for r in (
                    db.query(DOWNLOADMEDIAIDENTITY)
                    .filter(DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID.collate("NOCASE").in_(missing))
                    .order_by(DOWNLOADMEDIAIDENTITY.ID.desc())
                ):
                    digest = r.DOWNLOAD_ID.lower()
                    if digest in result:
                        continue
                    result[digest] = dict(title=r.TITLE, year=r.YEAR, resolution=r.RESPIX,
                                          image=_image(r.POSTER), backdrop=_image(r.IMAGE))
                    if key := tmdb_key(r.TYPE, r.TMDBID):
                        result[digest].update(type=key[0], tmdbid=key[1])
    return result


def queue(dl, name, owner, admin, include_media=False, *, transfers_only=False, seed_page=None):
    kind, client = choose(dl, name)
    rows = read_client(dl, kind, client)
    if seed_page is not None:
        seeds = sorted((row for row in rows if row["complete"]),
                       key=lambda row: (-row["added"], row["id"]))
        end = seed_page * 30
        rows = seeds[end - 30:end]
    elif transfers_only:
        # Avoid transferring or enriching a NAS's entire seeding list on each mobile refresh.
        rows = [dict(row, trackingID=row.get("_tracking_id", row["id"])) for row in rows if not row["complete"]]
    links = (
        associations(ActivityLog(), owner, admin, kind, rows, include_media)
        if rows and kind in LABELS
        else {}
    )
    return {
        "client": kind.value,
        "read_only": kind not in LABELS,
        **({"more": len(seeds) > end} if seed_page is not None else {}),
        "clients": [{"id": k.value, "label": LABELS.get(k, k.value)} for k in clients(dl)],
        "items": [
            {**{k: v for k, v in t.items() if not k.startswith("_")}, **links.get(t["id"], {})} for t in rows
        ],
    }


def history_identity(kind, mid, include_media):
    if include_media and (key := tmdb_key(kind, mid)):
        return {"type": key[0], "tmdbid": key[1]}
    return {}


def task_history(store, owner, admin, before=None, limit=30, *, include_media=False):
    """Stable creation cursor. Legacy title-based history is queried separately."""
    with Session(store.engine) as db:
        query = store.scope(db, owner, admin).filter(Task.client.isnot(None), Task.client != "")
        if before:
            query = query.filter(Task.id < before)
        tasks = query.order_by(Task.id.desc()).limit(limit + 1).all()
        items = []
        for task in tasks[:limit]:
            media = json.loads(task.media)
            items.append({
                "id": f"activity-{task.id}", "activity": task.id, "stage": task.state,
                **history_identity(media.get("type"), media.get("tmdbid"), include_media),
                "title": media.get("title"), "name": media.get("title") or "未识别影片",
                "year": media.get("year"), "episode": media.get("episode"), "image": media.get("image"),
                "backdrop": media.get("backdrop"), "resolution": media.get("resolution"),
                "client": task.client, "removal": media.get("removal"),
                "date": time.strftime("%Y/%m/%d %H:%M", time.localtime(task.created)),
            })
        return {"items": items, "more": len(tasks) > limit}


def _files(client, digest, kind):
    if kind == TR:
        # The RPC files field is stable across the files() → get_files() client API change.
        torrent = client.trc.get_torrent(digest, arguments=["hashString", "files"])
        if (torrent.get("hashString") or "").lower() != digest:
            raise ReviewError("任务已变化，请刷新队列")
        rows = torrent.get("files")
    else:
        rows = client.get_files(digest)
    if rows is None:
        raise ReviewError("无法核对文件列表，请稍后重试", 503)
    if isinstance(rows, dict):
        rows = rows.values()
    return [
        {"name": str(row.get("name") or ""), "size": int(row.get("size") or row.get("length") or 0)}
        for row in rows or []
    ]


def _owned_directory(store, owner, client, task, files):
    if not files or not task["added"] or not managed_path(task["_dir"]):
        return False
    mapped = client.get_replace_path(task["_dir"])
    if not mapped or not os.path.isabs(mapped) or os.path.realpath(mapped) != os.path.normpath(mapped):
        return False
    with Session(store.engine) as db:
        row = (
            db.query(Task, DownloadOrder)
            .join(DownloadOrder, Task.id == DownloadOrder.task_id)
            .filter(
                Task.owner == owner,
                Task.digest == task["id"],
                Task.client == task["client"],
                DownloadOrder.directory == os.path.normpath(mapped),
            )
            .first()
        )
        if (
            not row
            or abs(row[0].created - task["added"]) > 120
            or os.path.basename(os.path.normpath(mapped)) != "NAStool-" + row[1].reference[:20]
            or row[0].state not in ("submitted", "running", "queued", "paused", "complete")
        ):
            return False
        if json.loads(row[0].media).get("delivery") != "save":
            return False
    for file in files:
        name = file["name"].replace("\\", "/")
        if (
            not name
            or PurePosixPath(name).is_absolute()
            or any(p in (".", "..", "") for p in name.split("/"))
        ):
            return False
        path = os.path.join(mapped, name)
        if os.path.realpath(path) != os.path.normpath(path):
            return False
    return True


def verify(signer, ticket, payload):
    try:
        if isinstance(ticket, str) and signer.loads(ticket, max_age=180) == payload:
            return
    except BadData:
        pass
    raise ReviewError("确认已过期或任务已变更，请重新核对")


def _control_queue(kind, client, task, action):
    # Recheck the live row. A queued task may have completed or been forced since the menu opened.
    if action not in task["controls"]:
        raise ReviewError("当前任务不支持此操作，请刷新队列")
    digest = task["id"]
    if action in _MOVES:
        qb_method, tr_method = _MOVES[action]
        if kind == TR:
            return getattr(client.trc, tr_method)(ids=digest)
        try:
            return getattr(client.qbc, qb_method)(torrent_hashes=digest)
        except HTTP409Error:
            raise ReviewError("请先在 qBittorrent 中启用种子排队") from None
    if action == "start-now":
        return client.trc.start_torrent(ids=digest, bypass_queue=True)
    return client.qbc.torrents_set_force_start(enable=action == "force-start", torrent_hashes=digest)


def record_removal(owner, kind, t, erase):
    digest = t["id"]
    with _lock:
        _cache.pop(kind, None)
    store = ActivityLog()
    with store.writer() as db:
        task = (
            db.query(Task)
            .filter_by(client=kind.value, digest=digest, owner=owner)
            .filter(Task.created.between(t["added"] - 120, t["added"] + 120))
            .order_by(Task.created.desc(), Task.id.desc())
            .first()
        )
        if task:
            media = json.loads(task.media)
            media["removal"] = {"time": int(time.time()), "erase": erase}
            task.media = json.dumps(media, ensure_ascii=False)
            if task.state in ACTIVE + ("download_error", "missing"):
                store.append(db, task, "handled", "已移除任务" + ("和下载文件" if erase else "，下载文件保留"))
                restore_removed(db, media)
            task.live = None


def operate(dl, owner, action, data, signer):
    kind, client = choose(dl, data.get("client"))
    if kind not in LABELS:
        raise ReviewError("该下载器仅提供任务列表。请在下载器客户端管理任务。", 422)
    rows = read_client(dl, kind, client, fresh=True)
    t = next((r for r in rows if r["id"] == data.get("id") and r["identity"] == data.get("identity")), None)
    if not t or data.get("client") != kind.value:
        raise ReviewError("任务已变化，请刷新队列")
    digest = t["id"]
    if action in QUEUE_CONTROLS:
        ok = _control_queue(kind, client, t, action)
    elif action == "retry":
        if t["state"] != "Error" or not t["retry"]:
            raise ReviewError("当前任务无法重试，请刷新状态")
        ok = client.start_torrents(ids=digest)
    elif action in ("pause", "resume"):
        if t["state"] == "Error":
            raise ReviewError("任务异常，请先核对下载器")
        if (action == "resume") != (t["state"] == "Stoped") or t["state"] == "Checking":
            raise ReviewError("任务状态已变化，请刷新队列")
        method = client.start_torrents if action == "resume" else client.stop_torrents
        ok = method(ids=digest)
    elif action in ("files", "review-remove", "remove"):
        files = _files(client, digest, kind)
        if action == "files":
            return {"items": files}
        erase = data.get("erase")
        if type(erase) is not bool:
            raise ReviewError("请选择文件保留方式", 400)
        if erase:
            if not _owned_directory(ActivityLog(), owner, client, t, files):
                raise ReviewError("未能核实文件归属，或仍有整理任务，请保留下载文件")
            # Another task in the dedicated folder can be outside the monitored tag.
            all_jobs, failed = client.get_torrents()
            folder = os.path.normpath(t["_dir"])
            others = [
                os.path.normpath(other["_dir"])
                for raw in all_jobs or []
                if (other := normalize(kind, raw)) and other["id"] != digest
            ]
            if failed or any(p == folder or p.startswith(folder + os.sep) for p in others):
                raise ReviewError("无法确认目录独占，请保留下载文件")
        body = [owner, "remove", t["identity"], erase, fingerprint(files)]
        if action == "review-remove":
            return {"ticket": signer.dumps(body), "items": files, "name": t["name"]}
        verify(signer, data.get("ticket"), body)
        ok = client.delete_torrents(ids=digest, delete_file=erase)
        if ok is not False:
            record_removal(owner, kind, t, erase)
            return {"submitted": True}
    else:
        raise ReviewError("无效操作", 400)
    if ok is False:
        raise ReviewError("下载器未能执行操作", 503)
    with _lock:
        _cache.pop(kind, None)
    return {"submitted": True}


def decode_source(data):
    magnet = data.get("magnet")
    blob = data.get("torrent")
    try:
        if (
            isinstance(magnet, str)
            and not blob
            and len(magnet) <= 8192
            and re.fullmatch(r"magnet:\?[^\s\x00-\x1f]+", magnet)
        ):
            qs = parse_qs(urlsplit(magnet).query)
            if len(qs.get("xt", [])) != 1:
                raise ValueError
            digest = torrent_digest(magnet)
            if digest:
                return magnet, digest, (qs.get("dn") or [digest])[0][:240], None
        if not magnet and isinstance(blob, str) and 0 < len(blob) <= 4 * 1024 * 1024:
            from bencode import bdecode

            raw = base64.b64decode(blob, validate=True)
            parsed = bdecode(raw)
            info = parsed.get("info") or parsed.get(b"info")
            digest = torrent_digest(raw)

            def get(row, key):
                return row.get(key, row.get(key.encode()))

            name = get(info, "name")
            if isinstance(name, bytes):
                name = name.decode("utf-8", "replace")
            files = get(info, "files") or [info]

            def safe(part):
                if isinstance(part, bytes):
                    part = part.decode("utf-8", "replace")
                return (
                    isinstance(part, str)
                    and part not in ("", ".", "..")
                    and not re.search(r"[/\\\x00-\x1f]", part)
                )

            if not safe(name) or len(files) > 10000:
                raise ValueError
            size = 0
            for row in files:
                parts = get(row, "path") if row is not info else [name]
                length = get(row, "length")
                if (
                    not isinstance(parts, list)
                    or not parts
                    or not all(map(safe, parts))
                    or type(length) is not int
                    or length < 0
                ):
                    raise ValueError
                size += length
            if digest and 0 < size < 2**63 and get(info, "pieces"):
                return raw, digest, str(name)[:240], size
    except Exception:
        # Never return parser exceptions containing torrent data or private URLs.
        pass
    raise ReviewError("请输入有效的磁力链接或选择不超过 3 MB 的 v1 种子文件", 400)


def add(dl, owner, organize, action, data, signer):
    profiles, preferred = _profiles(dl, None)
    setting = data.get("setting", preferred)
    category = data.get("category", "MOV")
    paused = data.get("paused", False)
    if (
        not isinstance(setting, str)
        or setting not in profiles
        or category not in ("MOV", "TV")
        or type(paused) is not bool
    ):
        raise ReviewError("下载设置无效", 400)
    kind, attrs, label = profiles[setting]
    client = dl.activity_client(kind.value)
    if not client:
        raise ReviewError("下载器未连接", 503)
    media_type = MediaType.TV if category == "TV" else MediaType.MOVIE
    locations = _locations(dl, client, setting, kind, organize, media_type)
    if action == "choices":
        return {
            "profiles": [{"id": k, "label": v[2]} for k, v in profiles.items()],
            "setting": setting,
            "disks": [d[0] for d in locations],
        }
    slot = next((v for v in locations if v[0]["id"] == data.get("disk")), None)
    if not slot or slot[0]["free"] is None or not slot[2]:
        raise ReviewError("无法核对下载目录和剩余空间，请换盘")
    disk, path, mapped = slot
    content, digest, title, size = decode_source(data)
    if size and size > disk["free"]:
        raise ReviewError("所选下载盘空间不足")
    existing, failed = client.get_torrents(ids=[digest]) if kind == QB else client.get_torrents()
    if failed:
        raise ReviewError("下载器连接中断", 503)
    if any(str(t.get("hash" if kind == QB else "hashString")).lower() == digest for t in existing):
        raise ReviewError("下载器中已有该任务，请在队列或做种列表中查看")
    payload = [
        owner,
        "add",
        fingerprint(
            content if isinstance(content, str) else hashlib.sha256(content).hexdigest(),
            category,
            setting,
            attrs,
            kind.value,
            path,
            mapped,
            paused,
        ),
    ]
    if action == "review-add":
        return {
            "ticket": signer.dumps(payload),
            "title": title,
            "size": size,
            "client": label,
            "disk": disk["label"],
            "paused": paused,
        }
    verify(signer, data.get("ticket"), payload)
    store = ActivityLog()
    ref = uuid4().hex
    folder = "NAStool-" + ref[:20]
    target = os.path.join(path, folder)
    local = os.path.normpath(os.path.join(mapped, folder))
    if os.path.lexists(local) or os.path.normpath(client.get_replace_path(target) or "") != local:
        raise ReviewError("下载目录已变更")
    media = {"title": title, "subscription": False, "tmdbid": "", "type": category,
             "origin": "手动添加", "delivery": "save"}
    with store.writer() as db:
        if (
            db.query(Task.id)
            .filter(
                Task.client == kind.value,
                Task.digest == digest,
                Task.state.in_(ACTIVE + ("manual", "match", "copying", "conflict")),
            )
            .first()
        ):
            raise ReviewError("该任务已在处理，请刷新队列")
        apply_hash_media(db, digest, media)
        task = Task(
            owner=owner, created=int(time.time()), media=json.dumps(media), client=kind.value, digest=digest
        )
        db.add(task)
        db.flush()
        store.append(db, task, "manual")
        db.add(
            DownloadOrder(
                reference=ref,
                task_id=task.id,
                directory=local,
                options=json.dumps({"method": "save", "setting": setting, "disk": disk["id"]}),
            )
        )
    tags = list(dict.fromkeys([PT_TAG] + [x for x in (attrs.get("tags") or "").split(";") if x]))
    ok = client.add_torrent(
        content=content,
        download_dir=target,
        is_paused=paused,
        tag=tags,
        category=attrs.get("category"),
        upload_limit=attrs.get("upload_limit"),
        download_limit=attrs.get("download_limit"),
        ratio_limit=attrs.get("ratio_limit"),
        seeding_time_limit=attrs.get("seeding_time_limit"),
    )
    store.submitted(task.id, bool(ok))
    with _lock:
        _cache.pop(kind, None)
    if not ok:
        raise ReviewError("未收到成功响应，请先核对下载器中的任务", 503)
    if kind == TR and getattr(ok, "id", None):
        client.trc.change_torrent(ids=[ok.id], labels=tags)
    return {"submitted": True, "id": digest, "client": kind.value, "activity": task.id}
