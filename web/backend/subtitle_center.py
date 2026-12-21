"""A shared, read-only inventory. All writes resolve the live owner and file again."""
import hashlib
import re
import threading
from collections import defaultdict
from dataclasses import dataclass, replace
from pathlib import Path

import log
from app import subtitle_automation, subtitle_index, subtitle_sync
from app.db.media_db import MediaDb
from app.library_specs import source_specs
from app.library_subtitle import SUPPORTED_SUBTITLE_EXTENSIONS, VIDEO_EXTENSIONS
from app.mediaserver import MediaServer
from app.subtitle_files import SubtitleError, check_sidecar_owner, digest, fingerprint, local_video
from web.backend import subtitle_timing as timing, subtitles
from web.backend.film_detail import _local_path, version_sources
from web.backend.library import identity

_PAGE = 24
_LOCK = threading.Lock()
_current = None
_ISSUES = ("missing", "review", "failed")
_FILTERS = {"issues": _ISSUES, "all": ("external", "internal", "copy"),
            "tasks": ("active", "review", "failed", "done")}
_ACTIVE = ("queued", "running", "stopping")


def _stamp(path):
    stat = path.lstat()
    return [stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns]


@dataclass
class File:
    film: dict
    version: dict
    season: int
    episode: int
    video: Path | None
    streams: list | None
    media_id: str
    remote: str
    revision: str
    entries: list | None = None
    folder: list | None = None
    stamp: list | None = None
    sidecars: dict | None = None

    @property
    def key(self):
        return self.version["file_key"]

    def record(self):
        # Store the shared version once, even for releases with dozens of languages.
        return {**vars(self), "video": str(self.video) if self.video else None,
                "entries": [{k: v for k, v in e.items() if k != "version"} for e in self.entries]}

    @classmethod
    def restore(cls, record):
        file = cls(**record)
        file.video = Path(file.video) if file.video else None
        for entry in file.entries:
            entry["version"] = file.version
        return file

    def inspect(self):
        video = self.video
        if video:
            self.folder = _stamp(video.parent)
            self.stamp = _stamp(video)
            check_sidecar_owner(video)
        stamp = fingerprint(video) if video else ""
        disk = subtitles._sidecars(video)
        # Jellyfin can still advertise a removed sidecar until its next refresh.
        removed = (self.sidecars or {}).keys() - disk.keys() if video else set()
        if removed:
            self.streams = [s for s in self.streams if not (
                s.get("IsExternal") and Path(s.get("Path") or "").name in removed)] or [{"Type": "Video"}]
        self.sidecars = {name: _stamp(Path(item["path"])) for name, item in disk.items()}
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

    def refreshed(self):
        video = local_video(self.remote, self.film["type"])
        if self.video and not video:
            raise SubtitleError("媒体目录暂时不可用")
        file = replace(self, video=video)
        file.inspect()
        return file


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
    revision = subtitle_index.revision(info)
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
        for stream in captions:
            path = _local_path(stream.get("Path"))
            stream["Path"] = "/" + Path(path).name if path else ""
        yield File(film, version, season, episode, local_video(remote, kind), captions, str(info["Id"]), remote, revision)


def _shelf(server, types):
    rows = MediaDb().shelf_rows(server, types["movie"] + types["series"], titles_only=True, revisions=True)
    owners = {str(row.ITEM_ID): row for row in rows if re.fullmatch(r"[a-zA-Z0-9-]{1,128}", str(row.ITEM_ID))}
    revisions = {item: digest(tuple(getattr(row, k, None) for k in (
        "ID", "ITEM_TYPE", "TMDBID", "TITLE", "ORGIN_TITLE", "YEAR", "PATH", "DATE_CREATED", "SPEC_ETAG"
    ))) for item, row in owners.items()}
    return owners, revisions


def _changed_items(client, ids, series):
    """Only ask for tracks of explicit items or a newly added/changed series."""
    ids = sorted(ids)
    for i in range(0, len(ids), 40):
        batch = ids[i:i + 40]
        for info, _ in subtitle_automation._pages(client, "Movie,Episode", ids=batch, streams=True):
            if str(info["Id"]) not in batch:
                raise ValueError("媒体服务器未按条目筛选")
            yield info
    for parent in sorted(series):
        for info, _ in subtitle_automation._pages(client, "Episode", parent=parent, streams=True):
            if str(info.get("SeriesId")) != parent:
                raise ValueError("分集所属剧集不匹配")
            yield info


class Inventory:
    def __init__(self, scope):
        self.scope = scope
        self.files = {}
        self.dirty = set()
        self.observed = {}
        self.revisions = None
        self.scanning = self.updating = False
        self.checked = self.total = 0
        self.skipped = set()
        self.error = ""
        self.attempted = False
        self.writer = threading.Lock()
        try:
            stored = subtitle_index.load(scope)
            if stored:
                header, records = stored
                files = [File.restore(record) for record in records]
                self.files = {file.key: file for file in files}
                self.skipped = set(header["skipped"])
                self.revisions = header["revisions"]
                self.dirty.update(self._modified(subtitle_index.pending(scope)))
                # The worker queue is process-local. Never resurrect an interrupted job.
                self.dirty.update(f.key for f in files if any(e["state"] in _ACTIVE for e in f.entries))
        except (ValueError, TypeError, KeyError, AttributeError):
            self.files, self.revisions = {}, None
            log.warn("【字幕管理】索引格式已变化，将重新建立")

    def _modified(self, events):
        touched = {item[5:] for item in events.values() if item.startswith("file:")}
        if not touched:
            return set()
        return {f.key for f in self.files.values() if f.video and digest(str(f.video)) in touched}

    def _publish(self, files, revisions, skipped, events, rebuild):
        if self.scope != subtitle_automation._scope():
            raise ValueError("媒体库已变化")
        updates = {k: f.record() for k, f in files.items() if rebuild or f is not self.files.get(k)}
        removed = self.files.keys() - files.keys()
        if rebuild or updates or removed or events or revisions != self.revisions or skipped != self.skipped:
            header = dict(revisions=revisions, skipped=sorted(skipped))
            subtitle_index.save(self.scope, header, updates, removed, rebuild=rebuild, consumed=events)
            self.files, self.revisions, self.skipped = files, revisions, skipped
        self.error = ""

    def _manual_changes(self, fresh, ids, series):
        """Only an explicit refresh=changes may check folders for out-of-band edits."""
        directories = defaultdict(list)
        for file in fresh.values():
            if file.video:
                directories[file.video.parent].append(file)
            elif local_video(file.remote, file.film["type"]):
                ids.add(file.media_id)
        for folder, group in directories.items():
            try:
                mark = _stamp(folder)
            except OSError:
                # A disconnected volume must not empty the index.
                continue
            changed_stems = set()
            if any(f.folder != mark for f in group):
                # List a shared season folder once. A new subtitle for E01 should
                # not force a re-read of every episode in that directory.
                names = {f.video.name for f in group}
                known = {name for f in group for name in f.sidecars}
                try:
                    children = list(folder.iterdir())
                except OSError:
                    continue
                for child in children:
                    if child.suffix.lower() in VIDEO_EXTENSIONS and child.name not in names:
                        series.update(f.film["item_id"] for f in group if f.season)
                    if child.suffix.lower() in SUPPORTED_SUBTITLE_EXTENSIONS and child.name not in known:
                        stem = child.stem
                        while stem:
                            changed_stems.add(stem)
                            stem = stem.rpartition(".")[0]
            for f in group:
                try:
                    if _stamp(f.video) != f.stamp:
                        ids.add(f.media_id)
                        continue
                    if (f.video.stem not in changed_stems
                            and all(_stamp(folder / name) == value for name, value in f.sidecars.items())):
                        if mark != f.folder:
                            fresh[f.key] = replace(f, folder=mark)
                        continue
                except FileNotFoundError:
                    if not f.video.exists():
                        ids.add(f.media_id)
                        continue
                except OSError:
                    continue
                try:
                    fresh[f.key] = f.refreshed()
                except (OSError, SubtitleError):
                    ids.add(f.media_id)

    def _update(self, types, rebuild, manual):
        media = MediaServer()
        server = media.get_type().value
        if not media.server or server not in ("Jellyfin", "Emby"):
            raise ValueError
        events = subtitle_index.pending(self.scope)
        owners, revisions = _shelf(server, types)
        if rebuild:
            fresh, skipped = {}, set()
            records = subtitle_automation._pages(media.server, "Movie,Episode", streams=True)
        else:
            ids = {item for item in events.values() if ":" not in item}
            imports = {item[7:] for item in events.values() if item.startswith("import:")}
            if imports:
                ids.update(f.media_id for f in self.files.values()
                           if f.video and digest(str(f.video)) in imports)
            series = set()
            for item, signature in revisions.items():
                if self.revisions.get(item) != signature:
                    (ids if owners[item].ITEM_TYPE in types["movie"] else series).add(item)
            fresh = {k: f for k, f in self.files.items() if f.film["item_id"] in owners}
            for key in self._modified(events) & fresh.keys():
                try:
                    fresh[key] = fresh[key].refreshed()
                except (OSError, SubtitleError):
                    ids.add(fresh[key].media_id)
            if manual:
                self._manual_changes(fresh, ids, series)
            fresh = {k: f for k, f in fresh.items() if f.media_id not in ids and f.film["item_id"] not in series}
            skipped = self.skipped - ids - (self.revisions.keys() - revisions.keys())
            records = ((info, 0) for info in _changed_items(media.server, ids, series))
        for info, total in records:
            media_id = str(info["Id"])
            skipped.discard(media_id)
            if rebuild:
                self.total = total
                self.checked += 1
            try:
                matched = False
                for file in _files(info, owners, server, types["movie"]):
                    matched = True
                    try:
                        old = self.files.get(file.key)
                        if old and old.video == file.video:
                            file.sidecars = old.sidecars
                        file.inspect()
                        fresh[file.key] = file
                    except (OSError, SubtitleError):
                        skipped.add(media_id)
                if not matched:
                    skipped.add(media_id)
            except (OSError, SubtitleError, ValueError, RuntimeError):
                skipped.add(media_id)
        self._publish(fresh, revisions, skipped, events, rebuild)

    def run(self, types, rebuild, manual=False):
        with self.writer:
            try:
                self._update(types, rebuild, manual)
            except Exception as exc:
                log.warn(f"【字幕管理】读取片库失败：{type(exc).__name__}")
                self.error = "片库读取未完成，请检查媒体服务器或稍后刷新"
            finally:
                with _LOCK:
                    self.attempted = True
                    self.scanning = self.updating = False
            # An event may arrive after the transaction read its work list.
            # Never acknowledge it as part of that earlier batch.
            if not self.error:
                try:
                    if subtitle_index.pending(self.scope):
                        subtitle_index.schedule()
                except Exception as exc:
                    log.warn(f"【字幕管理】未能确认待更新记录：{type(exc).__name__}")

    def snapshot(self):
        # Never block the list on a media server request or mutate an already visible entry.
        if not self.writer.acquire(blocking=False):
            return list(self.files.values())
        try:
            recent = subtitle_sync.recent_states()
            transitions = {k: v for k, v in recent.items() if self.observed.get(k) != v}
            self.observed = recent
            with _LOCK:
                dirty, self.dirty = self.dirty, set()
            updates = {}
            for file in self.files.values():
                if file.key in dirty or any(
                    (pair := e.get("_pair")) and pair in transitions and transitions[pair] != e["state"]
                    for e in file.entries
                ):
                    try:
                        updates[file.key] = file.refreshed()
                    except (OSError, SubtitleError):
                        # An unavailable mount must not become a probe on every page poll.
                        # The next change event or explicit scan can revisit this file.
                        continue
            if updates and self.scope == subtitle_automation._scope():
                try:
                    subtitle_index.save(self.scope, None, {k: f.record() for k, f in updates.items()})
                except Exception:
                    self.dirty.update(updates)
                    raise
                self.files = {**self.files, **updates}
            return list(self.files.values())
        finally:
            self.writer.release()


def _inventory(scope):
    global _current
    if not _current or _current.scope != scope or not subtitle_index.path().is_file():
        _current = Inventory(scope)
    return _current


def maintain():
    """Drain queued events only. Never walk the library on a worker wake-up."""
    if not subtitle_index.path().is_file():
        return True
    scope = subtitle_automation._scope()
    if not scope or not subtitle_index.pending(scope):
        return True
    from web.ui import LIBRARY_TYPES
    with _LOCK:
        index = _inventory(scope)
        if index.revisions is None:
            return True
        if index.scanning or index.updating:
            return False
        index.updating = True
    index.run(LIBRARY_TYPES, False)
    return not index.error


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
    scope = subtitle_automation._scope()
    if not scope:
        raise SubtitleError("请先配置 Jellyfin 或 Emby", 409)
    with _LOCK:
        index = _inventory(scope)
        refresh = args.get("refresh")
        rebuild = index.revisions is None or refresh == "1"
        if (not index.scanning and not index.updating
                and (refresh in ("1", "changes") or (rebuild and not index.attempted))):
            index.scanning, index.updating = rebuild, not rebuild
            index.checked = index.total = 0
            index.error = ""
            try:
                threading.Thread(target=index.run, args=(types, rebuild, refresh == "changes"), daemon=True,
                                 name="subtitle-inventory").start()
            except RuntimeError:
                index.scanning = index.updating = False
                raise
        # Capture this before releasing the lock. A scan completing while the page
        # is assembled must not leave the client with an empty, "finished" page.
        scanning, updating = index.scanning, index.updating
        checked, expected, warning = index.checked, index.total, index.error
    files = index.snapshot()
    data = page(files, args, download)
    return dict(data, scanning=scanning, updating=updating, indexed=index.revisions is not None,
                checked=checked, expected=expected, skipped=len(index.skipped),
                warning=warning, engine=bool(timing.engine()))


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
