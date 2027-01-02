"""Account bindings for library recommendations. No server-wide fallback."""
import hashlib
import re
from dataclasses import dataclass
from uuid import uuid4

from sqlalchemy import text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.db.main_db import _Engine
from app.db.models import ViewingProfile
from app.mediaserver import MediaServer
from config import Config


def _digest(*parts):
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()


@dataclass(frozen=True)
class Viewer:
    server_type: str
    media_user: str
    scope: str
    name: str
    bound: bool
    enabled: bool

    def public(self):
        return {"server": self.server_type, "name": self.name, "bound": self.bound,
                "enabled": self.enabled, "personalized": bool(self.media_user)}


class ViewingProfiles:
    def __init__(self, engine=None):
        self.engine = engine or _Engine
        config = Config()
        self.kind = str((config.get_config("media") or {}).get("media_server") or "emby").lower()
        self.server = self.server_key(self.kind, config.get_config(self.kind) or {})

    @staticmethod
    def server_key(kind, connection):
        host = str(connection.get("host") or "").strip().rstrip("/")
        return _digest(kind, host, str(connection.get("api_key") or ""))

    def users(self):
        if self.kind not in ("jellyfin", "emby"):
            return {}
        client = MediaServer()
        active = client.get_type()
        if not active or active.value.lower() != self.kind:
            return {}
        users = client.get_users() or []
        return {str(u["id"]): u["name"] for u in users
                if re.fullmatch(r"[a-zA-Z0-9-]+", str(u.get("id") or ""))}

    def assignments(self):
        with Session(self.engine) as db:
            return {r.ACCOUNT: r.MEDIA_USER for r in
                    db.query(ViewingProfile).filter_by(SERVER=self.server)}

    def revision(self, account):
        if not account:
            return ""
        with Session(self.engine) as db:
            return self.row_revision(account, db.get(ViewingProfile, (account, self.server)))

    def row_revision(self, account, row):
        return _digest(self.server, account, row.REVISION if row else "unbound")

    def resolve(self, account, *, show_name=False, users=None):
        with Session(self.engine) as db:
            row = db.get(ViewingProfile, (account, self.server)) if account else None
        enabled = bool(row and row.ENABLED)
        name = ""
        if row and (enabled or show_name):
            # A removed user must not continue to receive a cached daily playlist.
            name = (self.users() if users is None else users).get(row.MEDIA_USER, "")
        media_user = row.MEDIA_USER if enabled and name else ""
        scope = _digest(self.server, account or "anonymous", media_user,
                        row.REVISION if row else "unbound")
        return Viewer(self.kind, media_user, scope, name, bool(row), enabled)

    def _current(self, db, account, expected):
        if expected is not None:
            # Check the displayed binding and mutate it in a single write transaction.
            db.execute(text("BEGIN IMMEDIATE"))
        row = db.get(ViewingProfile, (account, self.server))
        if expected is not None and self.row_revision(account, row) != expected:
            raise ValueError("观看账号或媒体服务器已变更，请刷新后重试")
        return row

    def assign(self, account, media_user, *, expected=None):
        if not account or not isinstance(media_user, str):
            raise ValueError("账号无效")
        if media_user and media_user not in self.users():
            raise ValueError("媒体账号不可用，请刷新列表")
        try:
            with Session(self.engine) as db, db.begin():
                row = self._current(db, account, expected)
                # Return the exact active revision retired by this transaction.
                previous = self.row_revision(account, row) if row and row.ENABLED and row.MEDIA_USER != media_user else None
                if not media_user:
                    if row:
                        db.delete(row)
                elif not row:
                    db.add(ViewingProfile(ACCOUNT=account, SERVER=self.server, MEDIA_USER=media_user))
                elif row.MEDIA_USER != media_user:
                    row.MEDIA_USER = media_user
                    row.REVISION = uuid4().hex
                return previous
        except IntegrityError as exc:
            raise ValueError("该媒体账号已分配给其他用户，请先解除原绑定") from exc

    def set_enabled(self, account, enabled, *, expected=None):
        if not account or not isinstance(enabled, bool):
            raise ValueError("请使用当前登录账号修改设置")
        with Session(self.engine) as db, db.begin():
            row = self._current(db, account, expected)
            if not row:
                raise ValueError("请先由管理员绑定媒体账号")
            if bool(row.ENABLED) != enabled:
                previous = self.row_revision(account, row) if row.ENABLED else None
                row.ENABLED = int(enabled)
                row.REVISION = uuid4().hex
                return previous
