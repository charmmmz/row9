"""Device logins. Only a short-lived access token authorizes application requests."""
import hashlib
import hmac
import json
import re
import secrets
import time

from sqlalchemy import select

from app.db.main_db import MainDb
from app.db.models import MobileSession, TVLoginGrant
from config import Config
from web.backend.user import User


ACCESS_TTL = 2 * 3600
REFRESH_TTL = 90 * 86400
DEVICE_LIMIT = 256
TV_GRANT_TTL = 120
sessions = MobileSession.__table__
grants = TVLoginGrant.__table__


def _digest(user, value):
    # Bind both credentials to the account, password and server key. A recreated
    # account must not inherit credentials even if the username is reused.
    data = json.dumps([user.account_key, Config().get_config("security").get("api_key"), value])
    return hmac.digest(user.password_hash.encode(), data.encode(), "sha256").hex()


def _tokens(access, refresh, lifetime):
    result = {"token": access, "expires_in": lifetime}
    if refresh:
        result["refresh_token"] = refresh
    return result


def issue(user, remember):
    with MainDb().session.get_bind().begin() as conn:
        return _issue(conn, user, remember, int(time.time()))


def _issue(conn, user, remember, now, phone=None):
    sid = secrets.token_hex(16)
    access = f"r9a.{sid}.{secrets.token_hex(32)}"
    refresh = f"r9r.{sid}.{secrets.token_hex(32)}" if remember else None
    lifetime = ACCESS_TTL
    conn.execute(sessions.delete().where(sessions.c.EXPIRES_AT <= now))
    keep = select(sessions.c.ID).where(sessions.c.USERNAME == user.username)
    if phone is not None:
        # Pairing at the device limit should not sign out the approving phone.
        keep = keep.order_by((sessions.c.ID == phone.ID).desc())
        if not phone.REFRESH_DIGEST:
            lifetime = min(lifetime, phone.ACCESS_EXPIRES_AT - now)
    oldest = keep.order_by(sessions.c.EXPIRES_AT.desc()).offset(DEVICE_LIMIT - 1)
    conn.execute(sessions.delete().where(sessions.c.ID.in_(oldest)))
    conn.execute(sessions.insert().values(
        ID=sid, USERNAME=user.username, ACCESS_DIGEST=_digest(user, access),
        ACCESS_EXPIRES_AT=now + lifetime,
        REFRESH_DIGEST=_digest(user, refresh) if remember else None,
        EXPIRES_AT=now + (REFRESH_TTL if remember else lifetime)))
    return _tokens(access, refresh, lifetime)


def _lookup(token, kind):
    match = re.fullmatch(r"(r9[ar])\.([0-9a-f]{32})\.[0-9a-f]{64}", token)
    if not match or match[1] != kind:
        return None, None
    with MainDb().session.get_bind().connect() as conn:
        return _session_user(conn, match[2])


def _session_user(conn, session_id):
    row = conn.execute(select(sessions).where(sessions.c.ID == session_id)).first()
    if not row:
        return None, None
    user = User().get_user(row.USERNAME, conn=conn)
    if not user or not user.password_hash or not user.account_key:
        return None, None
    return row, user


def access_user(token):
    row, user = _lookup(token, "r9a")
    if (row and row.ACCESS_EXPIRES_AT > int(time.time())
            and hmac.compare_digest(row.ACCESS_DIGEST, _digest(user, token))):
        user.mobile_session_id = row.ID
        return user
    return None


def _grant_digest(ticket, challenge):
    return hashlib.sha256((ticket + challenge).encode("ascii")).hexdigest()


def _grant_binding(user, digest, phone, remember):
    return _digest(user, f"tv:{digest}:{phone.ACCESS_DIGEST}:{int(remember)}")


def authorize_tv(token, challenge, remember):
    user = access_user(token)
    if not user:
        return None
    with MainDb().session.get_bind().begin() as conn:
        conn.exec_driver_sql("BEGIN IMMEDIATE")
        now = int(time.time())
        phone, user = _session_user(conn, user.mobile_session_id)
        if (not phone or phone.ACCESS_EXPIRES_AT <= now
                or not hmac.compare_digest(phone.ACCESS_DIGEST, _digest(user, token))):
            return None
        if remember and not phone.REFRESH_DIGEST:
            raise PermissionError("remember_unavailable")
        # One pending approval per session. Drop orphaned rows after logout or eviction.
        conn.execute(grants.delete().where((grants.c.EXPIRES_AT <= now) | (grants.c.SESSION_ID == phone.ID)
                                           | grants.c.SESSION_ID.not_in(select(sessions.c.ID))))
        ticket = secrets.token_hex(32)
        digest = _grant_digest(ticket, challenge)
        conn.execute(grants.insert().values(
            SESSION_ID=phone.ID, DIGEST=digest, BINDING=_grant_binding(user, digest, phone, remember),
            REMEMBER=int(remember), EXPIRES_AT=now + TV_GRANT_TTL))
    return {"ticket": ticket, "expires_in": TV_GRANT_TTL}


def redeem_tv(ticket, verifier):
    digest = _grant_digest(ticket, hashlib.sha256(verifier.encode("ascii")).hexdigest())
    with MainDb().session.get_bind().begin() as conn:
        grant = conn.execute(select(grants).where(grants.c.DIGEST == digest)).first()
        if not grant:
            return None
        # Claim once under SQLite's write lock. Recheck the source and create the
        # independent login in this transaction, so a failed insert rolls back the claim.
        if not conn.execute(grants.delete().where(grants.c.DIGEST == digest)).rowcount:
            return None
        now = int(time.time())
        if grant.EXPIRES_AT <= now:
            return None
        phone, user = _session_user(conn, grant.SESSION_ID)
        if not phone or phone.ACCESS_EXPIRES_AT <= now or (grant.REMEMBER and not phone.REFRESH_DIGEST):
            return None
        if not hmac.compare_digest(grant.BINDING, _grant_binding(user, digest, phone, grant.REMEMBER)):
            return None
        return user, _issue(conn, user, bool(grant.REMEMBER), now, phone)


def revoke_access(user, token):
    with MainDb().session.get_bind().begin() as conn:
        conn.execute(sessions.delete().where(sessions.c.ID == user.mobile_session_id,
                                             sessions.c.ACCESS_DIGEST == _digest(user, token)))


def exchange(token, request_id, *, revoke=False):
    """Rotate once. A lost reply can be recovered with the same Keychain request ID."""
    if not re.fullmatch(r"[0-9a-f]{32}", request_id):
        return None
    row, user = _lookup(token, "r9r")
    now = int(time.time())
    if not row or not row.REFRESH_DIGEST or row.EXPIRES_AT <= now:
        return None

    # The request ID is randomly chosen before dispatch and replaced only when
    # both new secrets are durable. Derive the same pair on a transport retry,
    # without storing bearer tokens or accepting the old token with a new ID.
    def successor(kind):
        secret = _digest(user, f"{kind}:{token}:{request_id}")
        return f"{kind}.{row.ID}.{secret}"

    access, refresh = successor("r9a"), successor("r9r")
    current = _digest(user, token)
    rotated = _digest(user, refresh)
    active = (sessions.c.ID == row.ID, sessions.c.EXPIRES_AT > now)
    with MainDb().session.get_bind().begin() as conn:
        if revoke:
            # Logout can race the rotation or follow a lost refresh response.
            conn.execute(sessions.delete().where(*active, sessions.c.REFRESH_DIGEST.in_([current, rotated])))
            return None
        changed = conn.execute(sessions.update().where(*active, sessions.c.REFRESH_DIGEST == current).values(
            ACCESS_DIGEST=_digest(user, access), ACCESS_EXPIRES_AT=now + ACCESS_TTL,
            REFRESH_DIGEST=rotated, EXPIRES_AT=now + REFRESH_TTL))
        if changed.rowcount:
            return _tokens(access, refresh, ACCESS_TTL)
        # A retry must neither extend the lifetime nor resurrect a revoked login.
        expires = conn.scalar(select(sessions.c.ACCESS_EXPIRES_AT).where(*active, sessions.c.REFRESH_DIGEST == rotated))
        if expires is not None:
            return _tokens(access, refresh, max(0, expires - now))
    return None
