"""Server-owned download choices. No tracker URLs or writable paths from the browser."""
import hashlib
import json
import os
import re
import time
from shutil import disk_usage

from itsdangerous import BadData
from sqlalchemy.orm import Session

import log
from app.activity import ACTIVE, ActivityLog, Task, _image, hash_media, media_fields, merge_media, torrent_digest
from app.activity_monitor import _snapshot, monitor_client
from app.confirmed_download import EpisodePack, occupied, safe_stem
from app.db.models import DownloadOrder, SEARCHRESULTINFO
from app.downloader.qbittorrent_storage import download_disks
from app.helper import DbHelper
from app.media.meta import MetaInfo
from app.search_result_scope import is_search_history_marker
from app.utils import StringUtils
from app.utils.types import DownloaderType, MediaType, SearchType
from config import Config
from web.backend.film_detail import _art


class ReviewError(ValueError):
    def __init__(self, msg, status=409):
        super().__init__(msg)
        self.status = status


def fingerprint(*values):
    return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()


def _size(value):
    # Search history uses both "67.8G" and "67.8 GB".
    text = re.sub(r"\s+", "", str(value or "")).upper()
    if not re.fullmatch(r"\d{1,16}(\.\d{1,6})?([KMGT]I?B?|B)?", text):
        return 0
    return StringUtils.num_filesize(text + "B" if text[-1] in "KMGT" else text)


def _resource(owner, search, rid):
    if (not isinstance(search, str) or not re.fullmatch(r"[\w-]{1,128}", search, re.ASCII)
            or type(rid) is not int or not 0 < rid < 2**63):
        raise ReviewError("请选择有效的搜索结果", 400)
    rows = DbHelper().get_search_result_by_id(rid, search_id=search, owner=owner)
    if len(rows) != 1 or is_search_history_marker(rows[0]) or not rows[0].ENCLOSURE:
        raise ReviewError("资源已失效，请返回结果重新选择", 404)
    return rows[0]


def _profiles(dl, site):
    default = dl.get_default_client_type()
    settings = dl.get_download_setting()
    preferred = str(dl.sites.get_site_download_setting(site) or dl.get_default_download_setting())
    choices = {}
    for key, attrs in settings.items():
        name = attrs.get("downloader")
        kind = next((k for k in DownloaderType if name in (k.value, k.name)), None) if name else default
        if kind not in (DownloaderType.QB, DownloaderType.TR):
            continue
        config, host = ("qbittorrent", "qbhost") if kind == DownloaderType.QB else ("transmission", "trhost")
        if not (Config().get_config(config) or {}).get(host):
            continue
        label = "qBittorrent" if kind == DownloaderType.QB else "Transmission"
        choices[str(key)] = (kind, attrs, label if str(key) == "-1" else label + " · " + attrs["name"])
    # A second configured client may not have a dedicated download preset.
    # In that case use the built-in limits and explicitly select that client.
    for kind, config, host, name in ((DownloaderType.QB, "qbittorrent", "qbhost", "qBittorrent"),
                                     (DownloaderType.TR, "transmission", "trhost", "Transmission")):
        if ("-1" in settings and not any(item[0] == kind for item in choices.values())
                and (Config().get_config(config) or {}).get(host)):
            choices["preset-" + kind.name] = (kind, settings["-1"], name)
    if not choices:
        raise ReviewError("未配置可用的 qBittorrent 或 Transmission 下载设置", 422)
    return choices, preferred if preferred in choices else next(iter(choices))


def _locations(dl, client, key, kind, organize, media_type):
    result = []
    paths = sorted(set(dl.get_download_dirs(setting=key) or []))
    labels = {}
    if kind == DownloaderType.QB:
        qb = Config().get_config("qbittorrent") or {}
        if qb.get("auto_management"):
            return []
        # Preserve the configured relative save folder, without switching global
        # client preferences, rewriting rules or moving existing torrents.
        disks = download_disks({"qbittorrent": qb})
        rules = Config().get_config("downloaddir") or []
        preferred = [r.get("save_path") for r in rules if isinstance(r, dict)
                     and r.get("type") == media_type.value and r.get("save_path") in paths]
        if preferred:
            paths = preferred
        for path in paths:
            if not os.path.isabs(path):
                continue
            parents = [d["qb"] for d in disks.values() if os.path.commonpath([path, d["qb"]]) == d["qb"]]
            if parents:
                relative = os.path.relpath(path, max(parents, key=len))
                for name, disk in disks.items():
                    target = os.path.normpath(os.path.join(disk["qb"], relative))
                    labels[target] = name if len(paths) == 1 or relative == "." else name + " · " + relative
        if not paths:
            labels = {disk["qb"]: name for name, disk in disks.items()}
        paths = list(dict.fromkeys([*map(os.path.normpath, paths), *labels]))
    for index, path in enumerate(paths):
        if not os.path.isabs(path):
            continue
        mapped = client.get_replace_path(path)
        usage = None
        if mapped and os.path.isabs(mapped) and os.path.isdir(mapped) and os.access(mapped, os.W_OK | os.X_OK):
            try:
                usage = disk_usage(mapped)
            except OSError:
                pass
        choice = {
            "id": fingerprint(key, path)[:20],
            "label": labels.get(path, path) if organize else f"下载盘 {index + 1}",
            "free": usage.free if usage else None,
            "used": usage.used if usage else None,
            "total": usage.total if usage else None,
        }
        result.append((choice, path, mapped))
    return result


def _media(row):
    movie = row.TYPE == "MOV"
    kind = MediaType.MOVIE if movie else MediaType.TV
    media = MetaInfo(title=row.TORRENT_NAME, subtitle=row.DESCRIPTION, mtype=kind)
    media.title, media.year, media.type = row.TITLE, row.YEAR, kind
    media.tmdb_id = row.TMDBID
    media.poster_path, media.backdrop_path = row.POSTER or "", row.IMAGE or ""
    media.set_torrent_info(enclosure=row.ENCLOSURE, site=row.SITE, page_url=row.PAGEURL,
                           size=_size(row.SIZE), upload_volume_factor=row.UPLOAD_VOLUME_FACTOR,
                           download_volume_factor=row.DOWNLOAD_VOLUME_FACTOR)
    return media


def _destination(dl, row, media, directory, rename, pack):
    if not re.fullmatch(r"[1-9]\d{0,15}", row.TMDBID or "") or row.TYPE not in ("MOV", "TV", "ANI"):
        raise ReviewError("无法确认影片编号，可选择仅下载")
    if pack:
        if rename:
            raise ReviewError("整季或多集资源按实际集号命名，请重新确认")
        media.begin_season, media.end_season = pack.season, None
    elif row.TYPE != "MOV":
        episode = re.fullmatch(r"S(\d{1,3})\s*E(\d{1,4})", row.ES_STRING or "", re.I)
        if not episode:
            raise ReviewError("无法确定单季范围，请仅下载后核对文件")
        media.begin_season, media.begin_episode = map(int, episode.groups())
        media.end_season = media.end_episode = None
    info = dl.media.get_tmdb_info(mtype=media.type, tmdbid=row.TMDBID)
    if not info or str(info["id"]) != row.TMDBID:
        raise ReviewError("暂时无法核对 TMDB 资料，可选择仅下载")
    media.set_tmdb_info(info)
    if pack:
        root = dl.filetransfer.download_root(media, directory)
        if (media.type not in (MediaType.TV, MediaType.ANIME) or not os.path.isabs(root)
                or os.path.realpath(root) != root or not os.path.isdir(root)):
            raise ReviewError("无法确认剧集片库目录，可选择仅下载")
        if os.stat(root).st_dev != os.stat(directory).st_dev:
            raise ReviewError("片库和下载盘无法硬链接，请换盘或仅下载")
        return root, None, "", ""
    root, stem = dl.filetransfer.download_destination(media, directory)
    root, stem = os.path.abspath(root), os.path.abspath(stem)
    if not safe_stem(root, stem):
        raise ReviewError("目标路径异常，请检查整理规则")
    if os.stat(root).st_dev != os.stat(directory).st_dev:
        raise ReviewError("片库和下载盘无法硬链接，请换盘或仅下载")
    quality = str(media.resource_pix or "").lower()
    suffix = quality if re.fullmatch(r"(?:\d{3,4}[pi]|[48]k)", quality) else "新版本"
    if rename:
        stem += " - " + suffix
    return root, stem, occupied(stem), suffix


def _receipt(store, owner, reference, refresh=None):
    with Session(store.engine) as db:
        pair = db.query(DownloadOrder, Task).join(Task, DownloadOrder.task_id == Task.id).filter(
            DownloadOrder.reference == reference, Task.owner == owner).first()
    if not pair:
        return None
    order, task = pair
    if refresh and task.state in ACTIVE + ("manual", "download_error", "missing"):
        client = refresh.activity_client(task.client)
        monitor_client(store, client, task.client, [task])
        return _receipt(store, owner, reference)
    return {"id": task.id, "revision": task.latest, "state": task.state, "client": task.client,
            "live": json.loads(task.live) if task.live and task.state in ACTIVE else None,
            "options": json.loads(order.options)}


def status(dl, owner, reference):
    if not isinstance(reference, str) or not re.fullmatch("[a-f0-9]{64}", reference):
        raise ReviewError("任务标识无效", 400)
    return {"task": _receipt(ActivityLog(), owner, reference, dl)}


class Confirmation:
    def __init__(self, dl, owner, organize, data):
        self.store, self.dl, self.owner = ActivityLog(), dl, owner
        self.row = row = _resource(owner, data.get("search"), data.get("id"))
        self.reference = fingerprint(owner, row.SEARCH_ID, row.ID, row.TORRENT_NAME, row.ENCLOSURE)
        self.task_id = None
        existing = _receipt(self.store, owner, self.reference)
        self.preview = {"reference": self.reference, "task": existing,
                        "title": row.TITLE, "year": row.YEAR, "episode": row.ES_STRING,
                        "backdrop": row.IMAGE, "size": _size(row.SIZE)}
        if existing:
            return
        profiles, default = _profiles(dl, row.SITE)
        key = data.get("setting", default)
        if not isinstance(key, str) or key not in profiles:
            raise ReviewError("下载设置已变化，请重新选择")
        self.kind, self.attrs, label = profiles[key]
        self.client = dl.activity_client(self.kind.value)
        if not self.client:
            raise ReviewError("无法连接下载器", 503)
        self.media = _media(row)
        locations = _locations(dl, self.client, key, self.kind, organize, self.media.type)
        self.preview.update(profiles=[{"id": k, "label": v[2]} for k, v in profiles.items()],
                            setting=key, disks=[d[0] for d in locations], paused=bool(self.attrs["is_paused"]))
        self.issue = ""
        if not locations:
            self.issue = "没有可用的下载盘，请核对下载目录和自动管理设置"
            return
        selection = data.get("disk", next((v["id"] for v, _, _ in locations
                                           if (v["free"] or 0) >= self.preview["size"]), locations[0][0]["id"]))
        location = next((d for d in locations if d[0]["id"] == selection), None)
        if not location:
            raise ReviewError("下载盘已变化，请重新选择")
        disk, path, mapped = location
        folder = "NAStool-" + self.reference[:20]
        self.download_dir = os.path.join(path, folder)
        self.directory = os.path.normpath(os.path.join(mapped or "", folder))
        self.root = self.stem = None
        conflict, suffix, unavailable = "", "", ""
        method = data.get("method", "link" if organize else "save")
        rename = data.get("rename", False)
        if method not in ("link", "save") or type(rename) is not bool:
            raise ReviewError("整理选项无效", 400)
        if method == "link" and not organize:
            raise ReviewError("没有媒体整理权限", 403)
        pack = EpisodePack.parse(row.ES_STRING) if row.TYPE in ("TV", "ANI") else None
        if not self.preview["size"]:
            self.issue = "资源大小未知，无法核对所需空间"
        elif disk["free"] is None:
            self.issue = "无法核对下载盘空间，请检查目录映射或换盘"
        elif disk["free"] < self.preview["size"]:
            self.issue = "空间不足，请换一个下载盘"
        elif os.path.lexists(self.directory):
            self.issue = "下载目录已存在，请核对已有任务"
        if not self.issue and method == "link":
            try:
                self.root, self.stem, conflict, suffix = _destination(dl, row, self.media, mapped, rename, pack)
                if conflict:
                    self.issue = "目标文件已存在，无法覆盖"
            except ReviewError as exc:
                self.issue = unavailable = str(exc)
            except Exception as exc:
                log.warn(f"【下载确认】预览失败：{type(exc).__name__}")
                self.issue = unavailable = "无法生成入库路径，请检查整理设置或仅下载"
            # Reuse the exact title verified by _destination. Keep the saved search image as a fallback.
            still = _art(self.media.tmdb_info.get("backdrop_path"), "w1280")
            if still:
                self.preview["tmdbBackdrop"] = still
        self.options = {"setting": key, "disk": selection, "method": method, "rename": rename}
        if pack and method == "link":
            self.options["episodePack"] = True
            self.preview["libraryRoot"] = self.root
        self.preview.update(self.options, original=self.media.original_title, download=self.download_dir if organize else "",
                            destination=self.stem, conflict=conflict, suffix=suffix,
                            linkUnavailable=unavailable, canOrganize=organize)
        self.signature = fingerprint(self.reference, self.options, self.attrs, self.kind.value, self.directory,
                                     self.root, self.stem, row.TMDBID, row.TYPE, row.ES_STRING, row.SIZE,
                                     row.SITE, row.PAGEURL, row.DESCRIPTION, row.RES_TYPE)

    def review(self, signer):
        if not self.preview["task"]:
            self.preview["issue"] = self.issue
            if not self.issue:
                self.preview["ticket"] = signer.dumps(self.signature)
        return self.preview

    def reserve(self, client, content, attrs, directory):
        """Last gate before add_torrent. Serialize claims across workers, never hold a DB lock over I/O."""
        if (client is not self.client or attrs != self.attrs or directory != self.download_dir
                or os.path.normpath(client.get_replace_path(directory)) != self.directory):
            raise ReviewError("下载设置已变化，请重新核对")
        digest = torrent_digest(content)
        if not digest:
            raise ReviewError("无法核对资源标识，请重新选择资源")
        try:
            queue = _snapshot(client, self.kind.value, [digest])
        except ConnectionError as exc:
            raise ReviewError("下载器暂时不可用，尚未提交") from exc
        if digest in queue:
            raise ReviewError("下载器已有相同任务，请在下载管理中核对")
        required = self.preview["size"]
        if isinstance(content, bytes):
            from bencode import bdecode
            raw = bdecode(content)
            info = raw.get("info") or raw.get(b"info")
            files = info.get("files") or info.get(b"files") or [info]
            required = max(required, sum(int(f.get("length") or f.get(b"length") or 0) for f in files))
        if disk_usage(os.path.dirname(self.directory)).free < required or os.path.lexists(self.directory):
            raise ReviewError("下载盘空间或目录已变化，请刷新确认")
        if self.stem and (not safe_stem(self.root, self.stem) or occupied(self.stem)):
            raise ReviewError("入库目标已变化，请重新确认")
        if self.options.get("episodePack") and (
                not os.path.isdir(self.root) or os.path.realpath(self.root) != self.root
                or os.stat(self.root).st_dev != os.stat(os.path.dirname(self.directory)).st_dev):
            raise ReviewError("片库目录已变化，请重新确认")
        fields = media_fields(self.media, False)
        fields["image"] = fields["image"] or _image(self.row.POSTER)
        fields["backdrop"] = fields["backdrop"] or _image(self.row.IMAGE)
        fields.update(delivery=self.options["method"], origin="资源搜索",
                      episode=(self.row.ES_STRING or "").replace(" ", ""))
        with self.store.writer() as db:
            # Fetch again in the claim transaction. Resolving a site link can take
            # long enough for a result to expire, be deleted or be replaced.
            latest = db.get(SEARCHRESULTINFO, self.row.ID)
            if not latest or any(getattr(latest, key) != getattr(self.row, key) for key in (
                "OWNER_KEY", "SEARCH_ID", "TMDBID", "TYPE", "ES_STRING", "TORRENT_NAME",
                "ENCLOSURE", "PAGEURL", "SIZE", "SITE", "RES_TYPE", "DESCRIPTION"
            )):
                raise ReviewError("搜索结果已变化，请重新选择")
            if db.get(DownloadOrder, self.reference) or db.query(Task.id).filter(
                    Task.digest == digest, Task.state.in_(ACTIVE + ("manual", "match", "complete", "conflict",
                                                                   "transfer_error"))).first():
                raise ReviewError("已有相同任务，请刷新核对")
            saved = hash_media(db, digest)
            if self.options.get("episodePack") and (
                    saved is None or (saved and (saved["type"], saved["tmdbid"]) != ("TV", fields["tmdbid"]))):
                raise ReviewError("种子对应的剧集与本次选择不一致，请核对资源")
            merge_media(fields, saved)
            task = Task(owner=self.owner, created=int(time.time()), media=json.dumps(fields),
                        client=self.kind.value, digest=digest)
            db.add(task)
            db.flush()
            self.store.append(db, task, "manual")
            db.add(DownloadOrder(reference=self.reference, task_id=task.id, options=json.dumps(self.options),
                                 directory=self.directory, root=self.root, stem=self.stem))
            self.task_id = task.id
        return digest

    def accepted(self):
        self.store.submitted(self.task_id, True)

    def submit(self, signer, ticket, username):
        if self.preview["task"]:
            return self.preview
        if self.issue:
            raise ReviewError(self.issue)
        try:
            if not isinstance(ticket, str) or signer.loads(ticket, max_age=300) != self.signature:
                raise ReviewError("下载选项已变更，请重新核对")
        except BadData as exc:
            raise ReviewError("确认已过期，请刷新预览") from exc
        try:
            key = self.options["setting"]
            result, _ = self.dl.download(media_info=self.media, download_dir=self.download_dir,
                                         download_setting="-1" if key.startswith("preset-") else key,
                                         confirmation=self)
        except ReviewError:
            existing = _receipt(self.store, self.owner, self.reference)
            if not existing:
                raise
            return {"task": existing}
        except Exception as exc:
            if not self.task_id:
                raise ReviewError("无法核对资源或下载器，尚未提交") from exc
            raise
        if not self.task_id:
            raise ReviewError("资源失效或站点暂时不可用，请重新选择")
        if result:
            try:
                self.media.user_name = username
                self.dl.message.send_download_message(in_from=SearchType.WEB, can_item=self.media)
            except Exception as exc:
                log.warn(f"【下载确认】任务已提交，通知失败：{type(exc).__name__}")
        # A timeout or a false return can still mean that the client received the request.
        return {"task": _receipt(self.store, self.owner, self.reference)}
