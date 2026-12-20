"""Project the same account-scoped milestones into notifications and Live Activities."""
import json
import re
import time
from urllib.parse import urlsplit

from sqlalchemy import func
from sqlalchemy.orm import Session

from app.activity import DIRECTORY, ActivityLog, Event, Task, _image, optional
from app.activity_specs import declared_formats, library_formats

ISSUE_TEXT = {
    "identify": ("待确认", "未能确定影片，请确认片名"),
    "conflict": ("待确认", "已有同名文件，请选择要保留的版本"),
    "download_error": ("下载异常", "下载器未能完成任务，请检查下载状态"),
    "transfer_error": ("整理失败", "文件未能入库，请检查整理记录"),
    "missing": ("任务丢失", "下载器中找不到这项任务"),
    "unlinked": ("未关联下载", "未能核对下载任务，请查看记录"),
    "awaiting": ("等待开始", "订阅的下载已暂停，请确认是否继续"),
}


def _reader(username):
    from web.backend.user import User
    return User().get_user(username)


def _rights(user):
    return set((user.pris or "").split(","))


def _scope(db, user):
    rights = _rights(user)
    return ActivityLog.scope(db, user.account_key, user.id == 0,
                             directory="媒体整理" in rights, downloads="下载管理" in rights)


def _artwork(media):
    # Only a public TMDB filename travels through APNs. Never relay a NAS address or signed URL.
    path = urlsplit(_image(media.get("backdrop"))).path
    if re.fullmatch(r"/t/p/[\w-]+/[\w-]{1,96}\.(?:jpg|png)", path):
        return path.rsplit("/", 1)[-1]


def _public_title(media):
    title = (media.get("title") or "").strip()
    if media.get("_torrent") or re.search(r"[/\\]|\.(?:mkv|mp4|avi|torrent|m2ts|iso)$", title, re.I):
        return ""
    return title


def _episode(code):
    found = re.fullmatch(r"S([0-9]{1,3})E([0-9]{1,4})", code, re.I)
    if found:
        return f"第 {int(found[1])} 季第 {int(found[2])} 集"
    return code


def notification(item, can_queue):
    """Generate a short system banner and the public fields for its expanded view."""
    state = item["state"]
    title = str(item.get("title") or "下载任务").strip()[:100]
    episode = str(item.get("episode") or "")[:30]
    formats = item.get("formats") or {}
    category = "ROW9_TASK"
    if state == "ready":
        label = "可观看"
        mode = {"vision": "杜比视界", "hdr": "HDR", "plus": "HDR10+"}.get(formats.get("effect"), "")
        version = " ".join(filter(None, (formats.get("resolution"), mode)))
        if episode:
            body = _episode(episode) + "已可观看"
        elif version:
            body = version + " 版已可观看"
        else:
            body = "已入库，可以观看了"
        if can_queue:
            category = "ROW9_WATCH"
    elif state == "complete":
        label = "下载完成"
        body = (_episode(episode) if episode else "") + "下载完成，已保存到 NAS"
    else:
        label, body = ISSUE_TEXT[state]
        category = "ROW9_REVIEW"
        if state == "identify":
            # The unresolved title can be a filename. It is not suitable for a lock screen.
            title = "需要确认片名"
            if item.get("choices"):
                body = "匹配到多个候选影片，请选择正确版本"
        elif episode:
            title += " · " + episode

    fields = dict(task=item["id"], revision=item["revision"], title=title, status=label, body=body,
                  subtitle=episode or str(item.get("year") or "")[:4], formats=formats)
    if state != "identify" and (art := _artwork(item)):
        fields["art"] = art
    return category, fields


def _milestone(db, task, event, rights):
    state = task.state
    media = json.loads(task.media)
    if state == "complete":
        if media.get("delivery") != "save":
            return
    elif state == "ready":
        if media.get("delivery") == "save" or not db.query(Event.id).filter_by(task=task.id, kind="complete").first():
            return
        if task.digest and db.query(Task.id).filter_by(
            owner=task.owner, client=task.client, digest=task.digest, files=task.files, state="ready"
        ).filter(Task.latest < event.id).first():
            return
    elif state not in ISSUE_TEXT:
        return
    # Task titles in directory review are filenames, too.
    title = "文件整理" if task.owner == DIRECTORY else _public_title(media)
    item = dict(id=task.id, revision=event.id, title=title, state=state,
                events=[{"detail": event.detail}], choices=bool(media.get("_torrent")),
                formats={} if state == "ready" else declared_formats(media))
    for key in ("episode", "year", "type", "tmdbid", "image", "backdrop"):
        item[key] = media.get(key)
    if state == "ready" and "我的媒体库" in rights and task.files and item["tmdbid"]:
        optional(library_formats)([item], {task.id: json.loads(task.files)})
    can_queue = (event.detail == "Jellyfin" and {"探索", "我的媒体库"} <= rights and item.get("tmdbid")
                 and (item["type"] == "MOV" or re.fullmatch(r"S\d+E\d+", item["episode"] or "")))
    return notification(item, can_queue)


class MobileActivityFeed:
    def __init__(self, engine=None, reader=_reader):
        self.engine = engine or ActivityLog().engine
        self.reader = reader

    def pending(self, device):
        binding = device["binding"]
        user = self.reader(device["user_name"])
        with Session(self.engine) as db:
            high = db.query(func.max(Event.id)).scalar() or 0
            if high <= binding["after"]:
                return [], binding["after"]
            if (not user or user.account_key != binding["account"]
                    or not _rights(user).intersection(("下载管理", "订阅管理", "媒体整理"))):
                return [], high
            rows = (_scope(db, user).join(Event, Task.latest == Event.id).add_entity(Event)
                    .filter(Event.id > binding["after"], Event.id <= high, Event.time >= time.time() - 3600,
                            Event.kind.in_(("complete", "ready", *ISSUE_TEXT)))
                    .order_by(Event.id).limit(50).all())
            notices = [notice for task, event in rows if (notice := _milestone(db, task, event, _rights(user)))]
            return notices, rows[-1][1].id if len(rows) == 50 else high

    def bind(self, user, task_id):
        if not user or "下载管理" not in _rights(user):
            return
        with Session(self.engine) as db:
            task = _scope(db, user).filter(Task.id == task_id).first()
            if task and task.digest:
                return dict(task=task.id, digest=task.digest, account=user.account_key, user=user.username)

    def tracked(self, binding):
        """An early library match is only a hint. The activity log owns completion."""
        user = self.reader(binding["user"])
        if not user or user.account_key != binding["account"] or "下载管理" not in _rights(user):
            return {"state": "Removed"}
        with Session(self.engine) as db:
            task = _scope(db, user).filter(Task.id == binding["task"], Task.digest == binding["digest"]).first()
            if not task:
                return {"state": "Removed"}
            media = json.loads(task.media)
            state = task.state
            if state in ("complete", "sorted", "copying"):
                state = "Saved" if media.get("delivery") == "save" else "Importing"
            elif state == "ready":
                state = "Ready" if db.query(Event.id).filter_by(task=task.id, kind="complete").first() else "Handled"
            elif state == "handled":
                state = "Handled"
            elif state in ISSUE_TEXT and state != "awaiting":
                state = "Review" if state in ("identify", "conflict", "transfer_error") else "Failed"
            else:
                state = {"paused": "Paused", "awaiting": "Paused", "queued": "Queued"}.get(state, "Downloading")
            live = json.loads(task.live or "{}")
            return {"state": state, "progress": live.get("progress"), "rate": live.get("speed"),
                    "title": " · ".join(filter(None, (_public_title(media), media.get("episode")))),
                    "year": media.get("year"), "respix": media.get("resolution"), "effect": media.get("effect")}
