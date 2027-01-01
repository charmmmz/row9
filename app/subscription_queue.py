"""Episode coverage for exact TV subscriptions. Queued files are not library files."""
import json
import re
import time

from sqlalchemy import Text, func, or_
from sqlalchemy.orm import Session

from app.activity import ACTIVE, ActivityLog, Event, Task
from app.db.models import DOWNLOADMEDIAIDENTITY, RSSTVEPISODES, RSSTVS, SubscriptionAttempt
from app.download_media_identity import info_hash, tmdb_key
from app.subscription_selection import SPLIT_SEASON


def _episodes(media, season, total, title=""):
    match = re.fullmatch(r"S(\d{1,3})(?:\s*E(\d{1,4})(?:-E?(\d{1,4}))?)?", media.get("episode") or "", re.I)
    if not match or int(match[1]) != season:
        return set()
    if match[2]:
        first, last = int(match[2]), int(match[3] or match[2])
        numbers = set(range(first, min(last, total) + 1)) if first else set()
    elif "_requestedEpisodes" not in media and SPLIT_SEASON.search(title or ""):
        return set()
    else:
        numbers = set(range(1, total + 1))
    # A single torrent can be submitted with only a subset of files enabled.
    if "_requestedEpisodes" in media:
        numbers.intersection_update(media["_requestedEpisodes"])
    return numbers


def _pending(db, mid, season, total):
    # The activity monitor already reconciles the shared queue by client, hash
    # and add time. Do not poll every downloader again for every RSS article.
    # Allow the same import window as the monitor for recently finished jobs.
    recent = Event.time >= int(time.time()) - 86400
    # After splitting a completed pack, its per-episode rows have files but
    # deliberately no torrent controls. Keep them covered until the library syncs.
    imported = (Task.state == "sorted") & Task.files.isnot(None) & recent
    tracked = (Task.client.isnot(None) & Task.digest.isnot(None)
               & (Task.state.in_(ACTIVE) | ((Task.state == "complete") & recent)))
    jobs = db.query(Task.media, Task.digest, Task.state, DOWNLOADMEDIAIDENTITY.TYPE,
                    DOWNLOADMEDIAIDENTITY.TMDBID, DOWNLOADMEDIAIDENTITY.TORRENT_NAME).outerjoin(
        Event, Task.latest == Event.id
    ).outerjoin(
        DOWNLOADMEDIAIDENTITY, DOWNLOADMEDIAIDENTITY.DOWNLOAD_ID.collate("NOCASE") == Task.digest
    ).filter(
        func.json_extract(Task.media, "$.type") == "TV",
        func.json_extract(Task.media, "$.tmdbid").cast(Text) == str(mid),
        ~Task.id.in_(db.query(SubscriptionAttempt.task_id).filter_by(status="failed")),
        or_(tracked, imported),
    ).all()
    covered = set()
    conflicts = {digest for _, digest, _, kind, tmdbid, _ in jobs
                 if tmdbid and tmdb_key(kind, tmdbid) != ("TV", str(mid))}
    for raw, digest, state, _, _, title in jobs:
        media = json.loads(raw)
        if digest in conflicts or media.get("removal"):
            continue
        if not info_hash(digest) and (state != "sorted" or "E" not in (media.get("episode") or "")):
            continue
        if state not in ACTIVE and media.get("delivery") == "save":
            continue
        covered.update(_episodes(media, season, total, title))
    return covered


def pending_episodes(mid, season, total):
    with Session(ActivityLog().engine) as db:
        return _pending(db, mid, season, total)


def exclude_pending(needs):
    """Narrow a single subscription batch. An empty episode list means *all*."""
    mid, rows = next(iter(needs.items()))
    scope = rows[0]
    total = scope["total_episodes"]
    required = set(scope["episodes"] or range(1, total + 1))
    covered = required.intersection(pending_episodes(mid, scope["season"], total))
    if covered:
        if covered == required:
            return {}, True
        scope["episodes"] = sorted(required - covered)
        scope.pop("prefer_pack", None)
    return needs, bool(covered)


def restore_removed(db, media, *, rss_id=None):
    """Reopen just the removed episodes in the existing subscription transaction."""
    key = tmdb_key(media.get("type"), media.get("tmdbid"))
    if not key or key[0] != "TV":
        return
    for row in db.query(RSSTVS).filter_by(TMDBID=key[1]):
        if rss_id is not None and row.ID != rss_id:
            continue
        match = re.fullmatch(r"S(\d+)", row.SEASON or "", re.I)
        if not match or not row.TOTAL or row.OVER_EDITION or row.FUZZY_MATCH:
            continue
        season, start = int(match[1]), row.CURRENT_EP or 1
        removed = _episodes(media, season, row.TOTAL).intersection(range(start, row.TOTAL + 1))
        if not removed:
            continue
        record = db.query(RSSTVEPISODES).filter_by(RSSID=str(row.ID)).first()
        if not record and row.LACK != 0:
            # No cached subset means the next search already checks the entire range.
            continue
        remaining = {int(n) for n in re.findall(r"\d+", record.EPISODES or "")} if record else set()
        remaining.update(removed)
        remaining.intersection_update(range(start, row.TOTAL + 1))
        remaining.difference_update(_pending(db, key[1], season, row.TOTAL))
        if not record:
            record = RSSTVEPISODES(RSSID=str(row.ID))
            db.add(record)
        record.EPISODES = ",".join(map(str, sorted(remaining)))
        row.LACK = len(remaining)
