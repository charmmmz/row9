"""Read-only film detail projections for the Vue interface."""

import hashlib
import re
import shutil
from pathlib import PurePosixPath

import log
from app.db.media_db import MediaDb
from app.media import DouBan, Media
from app.media.douban import douban_poster
from app.media.douban_ratings import douban_ratings
from app.media.ratings import RATING_LABELS, fetch_external_ratings, parse_rating_value
from app.media.jellyfin_metadata import episode_metadata, film_metadata
from app.mediaserver import MediaServer
from app.movie_cut import movie_cut
from app.subtitle_files import local_video
from app.subtitle_origin import original_filename
from app.utils.types import MediaType
from app.library_specs import source_specs
from app.stream_details import probe_fields, stream_fields, stream_key
from app.version_specs import library_comparison
from web.backend.clearlogo import FILM_EXTRAS, tmdb_logo_path

_FILE_SERVERS = ("Emby", "Jellyfin", "CloudDrive")


def _watched_identity(movie):
    mid = str(movie.get("tmdbid") or "")
    imdb = str(movie.get("imdb_id") or "")
    subject = str(movie.get("douban_id") or "")
    vote = douban_vote = None
    if re.fullmatch("[1-9][0-9]{0,15}", mid):
        try:
            info = catalog("MOV", mid, ratings_only=True) or {}
            vote = info.get("vote")
            other = info.get("imdb_id")
            if imdb and other and imdb != other:
                # Conflicting cross-references must not lead to rating a different film.
                imdb = subject = ""
            else:
                imdb = imdb or other or ""
        except Exception as error:
            log.warn(f"【观影动态】TMDB 评分暂不可用：{type(error).__name__}")
    if re.fullmatch("tt[0-9]{7,12}", imdb):
        try:
            resolved, score = douban_ratings().get(imdb, "movie")
            if resolved:
                if subject and subject != resolved:
                    subject = ""
                else:
                    subject, douban_vote = resolved, score
        except Exception as error:
            log.warn(f"【观影动态】豆瓣评分暂不可用：{type(error).__name__}")
    return mid, imdb, subject, vote, douban_vote


def douban_target(movie):
    _, imdb, subject, _, _ = _watched_identity(movie)
    if re.fullmatch(r"tt[0-9]{7,12}", imdb) and re.fullmatch(r"[1-9][0-9]{0,15}", subject):
        return {"subject": subject, "imdb": imdb}


def watched_ratings(movie):
    """Resolve only the selected movie. A known destination remains useful without a score."""
    mid, imdb, subject, vote, douban_vote = _watched_identity(movie)
    imdb_vote = None
    if re.fullmatch("tt[0-9]{7,12}", imdb):
        try:
            imdb_vote = next((r.get("value") for r in fetch_external_ratings(imdb, "MOV")
                              if r.get("source") == "imdb"), None)
        except Exception as error:
            log.warn(f"【观影动态】IMDb 评分暂不可用：{type(error).__name__}")
    ratings = []
    for source, key, score, prefix in (
        ("douban", subject, douban_vote, "https://movie.douban.com/subject/"),
        ("imdb", imdb, imdb_vote, "https://www.imdb.com/title/"),
        ("tmdb", mid, vote, "https://www.themoviedb.org/movie/"),
    ):
        pattern = "tt[0-9]{7,12}" if source == "imdb" else "[1-9][0-9]{0,15}"
        if not re.fullmatch(pattern, key):
            continue
        value = parse_rating_value(score)
        ratings.append({"source": source, "label": RATING_LABELS[source],
                        "display": f"{value:.1f}" if value and 0 < value <= 10 else "—",
                        "url": prefix + key + ("" if source == "tmdb" else "/")})
    return ratings


def _names(values, limit):
    if isinstance(values, str):
        values = [values]
    names = [v if isinstance(v, str) else v.get("name") or v.get("original_name")
             for v in values or [] if isinstance(v, str) or hasattr(v, "get")]
    return list(dict.fromkeys(n for n in names if isinstance(n, str) and n))[:limit]


def _art(path, size="w500"):
    if isinstance(path, str) and re.fullmatch(r"/[\w-]+\.(?:jpg|png|webp)", path):
        return "https://image.tmdb.org/t/p/" + size + path
    return ""


def search_release_movies(keyword, page):
    # Keep TMDB's original/alternate-title matches even when the localized title differs.
    year = re.fullmatch(r"(.+?)\s*[(（]([12][0-9]{3})[)）]", keyword)
    params = {"query": year[1], "year": year[2]} if year else {"query": keyword}
    rows = Media().search.movies({**params, "page": page})
    results = {}
    for row in rows:
        mid = str(row.get("id"))
        title = row.get("title") or row.get("original_title")
        if title and re.fullmatch(r"[1-9][0-9]{0,15}", mid):
            results[mid] = dict(key=f"MOV:{mid}", type="MOV", tmdbid=mid, title=title,
                                original_title=row.get("original_title"), year=(row.get("release_date") or "")[:4],
                                image=_art(row.get("poster_path")), backdrop=_art(row.get("backdrop_path"), "w780"))
    return list(results.values()), len(rows) == 20


def _related(info, kind, mid):
    related = []
    for row in (info.get("recommendations") or {}).get("results") or []:
        title = row.get("title") or row.get("name") or row.get("original_title") or row.get("original_name")
        rid = str(row.get("id"))
        if not title or not rid.isdigit() or rid == mid:
            continue
        related.append({
            "key": f"{kind}:{rid}", "type": kind, "tmdbid": rid, "title": title,
            "original_title": row.get("original_title") or row.get("original_name"),
            "year": (row.get("release_date") or row.get("first_air_date") or "")[:4],
            "image": _art(row.get("poster_path")), "backdrop": _art(row.get("backdrop_path"), "w780"),
            "overview": row.get("overview"),
        })
        if len(related) == 3:
            break
    return related


def _credit(person, role, portraits):
    entry = {"id": str(person.get("id")), "name": person.get("name") or person.get("original_name"), "role": role}
    if portraits:
        image = _art(person.get("profile_path"), "w185")
        if image:
            entry["image"] = image
        character = person.get("character")
        if role == "actor" and isinstance(character, str) and character.strip():
            entry["character"] = character.strip()
    return entry


def _douban_match(kind, subject, info, portraits):
    """Resolve only an opened detail. A name and year alone never establish identity."""
    movie = kind == "MOV"
    category = "movie" if movie else "tv"
    if str(info.get("id")) != subject or info.get("type", category) != category:
        return None
    media = Media()
    if not media.tmdb:
        return None
    imdb = info.get("imdb_id") or info.get("imdb")
    year = str(info.get("year") or "")
    if imdb:
        if not re.fullmatch(r"tt[0-9]{7,12}", str(imdb)):
            return None
        found = media.find.find_by_imdbid(imdb) or {}
        rows = found.get(category + "_results") or []
    else:
        title = (info.get("original_title") or info.get("title") or "").strip()
        if not title or not re.fullmatch(r"[12][0-9]{3}", year):
            return None
        field = "title" if movie else "name"
        date = "release_date" if movie else "first_air_date"
        search = media.search.movies if movie else media.search.tv_shows
        matches = search({"query": title, "year" if movie else "first_air_date_year": year})
        rows = [row for row in matches or [] if (row.get(date) or "")[:4] == year
                and any((row.get(key) or "").strip().casefold() == title.casefold()
                        for key in (field, "original_" + field))]
    if len(rows) != 1:
        return None
    tid = str(rows[0].get("id"))
    if not re.fullmatch(r"[1-9][0-9]{0,15}", tid):
        return None
    extra = _tmdb_catalog(media, kind, tid, portraits=portraits)
    if not extra or not extra["imdb_id"] or (year and extra["year"] != year):
        return None
    if imdb:
        if extra["imdb_id"] != imdb:
            return None
    elif douban_ratings().get(extra["imdb_id"], category)[0] != subject:
        return None
    vote = extra.pop("vote")
    if isinstance(vote, (float, int)) and 0 < vote <= 10:
        extra["tmdb_rating"] = dict(source="tmdb", label="TMDB", display=f"{vote:.1f}",
                                    url=f"https://www.themoviedb.org/{category}/{tid}")
    return extra


def catalog(kind, mid, *, portraits=False, logo_only=False, ratings_only=False):
    if not mid.startswith("DB:"):
        return _tmdb_catalog(Media(), kind, mid, portraits=portraits, logo_only=logo_only, ratings_only=ratings_only)
    subject = mid[3:]
    info = DouBan().get_douban_detail(doubanid=subject, mtype=MediaType.MOVIE if kind == "MOV" else MediaType.TV)
    if not info or str(info.get("id", subject)) != subject:
        return None
    base = {
        "title": info.get("title"), "original_title": info.get("original_title"),
        "year": info.get("year"), "overview": info.get("intro"), "image": douban_poster(info, detail=True),
        "countries": _names(info.get("countries"), 6), "languages": _names(info.get("languages"), 6),
        "genres": _names(info.get("genres"), 3), "directors": _names(info.get("directors"), 3),
        "cast": _names(info.get("actors"), 5), "vote": (info.get("rating") or {}).get("value"),
    }
    try:
        extra = _douban_match(kind, subject, info, portraits) or {}
    except Exception as error:
        log.debug(f"【豆瓣详情】补充资料暂不可用：{type(error).__name__}")
        extra = {}
    if logo_only:
        return {"logo": extra.get("logo")}
    # Keep the selected Douban identity, copy and score. Use TMDB credit names
    # alongside their own portraits, never assign photos by position.
    for key, value in base.items():
        if not extra.get(key) or (value and key not in ("directors", "cast")):
            extra[key] = value
    return extra


def _tmdb_catalog(media, kind, mid, *, portraits=False, logo_only=False, ratings_only=False):
    media_type = MediaType.MOVIE if kind == "MOV" else MediaType.TV
    info = media.get_tmdb_info(mtype=media_type, tmdbid=mid, append_to_response=FILM_EXTRAS)
    if not info or str(info.get("id")) != mid:
        return None
    imdb_id = (info.get("external_ids") or {}).get("imdb_id") or info.get("imdb_id")
    imdb_id = str(imdb_id) if re.fullmatch(r"tt[0-9]{7,12}", str(imdb_id)) else None
    if ratings_only:
        return {"vote": info.get("vote_average"), "imdb_id": imdb_id}
    logo = tmdb_logo_path(kind, mid, info.get("original_language"), media.tmdb.language)
    if logo_only:
        return {"logo": logo}
    credits = info.get("credits") or {}
    creators = info.get("created_by") or [r for r in credits.get("crew") or [] if r.get("job") == "Director"]
    people = [_credit(person, role, portraits)
              for role, values in (("creator", list(creators)[:3]), ("actor", list(credits.get("cast") or [])[:5]))
              for person in values
              if not isinstance(person, str) and (person.get("name") or person.get("original_name"))
              and str(person.get("id")).isdigit()]
    last = info.get("last_episode_to_air") or {}
    seasons = [
        {"number": row["season_number"], "total": row.get("episode_count"), "date": row.get("air_date")}
        for row in info.get("seasons") or [] if (row.get("season_number") or 0) > 0
    ]
    return {
        "title": info.get("title") or info.get("name") or info.get("original_title") or info.get("original_name"),
        "original_title": info.get("original_title") or info.get("original_name"),
        "year": (info.get("release_date") or info.get("first_air_date") or "")[:4],
        "overview": info.get("overview"), "genres": _names(info.get("genres"), 3),
        "runtime_minutes": info.get("runtime") or (info.get("episode_run_time") or [None])[0],
        "premiere": info.get("release_date") or info.get("first_air_date"),
        "countries": _names(info.get("production_countries"), 6),
        "languages": _names(info.get("spoken_languages"), 6),
        "imdb_id": imdb_id,
        "vote": info.get("vote_average"), "directors": _names(creators, 3),
        "cast": _names(credits.get("cast"), 5), "seasons": seasons, "people": people,
        "last_aired": {"season": last.get("season_number"), "episode": last.get("episode_number")} if last else None,
        "image": _art(info.get("poster_path")), "backdrop": _art(info.get("backdrop_path"), "w1280"),
        "logo": logo,
        "related": _related(info, kind, mid),
    }


def _local_path(path):
    # Remote streams may contain signed URLs or credentials.
    path = str(path or "").replace("\\", "/")
    return path if re.match(r"^(?:[a-zA-Z]:)?/(?!/)", path) and "?" not in path and "#" not in path else ""


def _track(stream):
    name = stream.get("DisplayTitle") or stream.get("Language") or stream.get("Codec")
    if not name or "://" in name or "/" in name or "\\" in name:
        return "未标注"
    return name[:100]


def subtitle_track(stream):
    """Return display metadata only, without paths or server-specific identifiers."""
    codec = str(stream.get("Codec") or "").upper()
    if not re.fullmatch(r"[A-Z0-9_+-]{1,24}", codec):
        codec = ""
    lang = str(stream.get("Language") or "")
    if stream.get("IsExternal") and lang.lower() in ("", "und", "zho", "chi", "zh"):
        name = PurePosixPath(_local_path(stream.get("Path"))).name
        script = re.search(r"(?i)\.(zh[-_](?:cn|tw|hk|hans|hant)|chs|cht)(?=\.)", name)
        if script:
            lang = script[1]
    fields = {
        "format": {"SUBRIP": "SRT", "HDMV_PGS_SUBTITLE": "PGS"}.get(codec, codec),
        "language": lang if re.fullmatch(r"[a-zA-Z]{2,3}(?:[-_][a-zA-Z0-9]{2,8})?", lang) else "",
        "commentary": stream.get("IsCommentary") is True,
        "sdh": stream.get("IsHearingImpaired") is True,
        "forced": stream.get("IsForced") is True,
    }
    label = _track(stream)
    title = str(stream.get("Title") or "").strip()
    if title and not stream.get("DisplayTitle") and not re.search(r"[/\\?#]", title):
        label = title[:100]
    return {"label": label, "external": bool(stream.get("IsExternal")),
            **{key: value for key, value in fields.items() if value}}


def version_sources(info, path):
    """Share the same identity across display, subtitle review and commit, even after reordering."""
    sources = info.get("MediaSources") or [info]
    for source in sources:
        streams = source.get("MediaStreams")
        if streams is None and len(sources) == 1:
            streams = info.get("MediaStreams")
        file = _local_path(source.get("Path") or ((info.get("Path") or path) if len(sources) == 1 else ""))
        identity = (file, source.get("Id"), source.get("Size"), info.get("Id"))
        yield hashlib.sha256(repr(identity).encode()).hexdigest(), source, streams, file


def _movie_origin(file, movie, expose_paths):
    """Look up this exact copy only. Never send download paths to the client."""
    try:
        video = local_video(file, "MOV")
        original = original_filename(video, "MOV", getattr(movie, "TMDBID", None), include_same=True) if video else None
    except (OSError, ValueError, RuntimeError):
        # A disconnected mount must not prevent inspecting the media server's streams.
        return {}
    fields = {"original_file": original or ""} if expose_paths else {}
    if original:
        cut = movie_cut(original, getattr(movie, "TITLE", None), getattr(movie, "ORGIN_TITLE", None))
        if cut:
            if not expose_paths:
                del cut["matched"]
            fields["cut"] = cut
    return fields


def _versions(info, path, url, expose_paths, *, probe=None, item_id=None, movie=None):
    for key, source, streams, file in version_sources(info, path):
        spec = source_specs(source, streams, file)
        audio = [s for s in streams or [] if s.get("Type") == "Audio"]
        # Only the live inspector needs the original names. Keep them out of the shelf index.
        for track, stream in zip(spec["audio_tracks"], audio):
            title = str(stream.get("Title") or "")
            track["title"] = title[:220] if not re.search(r"[/\\?#]", title) else ""
        version = {
            **spec,
            "file_key": key,
            "stream_details": stream_fields(streams, source.get("Size")),
            "file": PurePosixPath(file).name if file else "",
            "folder": str(PurePosixPath(file).parent) if file and expose_paths else "",
            "url": url,
            "languages": list(dict.fromkeys(
                s.get("Language", "").lower() for s in streams or [] if s.get("Type") == "Audio"
                and re.fullmatch(r"[a-zA-Z]{2,3}", s.get("Language") or "")
            )),
            "audio": [_track(s) for s in audio],
            # Jellyfin also returns an empty stream list before probing a file.
            "subtitles": [subtitle_track(s) for s in streams if s.get("Type") == "Subtitle"] if streams else None,
        }
        if movie is not None and file:
            version.update(_movie_origin(file, movie, expose_paths))
        # A TMDB result may combine several library rows. Keep the owning movie
        # or series on each file, even before probing or when MediaInfo is absent.
        if item_id and info:
            version["item_id"] = item_id
        if probe and file and streams:
            version["stream_probe"] = dict(probe, key=stream_key(key, streams))
        version["specs"] = library_comparison(version)
        yield version


def _episode_items(media, row, season, *, images=False):
    payload = media.server.film_episodes(row.ITEM_ID, season, **({"images": True} if images else {}))
    episodes = payload.get("Items")
    if not isinstance(episodes, list) or (payload.get("TotalRecordCount") or 0) > len(episodes):
        raise ValueError("剧集列表不完整")
    for item in episodes:
        if item.get("IsMissing") or item.get("LocationType") == "Virtual":
            continue
        parent = item.get("ParentIndexNumber", season)
        if season is None and parent == 0:
            continue
        if type(parent) is not int or parent < 1 or (season is not None and parent != season):
            raise ValueError("季号不一致")
        n = item.get("IndexNumber")
        end = item.get("IndexNumberEnd") or n
        if type(n) is not int or not 0 < n <= end <= 9999 or end - n > 500:
            raise ValueError("集号不明确")
        for episode in range(n, end + 1):
            yield episode, item


def inspect_streams(kind, item, season, key, types):
    """Only accept a matching version of a synced item, never a client-supplied path."""
    media = MediaServer()
    server = media.get_type()
    if not server or server.value not in ("Emby", "Jellyfin"):
        return None
    for row in MediaDb().film_rows(server.value, types, item_id=item):
        if row.ITEM_ID != item:
            continue
        entries = ((entry for _, entry in _episode_items(media, row, season))
                   if kind == "TV" else [media.get_iteminfo(item)])
        for info in entries:
            if not info:
                continue
            for file_key, source, streams, remote in version_sources(info, row.PATH if kind == "MOV" else None):
                if streams and stream_key(file_key, streams) == key:
                    return probe_fields(kind, remote, streams, source.get("Size"), key)
    return None


def subscription_inventory(kind, mid, types):
    """One light episode listing per series copy. Never infer completeness from partial results."""
    media = MediaServer()
    server = media.get_type()
    if not server:
        return None
    rows = MediaDb().film_rows(server.value, types, tmdbid=mid)
    if kind == "MOV":
        return bool(rows)
    if server.value not in _FILE_SERVERS:
        return None
    owned = {}
    for row in rows:
        for n, item in _episode_items(media, row, None):
            owned.setdefault(item["ParentIndexNumber"], set()).add(n)
    return owned


def holdings(kind, mid, item_id, season, expose_paths, types, *, metadata=False, logo_only=False):
    media = MediaServer()
    server = media.get_type()
    if logo_only and (not server or server.value != "Jellyfin"):
        return {"metadata": {}}
    if not server:
        raise RuntimeError("未配置媒体服务器")
    matches = MediaDb().film_rows(server.value, types, tmdbid=mid if mid.isdigit() else None, item_id=item_id)
    matches.sort(key=lambda r: r.ITEM_ID != item_id)
    ids = {r.ITEM_ID for r in matches if re.fullmatch(r"[a-zA-Z0-9-]{1,128}", r.ITEM_ID or "")}
    # A task cover only needs the selected movie or series, never its files or episodes.
    source = item_id or (matches[0].ITEM_ID if matches else None)
    if logo_only:
        if source not in ids:
            return {"metadata": {}}
        details = film_metadata(media.get_iteminfo(source), source, kind, mid, media.get_web_item_url(source))
        return {"metadata": {"logo": details["logo"]} if details and details.get("logo") else {}}
    # Never redirect an action for a removed edition to another copy with the same TMDB ID.
    selected = item_id if item_id in ids else ""
    if not item_id and len(ids) == 1:
        selected = next(iter(ids))
    result = {"server": server.value.lower(), "media_server": server.value.lower(), "item_id": selected,
              "versions": [], "episodes": {}, "local": bool(matches),
              "url": "", "complete": bool(matches) and server.value in _FILE_SERVERS}
    can_probe = server.value in ("Emby", "Jellyfin") and shutil.which("mediainfo")
    include_episodes = (metadata and kind == "TV" and season is not None
                        and server.value in ("Emby", "Jellyfin") and (not item_id or item_id in ids))
    # The synchronized database can contain several copies in different libraries.
    for row in matches:
        if not re.fullmatch(r"[a-zA-Z0-9-]+", row.ITEM_ID or ""):
            result["complete"] = False
            continue
        url = media.get_web_item_url(row.ITEM_ID)
        result["url"] = result["url"] or url
        probe = {"kind": kind, "item": row.ITEM_ID, "season": season if kind == "TV" else 0} if can_probe else None
        origin = None if server.value == "CloudDrive" else row
        info = None
        try:
            if kind == "TV" and server.value in _FILE_SERVERS:
                for number, item in _episode_items(media, row, season, images=include_episodes):
                    eid = str(item.get("Id") or "")
                    link = media.get_web_item_url(eid) if re.fullmatch(r"[a-zA-Z0-9-]+", eid) else ""
                    versions = result["episodes"].setdefault(str(number), [])
                    first = not versions
                    versions.extend(_versions(item, item.get("Path"), link, expose_paths,
                                              probe=probe, item_id=row.ITEM_ID))
                    # Requested copy first. Never fill a blank still from another library.
                    if include_episodes and first and versions:
                        details = episode_metadata(item, row.ITEM_ID)
                        if details:
                            result.setdefault("episode_details", {})[str(number)] = details
            elif kind == "MOV":
                info = media.get_iteminfo(row.ITEM_ID) if server.value in _FILE_SERVERS else {}
                if not info:
                    result["complete"] = False
                result["versions"].extend(_versions(info or {}, row.PATH, url, expose_paths,
                                                    probe=probe, item_id=row.ITEM_ID, movie=origin))
        except Exception as exc:
            log.warn(f"【影片详情】无法读取完整馆藏：{type(exc).__name__}")
            result["complete"] = False
            if kind == "MOV":
                result["versions"].extend(_versions({}, row.PATH, url, expose_paths, movie=origin))
        if metadata and server.value == "Jellyfin" and row.ITEM_ID == source:
            try:
                # Movie versions already supplied the item. Episodes do not describe their series.
                if kind == "TV":
                    info = media.get_iteminfo(source)
                details = film_metadata(info, source, kind, mid, url)
                if details:
                    result["metadata"] = details
            except Exception as exc:
                log.warn(f"【影片详情】无法读取馆藏资料：{type(exc).__name__}")
    return result
