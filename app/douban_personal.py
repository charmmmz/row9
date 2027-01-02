"""Personal Douban reads. Never enter the administrator's search or subscription pipeline."""
import json
import re
import time

from sqlalchemy.orm import Session

from app import douban_connection, movie_tickets
from app.activity import Task
from app.db.models import DoubanShelf, DoubanTicketRating, MovieTicket
from app.movie_tickets import TicketError


def _connection(owner, value=None):
    status = douban_connection.call(owner, "status")
    current = status.get("connection")
    if not current or (value is not None and value != current):
        raise TicketError("豆瓣连接已变更，请重新连接")
    return current


def _clear(db, owner):
    db.query(DoubanTicketRating).filter_by(owner=owner).delete()
    db.query(DoubanShelf).filter_by(owner=owner).delete()


def forget(store, owner, connection=None):
    with store.writer() as db:
        row = db.get(DoubanShelf, owner)
        if row and (not connection or connection == row.connection):
            _clear(db, owner)


def _open(db, account, owner, connection, version):
    if movie_tickets.viewer(db, account) != owner:
        raise TicketError("观看账号已变更，请重新打开")
    row = db.get(DoubanShelf, owner)
    if row and row.connection != connection:
        _clear(db, owner)
        row = None
    if version is not None and (type(version) is not int or version != (row.version if row else 0)):
        raise TicketError("豆瓣同步设置已更新，请重新载入")
    return row


def _snapshot(row):
    return dict(version=row.version if row else 0, account=row.account if row else None,
                wishes=bool(row and row.wishes), ratings=bool(row and row.ratings),
                updated=row.refreshed if row else None, more=bool(row and row.cursor),
                items=json.loads(row.cards) if row and row.wishes and row.cards else [])


def _verify(row, response):
    name = response.get("account")
    if (response.get("state") != "read" or not isinstance(name, str)
            or not re.fullmatch("[A-Za-z0-9_-]{1,80}", name) or (row.account and row.account != name)):
        raise TicketError("未能确认豆瓣账号，已停止同步")
    row.account = name


def _read(store, owner, connection, action, **fields):
    try:
        result = douban_connection.call(owner, action, connection=connection, **fields)
        _connection(owner, connection)
        return result
    except TicketError:
        if douban_connection.call(owner, "status").get("state") == "disconnected":
            forget(store, owner, connection)
        raise


def library(store, account, data=None):
    action = data.get("action") if data is not None else None
    if data is not None:
        allowed = {"action", "version", "connection"}
        if action == "settings":
            allowed |= {"wishes", "ratings"}
            if any(type(data.get(k)) is not bool for k in ("wishes", "ratings")):
                raise TicketError("请确认豆瓣同步范围", 400)
        if (action not in ("settings", "refresh", "more") or set(data) != allowed
                or type(data["version"]) is not int or not isinstance(data["connection"], str)):
            raise TicketError("无效的个人同步操作", 400)
    with Session(store.engine) as db:
        owner = movie_tickets.viewer(db, account)
    version = data["version"] if data else None
    connection = _connection(owner, data["connection"] if data else None)
    with store.writer() as db:
        row = _open(db, account, owner, connection, version)
        if action is None:
            return _snapshot(row)
        if action == "settings":
            if not row:
                row = DoubanShelf(owner=owner, connection=connection, version=0)
                db.add(row)
            row.wishes, row.ratings = int(data["wishes"]), int(data["ratings"])
            if not row.wishes:
                row.cards = row.refreshed = row.cursor = None
            if not row.ratings:
                db.query(DoubanTicketRating).filter_by(owner=owner).delete()
            row.version += 1
            return _snapshot(row)
        if not row or not row.wishes or (action == "more" and not row.cursor):
            raise TicketError("请先开启同步想看并刷新片单")
        start = row.cursor if action == "more" else 0
        linked = row.account
    # Keep the previous page available while waiting for the authenticated browser.
    response = _read(store, owner, connection, "wishes", account=linked, start=start)
    with store.writer() as db:
        row = _open(db, account, owner, connection, version)
        if not row or not row.wishes:
            raise TicketError("已关闭想看同步")
        _verify(row, response)
        cards = {card["id"]: card for card in json.loads(row.cards)} if start else {}
        cards.update((card["id"], card) for card in response["items"])
        row.cards = json.dumps(list(cards.values()), ensure_ascii=False)
        row.cursor = response["next"]
        if not start:
            row.refreshed = int(time.time())
        row.version += 1
        return _snapshot(row)


def resolve(store, account, subject):
    """Resolve only a card in this viewer's list. Never guess a movie from its title."""
    import app.media.douban as provider
    card = next((c for c in library(store, account)["items"] if c["id"] == subject), None)
    if not card:
        raise TicketError("这部影片不在当前账号的想看片单中", 404)
    try:
        info = provider.DouBan().get_douban_detail(subject) or {}
    except Exception:
        info = {}
    kind = {"movie": "MOV", "tv": "TV"}.get(info.get("type"))
    if not kind or str(info.get("id")) != subject:
        raise TicketError("未能确认影片类型，请在豆瓣查看")
    return dict(key=f"{kind}:DB:{subject}", type=kind, tmdbid="DB:" + subject,
                title=info.get("title") or card["title"], year=str(info.get("year") or ""), image=card["image"])


def pull(store, account, task_id, data):
    """Only a verified read of this movie can fill the ticket. A manual star always wins."""
    from web.backend.film_detail import douban_target

    if (set(data) != {"connection", "version"} or type(data["version"]) is not int
            or not isinstance(data["connection"], str)):
        raise TicketError("请确认要读取的票根和豆瓣连接", 400)
    with Session(store.engine) as db:
        task, ticket = movie_tickets._ticket(db, account, task_id)
        movie_tickets._match(ticket, data["version"])
        if not movie_tickets.latest(db, task):
            raise TicketError("只在最近一次观看的票根上同步豆瓣评分")
        owner, media = task.owner, task.media
        settings = db.get(DoubanShelf, owner)
        if not settings or not settings.ratings or settings.connection != data["connection"]:
            raise TicketError("请先在关联账号中开启同步个人评分")
        linked, version, connection = settings.account, settings.version, settings.connection
    _connection(owner, connection)
    target = douban_target(json.loads(media))
    if not target:
        raise TicketError("无法核对豆瓣条目，未修改票根")
    result = _read(store, owner, connection, "rating", account=linked, **target)
    stars = result.get("stars")
    if type(stars) is not int or not 0 <= stars <= 5:
        raise TicketError("没有识别到有效的个人评分")
    with store.writer() as db:
        settings = _open(db, account, owner, connection, version)
        if not settings or not settings.ratings:
            raise TicketError("已关闭个人评分同步")
        _verify(settings, result)
        task, ticket = movie_tickets._ticket(db, account, task_id)
        if task.media != media or not movie_tickets.latest(db, task):
            raise TicketError("观影记录已更新，请刷新后重试")
        movie_tickets._match(ticket, data["version"])
        previous = db.get(DoubanTicketRating, (owner, task_id))
        if not previous:
            previous = DoubanTicketRating(owner=owner, task=task_id)
            db.add(previous)
        previous.stars, previous.checked = stars, int(time.time())
        # A local override (including an explicit clear) stops later refreshes
        # from changing the star. Never erase a score on an empty remote result.
        auto = (not ticket or previous.imported_version == ticket.version
                or (ticket.version == 1 and not ticket.stars and ticket.note))
        if stars and auto:
            if not ticket:
                ticket = MovieTicket(owner=owner, task=task_id, version=0, stars=0, note="")
                db.add(ticket)
            if ticket.stars != stars:
                ticket.version += 1
                ticket.stars = stars
            previous.imported_version = ticket.version
        return movie_tickets._fields(ticket, previous)
