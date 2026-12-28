"""Group the current server's shelf without returning paths, stream IDs or user data."""

import re
from collections import defaultdict

from app import library_search as search
from app.library_specs import source_specs, synced_specs


def identity(row, movie_types):
    mid = str(row.TMDBID or "")
    if not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
        mid = ""
    kind = "MOV" if row.ITEM_TYPE in movie_types else "TV"
    return kind, mid, f"{kind}:{mid or 'local-' + str(row.ID)}"


def library_poster(row, server, item_id):
    if server == "CloudDrive":
        from app.mediaserver.client.clouddrive import mounted_poster
        return mounted_poster(row)
    if item_id and server in ("Jellyfin", "Emby"):
        return f"/mediaserver/image?item_id={item_id}&image_type=Primary"
    return ""


def shelf(rows, server, movie_types):
    works = {}
    files = defaultdict(lambda: defaultdict(list))
    missing = False
    for row in rows:
        kind, mid, key = identity(row, movie_types)
        item_id = str(row.ITEM_ID or "")
        if not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
            item_id = ""
        if key not in works:
            works[key] = {
                "key": key, "title": row.TITLE or row.ORGIN_TITLE or "未命名", "original_title": row.ORGIN_TITLE,
                "year": row.YEAR, "tmdbid": mid, "type": kind, "local": True,
                "item_id": item_id, "media_server": server.lower(),
                "image": library_poster(row, server, item_id),
            }
        specs = synced_specs(row)
        if not specs and kind == "MOV":
            specs = [source_specs({}, None, row.PATH)]
        if server in ("Jellyfin", "Emby") and (
                not row.SHELF_SPECS or any("lossless_surround" not in s for s in specs)):
            missing = True
        for spec in specs:
            files[key][(spec.get("season", 0), spec.get("episode", 0))].append(spec)

    for key, work in works.items():
        # For series, keep one example per distinct filter combination per season.
        # Never combine resolution, HDR or subtitles from different files.
        choices = {}
        seasons = defaultdict(int)
        for (season, episode), versions in sorted(files[key].items(), key=lambda pair: (-pair[0][0], pair[0][1])):
            if season:
                seasons[season] += 1
            for spec in versions:
                entry = {k: spec.get(k) for k in (
                    "resolution", "sound", "carrier", "effect", "chinese", "enhanced",
                    "lossless_surround", "default_audio", "best_audio",
                )}
                entry.update(count=len(versions), season=season, episode=episode)
                # List rows cannot explain a filename-only audio guess like the file inspector does.
                if "audio" in (spec.get("inferred") or []):
                    entry.update(sound="", carrier="", default_audio=None, best_audio=None)
                group = (season, spec.get("resolution"), spec.get("effect"), spec.get("chinese"), len(versions),
                         spec.get("lossless_surround"), entry["sound"], entry["carrier"], entry["enhanced"])
                if not season:
                    entry["size"] = spec.get("size")
                    group = len(choices)
                choices.setdefault(group, entry)
        work.update(seasons=dict(seasons), choices=list(choices.values()))
    return {"server": server, "items": list(works.values()), "needsIndex": missing}


def _local(rows, word, opts, allow_path):
    parts = word.casefold().split()
    ranked = []
    for i, row in enumerate(rows):
        titles = [str(row.TITLE or "").casefold(), str(row.ORGIN_TITLE or "").casefold()]
        fields = titles + ([str(row.PATH or "").casefold()] if allow_path and opts["scope"] == "full" else [])
        matched = sum(any(p in field for field in fields) for p in parts)
        if matched and (opts["strategy"] != "all" or matched == len(parts)):
            ranked.append((word.casefold() not in titles, -matched, i))
    return [i for _, _, i in sorted(ranked)]


def _matched(rows, server, word, opts, allow_path):
    if not word:
        return list(range(len(rows))), "local", False, False
    if server != "Jellyfin" or opts["engine"] != "meilisearch":
        return _local(rows, word, opts, allow_path), "local", False, False
    index = {str(row.ITEM_ID).lower().replace("-", ""): i for i, row in enumerate(rows)}
    try:
        hits, partial = search.lookup(opts, word, allow_path, list(index))
        return [index[guid] for guid in hits if guid in index], "meilisearch", False, partial
    except search.SearchUnavailable:
        if not opts["fallback"]:
            raise
        return _local(rows, word, opts, allow_path), "local", True, False


def _matches(choice, args):
    return (all(not args.get(k) or args[k] == choice.get(k) for k in ("resolution", "effect"))
            and (args.get("lossless_surround") != "true" or choice["lossless_surround"] is True)
            and (args.get("copies") != "true" or choice["count"] > 1)
            and (not args.get("subtitles") or choice.get("chinese") is (args["subtitles"] == "yes")))


def search_shelf(rows, server, movie_types, args, allow_path=False, *, opts=None):
    if opts is None:
        opts = search.settings()
    word = args.get("q", "").strip()
    page = int(args.get("page", "1"))
    size = int(args.get("page_size", "30"))
    kind = args.get("type", "all")
    sort = args.get("sort", "relevance")
    year = args.get("year", "")
    if (not 1 <= page <= 100000 or not 1 <= size <= 100 or len(word) > 120
            or kind not in ("movie", "series", "all") or sort not in ("relevance", "added", "year", "title")
            or args.get("subtitles", "") not in ("", "yes", "no")
            or args.get("lossless_surround", "") not in ("", "true", "false")
            or (year and not re.fullmatch(r"\d{4}", year))):
        raise ValueError
    # A numeric title alone (1917, 2012) is never a year filter. Try the complete
    # title as well as the year interpretation for names such as Blade Runner 2049.
    suffix = re.fullmatch(r"(.+?)\s+((?:18|19|20)\d{2})", word) if opts["years"] and not year else None
    # Do not let the relaxed strategies silently drop a numeric title suffix.
    title_opts = {**opts, "strategy": "all"} if suffix else opts
    indices, engine, fallback, partial = _matched(rows, server, word, title_opts, allow_path)
    if suffix:
        base, _, degraded, truncated = _matched(rows, server, suffix[1], opts, allow_path)
        indices.extend(i for i in base if str(rows[i].YEAR) == suffix[2])
        fallback |= degraded
        partial |= truncated
    keys = [identity(row, movie_types)[2] for row in rows]
    ordered = dict.fromkeys(keys[i] for i in indices if not year or str(rows[i].YEAR) == year)
    if kind != "all":
        prefix = "MOV:" if kind == "movie" else "TV:"
        ordered = {key: None for key in ordered if key.startswith(prefix)}
    # Include every edition of a matching work, even if only one ID matched.
    groups = defaultdict(list)
    for row, key in zip(rows, keys):
        if key in ordered:
            groups[key].append(row)
    order = list(ordered if sort == "relevance" else groups)
    if sort == "year":
        order.sort(key=lambda k: str(groups[k][0].YEAR or ""), reverse=True)
    elif sort == "title":
        order.sort(key=lambda k: (groups[k][0].TITLE or groups[k][0].ORGIN_TITLE or "").casefold())

    # Only parse per-episode specs for the requested page unless filtering by edition.
    def works(selected):
        records = (row for key in selected for row in groups[key])
        return shelf(records, server, movie_types)["items"]

    filtered = None
    if any(args.get(k) for k in ("resolution", "effect", "subtitles")) or any(
            args.get(k) == "true" for k in ("copies", "lossless_surround")):
        filtered = [f for f in works(order) if any(_matches(c, args) for c in f["choices"])]
        order = [f["key"] for f in filtered]
    total = len(order)
    result = dict(scope="library", server=server, query=word, engine=engine, fallback=fallback,
                  partial=partial, total=total, page=page, page_size=size, more=page * size < total,
                  pages=(total + size - 1) // size)
    if args.get("view") == "keys":
        # Web already holds this shelf and filters it locally by edition.
        return dict(result, keys=order, page=1, page_size=total, more=False, pages=int(bool(total)))
    window = slice((page - 1) * size, page * size)
    page_items = works(order[window]) if filtered is None else filtered[window]
    for item in page_items:
        choices = item.pop("choices")
        if choices:
            choice = next((c for c in choices if _matches(c, args)), choices[0])
            item["version_count"] = choice["count"]
            item.update({k: choice[k] for k in ("resolution", "effect", "sound", "carrier", "enhanced",
                                                "lossless_surround", "default_audio", "best_audio")})
            if item["type"] == "TV" and choice["season"] and choice["episode"]:
                item.update(season=choice["season"], spec_episode=choice["episode"])
    return dict(result, items=page_items)
