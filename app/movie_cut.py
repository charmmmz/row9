"""Explicit movie cut markers shared by file naming and library details."""

import re


_CUTS = (
    ("Director's Cut", "导演剪辑版", r"director(?:['’._ -]?s)?[ ._-]+cut|导演剪辑版"),
    ("Extended Edition", "加长版", r"extended[ ._-]+edition|加长版"),
    ("Extended Cut", "加长版", r"extended[ ._-]+cut|加长剪辑版"),
    ("Final Cut", "最终剪辑版", r"final[ ._-]+cut|最终剪辑版"),
    ("Redux", "加长版", r"redux"),
    ("Theatrical Cut", "剧场版", r"theatrical[ ._-]+(?:cut|version|edition)|院线版|剧场版"),
    ("Unrated", "未分级版", r"unrated|未分级版"),
    ("Uncut", "未删减版", r"uncut|未删减版"),
)
_MARKER = re.compile(
    r"(?<![^\W_])(?:" + "|".join(f"({pattern})" for _, _, pattern in _CUTS) + r")(?![^\W_])",
    re.I,
)


def movie_cut(filename, *titles):
    """Return one unambiguous edition and its exact spelling in the source basename."""
    name = re.split(r"[/\\]", filename or "")[-1]
    if not _MARKER.search(name):
        return None
    # Release groups can precede the actual title. Mask its first occurrence
    # without touching the spelling of any marker that comes after it.
    for title in dict.fromkeys(titles):
        if isinstance(title, str) and _MARKER.search(title):
            words = re.findall(r"[^\W_]+", title)
            name = re.sub(r"[\W_]+".join(words), "Title", name, count=1, flags=re.I)
    markers = {}
    for match in _MARKER.finditer(name):
        # Don't turn "The Final Cut (2004)" or "Uncut Gems" into edition metadata.
        prefix = re.findall(r"[^\W_]+", name[:match.start()].casefold())
        if not prefix or prefix == ["the"]:
            continue
        english, label, _ = _CUTS[match.lastindex - 1]
        markers[english] = {"name": english, "label": label, "matched": match.group()}
    return next(iter(markers.values())) if len(markers) == 1 else None
