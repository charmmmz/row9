# -*- coding: utf-8 -*-

from app.mobile_push import build_push_availability


def build_mobile_settings(config=None,
                          downloader_conf=None,
                          indexer_conf=None,
                          mediaserver_conf=None,
                          message_conf=None,
                          message_clients=None,
                          download_settings=None,
                          default_download_setting=None,
                          speed_limit=None,
                          mobile_push=None):
    """
    汇总移动端设置页需要的轻量配置状态。
    """
    config = config or {}
    message_conf = message_conf or {}
    return {
        "service_status": _build_service_status(config=config,
                                                downloader_conf=downloader_conf or {},
                                                indexer_conf=indexer_conf or {},
                                                mediaserver_conf=mediaserver_conf or {}),
        "download_settings": _build_download_settings(download_settings or {},
                                                      default_download_setting),
        "speed_limit": speed_limit or {},
        "notification_clients": _build_notification_clients(message_clients or {},
                                                            message_conf),
        "notification_types": _build_notification_types(message_conf),
        "mobile_push": _build_mobile_push(mobile_push or {}),
        "external_services": _build_external_services(config),
    }


def _build_service_status(config, downloader_conf, indexer_conf, mediaserver_conf):
    services = []
    services.extend(_build_service_group(config, "downloader", downloader_conf))
    services.extend(_build_service_group(config, "indexer", indexer_conf))
    services.extend(_build_service_group(config, "mediaserver", mediaserver_conf))
    return services


def _build_service_group(config, group, conf):
    items = []
    for service_id, service in conf.items():
        fields = service.get("config") or {}
        configured = _service_configured(config, group, service_id, fields)
        items.append({
            "id": "%s.%s" % (group, service_id),
            "group": "%ss" % group,
            "name": service.get("name") or service_id,
            "subtitle": _service_subtitle(config, fields),
            "configured": configured,
            "test_command": service.get("test_command") or "",
        })
    return items


def _service_configured(config, group, service_id, fields):
    if group == "mediaserver" and service_id == "plex":
        return _plex_configured(config)
    return _required_fields_configured(config, fields)


def _plex_configured(config):
    if not _config_value(config, "plex.host"):
        return False
    if _config_value(config, "plex.token"):
        return True
    return all(
        _config_value(config, field)
        for field in ["plex.servername", "plex.username", "plex.password"]
    )


def _required_fields_configured(config, fields):
    required_fields = [
        field for field in fields.values()
        if field.get("required")
    ]
    if not required_fields:
        return False
    return all(_config_value(config, field.get("id")) for field in required_fields)


def _service_subtitle(config, fields):
    values = []
    for field in fields.values():
        field_id = field.get("id")
        title = field.get("title") or ""
        value = _config_value(config, field_id)
        if not value:
            continue
        if _looks_secret(field_id, title):
            continue
        values.append(str(value))
        if len(values) >= 2:
            break
    return ":".join(values) if len(values) == 2 and values[1].isdigit() else " / ".join(values)


def _looks_secret(field_id, title):
    key = "%s %s" % (field_id or "", title or "")
    key = key.lower()
    return any(word in key for word in ["password", "secret", "token", "api_key", "apikey", "cookie"])


def _build_download_settings(download_settings, default_download_setting):
    items = []
    for setting_id, setting in download_settings.items():
        sid = str(setting.get("id") or setting_id)
        items.append({
            "id": sid,
            "name": setting.get("name") or sid,
            "downloader": setting.get("downloader") or "",
            "category": setting.get("category") or "",
            "is_default": sid == str(default_download_setting),
        })
    return sorted(items, key=lambda item: (not item["is_default"], item["name"]))


def _build_notification_clients(message_clients, message_conf):
    type_conf = message_conf.get("client") or {}
    clients = []
    for client_id, client in message_clients.items():
        client_type = client.get("type") or ""
        switches = client.get("switchs") or client.get("switches") or []
        clients.append({
            "id": str(client.get("id") or client_id),
            "name": client.get("name") or client_type,
            "type": client_type,
            "type_name": (type_conf.get(client_type) or {}).get("name") or client_type,
            "enabled": _to_bool(client.get("enabled")),
            "interactive": _to_bool(client.get("interactive")),
            "switch_count": len(switches),
        })
    return sorted(clients, key=lambda item: item["name"])


def _build_notification_types(message_conf):
    clients = message_conf.get("client") or {}
    return [
        {"id": client_id, "name": client.get("name") or client_id}
        for client_id, client in sorted(clients.items())
    ]


def _build_mobile_push(mobile_push):
    availability = build_push_availability(mobile_push)
    return {
        "enabled": availability.get("enabled", False),
        "push_available": availability.get("push_available", False),
        "bundle_id": availability.get("bundle_id") or "",
        "environment": availability.get("environment") or "",
        "completion_notifications_enabled": availability.get("completion_notifications_enabled", False),
        "live_activity_updates_enabled": availability.get("live_activity_updates_enabled", False),
        "poll_interval_seconds": availability.get("poll_interval_seconds", 15),
    }


def _build_external_services(config):
    trakt = config.get("trakt") or {}
    douban = config.get("douban") or {}
    users = douban.get("users") or []
    if not isinstance(users, list):
        users = [users]
    ratings = config.get("ratings") or {}
    services = [
        {
            "id": "trakt",
            "name": "Trakt",
            "configured": bool(trakt.get("client_id")),
            "authorized": bool(trakt.get("access_token") or trakt.get("refresh_token")),
        },
        {
            "id": "douban",
            "name": "豆瓣",
            "configured": bool(douban.get("cookie") or any(str(user or "").strip() for user in users)),
            "authorized": bool(douban.get("cookie")),
        },
        {
            "id": "mdblist",
            "name": "MDBList",
            "configured": bool(ratings.get("mdblist_api_key")),
            "authorized": bool(ratings.get("mdblist_api_key")),
        },
    ]
    if _config_value(config, "trawl.host"):
        # Shared clients may display the integration, but never its address or credentials.
        services.append({"id": "trawl", "name": "TRAWL", "configured": True, "authorized": False})
    return services


def _config_value(config, key):
    value = config
    for part in str(key or "").split("."):
        if isinstance(value, dict):
            value = value.get(part)
        else:
            return None
    return value


def _to_bool(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, int):
        return value != 0
    if isinstance(value, str):
        return value.lower() in ["1", "true", "yes", "on"]
    return False
