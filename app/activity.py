"""Durable personal activity. A disappearing queue entry is never proof of completion."""
import base64
import hashlib
import json
import os
import re
import time
from contextlib import contextmanager
from functools import wraps
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from sqlalchemy import Text, func, or_, select, text
from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.orm import Session

import log
from app.db.main_db import _Engine
from app.db.models import ActivityEvent as Event, ActivityTask as Task, DownloadOrder, DOWNLOADMEDIAIDENTITY, TRANSFERUNKNOWN
from app.db.models import ReleaseAlertRead
from app.download_media_identity import info_hash, tmdb_key
from app.utils.types import DownloaderType, MediaType, SyncType


SHARED = "shared-subscription"
DIRECTORY = "directory-review"
ACTIVE = ("submitted", "running", "queued", "paused", "awaiting")
WORKING = ACTIVE + ("complete", "sorted", "copying")
ISSUES = ("awaiting", "download_error", "missing", "unlinked", "transfer_error", "conflict", "identify")
ALERTS = ("match", "ready", "watched") + ISSUES


def can_handle_missing(task):
    return (task.state == "missing" and task.owner != DIRECTORY
            and task.client in (DownloaderType.QB.value, DownloaderType.TR.value)
            and bool(info_hash(task.digest)))


def optional(fn):
    """An unavailable inbox must not turn a successful submission into a retry."""
    @wraps(fn)
    def attempt(*args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except Exception as exc:
            log.warn(f"【动态】{fn.__name__} 未完成：{type(exc).__name__}")
    return attempt


def request_account():
    from web.security import account_key
    return account_key()


def torrent_digest(content):
    """Use the actual info hash, never a name, media ID or reusable queue number."""
    if isinstance(content, str):
        for xt in parse_qs(urlsplit(content).query).get("xt", []):
            if not xt.lower().startswith("urn:btih:"):
                continue
            value = xt[9:]
            if re.fullmatch("[A-Fa-f0-9]{40}", value):
                return value.lower()
            if re.fullmatch("[A-Za-z2-7]{32}", value):
                return base64.b32decode(value.upper()).hex()
    elif isinstance(content, bytes):
        from bencode import bdecode, bencode
        data = bdecode(content)
        info = data.get("info") or data.get(b"info")
        if info:
            encoded = bencode(info)
            if b"4:info" + encoded in content:
                return hashlib.sha1(encoded).hexdigest()
    return None


def _image(value):
    if not isinstance(value, str):
        return ""
    # No arbitrary origins, query parameters, client credentials or signed image URLs.
    if re.fullmatch(r"https?://image\.tmdb\.org/t/p/[\w./-]+", value):
        return value
    if re.fullmatch(r"/[\w-]+\.(jpg|png|webp)", value):
        return "https://image.tmdb.org/t/p/w780" + value
    return ""


def hash_media(db, digest):
    """Only public metadata from an exact hash. Never inherit ownership or source paths."""
    digest = info_hash(digest)
    if not digest:
        return {}
    found = {}
    rows = db.query(DOWNLOADMEDIAIDENTITY).filter(
        DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID.collate("NOCASE") == digest
    ).order_by(DOWNLOADMEDIAIDENTITY.ID.desc())
    for row in rows:
        key = tmdb_key(row.TYPE, row.TMDBID)
        if key:
            found.setdefault(key, dict(type=key[0], tmdbid=key[1], title=row.TITLE or "",
                                       year=row.YEAR or "", image=_image(row.POSTER), backdrop=_image(row.IMAGE)))
    if len(found) > 1:
        return None
    return next(iter(found.values()), {})


def merge_media(media, saved):
    if not saved:
        return
    saved_key = tmdb_key(saved.get("type"), saved.get("tmdbid"))
    if not saved_key:
        return
    key = tmdb_key(media.get("type"), media.get("tmdbid"))
    if key and key != saved_key:
        return
    for field in ("type", "tmdbid", "title", "original_title", "year", "image", "backdrop"):
        value = saved.get(field)
        if value and (not key or not media.get(field)):
            media[field] = value


def apply_hash_media(db, digest, media):
    merge_media(media, hash_media(db, digest))


def display_media_size(size):
    if not size:
        return ""
    return f"{size / 1024**3:.1f} GB" if size >= 1024**3 else f"{max(1, round(size / 1024**2))} MB"


def media_fields(media, subscription):
    def value(name):
        item = getattr(media, name, None)
        return str(item)[:250] if isinstance(item, (str, int, float)) else ""

    title = value("title") or value("cn_name") or value("en_name")
    episode = media.get_season_episode_string() if hasattr(media, "get_season_episode_string") else ""
    size = value("size")
    if size.isdigit() and int(size):
        size = display_media_size(int(size))
    elif not re.fullmatch(r"[\d.]+ ?[KMGT]i?B", size, re.I):
        size = ""
    resolution = value("resource_pix")
    return {
        "title": title or "未识别影片", "original_title": value("original_title"),
        "year": value("year"), "tmdbid": value("tmdb_id"),
        "type": "MOV" if getattr(media, "type", None) == MediaType.MOVIE else "TV",
        "episode": episode.replace(" ", "") if isinstance(episode, str) else "",
        "resolution": "4K" if resolution.lower() in ("4k", "2160p") else resolution,
        "effect": value("resource_effect"), "size": size, "subscription": subscription,
        "image": _image(value("poster_path")), "backdrop": _image(value("backdrop_path")),
    }


def delivery_plan(order, media, show_paths):
    """Use confirmed instructions, never guess a destination from a release name."""
    origin = media.get("origin")
    if not origin and media.get("subscription"):
        origin = "订阅"
    if order and not origin:
        origin = "资源搜索" if len(order.reference) == 64 else "手动添加"
    result = {"origin": origin or "手动添加", "method": media.get("delivery")}
    if order and show_paths:
        result.update(directory=order.directory, destination=order.stem or order.root)
    return result


@optional
def _watch_url(index):
    from app.mediaserver.media_server import MediaServer
    from app.utils.types import MediaServerType
    item = index.get("item")
    if index["server"] != "Jellyfin" or not item or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", str(item)):
        return
    service = MediaServer()
    if service.get_type() == MediaServerType.JELLYFIN:
        url = service.get_web_item_url(item)
        if isinstance(url, str) and urlsplit(url).scheme in ("http", "https") and urlsplit(url).hostname:
            return url


def _watchable(task, media, events, library):
    """Historical ready downloads already passed both checks. Directory-only imports did not."""
    index = media.pop("_index", None)
    media.pop("_linkJob", None)
    media.pop("_episodes", None)
    media.pop("_selected", None)
    media.pop("_requestedEpisodes", None)
    if (task.state != "ready" or media.get("delivery") == "save"
            or not any(event["kind"] == "complete" for event in events)):
        return False
    events[0]["watchable"] = True
    if index and index.get("files") == sorted(json.loads(task.files or "[]")):
        if library and (url := _watch_url(index)):
            media["watchUrl"] = url
        # Preserve revision order when the system clock changed. Insert only the
        # two milestones that may have been observed before download completion.
        if index.get("linked"):
            original = next((event for event in events if event["kind"] == "sorted"), None)
            if original:
                events.remove(original)
                original["time"] = index["linked"]
                _insert_milestone(events, original)
        _insert_milestone(events, {"kind": "indexed", "time": index["time"], "detail": index["server"]})
    return True


def _insert_milestone(events, event):
    pos = next((i for i in range(1, len(events)) if events[i]["time"] <= event["time"]), len(events))
    events.insert(pos, event)


class ActivityLog:
    def __init__(self, engine=None):
        self.engine = engine or _Engine

    @contextmanager
    def writer(self):
        # Serialize read-modify-write transitions across the web and scheduler processes.
        with Session(self.engine, expire_on_commit=False) as db, db.begin():
            db.execute(text("BEGIN IMMEDIATE"))
            yield db

    @staticmethod
    def append(db, task, kind, detail="", *, alert=True, at=None):
        if task.state == kind:
            return
        if task.state == "ready":
            # Older directory links could already be indexed while the source
            # was downloading. Only a verified, unfinished link can resume.
            if (task.owner != DIRECTORY or kind not in ACTIVE + ("complete",)
                    or not json.loads(task.media).get("_linkJob")
                    or db.query(Event.id).filter_by(task=task.id, kind="complete").first()):
                return
        event = Event(task=task.id, kind=kind, detail=detail, time=int(time.time()) if at is None else at)
        db.add(event)
        db.flush()
        task.state, task.latest = kind, event.id
        if alert and (kind in ALERTS or (kind == "complete" and json.loads(task.media).get("delivery") == "save")):
            task.unread, task.read_batch = 1, None

    def create(self, owner, media):
        if not owner:
            return None
        with self.writer() as db:
            row = Task(owner=owner, created=int(time.time()), media=json.dumps(media, ensure_ascii=False))
            db.add(row)
            db.flush()
            if media["subscription"]:
                self.append(db, row, "match", " · ".join(filter(None, [media.get("resolution"), media.get("effect")])))
            else:
                self.append(db, row, "manual")
            return row.id

    def bind(self, task_id, client, digest):
        with self.writer() as db:
            task = db.get(Task, task_id)
            # A downloader may return success for an already queued hash. It does
            # not transfer ownership or allow another account to control that job.
            if digest and db.query(Task.id).filter(
                Task.client == client, Task.digest == digest,
                Task.state.in_(ACTIVE + ("manual", "match", "complete", "conflict", "transfer_error", "identify", "copying")),
            ).first():
                digest = None
            task.client, task.digest = client, digest
            if digest:
                media = json.loads(task.media)
                apply_hash_media(db, digest, media)
                task.media = json.dumps(media, ensure_ascii=False)
            return digest

    def submitted(self, task_id, success):
        with self.writer() as db:
            task = db.get(Task, task_id)
            if task.state not in ("match", "manual"):
                return
            status = "download_error"
            if success:
                supported = task.client in (DownloaderType.QB.value, DownloaderType.TR.value)
                status = "submitted" if task.digest and supported else "unlinked"
            self.append(db, task, status, task.client or "")

    def observe(self, task_id, state, source=None, live=None):
        with self.writer() as db:
            task = db.get(Task, task_id)
            if not task or task.state not in ACTIVE + ("missing", "download_error", "manual", "match"):
                return
            if source:
                task.source = os.path.normpath(source)
            task.live = json.dumps(live) if live else None
            if (state == "paused" and task.state in ("submitted", "awaiting")
                    and json.loads(task.media)["subscription"] and live and live["progress"] == 0):
                state = "awaiting"
            if state == "complete":
                media = json.loads(task.media)
                if not media.get("image") or not tmdb_key(media.get("type"), media.get("tmdbid")):
                    apply_hash_media(db, task.digest, media)
                    task.media = json.dumps(media, ensure_ascii=False)
                detail = media.get("size")
            else:
                detail = task.client
            self.append(db, task, state, detail)
            if state == "missing":
                from app.subscription_queue import restore_removed
                restore_removed(db, json.loads(task.media))

    def transfer(self, task_id, files=None, failure=None, conflict=None, identified=None):
        with self.writer() as db:
            task = db.get(Task, task_id)
            if not task or task.state not in ("complete", "conflict", "transfer_error", "identify"):
                return
            if json.loads(task.media).get("delivery") == "save":
                return
            # A watcher retry must not replace an actionable issue with a generic
            # error and turn the same read item back into an unread alert.
            if task.state in ("identify", "conflict") and failure and not conflict:
                return
            if task.state == "identify" and conflict and not json.loads(task.media).get("tmdbid"):
                return
            if conflict:
                task.conflict = json.dumps(conflict, ensure_ascii=False)
                self.append(db, task, "conflict", "目标文件已存在")
            elif failure:
                if files:
                    # A partially imported pack still needs review. Retain its
                    # successful paths without announcing the whole season as ready.
                    task.files = json.dumps(files, ensure_ascii=False)
                self.append(db, task, "transfer_error", failure)
            elif files:
                self.record_files(db, task, files, identified)

    def record_files(self, db, task, files, identified=None, *, at=None):
        """Finish a matched transfer in the same transaction as the ownership check."""
        task.files = json.dumps(files, ensure_ascii=False)
        media = json.loads(task.media)
        if identified:
            merge_media(media, identified)
            task.media = json.dumps(media, ensure_ascii=False)
        if unknown := media.get("_unknown"):
            db.query(TRANSFERUNKNOWN).filter_by(
                ID=unknown, PATH=task.source, STATE="N").update({"STATE": "Y"})
        task.conflict = None
        self.append(db, task, "sorted", f"{len(files)} 个文件", at=at)

    def ready(self, task_id, version, server, files=None, item_id=None, linked_at=None):
        """Remember early visibility without ending a download or changing its unread revision."""
        with self.writer() as db:
            task = db.get(Task, task_id)
            if not task or task.latest != version or task.state not in ACTIVE + ("complete", "sorted"):
                return False
            media = json.loads(task.media)
            if media.get("delivery") == "save":
                return False
            if files is None:
                if task.state != "sorted":
                    return False
                files = json.loads(task.files or "[]")
            if not files or (task.state == "sorted" and sorted(files) != sorted(json.loads(task.files or "[]"))):
                return False
            previous = media.get("_index", {})
            if (previous.get("server") != server or previous.get("files") != sorted(files)
                    or (previous.get("item") and previous["item"] != item_id)):
                previous = {"server": server, "files": sorted(files), "time": int(time.time())}
            previous["item"] = item_id
            if linked_at:
                previous["linked"] = linked_at
            media["_index"] = previous
            task.media = json.dumps(media, ensure_ascii=False)
            if task.state == "sorted":
                # Re-adding a previously finished hash must not alert the same
                # owner for the same target twice. Different editions stay independent.
                repeated = task.digest and db.query(Task.id).filter_by(
                    owner=task.owner, client=task.client, digest=task.digest, files=task.files, state="ready"
                ).first()
                # A directory link alone may still point at a growing download.
                directory_only = task.owner == DIRECTORY and (media.get("origin") == SyncType.MON.value
                                                               or media.get("_linkJob")) and not (
                    db.query(Event.id).filter_by(task=task.id, kind="complete").first()
                )
                self.append(db, task, "ready", server, alert=not repeated and not directory_only)
            return True

    @staticmethod
    def scope(db, owner, admin, directory=False, *, downloads=True, watched=False):
        owners = [owner] if owner and owner not in (SHARED, DIRECTORY) else []
        if watched and owners:
            from app.watched_movies import inbox_owner
            if viewer := inbox_owner(db, owner):
                owners.append(viewer)
        if admin and owner:
            owners.append(SHARED)
            if directory:
                owners.append(DIRECTORY)
        tasks = db.query(Task).filter(Task.owner.in_(owners))
        if not downloads:
            tasks = tasks.filter(func.coalesce(func.json_extract(Task.media, "$.origin"), "") != "下载识别")
        return tasks

    def inbox(self, owner, admin, *, count_only=False, tab="all", query="", film_keys=(), queue=False, limit=50, before=None,
              files=False, item_id=None, film=None, plans=False, library=False, downloads=False, history=False,
              watched=False, oldest=False):
        from app.activity_specs import declared_formats, library_formats

        with Session(self.engine) as db:
            # SQLite otherwise starts the read transaction only after the first write.
            db.execute(text("BEGIN"))
            scope = self.scope(db, owner, admin, directory=files, downloads=downloads,
                               watched=watched and library and not film)
            tasks = scope
            result = {"unread": tasks.filter(Task.unread == 1).count()}
            if count_only:
                return result
            result["issues"] = tasks.filter(Task.state.in_(ISSUES)).count()
            result["revision"] = tasks.with_entities(func.max(Task.latest)).scalar() or 0
            # Match aliases inside this account's scope, before filtering and pagination.
            # One bound value also handles searches larger than SQLite's variable limit.
            by_title = None
            if query and library and film_keys:
                keys = func.json_each(json.dumps(film_keys)).table_valued("value")
                identity = func.json_extract(Task.media, "$.type") + ":" + func.json_extract(Task.media, "$.tmdbid")
                by_title = identity.in_(select(keys.c.value))
                if queue and downloads:
                    result["queueKeys"] = [key for key, in tasks.with_entities(identity).filter(by_title).distinct()]
            if item_id:
                tasks = tasks.filter(Task.id == item_id)
            if film:
                kind, mid = film
                tasks = tasks.filter(func.json_extract(Task.media, "$.type") == kind,
                                     func.json_extract(Task.media, "$.tmdbid").cast(Text) == mid)
                if history and (downloads or files):
                    from app.film_history import film_history
                    # Compare against all visible tasks, including older pages. History
                    # has no personal ownership, revision, actions or unread state.
                    result["history"] = film_history(db, tasks, kind, mid, downloads=downloads,
                                                     organize=files, library=library)
            saved_only = func.coalesce(func.json_extract(Task.media, "$.delivery"), "") == "save"
            if tab == "unread":
                tasks = tasks.filter(Task.unread == 1)
            elif tab == "watched":
                tasks = tasks.filter(Task.state == "watched")
            elif tab == "active":
                tasks = tasks.filter(Task.state.in_(WORKING), ~((Task.state == "complete") & saved_only))
            elif tab == "watchable":
                # Also include existing confirmed downloads without rewriting their read state.
                complete = db.query(Event).filter(Event.task == Task.id, Event.kind == "complete").correlate(Task).exists()
                tasks = tasks.filter(Task.state == "ready", ~saved_only, complete)
            elif tab == "issues":
                tasks = tasks.filter(Task.state.in_(ISSUES))
            elif tab == "completed":
                # Submission history and a task disappearing from a queue are not completion signals.
                pack = (Task.state == "handled") & func.json_extract(Task.media, "$._episodes").isnot(None)
                tasks = tasks.filter(Task.client.isnot(None), Task.client != "",
                                     Task.state.in_(("complete", "sorted", "ready", "copying")) | pack)
            # Late imports retain their original dates. Keep the event ID as the
            # public cursor and revision, even if the task has since advanced.
            tasks = tasks.join(Event, Event.id == Task.latest)
            oldest = oldest and tab == "watched"
            if before:
                stamp = (scope
                         .join(Event, Event.task == Task.id).filter(Event.id == before)
                         .with_entities(Event.time).scalar())
                if stamp is None:
                    tasks = tasks.filter(Task.latest > before if oldest else Task.latest < before)
                elif oldest:
                    tasks = tasks.filter((Event.time > stamp) | ((Event.time == stamp) & (Task.latest > before)))
                else:
                    tasks = tasks.filter((Event.time < stamp) | ((Event.time == stamp) & (Task.latest < before)))
            if query:
                fields = [func.json_extract(Task.media, "$." + key)
                          for key in ("title", "original_title", "year", "episode", "resolution")]
                matches = [field.contains(query, autoescape=True) for field in fields]
                if by_title is not None:
                    matches.append(by_title)
                tasks = tasks.filter(or_(*matches))
            if tab == "watched" and not before:
                result["ticketCount"] = tasks.count()
            order = (Event.time, Task.latest) if oldest else (Event.time.desc(), Task.latest.desc())
            rows = tasks.order_by(*order).limit(limit + 1).all()
            result["more"] = len(rows) > limit
            rows = rows[:limit]
            timelines = {r.id: [] for r in rows}
            orders = {}
            if plans and timelines:
                orders = {o.task_id: o for o in db.query(DownloadOrder).filter(DownloadOrder.task_id.in_(timelines))}
            for event in db.query(Event).filter(Event.task.in_(timelines)).order_by(Event.id.desc()):
                timelines[event.task].append({"kind": event.kind, "time": event.time, "detail": event.detail})
            items = []
            destinations = {}
            for r in rows:
                media = json.loads(r.media)
                events = timelines[r.id]
                watchable = _watchable(r, media, events, library)
                unknown_id = media.pop("_unknown", None)
                media.pop("_copy", None)
                torrent = media.pop("_torrent", None)
                if torrent and downloads:
                    media["torrentChoices"] = torrent["choices"]
                item = {**media, "id": r.id, "revision": r.latest,
                        "unread": bool(r.unread), "shared": r.owner == SHARED and media.get("origin") != "下载识别",
                        "state": r.state, "watchable": watchable, "events": events, "client": r.client,
                        "live": json.loads(r.live) if r.live and r.state in ACTIVE else None}
                if downloads and can_handle_missing(r):
                    item["canHandleMissing"] = True
                item["formats"] = {} if r.state == "ready" else declared_formats(media)
                if library and r.state == "ready" and r.files and media.get("tmdbid"):
                    destinations[r.id] = json.loads(r.files)
                if plans and r.client:
                    item["plan"] = delivery_plan(orders.get(r.id), media, files and r.owner == owner)
                if files:
                    if r.state == "identify" and unknown_id:
                        item["review"] = "identify"
                    if r.owner == DIRECTORY:
                        item["directory"] = True
                    item["files"] = [os.path.basename(p) for p in json.loads(r.files or "[]")]
                    if r.state == "conflict" and r.conflict:
                        if media["type"] == "MOV":
                            item["review"] = "conflict"
                        info = json.loads(r.conflict)
                        item["conflict"] = {key: os.path.basename(info[key]) for key in ("old", "new")}
                        item["conflict"].update(oldSize=info["oldSize"], newSize=info["newSize"])
                items.append(item)
            if watched and any(r.state == "watched" for r in rows):
                from app.movie_tickets import attach_tickets
                attach_tickets(db, owner, items)
        if destinations:
            optional(library_formats)(items, destinations)
        return {**result, "items": items}

    def mark(self, owner, admin, operation, revision=None, task_id=None, batch=None, *, directory=False,
             downloads=False, releases=(), watched=False):
        with self.writer() as db:
            tasks = self.scope(db, owner, admin, directory=directory, downloads=downloads, watched=watched)
            token = uuid4().hex if operation == "all" else None
            if releases:
                # Undo only the unread notices consumed by this exact batch.
                db.execute(insert(ReleaseAlertRead).on_conflict_do_nothing(),
                           [dict(ACCOUNT=owner, RELEASE=key, BATCH=token) for key in releases])
            if operation == "release":
                return {"saved": True}
            if operation == "all":
                tasks.filter(Task.unread == 1, Task.latest <= revision).update(
                    {Task.unread: 0, Task.read_batch: token}, synchronize_session=False)
                return {"batch": token}
            if operation == "undo":
                db.query(ReleaseAlertRead).filter_by(ACCOUNT=owner, BATCH=batch).delete(synchronize_session=False)
                tasks.filter(Task.read_batch == batch).update(
                    {Task.unread: 1, Task.read_batch: None}, synchronize_session=False)
            else:
                updated = tasks.filter(Task.id == task_id, Task.latest == revision).update(
                    {Task.unread: int(operation == "unread"), Task.read_batch: None}, synchronize_session=False)
                if not updated:
                    return None
            return {"saved": True}


@optional
def begin_download(media):
    subscription = hasattr(media, "_activity_subscription")
    owner = (media._activity_subscription or SHARED) if subscription else request_account()
    if owner and isinstance(owner, str):
        fields = media_fields(media, subscription)
        requested = getattr(media, "_requested_episodes", None)
        if isinstance(requested, (list, set, tuple)):
            fields["_requestedEpisodes"] = sorted(requested)
        return ActivityLog().create(owner, fields)


@optional
def bind_download(task_id, client, content):
    digest = torrent_digest(content) if client in (DownloaderType.QB, DownloaderType.TR) else None
    if task_id:
        return ActivityLog().bind(task_id, client.value, digest)
    return digest


@optional
def finish_download(task_id, success):
    if task_id:
        ActivityLog().submitted(task_id, success)
