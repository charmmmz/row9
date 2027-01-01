"""Track only magnets added by an active subscription. Never delete downloads."""
import json
import time
from dataclasses import dataclass

from sqlalchemy import func
from sqlalchemy.orm import Session, object_session

import log
from app.activity import ACTIVE, ActivityLog, Task, torrent_digest
from app.db.models import RSSMOVIES, RSSTVS, SubscriptionEvent
from app.db.models import SubscriptionAttempt as Attempt
from app.download_media_identity import info_hash
from app.download_state import torrent_fields
from app.release_preferences import ReleasePreference, preference_for
from app.subscription_selection import priority_number, subscription_candidate
from app.utils.types import DownloaderType

METADATA_TIMEOUT = 30 * 60
# The activity monitor runs every 12s. Don't charge downtime to the torrent.
MAX_SAMPLE_GAP = 60


@dataclass(frozen=True)
class Plan:
    scope: str
    rss_id: int
    movie: bool
    failed: frozenset
    pending: bool
    started: int | None
    preference: ReleasePreference = ReleasePreference()


def _scope(db, row):
    # SQLite can reuse RSS IDs. Pausing and resuming should keep the attempt,
    # but cancellation, re-adding and editing must invalidate the old plan.
    kind = "MOV" if isinstance(row, RSSMOVIES) else "TV"
    season = getattr(row, "SEASON", None)
    revision = db.query(func.max(SubscriptionEvent.ID)).filter_by(
        TYPE=kind, TMDBID=row.TMDBID, SEASON=season
    ).filter(SubscriptionEvent.ACTION.in_(("added", "edit", "cancel"))).scalar()
    return f"{kind}:{row.ID}:{row.TMDBID}:{season}:{revision or 0}"


def plan_for(row):
    if row.FUZZY_MATCH or not row.TMDBID:
        return None
    db = object_session(row)
    if db is None:
        return None
    scope = _scope(db, row)
    jobs = db.query(Attempt.status, Task.digest, Task.state, Attempt.priority).join(
        Task, Task.id == Attempt.task_id).filter(Attempt.scope == scope).all()
    movie = isinstance(row, RSSMOVIES)
    exclusive = movie or row.OVER_EDITION
    failed = frozenset(digest for status, digest, _, _ in jobs if status == "failed")
    waiting = any(status in ("waiting", "stopping") and state in ACTIVE + ("match",)
                  for status, _, state, _ in jobs)
    # Upgrade subscriptions remain active after advancing a rung. Do not
    # process the previous successful submission again on every later search.
    started = max((rank for status, _, state, rank in jobs if status == "started"
                   and (not row.OVER_EDITION or not row.FILTER_ORDER or rank > row.FILTER_ORDER)
                   and state not in ("missing", "unlinked", "download_error")), default=None)
    preference = preference_for(db, row.ACTIVITY_OWNER) or ReleasePreference()
    return Plan(scope, row.ID, movie, failed, bool(exclusive and waiting),
                started if exclusive and not waiting else None, preference.for_subscription(row))


def apply_preference(filters, plan):
    if isinstance(plan, Plan) and plan.preference.four_k_atmos:
        filters.update(pix="4k", prefer_atmos=True)


def eligible(item, plan=None, *, primary_only=False):
    if not subscription_candidate(item):
        return False
    if not isinstance(plan, Plan):
        return True
    if plan.pending or plan.started is not None:
        return False
    if plan.preference.four_k_atmos and plan.preference.item_tier(item) < (2 if primary_only else 1):
        return False
    if not plan.failed:
        return True
    if info_hash(getattr(item, "_indexer_hash", None)) in plan.failed:
        return False
    url = getattr(item, "enclosure", None)
    return not (isinstance(url, str) and url.startswith("magnet:")
                and torrent_digest(url) in plan.failed)


def _read(client, qb, digest):
    rows, failed = client.get_torrents(ids=[digest]) if qb else client.get_torrents()
    if failed:
        raise ConnectionError("下载器不可用")
    for row in rows:
        if (row.get("hash", "") if qb else row.hashString).lower() == digest:
            return torrent_fields(row)
    return None


def reserve(item, task_id, client, kind, content):
    """Called once the downloader and final hash are known, before adding it."""
    plan = getattr(item, "_subscription_plan", None)
    if not isinstance(plan, Plan) or kind not in (DownloaderType.QB, DownloaderType.TR):
        return True
    if not isinstance(content, str) or not content.startswith("magnet:"):
        if plan.failed and torrent_digest(content) in plan.failed:
            return False
        return True
    digest = torrent_digest(content)
    if not task_id or not info_hash(digest) or digest in plan.failed:
        return False
    # A client's successful "add" may just mean that the magnet already exists.
    if _read(client, kind == DownloaderType.QB, digest) is not None:
        return False
    with ActivityLog().writer() as db:
        row = db.get(RSSMOVIES if plan.movie else RSSTVS, plan.rss_id)
        if not row or row.STATE not in ("R", "S"):
            return False
        current = plan_for(row)
        if not current or current.scope != plan.scope or not eligible(item, current) or digest in current.failed:
            return False
        db.add(Attempt(task_id=task_id, scope=plan.scope, rss_id=plan.rss_id, movie=plan.movie,
                       priority=priority_number(getattr(item, "res_order", None))))
    item._awaiting_magnet = True
    return True


def _progress(row, qb):
    """Separate metadata acquisition from a queued magnet or an actual payload."""
    if qb:
        added, state = row.get("added_on"), row.get("state")
        waiting = state in ("metaDL", "forcedMetaDL") and row.get("has_metadata") is not True
        paused = state in ("pausedDL", "stoppedDL") and row.get("has_metadata") is not True
        payload = (row.get("progress") or 0) > 0 or (row.get("downloaded") or 0) > 0
    else:
        added, state = row.get("addedDate"), row.get("status")
        waiting = state == 4 and row.get("metadataPercentComplete", 1) < 1
        paused = state == 0 and row.get("metadataPercentComplete", 1) < 1
        payload = (row.get("percentDone") or 0) > 0 or (row.get("downloadedEver") or 0) > 0
    if payload:
        return added, "started"
    if waiting:
        return added, "metadata"
    return added, "paused" if paused else "idle"


def _subscription(db, attempt):
    row = db.get(RSSMOVIES if attempt.movie else RSSTVS, attempt.rss_id)
    if row and _scope(db, row) == attempt.scope:
        return row
    return None


def _timeout(store, client, qb, task_id, digest, added):
    # No network operation while holding SQLite's writer lock.
    fresh = _read(client, qb, digest)
    if fresh is None or _progress(fresh, qb) != (added, "metadata"):
        return
    with store.writer() as db:
        attempt = db.get(Attempt, task_id)
        task = db.get(Task, task_id)
        if not attempt or attempt.status != "waiting" or not task or task.state != "running":
            return
        row = _subscription(db, attempt)
        if not row or row.STATE != "R" or task.digest != digest or attempt.added != added:
            return
        attempt.status = "stopping"
    if client.stop_torrents(ids=[digest]) is False:
        with store.writer() as db:
            db.query(Attempt).filter_by(task_id=task_id, status="stopping").update({"status": "waiting"})
        return
    # Some clients acknowledge stop before their next snapshot reflects it.
    # Confirm the pause immediately when possible, otherwise on the next poll.
    stopped = _read(client, qb, digest)
    if stopped is not None and _progress(stopped, qb) == (added, "paused"):
        with store.writer() as db:
            attempt = db.get(Attempt, task_id)
            task = db.get(Task, task_id)
            if attempt and task and task.digest == digest and attempt.added == added:
                _retry(db, store, attempt, task, _subscription(db, attempt))


def _retry(db, store, attempt, task, row):
    if not row or row.STATE != "R" or attempt.status != "stopping" or task.state not in ("running", "paused"):
        return
    attempt.status = "failed"
    store.append(db, task, "paused", "未获取到元数据，订阅将重新选源")
    if not attempt.movie:
        from app.subscription_queue import restore_removed
        restore_removed(db, json.loads(task.media), rss_id=attempt.rss_id)
    row.STATE = "D"
    log.info(f"【订阅】下载任务 {task.id} 等待元数据超时，已暂停并重新排入搜索队列")


def monitor_attempts(store, client, kind, tasks, snapshots):
    ids = [t.id for t in tasks if t.digest in snapshots]
    if not ids:
        return
    tracked = (Attempt.task_id.in_(ids), Attempt.status.in_(("waiting", "stopping")))
    with Session(store.engine) as db:
        if not db.query(Attempt.task_id).filter(*tracked).first():
            return
    qb = kind == DownloaderType.QB.value
    now = int(time.time())
    due = []
    with store.writer() as db:
        for attempt, task in db.query(Attempt, Task).join(Task, Task.id == Attempt.task_id).filter(*tracked):
            row = _subscription(db, attempt)
            if not row or task.client != kind or task.digest not in snapshots:
                attempt.status = "detached"
                continue
            added, phase = _progress(snapshots[task.digest], qb)
            if not added or not task.created - 5 <= added <= task.created + 120 or (
                    attempt.added and attempt.added != added):
                attempt.status = "detached"
                continue
            attempt.added = added
            if row.STATE != "R":
                attempt.sampled = None
                continue
            if phase == "started":
                attempt.status = "started"
                if attempt.movie or row.OVER_EDITION:
                    row.STATE = "D"
                continue
            if attempt.status == "stopping":
                if phase == "paused":
                    _retry(db, store, attempt, task, row)
                    continue
                if phase != "metadata" or now - (attempt.sampled or 0) < MAX_SAMPLE_GAP:
                    continue
                attempt.status = "waiting"
            if phase != "metadata" or task.state != "running":
                attempt.sampled = None
                continue
            if attempt.sampled and 0 < now - attempt.sampled <= MAX_SAMPLE_GAP:
                attempt.seconds += now - attempt.sampled
            attempt.sampled = now
            if attempt.seconds >= METADATA_TIMEOUT:
                due.append((task.id, task.digest, added))
    for job in due:
        _timeout(store, client, qb, *job)
