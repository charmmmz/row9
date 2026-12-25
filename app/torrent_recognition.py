"""Resolve only unambiguous titles from a downloader's complete file manifest."""
import re
import unicodedata
from dataclasses import dataclass
from pathlib import PurePosixPath

from app.activity import _image
from app.download_media_identity import tmdb_key
from app.media.meta import MetaInfo
from app.utils.types import MediaType
from config import RMT_MEDIAEXT


@dataclass(frozen=True)
class Member:
    path: str
    size: int


def is_extra_video(path):
    return bool(re.search(r"(?:^|/)(?:extras?|featurettes?|trailers?|samples?|behind the scenes)/"
                          r"|(?:^|[ ._/-])(?:sample|trailer)(?:[ ._-]\d+)?\.[^.]+$", path, re.I))


def video_members(rows):
    """Keep all main features, even unselected files. Never open a client-supplied path."""
    members = []
    for row in rows:
        path = str(row.get("name") or "").replace("\\", "/")
        size = int(row.get("size") or row.get("length") or 0)
        if not path or any(part in ("", ".", "..") for part in path.split("/")):
            return []
        ext = PurePosixPath(path).suffix.lower()
        if ext not in RMT_MEDIAEXT or ext == ".strm":
            continue
        if size <= 0:
            return None  # The client may still be populating the manifest.
        if is_extra_video(path):
            continue
        members.append(Member(path, size))
    if len({m.path for m in members}) != len(members):
        return []
    return sorted(members, key=lambda m: m.path)


def _key(text):
    return "".join(c for c in unicodedata.normalize("NFKC", text or "").casefold() if c.isalnum())


def _usable(text):
    key = _key(text)
    if key in ("", "movie", "movies", "video", "main", "feature", "episode", "season",
               "disc", "cd", "stream", "bdmv", "unknown", "电影", "正片", "合集"):
        return False
    return not re.fullmatch(r"(?:cd|disc|part|season|episode|s|ep?)?\d{1,3}|\d{5,}|0\d+|[a-f0-9]{32,64}", key)


@dataclass(frozen=True)
class Hint:
    title: str
    year: str
    kind: str
    conflict: bool = False


def _hint(member, torrent_name, single, category):
    path = PurePosixPath(member.path)
    disc = path.parent.name.upper() == "STREAM" and path.parent.parent.name.upper() == "BDMV"
    # Blu-ray stream numbers are not episode numbers. Read the disc folder instead.
    file = MetaInfo((path.parent.parent.parent.name or torrent_name) if disc else path.name)
    tv = file.type in (MediaType.TV, MediaType.ANIME)
    title = file.get_name() or ""
    year = str(file.year or "")
    conflict = False
    # A generic S01E01.mkv or movie.mkv needs the release folder. Never
    # supply a collection's name as the name of an individual movie.
    for label in dict.fromkeys([*reversed(path.parts[:-1]), torrent_name]):
        if not label or label == path.name or not _usable(label):
            continue
        parent = MetaInfo(label)
        pt = parent.get_name()
        if not _usable(pt):
            continue
        if not _usable(title):
            if not single and parent.type == MediaType.MOVIE and not file.begin_episode:
                continue
            title = pt
            tv = tv or parent.type in (MediaType.TV, MediaType.ANIME)
        if _key(pt) == _key(title):
            if parent.year:
                conflict |= bool(year and str(parent.year) != year)
                year = year or str(parent.year)
            tv |= parent.type in (MediaType.TV, MediaType.ANIME)
        elif single and parent.year and _usable(title):
            conflict = True
    kind = "TV" if tv else "MOV"
    if category and kind != category:
        conflict = True
    return Hint(title if _usable(title) else "", year, kind, conflict)


def public_media(info, kind):
    tv = kind == "TV"
    key = tmdb_key(kind, info.get("id"))
    title = info.get("name" if tv else "title")
    if not key or not title:
        return None
    return dict(type=kind, tmdbid=key[1], title=title,
                original_title=info.get("original_name" if tv else "original_title") or "",
                year=(info.get("first_air_date" if tv else "release_date") or "")[:4],
                image=_image(info.get("poster_path")), backdrop=_image(info.get("backdrop_path")))


def resolve(hint, search):
    """Never take the top-ranked result or relax a conflicting release year."""
    if not hint.title:
        return None, []
    results, complete = search.identity_candidates(hint.title, hint.kind == "TV", hint.year)
    choices = {}
    exact = {}
    for info in results:
        item = public_media(info, hint.kind)
        if not item:
            continue
        mid = item["tmdbid"]
        choices[mid] = item
        if (_key(hint.title) in (_key(item["title"]), _key(item["original_title"]))
                and (not hint.year or hint.year == item["year"])):
            exact[mid] = item
    if complete and len(exact) == 1 and not hint.conflict:
        return next(iter(exact.values())), []
    candidates = {**exact, **choices}
    return None, [{k: item[k] for k in ("tmdbid", "type", "title", "year")}
                  for item in list(candidates.values())[:6]]


def recognition_units(members, name, category):
    """The empty member key represents the entire torrent, including a single series."""
    folders = {PurePosixPath(member.path).parent for member in members}
    if len(folders) == 1:
        folder = folders.pop()
        if folder.name.upper() == "STREAM" and folder.parent.name.upper() == "BDMV":
            return [(None, _hint(members[0], name, True, category))]
    hints = [_hint(member, name, len(members) == 1, category) for member in members]
    if len(hints) == 1:
        return [(None, hints[0])]
    if (all(h.kind == "TV" and h.title for h in hints)
            and len({_key(h.title) for h in hints}) == 1
            and len({h.year for h in hints if h.year}) <= 1):
        return [(None, Hint(hints[0].title, next((h.year for h in hints if h.year), ""),
                            "TV", any(h.conflict for h in hints)))]
    return list(zip(members, hints))
