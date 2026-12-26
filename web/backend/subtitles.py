"""Version-scoped subtitle management for the Web and native clients."""

import os
import re
from pathlib import Path

from itsdangerous import BadData

from app.db.media_db import MediaDb
from app.library_specs import chinese_subtitles
from app.library_subtitle import LibrarySubtitleService
from app.mediaserver import MediaServer
from app.subtitle_candidates import CandidateSource, OpenSubtitleSource, search_sources
from app.subtitle_files import SubtitleError, digest, fingerprint, local_video, output_plan, publish
from app.subtitle_origin import original_filename
from web.backend import subtitle_timing as timing
from web.backend.film_detail import _episode_items, _local_path, subtitle_track, version_sources

_TARGET = {"kind", "mid", "item", "season", "episode", "key"}
_EXTRA = {"list": set(), "sync": {"ticket"}, "search": set(), "preview": {"candidate"},
          "adjust": {"ticket", "offset_ms", "confirmed"},
          "save": {"ticket", "mode", "confirmed"}}


def resolve_version(data, types, *, exact_item):
    kind, mid, item = data["kind"], data["mid"], data["item"]
    season, episode = data["season"], data["episode"]
    if (kind not in ("MOV", "TV") or not all(isinstance(data[k], str) for k in ("mid", "item", "key"))
            or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item)
            or not re.fullmatch(r"(?:local|[1-9]\d{0,15})", mid)
            or not re.fullmatch(r"[a-f0-9]{64}", data["key"])
            or type(season) is not int or type(episode) is not int
            or (kind == "MOV" and (season or episode))
            or (kind == "TV" and not (1 <= season <= 999 and 1 <= episode <= 9999))):
        raise SubtitleError("请选择片库中的具体版本或分集", 400)
    media = MediaServer()
    server = media.get_type()
    if not server or server.value not in ("Jellyfin", "Emby"):
        raise SubtitleError("当前媒体服务器无法核对文件版本")
    rows = MediaDb().film_rows(server.value, types["movie" if kind == "MOV" else "series"],
                               tmdbid=None if mid == "local" else mid, item_id=item)
    if not any(r.ITEM_ID == item for r in rows):
        raise SubtitleError("馆藏记录已变更，请重新打开片库")
    # The app sends the owner of the selected file. Older Web clients send
    # the shelf item even when another copy of the title owns that file.
    for row in rows:
        if exact_item and row.ITEM_ID != item:
            continue
        if not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", row.ITEM_ID or ""):
            continue
        if kind == "TV":
            entries = (i for number, i in _episode_items(media, row, season) if number == episode)
        else:
            entries = [media.get_iteminfo(row.ITEM_ID)]
        for info in entries:
            if not info:
                continue
            for key, source, streams, remote in version_sources(info, row.PATH if kind == "MOV" else None):
                if key == data["key"]:
                    return row, info, source, streams, remote, media
    raise SubtitleError("版本或分集已变化，请刷新片库")


def _resolve(data, types, *, exact_item):
    row, info, _, streams, remote, _ = resolve_version(data, types, exact_item=exact_item)
    item_id = str(info.get("Id") or (row.ITEM_ID if data["kind"] == "MOV" else ""))
    path = _local_path(info.get("Path"))
    primary = remote == path if path else len(info.get("MediaSources") or []) <= 1
    return row, streams, remote, item_id, primary


def _providers(server, item_id, primary):
    assrt = CandidateSource()
    providers = {assrt.source: assrt} if assrt.enabled else {}
    if server == "Jellyfin" and re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
        client = MediaServer().server
        if client and client.has_open_subtitles() is True:
            plugin = OpenSubtitleSource(client, item_id, primary)
            providers[plugin.source] = plugin
    return providers


def _sidecars(video):
    disk = {}
    if video:
        for f in LibrarySubtitleService(media_paths=[]).scan_existing_subtitles(str(video)):
            if not os.path.islink(f["path"]):
                disk[f["filename"]] = f
    return disk


def _tracks(streams, sidecars):
    disk = sidecars.copy()
    tracks = []
    languages = []
    for s in streams or []:
        if s.get("Type") != "Subtitle":
            continue
        external = bool(s.get("IsExternal"))
        name = Path(_local_path(s.get("Path"))).name if external else ""
        record = disk.pop(name, {})
        track = subtitle_track(s)
        language = track.get("language") or record.get("language") or ""
        languages.append({**s, "Language": language or s.get("Language")})
        tracks.append({
            **track, "file": name, "indexed": True, "language": language,
            "format": track.get("format", ""),
            "source": record.get("source", ""), "default": bool(s.get("IsDefault")),
            "sdh": bool(track.get("sdh")), "forced": bool(track.get("forced")),
        })
    for name, f in disk.items():
        languages.append({"Language": f["language"]})
        tracks.append({"external": True, "indexed": False, "file": name, "label": name, "language": f["language"],
                       "format": f["extension"].upper(), "source": f["source"]})
    chinese = chinese_subtitles(languages)
    return {"tracks": sorted(tracks, key=lambda t: not t["external"]), "known": bool(streams),
            "chinese": chinese if streams or chinese else None}


def _open(signer, token, scope, action):
    try:
        if isinstance(token, str) and len(token) <= 8192:
            payload = signer.loads(token, max_age=300)
            if payload["scope"] == scope and payload["action"] == action:
                return payload
    except BadData:
        pass
    if action == "sync":
        raise SubtitleError("视频或字幕已变化，或校准凭证已过期，请刷新字幕列表")
    raise SubtitleError("选择已过期或文件已变更，请重新搜索字幕")


def handle(operation, data, types, signer, download, organize, *, exact_item=False,
           provider_filter="", missing_only=None):
    if not isinstance(data, dict):
        raise SubtitleError("字幕操作参数无效", 400)
    fields = set(data)
    if operation == "save" and type(data.get("sync")) is bool:
        fields.discard("sync")
    if operation not in _EXTRA or fields != _TARGET | _EXTRA[operation]:
        raise SubtitleError("字幕操作参数无效", 400)
    if operation != "list" and not download:
        raise SubtitleError("没有字幕下载权限", 403)
    if operation == "save":
        if data["mode"] not in ("copy", "replace") or data["confirmed"] is not (data["mode"] == "replace"):
            raise SubtitleError("请明确确认是否替换同名外挂字幕", 400)
        if data["mode"] == "replace" and not organize:
            raise SubtitleError("替换外挂字幕需要媒体整理权限", 403)
    row, streams, remote, item_id, primary = _resolve(data, types, exact_item=exact_item)
    video = local_video(remote, data["kind"])
    backend = None
    needs_timing = operation in ("list", "sync", "adjust", "preview") or data.get("sync")
    if video and needs_timing and re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
        backend = timing.engine()
    identity = fingerprint(video) if video else None
    scope = digest((row.SERVER, row.ITEM_ID, identity, sorted((k, data[k]) for k in _TARGET)))
    if missing_only and (identity != missing_only or _tracks(streams, _sidecars(video))["chinese"] is not False):
        raise SubtitleError("文件已变更或无法确认缺少中文字幕，已跳过")
    providers = _providers(row.SERVER, item_id, primary) if video and download and operation not in ("sync", "adjust") else {}
    if provider_filter:
        providers = {k: v for k, v in providers.items() if k == provider_filter}
    if operation in ("list", "sync", "adjust"):
        token = _open(signer, data["ticket"], scope, "sync") if operation != "list" else None
        disk = _sidecars(video)
        listing = _tracks(streams, disk)
        sources = timing.describe(backend, video, listing["tracks"], disk, scope,
                                  signer if download and not token else None)
        if token:
            if not backend:
                raise SubtitleError("字幕校准暂不可用，请刷新字幕列表", 503)
            if token["source"] not in sources:
                raise SubtitleError("字幕文件已变化，请刷新字幕列表")
            subtitle, current = sources[token["source"]]
            if operation == "adjust":
                if data["confirmed"] is not True or not current or current["state"] != "review":
                    raise SubtitleError("请先核对待调整的字幕并确认另存", 400)
                expected = digest((identity, token["source"]))
                return {"sync": backend.adjust(video, subtitle, item_id=item_id, server=row.SERVER,
                                               expected=expected, offset_ms=data["offset_ms"])}
            if current and current["state"] not in ("failed", "review", "stopped"):
                return {"sync": current}
            return {"sync": timing.enqueue(backend, video, subtitle, item_id, row.SERVER)}
        reason = ""
        if not download:
            reason = "当前账号只能查看字幕"
        elif not video:
            reason = "无法定位唯一的视频文件，请核对媒体库目录映射"
        elif not providers:
            reason = "请在字幕设置中配置 Assrt"
            if row.SERVER == "Jellyfin":
                reason += "，或在 Jellyfin 启用 Open Subtitles 插件"
        return {**listing, "reason": reason, "sources": list(providers)}
    if not video or not providers:
        raise SubtitleError("视频文件或字幕服务不可用，请重新核对")
    code = f"S{data['season']:02}E{data['episode']:02}" if data["kind"] == "TV" else ""
    if operation == "search":
        results = []
        original = original_filename(video, data["kind"], getattr(row, "TMDBID", None))
        video_stream = next((s for s in streams or [] if s.get("Type") == "Video" and not s.get("IsImage")), {})
        rows, warnings = search_sources(providers, {
            "name": row.TITLE, "title": row.ORGIN_TITLE, "tmdbid": getattr(row, "TMDBID", None),
            "year": None if code else row.YEAR, "file": video.name, "original_file": original, "episode_code": code,
            "video_rate": video_stream.get("AverageFrameRate") or video_stream.get("RealFrameRate"),
        })
        for sid, summary in rows:
            token = signer.dumps({"scope": scope, "action": "preview", "source": summary["source"],
                                  "sid": sid, "name": summary["name"]})
            results.append({**summary, "candidate": token})
        return {"results": results, "warnings": warnings, "sources": list(providers)}
    selected = _open(signer, data["candidate" if operation == "preview" else "ticket"], scope, operation)
    source = selected.get("source", "assrt")
    provider = providers.get(source)
    if not provider:
        raise SubtitleError("该字幕来源已停用，请重新搜索")
    if operation == "preview":
        options = []
        for key, name, tag, ext in provider.options(selected["sid"], code, selected["name"]):
            plan = output_plan(video, tag, ext, source)
            sync = {"can_sync": True} if backend and timing.supported(tag.lstrip("."), ext) else {}
            ticket = signer.dumps({**selected, "action": "save", "key": key, "tag": tag, "ext": ext,
                                   "plan": plan, **sync})
            options.append({"file": name, "copy": plan["copy"], "replace": plan["replace"],
                            "can_replace": organize and bool(plan["replace"]), "ticket": ticket, **sync})
        if not options:
            raise SubtitleError("没有适用于此版本或分集的字幕文件，请换一个候选", 422)
        return {"options": options}

    if data.get("sync") and not selected.get("can_sync"):
        raise SubtitleError("此字幕不支持自动校准，请重新确认", 400)
    plan = selected["plan"]
    replace = data["mode"] == "replace"
    if (replace and not plan["replace"]) or output_plan(video, selected["tag"], selected["ext"], source) != plan:
        raise SubtitleError("同名文件已变更，请重新确认")
    content = next(provider.options(selected["sid"], code, selected["name"], selected["key"]), None)
    if not content:
        raise SubtitleError("字幕候选已更新，请重新搜索")
    if missing_only and _tracks(streams, _sidecars(video))["chinese"] is not False:
        raise SubtitleError("已有中文字幕，已跳过")
    name = publish(video, identity, selected["tag"], selected["ext"], plan, replace, content, source)
    from app.subtitle_sync import record_download
    record_download(video, video.with_name(name))
    saved = {"file": name, "replaced": replace}
    if data.get("sync"):
        saved["sync"] = timing.enqueue(backend, video, video.with_name(name), item_id, row.SERVER)
    elif selected.get("can_sync"):
        from app.subtitle_automation import declined
        declined(video, video.with_name(name))
    return saved
