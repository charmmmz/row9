"""Public film and episode fields from library items. Never cache user state or streams."""
import re
from datetime import date

from cacheout import LRUCache


# One current projection per item. Library requests already read the live item
# for versions, so its Etag is authoritative even between scheduled syncs.
_metadata = LRUCache(maxsize=512)


def _text(value):
    return value.strip() if isinstance(value, str) else ""


def _names(values):
    return list(dict.fromkeys(v.strip() for v in values if _text(v))) if isinstance(values, list) else []


def _image(item_id, kind, tag):
    if re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", _text(tag)):
        return f"/mediaserver/image?item_id={item_id}&image_type={kind}&tag={tag.strip()}"


def _minutes(ticks):
    if type(ticks) is int and 0 < ticks < 2**63:
        return round(ticks / 600_000_000)


def episode_metadata(item, series_id):
    """Only a single, owned episode can supply episode-specific metadata."""
    eid = str(item["Id"]) if type(item.get("Id")) in (str, int) else ""
    if (not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", eid) or eid == series_id
            or item.get("Type", "Episode") != "Episode" or str(item.get("SeriesId", series_id)) != series_id
            or (item.get("IndexNumberEnd") and item["IndexNumberEnd"] != item.get("IndexNumber"))):
        return {}
    result = {}
    title = _text(item.get("Name"))
    if title and not re.search(r"^/|://|[\\\r\n]", title):
        result["title"] = title
    result["overview"] = _text(item.get("Overview"))
    tags = item.get("ImageTags")
    if (isinstance(tags, dict) and str(item.get("PrimaryImageItemId") or eid) == eid
            and tags.get("Primary") != item.get("SeriesPrimaryImageTag")):
        result["still"] = _image(eid, "Primary", tags.get("Primary"))
    # Match the file shown first. A merged item's duration may describe another cut.
    sources = item.get("MediaSources") or []
    ticks = sources[0].get("RunTimeTicks") if sources else None
    if ticks is None and len(sources) <= 1:
        ticks = item.get("RunTimeTicks")
    result["runtime_minutes"] = _minutes(ticks)
    return {key: value for key, value in result.items() if value}


def _credits(values):
    people = []
    seen = set()
    for person in values if isinstance(values, list) else []:
        if not isinstance(person, dict):
            continue
        name = _text(person.get("Name"))
        role = {"director": "creator", "creator": "creator", "actor": "actor"}.get(_text(person.get("Type")).lower())
        if not name or not role or (role, name) in seen:
            continue
        seen.add((role, name))
        # Jellyfin person IDs are not TMDB IDs. A name-only credit stays
        # non-interactive unless the client can match a unique TMDB credit.
        providers = person.get("ProviderIds")
        mid = str(providers.get("Tmdb", "")) if isinstance(providers, dict) else ""
        entry = {"role": role, "name": name, "id": mid if re.fullmatch(r"[1-9][0-9]{0,12}", mid) else "name:" + name}
        if role == "actor" and _text(person.get("Role")):
            entry["character"] = person["Role"].strip()
        people.append(entry)
    creators = [p for p in people if p["role"] == "creator"][:3]
    actors = [p for p in people if p["role"] == "actor"][:5]
    return creators + actors


def _project(item, item_id, providers, etag):
    people = _credits(item.get("People"))
    result = {
        "title": _text(item.get("Name")),
        "original_title": _text(item.get("OriginalTitle")),
        "overview": _text(item.get("Overview")),
        "genres": _names(item.get("Genres")),
        "countries": _names(item.get("ProductionLocations")),
        "people": people,
        "directors": [p["name"] for p in people if p["role"] == "creator"],
        "cast": [p["name"] for p in people if p["role"] == "actor"],
    }
    if etag:
        result["etag"] = etag
    premiere = _text(item.get("PremiereDate"))[:10]
    if re.fullmatch(r"[1-9]\d{3}-\d\d-\d\d", premiere):
        try:
            result["premiere"] = date.fromisoformat(premiere).isoformat()
        except ValueError:
            pass
    year = str(item.get("ProductionYear") or "")
    if re.fullmatch(r"[1-9][0-9]{3}", year):
        result["year"] = year
    elif result.get("premiere"):
        result["year"] = premiere[:4]
    result["runtime_minutes"] = _minutes(item.get("RunTimeTicks"))
    if re.fullmatch(r"tt[0-9]{7,12}", _text(providers.get("Imdb"))):
        result["imdb_id"] = providers["Imdb"].strip()
    rating = item.get("CommunityRating")
    if isinstance(rating, (float, int)) and not isinstance(rating, bool) and 0 < rating <= 10:
        result["library_rating"] = rating
    tags = item.get("ImageTags")
    tags = tags if isinstance(tags, dict) else {}
    backdrops = item.get("BackdropImageTags")
    for key, kind, tag in (("image", "Primary", tags.get("Primary")),
                           ("logo", "Logo", tags.get("Logo")),
                           ("backdrop", "Backdrop", backdrops[0] if isinstance(backdrops, list) and backdrops else None)):
        result[key] = _image(item_id, kind, tag)
    return {key: value for key, value in result.items() if value}


def film_metadata(item, item_id, kind, mid, server):
    """Only use the requested copy, never an episode, different work or stale provider match."""
    if not isinstance(item, dict) or not item or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
        return None
    if item.get("Id") and str(item["Id"]) != item_id:
        return None
    if item.get("Type") and item["Type"] != ("Movie" if kind == "MOV" else "Series"):
        return None
    providers = item.get("ProviderIds") if isinstance(item.get("ProviderIds"), dict) else {}
    if mid.isdigit() and providers.get("Tmdb") and str(providers["Tmdb"]) != mid:
        return None
    etag = _text(item.get("Etag") or item.get("ETag"))
    if not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", etag):
        etag = ""
    key = (server, _text(item.get("ServerId")), kind, item_id)
    if etag:
        cached = _metadata.get(key)
        if cached is not None and cached["etag"] == etag:
            return cached
    else:
        _metadata.delete(key)
    result = _project(item, item_id, providers, etag)
    if etag:
        _metadata.set(key, result)
    return result or None
