# -*- coding: utf-8 -*-

import re

from app.mobile_push import now_text


TICKS_PER_SECOND = 10000000


def ticks_to_seconds(value):
    try:
        return int((int(value or 0)) / TICKS_PER_SECOND)
    except (TypeError, ValueError):
        return 0


def normalize_emby_session(session, image_resolver=None, *, server="emby"):
    session = session or {}
    item = session.get("NowPlayingItem") or {}
    play_state = session.get("PlayState") or {}
    position_seconds = ticks_to_seconds(play_state.get("PositionTicks"))
    duration_seconds = ticks_to_seconds(item.get("RunTimeTicks"))
    progress = 0
    if duration_seconds:
        progress = round(position_seconds * 100 / duration_seconds, 1)
    item_id = item.get("Id") or ""
    subtitle = item.get("SeriesName") or item.get("Album") or ""
    if item.get("SeasonName") or item.get("IndexNumber"):
        episode = item.get("IndexNumber")
        subtitle = "%s%s" % (item.get("SeasonName") or "", "E%s" % episode if episode else "")
    return {
        "server": server,
        "session_id": session.get("Id") or "",
        "user": session.get("UserName") or "",
        "device": session.get("DeviceName") or "",
        "client": session.get("Client") or "",
        "title": item.get("Name") or "",
        "subtitle": subtitle,
        "state": "paused" if play_state.get("IsPaused") else "playing",
        "position_seconds": position_seconds,
        "duration_seconds": duration_seconds,
        "progress": progress,
        "image": image_resolver(item_id) if image_resolver and item_id else "",
        "updated_at": now_text()
    }


def _poster(item_id):
    if re.fullmatch(r"[a-zA-Z0-9-]{1,128}", str(item_id)):
        return f"/mediaserver/image?item_id={item_id}&image_type=Primary"
    return ""


def _viewer_id(server, value):
    # Jellyfin may serialize the same Guid with or without hyphens.
    if server == "jellyfin" and isinstance(value, str) and re.fullmatch(
            r"[a-fA-F0-9]{32}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", value):
        return value.replace("-", "").lower()
    return value


def playback_sessions(media_server=None, *, user_id=None, film_resolver=None):
    if not user_id:
        return []
    if media_server is None:
        from app.mediaserver import MediaServer
        media_server = MediaServer()
    try:
        server_type = media_server.get_type()
        if hasattr(server_type, "value"):
            server_type = server_type.value
        server = str(server_type).lower()
        if server not in ("emby", "jellyfin"):
            return []
        sessions = media_server.get_playing_sessions() or []
        viewer = _viewer_id(server, user_id)
        results = []
        for session in sessions:
            if not isinstance(session, dict) or _viewer_id(server, session.get("UserId")) != viewer:
                continue
            item = session.get("NowPlayingItem")
            if not isinstance(item, dict) or not item:
                continue
            row = normalize_emby_session(session, image_resolver=_poster, server=server)
            if film_resolver:
                row["film"] = film_resolver(server, item)
            results.append(row)
        return results
    except Exception:
        return []


def build_mobile_playback(media_server=None, *, user_id=None):
    return {"code": 0, "result": playback_sessions(media_server, user_id=user_id)}
