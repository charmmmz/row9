# -*- coding: utf-8 -*-

import re
from urllib.parse import quote, urlencode, urlparse

RATING_LABELS = {
    "tmdb": "TMDB",
    "trakt": "Trakt",
    "douban": "豆瓣",
    "bangumi": "Bangumi",
    "mdblist": "MDB",
    "rotten_tomatoes": "RT",
    "rotten_popcorn": "Popcorn",
    "metacritic": "MC",
    "metacritic_user": "MC User",
    "imdb": "IMDb",
    "letterboxd": "Letterboxd",
    "rogerebert": "Ebert",
    "myanimelist": "MAL",
    "vote": ""
}

PERCENT_RATING_SOURCES = {"mdblist", "rotten_tomatoes", "rotten_popcorn", "metacritic"}
MDBLIST_RATING_SOURCES = {
    "imdb",
    "tomatoes",
    "popcorn",
    "metacritic",
    "metacriticuser",
    "letterboxd",
    "rogerebert",
    "myanimelist",
}
MDBLIST_RATING_ORDER = {
    "rotten_tomatoes": 10,
    "rotten_popcorn": 20,
    "imdb": 30,
    "metacritic": 40,
    "metacritic_user": 50,
    "letterboxd": 60,
    "rogerebert": 70,
    "myanimelist": 80,
    "mdblist": 90,
}
RATING_MAX_VALUES = {
    "mdblist": 100,
    "rotten_tomatoes": 100,
    "rotten_popcorn": 100,
    "metacritic": 100,
    "metacritic_user": 10,
    "imdb": 10,
    "letterboxd": 5,
    "rogerebert": 4,
    "myanimelist": 10,
}


def build_rating(source, value, label=None, max_value=None, display=None, url=None,
                 imdbid=None, media_type=None, title=None, year=None):
    source = normalize_rating_source(source)
    parsed_value = parse_rating_value(value)
    if parsed_value is None or parsed_value <= 0:
        return None

    max_value = max_value or RATING_MAX_VALUES.get(source) or (100 if source in PERCENT_RATING_SOURCES else 10)
    label = label if label is not None else RATING_LABELS.get(source, source.upper())
    display = display or format_rating_display(source=source, value=parsed_value)
    rating_url = normalize_rating_url(source=source,
                                      url=url,
                                      imdbid=imdbid,
                                      media_type=media_type,
                                      title=title,
                                      year=year)

    rating = {
        "source": source,
        "label": label,
        "value": parsed_value,
        "max": max_value,
        "display": display
    }
    if rating_url:
        rating["url"] = rating_url
    return rating


def ensure_card_ratings(card, default_source=None):
    ratings = normalize_ratings(card.get("ratings"))
    if not ratings:
        source = infer_rating_source(card=card, default_source=default_source)
        rating = build_rating(source=source,
                              value=card.get("vote"),
                              url=infer_card_rating_url(card=card, source=source))
        ratings = [rating] if rating else []
    card["ratings"] = ratings
    return ratings


def normalize_ratings(ratings):
    result = []
    for rating in ratings or []:
        if not isinstance(rating, dict):
            continue
        normalized = build_rating(
            source=rating.get("source"),
            value=rating.get("value") if rating.get("value") is not None else rating.get("display"),
            label=rating.get("label"),
            max_value=rating.get("max") or rating.get("max_value"),
            display=rating.get("display"),
            url=rating.get("url") or rating.get("link") or rating.get("href")
        )
        if normalized:
            result.append(normalized)
    return merge_ratings(result)


def merge_ratings(*rating_groups):
    result = []
    seen_sources = set()
    for group in rating_groups:
        for rating in group or []:
            normalized = normalize_rating(rating)
            if not normalized:
                continue
            source = normalized.get("source")
            if source in seen_sources:
                continue
            seen_sources.add(source)
            result.append(normalized)
    return result


def normalize_rating(rating):
    if not isinstance(rating, dict):
        return None
    return build_rating(
        source=rating.get("source"),
        value=rating.get("value") if rating.get("value") is not None else rating.get("display"),
        label=rating.get("label"),
        max_value=rating.get("max") or rating.get("max_value"),
        display=rating.get("display"),
        url=rating.get("url") or rating.get("link") or rating.get("href")
    )


def infer_rating_source(card, default_source=None):
    source = default_source or card.get("source") or card.get("site") or "tmdb"
    source = normalize_rating_source(source)
    if source in ("", "recommend"):
        return "tmdb"
    return source


def infer_card_rating_url(card, source):
    source = normalize_rating_source(source)
    if source != "tmdb" or not isinstance(card, dict):
        return None
    tmdbid = card.get("tmdbid") or card.get("tmdb_id") or card.get("id")
    if not tmdbid:
        return None
    media_path = "tv" if _card_media_type_text(card) in ("tv", "电视剧", "show", "series") else "movie"
    return "https://www.themoviedb.org/%s/%s" % (media_path, tmdbid)


def _card_media_type_text(card):
    text = str(card.get("type") or card.get("media_type") or "").strip().lower()
    if text == "mov":
        return "movie"
    return text


def normalize_rating_source(source):
    source = str(source or "").strip().lower().replace(" ", "_")
    aliases = {
        "豆瓣": "douban",
        "rt": "rotten_tomatoes",
        "tomatoes": "rotten_tomatoes",
        "rottentomatoes": "rotten_tomatoes",
        "rotten_tomatoes": "rotten_tomatoes",
        "popcorn": "rotten_popcorn",
        "audience": "rotten_popcorn",
        "metacriticuser": "metacritic_user",
        "metacritic_user": "metacritic_user",
        "internet_movie_database": "imdb",
        "imdb": "imdb",
        "metacritic": "metacritic",
        "mdb": "mdblist",
        "score": "mdblist",
        "mdblist": "mdblist",
        "letterboxd": "letterboxd",
        "rogerebert": "rogerebert",
        "roger_ebert": "rogerebert",
        "mal": "myanimelist",
        "myanimelist": "myanimelist",
    }
    return aliases.get(source, source)


def parse_rating_value(value):
    if value is None or value == "":
        return None
    if isinstance(value, (int, float)):
        return round(float(value), 1)

    text = str(value).strip()
    if not text or text.upper() in ("N/A", "NONE", "NULL"):
        return None
    if text.endswith("%"):
        text = text[:-1]
    if "/" in text:
        text = text.split("/", 1)[0]
    try:
        return round(float(text), 1)
    except (TypeError, ValueError):
        return None


def format_rating_display(source, value):
    if source in PERCENT_RATING_SOURCES:
        return "%s%%" % int(round(value))
    return ("%0.1f" % value).rstrip("0").rstrip(".")


def normalize_rating_url(source, url=None, imdbid=None, media_type=None, title=None, year=None):
    source = normalize_rating_source(source)
    raw_url = str(url or "").strip()
    if raw_url.upper() in ("", "N/A", "NONE", "NULL"):
        raw_url = ""

    if _is_absolute_http_url(raw_url):
        return raw_url

    if source == "imdb":
        imdb_url = _imdb_rating_url(imdbid) or _imdb_rating_url(raw_url)
        return imdb_url

    if not raw_url:
        return None

    if source in ("rotten_tomatoes", "rotten_popcorn"):
        return _join_rating_url("https://www.rottentomatoes.com", raw_url)
    if source == "metacritic":
        return _metacritic_rating_url(raw_url, media_type=media_type, title=title, year=year)
    if source == "letterboxd":
        return _join_rating_url("https://letterboxd.com", raw_url)
    if source == "rogerebert":
        if raw_url.lstrip("/").startswith("reviews/"):
            return _join_rating_url("https://www.rogerebert.com", raw_url)
        return _join_rating_url("https://www.rogerebert.com/reviews", raw_url)
    if source == "myanimelist":
        return _join_rating_url("https://myanimelist.net", raw_url)
    return None


def _is_absolute_http_url(url):
    if not url:
        return False
    parsed = urlparse(url)
    return parsed.scheme in ("http", "https") and bool(parsed.netloc)


def _join_rating_url(base_url, path):
    if not path:
        return None
    path = str(path).strip()
    if not path or path.upper() in ("N/A", "NONE", "NULL"):
        return None
    if _is_absolute_http_url(path):
        return path
    return "%s/%s" % (base_url.rstrip("/"), path.lstrip("/"))


def _imdb_rating_url(value):
    text = str(value or "").strip()
    if text.startswith("tt") and text[2:].isdigit():
        return "https://www.imdb.com/title/%s/" % text
    return None


def _metacritic_rating_url(path, media_type=None, title=None, year=None):
    clean_path = str(path or "").strip()
    if not clean_path:
        return None
    normalized_path = clean_path.lstrip("/")
    if normalized_path.startswith(("movie/", "tv/")):
        return _join_rating_url("https://www.metacritic.com", clean_path)
    if title and "/" not in normalized_path:
        return _metacritic_search_url(title=title, year=year)
    media_path = "tv" if _mdblist_media_type(media_type) == "show" else "movie"
    return _join_rating_url("https://www.metacritic.com/%s" % media_path, clean_path)


def _metacritic_search_url(title, year=None):
    query = str(title or "").strip()
    year_text = str(year or "").strip()
    if year_text:
        query = "%s %s" % (query, year_text)
    if not query:
        return None
    return "https://www.metacritic.com/search/%s/" % quote(query)


def fetch_douban_ratings(imdb_id, kind):
    """Resolve only an unambiguous IMDb lookup. Never guess from the title."""
    from app.media.doubanapi import DoubanApi

    expected = {"MOV": "movie", "TV": "tv"}.get(kind)
    if not expected or not re.fullmatch(r"tt[0-9]{7,12}", imdb_id or ""):
        return []
    data = DoubanApi().rating_search(imdb_id)
    if not isinstance(data, dict) or data.get("banned") or data.get("total") != 1:
        return []
    items = data.get("items")
    if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
        return []
    item = items[0]
    target = item.get("target")
    if not isinstance(target, dict) or item.get("target_type") != expected:
        return []
    subject = str(target.get("id") or "")
    if not re.fullmatch(r"[1-9][0-9]{0,15}", subject) or str(item.get("target_id")) != subject:
        return []
    if (target.get("imdb_id") or target.get("imdb") or imdb_id) != imdb_id:
        return []
    rating = target.get("rating")
    if not isinstance(rating, dict) or rating.get("max") != 10:
        return []
    value, count = rating.get("value"), rating.get("count")
    if type(value) not in (float, int) or not 0 < value <= 10 or type(count) is not int or count <= 0:
        return []
    return [build_rating("douban", value, display=f"{value:.1f}",
                         url=f"https://movie.douban.com/subject/{subject}/")]


def fetch_external_ratings(imdbid, media_type=None, config=None, request=None):
    if not imdbid:
        return []
    config = config if config is not None else _load_config()
    mdblist_api_key = _nested_config_value(config, ("ratings", "mdblist_api_key")) \
        or _nested_config_value(config, ("mdblist", "api_key")) \
        or _nested_config_value(config, ("app", "mdblist_api_key"))
    if not mdblist_api_key:
        return []
    return fetch_mdblist_ratings(imdbid=imdbid,
                                 media_type=media_type,
                                 api_key=mdblist_api_key,
                                 request=request)


def fetch_mdblist_ratings(imdbid, media_type=None, api_key=None, request=None):
    if not imdbid or not api_key:
        return []
    if request is None:
        from app.utils import RequestUtils
        request = RequestUtils(timeout=5)

    mtype = _mdblist_media_type(media_type)
    url = "https://api.mdblist.com/imdb/%s/%s/?%s" % (
        mtype,
        imdbid,
        urlencode({"apikey": api_key})
    )
    try:
        response = request.get_res(url)
        if not response or response.status_code != 200:
            return []
        data = response.json() or {}
    except Exception:
        return []

    return normalize_mdblist_ratings(data, imdbid=imdbid, media_type=mtype)


def normalize_mdblist_ratings(data, imdbid=None, media_type=None):
    if not isinstance(data, dict):
        return []

    result = []
    for item in data.get("ratings") or []:
        if not isinstance(item, dict):
            continue
        source = str(item.get("source") or "").strip().lower()
        if source not in MDBLIST_RATING_SOURCES:
            continue
        rating = build_rating(source=source,
                              value=item.get("value"),
                              url=item.get("url"),
                              imdbid=imdbid,
                              media_type=media_type,
                              title=data.get("title"),
                              year=data.get("year"))
        if rating:
            result.append(rating)

    score_rating = build_rating(source="mdblist", value=data.get("score"))
    if score_rating:
        result.append(score_rating)

    return sorted(merge_ratings(result),
                  key=lambda rating: MDBLIST_RATING_ORDER.get(rating.get("source"), 999))


def _mdblist_media_type(media_type):
    value = getattr(media_type, "value", media_type)
    text = str(value or "").strip().lower()
    if text in ("show", "tv", "电视剧", "tv_series", "series"):
        return "show"
    return "movie"


def _load_config():
    try:
        from config import Config
        return Config().get_config() or {}
    except Exception:
        return {}


def _nested_config_value(config, path):
    current = config or {}
    for key in path:
        if not isinstance(current, dict):
            return None
        current = current.get(key)
    return current
