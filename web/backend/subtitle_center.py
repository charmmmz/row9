"""A shared, read-only inventory. All writes resolve the live owner and file again."""
import hashlib
import re
import threading
import time
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

import log
from app import subtitle_automation, subtitle_sync
from app.db.media_db import MediaDb
from app.library_specs import source_specs
from app.mediaserver import MediaServer
from app.subtitle_files import SubtitleError, check_sidecar_owner, digest, fingerprint, local_video
from web.backend import subtitle_timing as timing, subtitles
from web.backend.film_detail import version_sources
from web.backend.library import identity

_PAGE = 24
_TTL = 600
_LOCK = threading.Lock()
_current = None
_ISSUES = ("missing", "review", "failed")
_FILTERS = {"issues": _ISSUES, "all": ("external", "internal", "copy"),
            "tasks": ("active", "review", "failed", "done")}
_ACTIVE = ("queued", "running", "stopping")


@dataclass
class File:
    film: dict
    version: dict
    season: int
    episode: int
    video: Path | None
    streams: list | None
    entries: list | None = None

    @property
    def key(self):
        return self.version["file_key"]

    def inspect(self):
        video = self.video
        if video:
            check_sidecar_owner(video)
        stamp = fingerprint(video) if video else ""
        disk = subtitles._sidecars(video)
        listing = subtitles._tracks(self.streams, disk)
        tracks = listing["tracks"]
        base = dict(version=self.version, season=self.season, episode=self.episode)
        entries = []
        if listing["chinese"] is False:
            entries.append(dict(base, state="missing", id=digest((self.key, stamp, "missing")),
                                track=tracks[0] if tracks else None, writable=bool(video)))
        for i, track in enumerate(tracks):
            record = disk.get(track["file"]) if track["external"] else None
            state = "external" if track["external"] else "internal"
            pair = ""
            event = ""
            token = digest((self.key, i, track["file"], track["label"]))
            if record:
                sub = Path(record["path"])
                sub_stamp = fingerprint(sub)
                event = "download:" + digest((stamp, sub_stamp))
                token = digest((self.key, stamp, sub_stamp))
                if "校时版" in sub.stem[len(video.stem):].split("."):
                    state = "copy"
                elif timing.supported(track["language"], sub.suffix):
                    try:
                        pair = subtitle_sync.pair_key(video, sub)
                        result = timing._public(subtitle_sync.status(video, sub), video)
                        state = "ready"
                        if result:
                            track["sync"] = result
                            state = result["state"]
                    except SubtitleError:
                        pass
            entries.append(dict(base, id=token, state=state, track=track, writable=bool(record),
                                _pair=pair, _download=event))
        if not entries:
            entries.append(dict(base, id=digest((self.key, "unknown")), state="unknown", track=None, writable=False))
        self.entries = entries


def _files(info, owners, server, movie_types):
    movie = info["Type"] == "Movie"
    item = str(info.get("Id" if movie else "SeriesId") or "")
    row = owners.get(item)
    if not row or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item):
        return
    kind, mid, work = identity(row, movie_types)
    if movie != (kind == "MOV"):
        return
    season = episode = 0
    if not movie:
        season, episode = info.get("ParentIndexNumber"), info.get("IndexNumber")
        if type(season) is not int or type(episode) is not int or not 1 <= season <= 999 or not 1 <= episode <= 9999:
            return
    film = dict(key=work, type=kind, title=row.TITLE or row.ORGIN_TITLE or "未命名",
                original_title=row.ORGIN_TITLE, year=row.YEAR, tmdbid=mid, item_id=item, local=True,
                media_server=server.lower(), image=f"/mediaserver/image?item_id={item}&image_type=Primary")
    for key, source, streams, remote in version_sources(info, None):
        if not remote or source.get("IsRemote"):
            continue
        spec = source_specs(source, streams, remote)
        version = {k: spec.get(k) for k in ("resolution", "effect", "range", "enhanced", "source", "size",
                                            "inferred", "sound", "carrier", "best_audio", "default_audio")}
        if "audio" in spec.get("inferred", []):
            version.update(sound="", carrier="", best_audio=None, default_audio=None)
        version.update(file=Path(remote).name, file_key=key, item_id=item)
        # Keep only fields used by subtitle_track and language detection, never a server stream URL.
        captions = [{k: s.get(k) for k in ("Type", "Codec", "Language", "Title", "DisplayTitle", "IsExternal",
                                          "IsForced", "IsDefault", "IsCommentary", "IsHearingImpaired", "Path")}
                    for s in streams or [] if s.get("Type") == "Subtitle"]
        if streams and not captions:
            captions.append({"Type": "Video"})
        yield File(film, version, season, episode, local_video(remote, kind), captions)


class Inventory:
    def __init__(self, scope):
        self.scope = scope
        self.files = {}
        self.dirty = set()
        self.scanning = False
        self.checked = self.total = self.skipped = 0
        self.updated = 0
        self.error = ""

    def scan(self, types):
        fresh = {}
        try:
            media = MediaServer()
            server = media.get_type().value
            if not media.server or server not in ("Jellyfin", "Emby"):
                raise ValueError
            rows = MediaDb().shelf_rows(server, types["movie"] + types["series"], titles_only=True)
            owners = {str(r.ITEM_ID): r for r in rows}
            for info, total in subtitle_automation._pages(media.server, "Movie,Episode", streams=True):
                if not self.checked % 100 and self.scope != subtitle_automation._scope():
                    raise ValueError
                self.total = total
                self.checked += 1
                try:
                    matched = False
                    for file in _files(info, owners, server, types["movie"]):
                        matched = True
                        try:
                            file.inspect()
                            fresh[file.key] = file
                        except (OSError, SubtitleError):
                            self.skipped += 1
                    if not matched:
                        self.skipped += 1
                except (OSError, SubtitleError, ValueError, RuntimeError):
                    self.skipped += 1
            if self.scope != subtitle_automation._scope():
                raise ValueError
            with _LOCK:
                self.files = fresh
        except Exception as exc:
            log.warn(f"【字幕管理】读取片库失败：{type(exc).__name__}")
            self.error = "片库读取未完成，请检查媒体服务器或稍后刷新"
        finally:
            with _LOCK:
                self.updated = time.monotonic()
                self.scanning = False

    def snapshot(self):
        # Re-read only changed files, including jobs started by the background import worker.
        recent = subtitle_sync.recent_states()
        with _LOCK:
            files = self.files.copy()
            scanning = self.scanning
            dirty = self.dirty.copy()
            if not self.scanning:
                self.dirty.clear()
        for file in files.values():
            if file.key in dirty or any(
                (pair := e.get("_pair")) and pair in recent and recent[pair] != e["state"] for e in file.entries
            ):
                try:
                    file.inspect()
                except (OSError, SubtitleError):
                    file.entries = []
        return list(files.values()), scanning


def changed(key):
    with _LOCK:
        if _current:
            _current.dirty.add(key)


def _matches(entry, args):
    track = entry.get("track") or {}
    source = "internal" if not track.get("external") else track.get("source") or "local"
    if not track:
        source = ""
    return ((not args.get("source") or args["source"] == source)
            and (not args.get("language") or args["language"] == track.get("language"))
            and (not args.get("format") or args["format"] == track.get("format")))


def page(files, args, download):
    tab, filter_by = args.get("tab", "issues"), args.get("filter", "")
    kind = args.get("type", "")
    word = args.get("q", "").strip().casefold()
    number = args.get("page", "1")
    if (tab not in _FILTERS or filter_by and filter_by not in _FILTERS[tab] or kind not in ("", "MOV", "TV")
            or len(word) > 120 or not re.fullmatch(r"[1-9]\d{0,5}", number)):
        raise SubtitleError("字幕筛选条件无效", 400)
    groups, other = {}, defaultdict(list)
    counts = dict.fromkeys(_FILTERS[tab], 0)
    issue_count = 0
    languages, formats, sources = set(), set(), set()
    active = False
    times = subtitle_sync.event_times() if tab == "tasks" else {}
    for file in files:
        film = file.film
        code = f"S{file.season:02}E{file.episode:02}" if file.season else ""
        text = " ".join(str(x or "") for x in (film["title"], film["original_title"], film["year"], code,
                                                file.version["file"])).casefold()
        match = (not kind or kind == film["type"]) and word in text
        if not file.season and file.entries:
            other[film["key"]].append(file.entries[0])
        for e in file.entries:
            state, track = e["state"], e["track"]
            issue_count += state in _ISSUES
            active |= state in _ACTIVE
            if tab == "issues":
                if state not in _ISSUES:
                    continue
                facets = [state]
            elif tab == "tasks":
                if e.get("_download") in times:
                    if match and _matches(e, args):
                        counts["done"] += 1
                        if filter_by in ("", "done"):
                            saved = dict(e, id="saved-" + e["id"], state="saved", time=times[e["_download"]])
                            groups[saved["id"]] = dict(id=saved["id"], film=film, entries=[saved])
                    languages.add(track.get("language"))
                    formats.add(track.get("format"))
                    sources.add(track.get("source") or "local")
                if not track or not track.get("sync"):
                    continue
                e = dict(e, time=times.get(e.get("_pair"), 0))
                facets = ["active" if state in _ACTIVE else state if state in _ISSUES else "done"]
            else:
                if state == "missing" and track:
                    continue
                facets = (["external"] if track["external"] else ["internal"]) if track else []
                if state == "copy":
                    facets.append("copy")
            if track:
                languages.add(track.get("language"))
                formats.add(track.get("format"))
                sources.add((track.get("source") or "local") if track["external"] else "internal")
            if not match or not _matches(e, args):
                continue
            for facet in facets:
                counts[facet] += 1
            if filter_by and filter_by not in facets:
                continue
            group = f'{film["key"]}:{file.season}:{state}' if tab == "issues" else e["id"]
            groups.setdefault(group, dict(id=group, film=film, entries=[]))["entries"].append(e)
    ordered = list(groups.values())
    if tab == "tasks":
        ordered.sort(key=lambda g: (g["entries"][0]["state"] not in _ACTIVE, -g["entries"][0].get("time", 0)))
    pages = max(1, (len(ordered) + _PAGE - 1) // _PAGE)
    number = min(int(number), pages)
    items = ordered[(number - 1) * _PAGE:number * _PAGE]

    def public(e):
        visible = {**{k: v for k, v in e.items() if not k.startswith("_")}, "writable": download and e["writable"]}
        if e["state"] == "synced":
            visible["offset_ms"] = e["track"]["sync"].get("offset_ms")
        if visible["writable"] and e["state"] in ("queued", "running"):
            token = subtitle_sync.stop_token(e["_pair"])
            if token:
                visible["stop"] = digest((e["id"], token))
        return visible

    for group in items:
        entries = sorted(group["entries"], key=lambda e: e["episode"])
        group["entries"] = [public(e) for e in entries]
        group["others"] = []
        if tab == "issues" and not entries[0]["season"]:
            keys = {e["version"]["file_key"] for e in entries}
            group["others"] = [public(e) for e in other[group["film"]["key"]] if e["version"]["file_key"] not in keys]
    return dict(items=items, page=number, pages=pages, total=len(groups), issues=issue_count, counts=counts,
                formats=sorted(filter(None, formats)), languages=sorted(filter(None, languages)),
                sources=sorted(sources), active=active)


def read(args, types, download):
    global _current
    scope = subtitle_automation._scope()
    if not scope:
        raise SubtitleError("请先配置 Jellyfin 或 Emby", 409)
    with _LOCK:
        if not _current or _current.scope != scope:
            _current = Inventory(scope)
        index = _current
        age = time.monotonic() - index.updated
        if not index.scanning and (not index.updated or age > _TTL or (args.get("refresh") == "1" and age > 3)):
            index.scanning = True
            index.checked = index.total = index.skipped = 0
            index.error = ""
            try:
                threading.Thread(target=index.scan, args=(types,), daemon=True, name="subtitle-inventory").start()
            except RuntimeError:
                index.scanning = False
                raise
    files, scanning = index.snapshot()
    data = page(files, args, download)
    return dict(data, scanning=scanning, checked=index.checked, expected=index.total,
                skipped=index.skipped, warning=index.error, engine=bool(timing.engine()))


def _duplicates(disk):
    sizes = defaultdict(list)
    for record in disk.values():
        if record["extension"] in ("srt", "ass", "ssa", "vtt") and 0 < record["size"] <= 8 * 1024 * 1024:
            sizes[record["size"]].append(Path(record["path"]))
    hashes = defaultdict(list)
    for group in sizes.values():
        if len(group) < 2:
            continue
        for path in group:
            before = fingerprint(path)
            data = subtitle_sync._read(path)
            if fingerprint(path) != before:
                raise SubtitleError("字幕已变更，请刷新")
            hashes[hashlib.sha256(data).digest()].append(path.name)
    return [names for names in hashes.values() if len(names) > 1]


def _fill(target, types, signer, source, auto, stamp):
    def perform(operation, **extra):
        return subtitles.handle(operation, {**target, **extra}, types, signer, True, False, exact_item=True,
                                provider_filter=source, missing_only=stamp)

    results = [r for r in perform("search")["results"] if not r.get("rate_mismatch")]
    matches = [r for r in results if r.get("hash_match")] or [r for r in results if r.get("filename_match")]
    if len(matches) == 1:
        result = matches[0]
        options = perform("preview", candidate=result["candidate"])["options"]
        verified = []
        for option in options:
            token = signer.loads(option["ticket"], max_age=300)
            if not option.get("replace") and timing.supported(token["tag"].lstrip("."), token["ext"]):
                verified.append(option)
        if len(verified) == 1:
            option = verified[0]
            return perform("save", ticket=option["ticket"], mode="copy", confirmed=False,
                           sync=bool(auto and option.get("can_sync")))
    return {"skipped": "没有唯一匹配的中文文件，请手动选择"}


def batch(data, types, signer, download):
    """One item per request. Stopping a selection never replays an uncertain write."""
    if not download:
        raise SubtitleError("没有字幕下载权限", 403)
    if (not isinstance(data, dict) or set(data) != subtitles._TARGET | {
            "selection", "task", "confirmed", "source", "auto"} or data["confirmed"] is not True
            or data["source"] not in ("", "assrt", "opensubtitles") or type(data["auto"]) is not bool
            or data["task"] not in ("fill", "sync", "retry", "duplicates", "stop")):
        raise SubtitleError("请确认要处理的文件和操作", 400)
    target = {k: data[k] for k in subtitles._TARGET}
    row, streams, remote, item_id, _ = subtitles._resolve(target, types, exact_item=True)
    video = local_video(remote, target["kind"])
    if not video:
        raise SubtitleError("无法定位当前版本，请核对目录映射")
    check_sidecar_owner(video)
    stamp = fingerprint(video)
    selection = data["selection"]
    if data["task"] == "fill":
        if selection != digest((target["key"], stamp, "missing")):
            raise SubtitleError("视频已变化，请刷新后重新选择")
        return _fill(target, types, signer, data["source"], data["auto"], stamp)

    disk = subtitles._sidecars(video)
    for track in subtitles._tracks(streams, disk)["tracks"]:
        if not track["external"] or track["file"] not in disk:
            continue
        sub = Path(disk[track["file"]]["path"])
        sub_stamp = fingerprint(sub)
        entry_id = digest((target["key"], stamp, sub_stamp))
        if data["task"] == "stop":
            pair = digest((stamp, sub_stamp))
            token = subtitle_sync.stop_token(pair)
            if token and selection == digest((entry_id, token)):
                subtitle_sync.stop(pair, token)
                return {"sync": {"state": "stopping"}}
            continue
        if selection != entry_id:
            continue
        if data["task"] == "duplicates":
            return {"duplicates": _duplicates(disk)}
        if not timing.supported(track["language"], sub.suffix) or not timing.engine():
            raise SubtitleError("该字幕无法校准")
        current = subtitle_sync.status(video, sub)
        if ((current or {}).get("state") not in (None, "failed", "review", "stopped")
                or data["task"] == "retry" and (current or {}).get("state") != "failed"):
            return {"skipped": "校准状态已变化，请刷新"}
        result = subtitle_sync.submit(video, sub, item_id=item_id, server=row.SERVER,
                                      expected=digest((stamp, sub_stamp)))
        if result["state"] == "failed":
            raise SubtitleError("未能加入校准队列，请稍后重试")
        return {"sync": timing._public(result, video)}
    raise SubtitleError("字幕或所属视频已变更，请重新选择")
