# -*- coding: utf-8 -*-

import os
import time
from datetime import datetime


DEFAULT_MOBILE_PUSH_CONFIG = {
    "enabled": False,
    "team_id": "",
    "key_id": "",
    "bundle_id": "com.charm.row9",
    "environment": "development",
    "private_key": "",
    "completion_notifications_enabled": False,
    "live_activity_updates_enabled": False,
    "poll_interval_seconds": 15
}

MOBILE_PUSH_ENV_MAP = {
    "NASTOOL_MOBILE_PUSH_ENABLED": "enabled",
    "NASTOOL_MOBILE_PUSH_TEAM_ID": "team_id",
    "NASTOOL_MOBILE_PUSH_KEY_ID": "key_id",
    "NASTOOL_MOBILE_PUSH_BUNDLE_ID": "bundle_id",
    "NASTOOL_MOBILE_PUSH_ENVIRONMENT": "environment",
    "NASTOOL_MOBILE_PUSH_PRIVATE_KEY": "private_key",
    "NASTOOL_MOBILE_PUSH_POLL_INTERVAL_SECONDS": "poll_interval_seconds"
}
MOBILE_PUSH_PRIVATE_KEY_FILE_ENV = "NASTOOL_MOBILE_PUSH_PRIVATE_KEY_FILE"
MOBILE_PUSH_BOOL_FIELDS = {
    "enabled",
    "completion_notifications_enabled",
    "live_activity_updates_enabled"
}
MOBILE_PUSH_INT_FIELDS = {"poll_interval_seconds"}
TRUE_TEXT = {"1", "true", "yes", "on", "y"}
FALSE_TEXT = {"0", "false", "no", "off", "n"}


def now_text():
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def resolve_mobile_push_config(config=None, environ=None):
    """
    Merge MobilePush defaults, database config, and Docker environment overrides.
    Deployment secrets are expected to come from environment variables or files.
    """
    resolved = dict(DEFAULT_MOBILE_PUSH_CONFIG)
    if isinstance(config, dict):
        for key, value in config.items():
            if key in resolved and value is not None:
                resolved[key] = value

    env = environ if environ is not None else os.environ
    for env_name, config_key in MOBILE_PUSH_ENV_MAP.items():
        value = env.get(env_name)
        if value is None or str(value).strip() == "":
            continue
        resolved[config_key] = _coerce_mobile_push_value(config_key, value, resolved.get(config_key))

    private_key_file = env.get(MOBILE_PUSH_PRIVATE_KEY_FILE_ENV)
    if private_key_file and str(private_key_file).strip():
        private_key = _read_private_key_file(str(private_key_file).strip())
        if private_key:
            resolved["private_key"] = private_key

    return resolved


def update_mobile_push_preferences(config, updates):
    """
    Apply mobile-app controlled push preferences without touching deployment secrets.
    """
    resolved = dict(DEFAULT_MOBILE_PUSH_CONFIG)
    if isinstance(config, dict):
        for key, value in config.items():
            if key in resolved and value is not None:
                resolved[key] = value

    for key in ["completion_notifications_enabled", "live_activity_updates_enabled"]:
        if key in (updates or {}):
            resolved[key] = _coerce_bool((updates or {}).get(key), resolved.get(key))
    return resolved


def _coerce_mobile_push_value(key, value, current):
    if key in MOBILE_PUSH_BOOL_FIELDS:
        return _coerce_bool(value, current)
    if key in MOBILE_PUSH_INT_FIELDS:
        return _coerce_int(value, current)
    if key == "private_key":
        return _normalize_private_key(value)
    if key == "environment":
        return str(value).strip().lower()
    return str(value).strip()


def _coerce_bool(value, current):
    text = str(value).strip().lower()
    if text in TRUE_TEXT:
        return True
    if text in FALSE_TEXT:
        return False
    return bool(current)


def _coerce_int(value, current):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return current


def _normalize_private_key(value):
    return str(value or "").replace("\\n", "\n").strip()


def _read_private_key_file(path):
    try:
        with open(path, "r", encoding="utf-8") as private_key_file:
            return _normalize_private_key(private_key_file.read())
    except OSError:
        return ""


def matches_push_app(record, config):
    """Keep registrations for a previous app usable if the server rolls back."""
    registered = record.get("bundle_id") or record.get("BUNDLE_ID")
    topic = config.get("bundle_id") or DEFAULT_MOBILE_PUSH_CONFIG["bundle_id"]
    environment = record.get("environment") or record.get("ENVIRONMENT")
    return ((not registered or registered == topic)
            and (not environment or environment == config.get("environment", "development")))


def normalize_apns_token(token):
    """
    Normalize APNs token strings from Swift Data descriptions or hex input.
    """
    return "".join(str(token or "").replace("<", "").replace(">", "").split()).lower()


def clamp_progress(progress):
    try:
        value = float(progress)
    except (TypeError, ValueError):
        value = 0
    return min(max(value, 0), 100)


def build_push_availability(config):
    config = config or {}
    enabled = bool(config.get("enabled"))
    required_values = [
        config.get("team_id"),
        config.get("key_id"),
        config.get("bundle_id"),
        config.get("private_key")
    ]
    push_available = enabled and all(required_values)
    return {
        "enabled": enabled,
        "push_available": bool(push_available),
        "bundle_id": config.get("bundle_id") or DEFAULT_MOBILE_PUSH_CONFIG["bundle_id"],
        "environment": config.get("environment") or DEFAULT_MOBILE_PUSH_CONFIG["environment"],
        "completion_notifications_enabled": config.get(
            "completion_notifications_enabled",
            DEFAULT_MOBILE_PUSH_CONFIG["completion_notifications_enabled"]
        ),
        "live_activity_updates_enabled": config.get(
            "live_activity_updates_enabled",
            DEFAULT_MOBILE_PUSH_CONFIG["live_activity_updates_enabled"]
        ),
        "poll_interval_seconds": int(config.get("poll_interval_seconds") or 15)
    }


def build_device_registration_response(registered, config):
    availability = build_push_availability(config)
    return {
        "code": 0 if registered else 1,
        "success": bool(registered),
        "data": dict({
            "device_registered": bool(registered)
        }, **availability)
    }


def build_live_activity_registration_response(registered, config):
    availability = build_push_availability(config)
    return {
        "code": 0 if registered else 1,
        "success": bool(registered),
        "data": dict({
            "activity_registered": bool(registered)
        }, **availability)
    }


def build_live_activity_media_info_text(task):
    """
    Build a compact media technical summary for Live Activity display.
    """
    if not isinstance(task, dict):
        return ""
    parts = [
        task.get("year"),
        task.get("respix") or task.get("pix"),
        task.get("restype"),
        task.get("effect") or task.get("reseffect"),
        task.get("audio_codec") or task.get("audio_encode"),
    ]
    return " · ".join([str(part).strip() for part in parts if str(part or "").strip()])


def live_activity_display_title(task):
    """
    Live Activities should prefer recognized media names and avoid raw torrent filenames.
    """
    if not isinstance(task, dict):
        return "Row 9 下载"
    return str(task.get("title") or "").strip() or "Row 9 下载"


def build_content_state(title, speed, state, progress, media_info_text="", poster_url=""):
    return {
        "title": title or "Row 9 下载",
        "speedText": speed or "",
        "state": state or "",
        "progress": clamp_progress(progress),
        "mediaInfoText": media_info_text or "",
        "posterURLString": poster_url or "",
        # Swift's default Codable Date is measured from 2001-01-01.
        "updatedAt": time.time() - 978307200
    }


def build_live_activity_payload(event, title, speed, state, progress, timestamp=None,
                                media_info_text="", poster_url=""):
    if event not in ["update", "end"]:
        raise ValueError("event must be update or end")
    payload = {
        "aps": {
            "timestamp": int(timestamp or time.time()),
            "event": event,
            "content-state": build_content_state(
                title=title,
                speed=speed,
                state=state,
                progress=progress,
                media_info_text=media_info_text,
                poster_url=poster_url
            )
        }
    }
    if event == "end":
        payload["aps"]["dismissal-date"] = payload["aps"]["timestamp"] + (0 if state in {
            "Ready", "Saved", "Review", "Failed", "Removed", "Handled"
        } else 60)
    else:
        payload["aps"]["stale-date"] = payload["aps"]["timestamp"] + 600
    return payload
