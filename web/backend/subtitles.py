"""Version-scoped subtitle management for the Web and native clients."""

import os
import re
from pathlib import Path

from itsdangerous import BadData

from app.db.media_db import MediaDb
from app.library_specs import chinese_subtitles
from app.library_subtitle import LibrarySubtitleService
from app.mediaserver import MediaServer
from app.subtitle_candidates import CandidateSource
from app.subtitle_files import SubtitleError, digest, fingerprint, local_video, output_plan, publish
from web.backend.film_detail import _episode_items, _local_path, subtitle_track, version_sources

_TARGET = {"kind", "mid", "item", "season", "episode", "key"}
_EXTRA = {"list": set(), "search": set(), "preview": {"candidate"},
          "save": {"ticket", "mode", "confirmed"}}


def _resolve(data, types, *, exact_item):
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
            for key, _, streams, remote in version_sources(info, row.PATH if kind == "MOV" else None):
                if key == data["key"]:
                    return row, streams, remote
    raise SubtitleError("版本或分集已变化，请刷新片库")


def _tracks(streams, video):
    disk = {}
    if video:
        for f in LibrarySubtitleService(media_paths=[]).scan_existing_subtitles(str(video)):
            if not os.path.islink(f["path"]):
                disk[f["filename"]] = f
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
    raise SubtitleError("选择已过期或文件已变更，请重新搜索字幕")


def handle(operation, data, types, signer, download, organize, *, exact_item=False):
    if operation not in _EXTRA or set(data) != _TARGET | _EXTRA[operation]:
        raise SubtitleError("字幕操作参数无效", 400)
    if operation != "list" and not download:
        raise SubtitleError("没有字幕下载权限", 403)
    if operation == "save":
        if data["mode"] not in ("copy", "replace") or data["confirmed"] is not (data["mode"] == "replace"):
            raise SubtitleError("请明确确认是否替换同名外挂字幕", 400)
        if data["mode"] == "replace" and not organize:
            raise SubtitleError("替换外挂字幕需要媒体整理权限", 403)
    row, streams, remote = _resolve(data, types, exact_item=exact_item)
    video = local_video(remote, data["kind"])
    provider = CandidateSource()
    if operation == "list":
        reason = ""
        if not download:
            reason = "当前账号只能查看字幕"
        elif not video:
            reason = "无法定位唯一的视频文件，请核对媒体库目录映射"
        elif not provider.enabled:
            reason = "请在字幕设置中启用并配置 Assrt"
        return {**_tracks(streams, video), "reason": reason}
    if not video or not provider.enabled:
        raise SubtitleError("视频文件或字幕服务不可用，请重新核对")
    identity = fingerprint(video)
    scope = digest((row.SERVER, row.ITEM_ID, identity, sorted((k, data[k]) for k in _TARGET)))
    code = f"S{data['season']:02}E{data['episode']:02}" if data["kind"] == "TV" else ""
    if operation == "search":
        results = []
        for sid, summary in provider.search({"name": row.TITLE, "title": row.ORGIN_TITLE,
                                             "year": None if code else row.YEAR, "file": video.name,
                                             "episode_code": code}):
            token = signer.dumps({"scope": scope, "action": "preview", "sid": sid, "name": summary["name"]})
            results.append({**summary, "candidate": token})
        return {"results": results}
    if operation == "preview":
        selected = _open(signer, data["candidate"], scope, "preview")
        options = []
        for key, name, tag, ext in provider.options(selected["sid"], code, selected["name"]):
            plan = output_plan(video, tag, ext)
            ticket = signer.dumps({**selected, "action": "save", "key": key, "tag": tag, "ext": ext,
                                   "plan": plan})
            options.append({"file": name, "copy": plan["copy"], "replace": plan["replace"],
                            "can_replace": organize and bool(plan["replace"]), "ticket": ticket})
        if not options:
            raise SubtitleError("没有适用于此版本或分集的字幕文件，请换一个候选", 422)
        return {"options": options}

    selected = _open(signer, data["ticket"], scope, "save")
    plan = selected["plan"]
    replace = data["mode"] == "replace"
    if (replace and not plan["replace"]) or output_plan(video, selected["tag"], selected["ext"]) != plan:
        raise SubtitleError("同名文件已变更，请重新确认")
    content = next(provider.options(selected["sid"], code, selected["name"], selected["key"]), None)
    if not content:
        raise SubtitleError("字幕候选已更新，请重新搜索")
    name = publish(video, identity, selected["tag"], selected["ext"], plan, replace, content)
    return {"file": name, "replaced": replace}
