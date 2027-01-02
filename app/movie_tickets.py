"""Private viewing journal. Writing a note never contacts an external service."""
import json
import re
import time

from sqlalchemy import Text, func
from sqlalchemy.orm import Session

from app.activity import Task
from app.db.models import DoubanShelf, DoubanTicketRating, MovieTicket
from app.watched_movies import inbox_owner


class TicketError(ValueError):
    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


def viewer(db, account):
    owner = inbox_owner(db, account)
    if not owner:
        raise TicketError("请先绑定并启用观看账号")
    return owner


def _ticket(db, account, task_id):
    owner = viewer(db, account)
    task = db.query(Task).filter_by(id=task_id, owner=owner, state="watched").one_or_none()
    if not task:
        raise TicketError("没有找到这张观影票根", 404)
    return task, db.get(MovieTicket, (owner, task_id))


def _fields(row, remote=None):
    value = dict(stars=row.stars, note=row.note, version=row.version,
                 sentStars=row.sent_stars, sentAt=row.sent_at) if row else dict(stars=0, note="", version=0)
    if remote:
        value.update(personalStars=remote.stars, checkedAt=remote.checked,
                     imported=bool(row and remote.imported_version == row.version))
    return value


def _identity():
    keys = [func.nullif(func.json_extract(Task.media, "$." + key).cast(Text), "") for key in
            ("tmdbid", "imdb_id", "item_id")]
    return func.coalesce("tmdb:" + keys[0], "imdb:" + keys[1], "file:" + keys[2], Task.id)


def latest(db, task):
    key = db.query(_identity()).filter(Task.id == task.id).scalar()
    return db.query(Task.id).filter_by(owner=task.owner, state="watched").filter(
        _identity() == key).order_by(Task.created.desc(), Task.id.desc()).first()[0] == task.id


def attach_tickets(db, account, items):
    """Rank by original watch time across pages, including older completions."""
    owner = inbox_owner(db, account)
    if not owner:
        return
    by_id = {item["id"]: item for item in items if item["state"] == "watched"}
    shelf = db.get(DoubanShelf, owner)
    window = dict(partition_by=_identity(), order_by=(Task.created, Task.id))
    ranked = db.query(
        Task.id, func.row_number().over(**window).label("number"),
        func.lead(Task.id).over(**window).label("following"),
        func.lag(Task.created).over(**window).label("previous"),
        func.lag(MovieTicket.stars).over(**window).label("previous_stars"),
    ).outerjoin(MovieTicket, (MovieTicket.task == Task.id) & (MovieTicket.owner == owner)).filter(
        Task.owner == owner, Task.state == "watched").subquery()
    rows = db.query(ranked, MovieTicket, DoubanTicketRating).outerjoin(
        MovieTicket, (MovieTicket.task == ranked.c.id) & (MovieTicket.owner == owner)
    ).outerjoin(
        DoubanTicketRating, (DoubanTicketRating.task == ranked.c.id) & (DoubanTicketRating.owner == owner)
    ).filter(ranked.c.id.in_(list(by_id)))
    for task_id, number, following, previous, previous_stars, row, remote in rows:
        item = by_id[task_id]
        item["ticket"] = dict(_fields(row, remote), number=number, previous=previous, previousStars=previous_stars,
                              pullEnabled=bool(shelf and shelf.ratings and not following))
        if re.fullmatch(r"[A-Za-z0-9-]{1,128}", item.get("item_id") or ""):
            item["ticket"]["logo"] = "/mediaserver/image?item_id=" + item["item_id"] + "&image_type=Logo"


def _match(row, version):
    if type(version) is not int or version != (row.version if row else 0):
        raise TicketError("这张票根已在其他设备上更新，请刷新后重试")


def save(store, account, task_id, data):
    stars, note = data.get("stars"), data.get("note")
    if (set(data) != {"stars", "note", "version"} or type(stars) is not int or not 0 <= stars <= 5
            or not isinstance(note, str) or len(note) > 140 or "\x00" in note
            or re.search(r"[\ud800-\udfff]", note)):
        raise TicketError("请使用 1 至 5 星，短评最多 140 字", 400)
    with store.writer() as db:
        task, row = _ticket(db, account, task_id)
        _match(row, data["version"])
        remote = db.get(DoubanTicketRating, (task.owner, task.id))
        if row is None:
            row = MovieTicket(owner=task.owner, task=task.id, version=0)
            db.add(row)
        if remote and remote.imported_version == row.version:
            remote.imported_version = row.version + 1 if stars == row.stars else None
        row.stars, row.note = stars, note.strip()
        row.version += 1
        return _fields(row, remote)


def sync(store, account, task_id, data):
    from app.douban_connection import call
    from web.backend.film_detail import douban_target

    if (set(data) != {"stars", "version", "connection"} or type(data["stars"]) is not int
            or not 1 <= data["stars"] <= 5 or not isinstance(data["connection"], str)
            or not re.fullmatch("[a-f0-9]{32}", data["connection"])):
        raise TicketError("请确认要同步的星级和豆瓣连接", 400)
    with Session(store.engine) as db:
        task, row = _ticket(db, account, task_id)
        _match(row, data["version"])
        if not row or row.stars != data["stars"]:
            raise TicketError("请先保存本次评分")
        owner, movie = task.owner, json.loads(task.media)
    target = douban_target(movie)
    if not target:
        raise TicketError("无法核对豆瓣条目，请从平台评分手动打开影片")
    # Recheck after an external lookup. Never pass the note or a client-provided URL.
    with Session(store.engine) as db:
        task, row = _ticket(db, account, task_id)
        _match(row, data["version"])
        if task.owner != owner or json.loads(task.media) != movie:
            raise TicketError("观影记录已更新，请刷新后重试")
    result = call(owner, "rate", connection=data["connection"], stars=data["stars"], **target)
    if result.get("state") != "synced":
        raise TicketError(result.get("message") or "未确认豆瓣评分，请到豆瓣核对")
    with store.writer() as db:
        task, row = _ticket(db, account, task_id)
        if task.owner != owner or not row:
            raise TicketError("观看账号已变更，请核对豆瓣评分")
        row.sent_stars, row.sent_at = data["stars"], int(time.time())
        remote = db.get(DoubanTicketRating, (owner, task_id))
        if remote:
            remote.stars, remote.checked = row.sent_stars, row.sent_at
        return _fields(row, remote)
