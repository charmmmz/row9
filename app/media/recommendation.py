# -*- coding: utf-8 -*-

import json
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from functools import lru_cache
from urllib.parse import quote, urlparse

from lxml import etree

import log
from app.media.media import Media
from app.media.tmdb_locale import display_language, using_language
from app.media.ratings import build_rating, ensure_card_ratings, fetch_external_ratings, merge_ratings, normalize_rating_source
from app.mediaserver import MediaServer
from app.utils import RequestUtils
from app.utils.types import MediaType
from config import TMDB_IMAGE_ORIGINAL_URL, TMDB_IMAGE_W500_URL

__OG_IMAGE_XPATH = (
    "//meta[translate(@property, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', "
    "'abcdefghijklmnopqrstuvwxyz')='og:image']/@content"
)
__DOUBAN_IMAGE_PROXY_PATH = "/douban/image"
_POSTER_CACHE_TYPE = "RecommendationPosterCache"


def regional_chart_params(chart, region):
    """Keep the Web charts and the mobile Explore feeds on the same TMDB filters."""
    if chart == "streaming":
        return {"sort_by": "popularity.desc", "watch_region": region, "with_watch_monetization_types": "flatrate"}
    if chart == "theaters":
        return {"sort_by": "popularity.desc", "region": region, "with_release_type": "2|3"}
    raise ValueError("Unknown regional chart")


class RecommendationPosterCache:
    def __init__(self, dict_helper=None):
        if dict_helper:
            self._dict_helper = dict_helper
        else:
            from app.helper import DictHelper
            self._dict_helper = DictHelper()

    def get(self, key):
        if not key:
            return None
        value = self._dict_helper.get(_POSTER_CACHE_TYPE, key)
        if not value:
            return None
        try:
            return json.loads(value)
        except (TypeError, ValueError):
            return None

    def set(self, key, value):
        if not key or not value:
            return
        self._dict_helper.set(_POSTER_CACHE_TYPE,
                              key,
                              json.dumps(value, ensure_ascii=False))


class RecommendationService:
    def __init__(self,
                 media_factory=None,
                 douban_factory=None,
                 trakt_factory=None,
                 bangumi_factory=None,
                 filetransfer_factory=None,
                 search_provider=None,
                 downloaded_provider=None,
                 poster_cache=None,
                 max_workers=4,
                 ratings_provider=None,
                 hydrate_external_ratings=True,
                 hydrate_tmdb_details=True):
        self._media_factory = media_factory or Media
        self._douban_factory = douban_factory or self.__default_douban
        self._trakt_factory = trakt_factory or self.__default_trakt
        self._bangumi_factory = bangumi_factory or self.__default_bangumi
        self._filetransfer_factory = filetransfer_factory or self.__default_filetransfer
        self._search_provider = search_provider or self.__default_search_provider
        self._downloaded_provider = downloaded_provider
        self._poster_cache = poster_cache or RecommendationPosterCache()
        self._max_workers = max(1, int(max_workers or 1))
        self._ratings_provider = ratings_provider or fetch_external_ratings
        self._hydrate_external_ratings = bool(hydrate_external_ratings)
        self._hydrate_tmdb_details = bool(hydrate_tmdb_details)

    @staticmethod
    def __default_douban():
        from app.media import DouBan
        return DouBan()

    @staticmethod
    def __default_trakt():
        from app.media import Trakt
        return Trakt()

    @staticmethod
    def __default_bangumi():
        from app.media import Bangumi
        return Bangumi()

    @staticmethod
    def __default_filetransfer():
        from app.filetransfer import FileTransfer
        return FileTransfer()

    @staticmethod
    def __default_search_provider(keyword, source, page):
        from web.backend.web_utils import WebUtils
        return [media.to_dict() for media in WebUtils.search_media_infos(
            keyword=keyword,
            source=source,
            page=page
        )]

    def get_recommend(self, data):
        data = data or {}
        recommend_type = data.get("type")
        subtype = data.get("subtype")
        page = int(data.get("page") or 1)
        items, source, more = self.__fetch_items(data, recommend_type, subtype, page)
        items = self.normalize_items(items, source=source)
        self.__append_library_state(items, fallback_type=recommend_type)
        result = {"code": 0, "Items": items}
        if more is not None:
            result["more"] = more
        return result

    def normalize_items(self, items, source=""):
        source = (source or "").lower()
        normalized = [
            self.__normalize_card(item, source=source)
            for item in (items or [])
            if isinstance(item, dict)
        ]
        self.__hydrate_posters(normalized, source=source)
        return normalized

    def __fetch_items(self, data, recommend_type, subtype, page):
        poster_source = ""
        result = []
        more = None
        media = self._media_factory()
        if recommend_type in ["MOV", "TV"]:
            result, poster_source = self.__fetch_movie_tv_items(media=media,
                                                                subtype=subtype,
                                                                page=page,
                                                                data=data)
        elif recommend_type == "SEARCH":
            result = self._search_provider(data.get("keyword"),
                                           data.get("source"),
                                           page)
        elif recommend_type == "DOWNLOADED":
            if self._downloaded_provider:
                result = self._downloaded_provider(page) or []
        elif recommend_type == "TRENDING":
            kind = {"MOV": MediaType.MOVIE, "TV": MediaType.TV}.get(subtype)
            window = "day" if data.get("window") == "day" else "week"
            if kind:
                result = media.get_tmdb_trending(kind, window, page=page)
            elif subtype == "all":
                result, more = media.get_tmdb_trending_page(window, page)
            else:
                result = media.get_tmdb_trending_all_week(page=page)
        elif recommend_type == "DISCOVER":
            mtype = MediaType.MOVIE if subtype in ["MOV", MediaType.MOVIE.value] else MediaType.TV
            result = media.get_tmdb_discover(mtype=mtype,
                                             page=page,
                                             params=data.get("params") or {})
        elif recommend_type == "DOUBANTAG":
            mtype = MediaType.MOVIE if subtype in ["MOV", MediaType.MOVIE.value] else MediaType.TV
            params = data.get("params") or {}
            result = self._douban_factory().get_douban_disover(
                mtype=mtype,
                sort=params.get("sort") or "T",
                tags=params.get("tags") or "",
                page=page
            )
            poster_source = "douban"
        elif recommend_type == "TRAKT":
            params = data.get("params") or {}
            trakt = self._trakt_factory()
            if data.get("chart"):
                result, more = trakt.get_chart(data["chart"], subtype, page)
            elif subtype == "movie":
                result = trakt.get_movie_recommendations(page=page, params=params)
            elif subtype == "show":
                result = trakt.get_show_recommendations(page=page, params=params)
            poster_source = "trakt"
        return result or [], poster_source, more

    def __fetch_movie_tv_items(self, media, subtype, page, data):
        douban = None
        source = ""
        if subtype == "hm":
            return media.get_tmdb_hot_movies(page), source
        if subtype == "ht":
            return media.get_tmdb_hot_tvs(page), source
        if subtype == "nm":
            return media.get_tmdb_new_movies(page), source
        if subtype == "nt":
            return media.get_tmdb_new_tvs(page), source
        if subtype == "upcoming":
            return media.get_tmdb_upcoming_movies(page), source
        if subtype == "top":
            kind = MediaType.TV if data.get("type") == "TV" else MediaType.MOVIE
            return media.get_tmdb_top_rated(kind, page), source
        if subtype == "sim":
            tmdbid = data.get("tmdbid")
            if not tmdbid:
                return [], source
            if data.get("type") == "MOV":
                return media.get_movie_similar(tmdbid=tmdbid, page=page), source
            return media.get_tv_similar(tmdbid=tmdbid, page=page), source
        if subtype == "more":
            tmdbid = data.get("tmdbid")
            if not tmdbid:
                return [], source
            if data.get("type") == "MOV":
                return media.get_movie_recommendations(tmdbid=tmdbid, page=page), source
            return media.get_tv_recommendations(tmdbid=tmdbid, page=page), source
        if subtype == "person":
            personid = data.get("personid")
            if not personid:
                return [], source
            mtype = MediaType.MOVIE if data.get("type") == "MOV" else MediaType.TV
            return media.get_person_medias(personid=personid, mtype=mtype, page=page), source
        if subtype == "bangumi":
            return self._bangumi_factory().get_bangumi_calendar(page=page,
                                                                week=data.get("week")), source
        douban_subtypes = {
            "dbom": "get_douban_online_movie",
            "dbhm": "get_douban_hot_movie",
            "dbht": "get_douban_hot_tv",
            "dbdh": "get_douban_hot_anime",
            "dbnm": "get_douban_new_movie",
            "dbtop": "get_douban_top250_movie",
            "dbzy": "get_douban_hot_show",
            "dbct": "get_douban_chinese_weekly_tv",
            "dbgt": "get_douban_weekly_tv_global"
        }
        method_name = douban_subtypes.get(subtype)
        if method_name:
            douban = douban or self._douban_factory()
            return getattr(douban, method_name)(page), "douban"
        return [], source

    def __normalize_card(self, item, source):
        card = dict(item)
        mtype = _card_media_type(card)
        source_id = card.get("source_id") or card.get("id") or ""
        source_image = card.get("source_image") or card.get("image") or ""
        if mtype == MediaType.MOVIE:
            card["type"] = "MOV"
            card["media_type"] = MediaType.MOVIE.value
        elif mtype == MediaType.TV:
            card["type"] = "TV"
            card["media_type"] = MediaType.TV.value
        card["source"] = source
        card["source_id"] = str(source_id)
        card["source_image"] = source_image
        if source and not card.get("site"):
            card["site"] = "Trakt" if source == "trakt" else "豆瓣" if source == "douban" else source
        if source == "trakt" and _is_numeric_id(card.get("id")) and not card.get("tmdbid"):
            card["tmdbid"] = int(card.get("id"))
        if card.get("tmdb_id") and not card.get("tmdbid"):
            card["tmdbid"] = card.get("tmdb_id")
        # Trakt's id/source_id is a TMDB ID. Only orgid from the provider identifies a Trakt title.
        if source != "trakt" and not card.get("orgid"):
            card["orgid"] = source_id
        card["year"] = str(card.get("year") or "")
        ensure_card_ratings(card=card, default_source=source)
        return card

    def __hydrate_posters(self, cards, source):
        if source not in ("trakt", "douban") or not cards:
            return
        if self._max_workers == 1 or len(cards) == 1:
            for card in cards:
                self.__hydrate_one_poster(card, source=source)
            return
        with ThreadPoolExecutor(max_workers=min(self._max_workers, len(cards))) as executor:
            hydrate = using_language(display_language())(self.__hydrate_one_poster)
            futures = {
                executor.submit(hydrate, card, source): card
                for card in cards
            }
            for future in as_completed(futures):
                try:
                    future.result()
                except Exception as err:
                    log.warn("【Recommend】补充海报失败：%s" % err)

    def __hydrate_one_poster(self, card, source):
        try:
            if source == "trakt":
                self.__hydrate_trakt_poster(card)
            elif source == "douban":
                self.__hydrate_douban_poster(card)
        except Exception as err:
            log.warn("【Recommend】补充海报失败：%s" % err)

    def __hydrate_trakt_poster(self, card):
        tmdbid = card.get("tmdbid") or card.get("id")
        if not _is_numeric_id(tmdbid):
            return
        tmdbid = int(tmdbid)
        mtype = _card_media_type(card)
        cache_key = _poster_cache_key(source="trakt", mtype=mtype, media_id=tmdbid)
        cached = self.__apply_cached_poster(card, cache_key)
        cached_image = card.get("image") if cached else ""
        if not self._hydrate_tmdb_details:
            return
        if cached and (cached.get("detail_hydrated") or card.get("backdrop")):
            if self._hydrate_external_ratings and not cached.get("external_ratings_hydrated"):
                self.__hydrate_external_ratings(card=card,
                                                mtype=mtype,
                                                cache_key=cache_key,
                                                cached=cached)
            return
        tmdbinfo = self._media_factory().get_tmdb_info(mtype=mtype, tmdbid=tmdbid)
        poster_url = _tmdb_poster_url((tmdbinfo or {}).get("poster_path"))
        backdrop_url = _tmdb_backdrop_url((tmdbinfo or {}).get("backdrop_path"))
        if not poster_url:
            poster_url = _get_tmdb_web_poster(mtype=mtype, tmdbid=tmdbid)
        if poster_url and not cached_image:
            card["image"] = poster_url
        if backdrop_url:
            card["backdrop"] = backdrop_url
        external_ids = (tmdbinfo or {}).get("external_ids") or {}
        if external_ids.get("imdb_id"):
            card["imdbid"] = external_ids.get("imdb_id")
        card["tmdbid"] = tmdbid
        tmdb_rating = build_rating("tmdb",
                                   (tmdbinfo or {}).get("vote_average"),
                                   url=_tmdb_detail_url(mtype=mtype, tmdbid=tmdbid))
        if tmdb_rating:
            card["ratings"] = merge_ratings(card.get("ratings"), [tmdb_rating])
        external_ratings_hydrated = False
        if self._hydrate_external_ratings:
            external_ratings_hydrated = self.__apply_external_ratings(card=card, mtype=mtype)
        if poster_url or backdrop_url or tmdb_rating:
            cached_value = {
                "image": card.get("image"),
                "backdrop": card.get("backdrop"),
                "tmdbid": tmdbid,
                "imdbid": card.get("imdbid"),
                "ratings": card.get("ratings"),
                "detail_hydrated": True
            }
            if self._hydrate_external_ratings:
                cached_value["external_ratings_hydrated"] = external_ratings_hydrated
            self.__set_cached_poster(cache_key, cached_value)

    def __hydrate_external_ratings(self, card, mtype, cache_key, cached):
        if not self.__apply_external_ratings(card=card, mtype=mtype):
            return
        cached_value = dict(cached or {})
        cached_value.update({
            "image": card.get("image"),
            "backdrop": card.get("backdrop"),
            "tmdbid": card.get("tmdbid"),
            "imdbid": card.get("imdbid"),
            "ratings": card.get("ratings"),
            "detail_hydrated": True,
            "external_ratings_hydrated": True
        })
        self.__set_cached_poster(cache_key, cached_value)

    def __apply_external_ratings(self, card, mtype):
        if not card.get("imdbid"):
            return False
        external_ratings = self._ratings_provider(card.get("imdbid"), mtype)
        if not external_ratings:
            return False
        card["ratings"] = merge_ratings(card.get("ratings"), external_ratings)
        return True

    def __hydrate_douban_poster(self, card):
        title = card.get("title")
        year = card.get("year")
        mtype = _card_media_type(card)
        if not title or not year or not mtype:
            _proxy_douban_image(card)
            return
        cache_key = _poster_cache_key(source="douban", mtype=mtype, media_id="%s:%s" % (title, year))
        if self.__apply_cached_poster(card, cache_key):
            return
        media_info = self._media_factory().get_media_info(title="%s %s" % (title, year),
                                                          mtype=mtype,
                                                          strict=True)
        if not media_info or not _is_numeric_id(getattr(media_info, "tmdb_id", None)):
            _proxy_douban_image(card)
            return
        poster_url = _tmdb_poster_url(getattr(media_info, "poster_path", ""))
        if not poster_url:
            _proxy_douban_image(card)
            return
        card["image"] = poster_url
        card["tmdbid"] = getattr(media_info, "tmdb_id")
        self.__set_cached_poster(cache_key, {
            "image": card["image"],
            "tmdbid": card["tmdbid"]
        })

    def __apply_cached_poster(self, card, cache_key):
        try:
            cached = self._poster_cache.get(cache_key)
        except Exception as err:
            log.warn("【Recommend】读取海报缓存失败：%s" % err)
            return False
        if not cached:
            return False
        if isinstance(cached, str):
            cached = {"image": cached}
        if cached.get("image"):
            card["image"] = cached.get("image")
        if cached.get("backdrop"):
            card["backdrop"] = cached.get("backdrop")
        if cached.get("tmdbid"):
            card["tmdbid"] = cached.get("tmdbid")
        if cached.get("imdbid"):
            card["imdbid"] = cached.get("imdbid")
        if cached.get("ratings"):
            cached_ratings = cached.get("ratings")
            if not self._hydrate_external_ratings:
                cached_ratings = [
                    rating for rating in cached_ratings
                    if isinstance(rating, dict)
                    and normalize_rating_source(rating.get("source")) in ("tmdb", "trakt", "douban", "bangumi", "vote")
                ]
            card["ratings"] = merge_ratings(card.get("ratings"), cached_ratings)
        return cached if cached.get("image") else None

    def __set_cached_poster(self, cache_key, value):
        if isinstance(value, dict):
            value = dict(value)
            value.setdefault("updated_at", int(time.time()))
        try:
            self._poster_cache.set(cache_key, value)
        except Exception as err:
            log.warn("【Recommend】写入海报缓存失败：%s" % err)

    def __append_library_state(self, cards, fallback_type):
        if not cards:
            return
        filetransfer = self._filetransfer_factory()
        for card in cards:
            media_id = card.get("tmdbid") or card.get("id")
            fav, rssid = filetransfer.get_media_exists_flag(
                mtype=card.get("type") or fallback_type,
                title=card.get("title"),
                year=card.get("year"),
                mediaid=media_id
            )
            card.update({
                "fav": fav,
                "rssid": rssid
            })
            if fallback_type == "SEARCH":
                card["in_library"] = str(fav) == "2" or (
                    str(fav) == "1" and bool(MediaServer().check_item_exists(
                        title=card.get("title"),
                        year=card.get("year"),
                        tmdbid=media_id if str(media_id).isdigit() else None
                    ))
                )


def _card_media_type(card):
    card_type = card.get("type")
    if card_type == "MOV" or card.get("media_type") == MediaType.MOVIE.value:
        return MediaType.MOVIE
    if card_type == "TV" or card.get("media_type") == MediaType.TV.value:
        return MediaType.TV
    return None


def _is_numeric_id(value):
    try:
        int(value)
        return True
    except (TypeError, ValueError):
        return False


def _poster_cache_key(source, mtype, media_id):
    return "poster:%s:%s:%s:%s" % (display_language(), source or "", getattr(mtype, "value", mtype) or "", media_id or "")


def _tmdb_poster_url(poster_path):
    if not poster_path:
        return ""
    if str(poster_path).startswith("http"):
        return poster_path
    return TMDB_IMAGE_W500_URL % poster_path


def _tmdb_backdrop_url(backdrop_path):
    if not backdrop_path:
        return ""
    if str(backdrop_path).startswith("http"):
        return backdrop_path
    return TMDB_IMAGE_ORIGINAL_URL % backdrop_path


def _tmdb_detail_url(mtype, tmdbid):
    if not tmdbid:
        return None
    media_path = "movie" if mtype == MediaType.MOVIE else "tv"
    return "https://www.themoviedb.org/%s/%s" % (media_path, tmdbid)


def _proxy_douban_image(card):
    image_url = card.get("image")
    if not _is_douban_image_url(image_url):
        return
    card["image"] = "%s?url=%s" % (__DOUBAN_IMAGE_PROXY_PATH, quote(image_url, safe=""))


def _is_douban_image_url(image_url):
    parsed = urlparse(image_url or "")
    hostname = parsed.hostname or ""
    return parsed.scheme in ("http", "https") \
        and hostname.endswith(".doubanio.com") \
        and parsed.path.startswith("/view/photo/")


@lru_cache(maxsize=512)
def _get_tmdb_web_poster(mtype, tmdbid):
    if mtype == MediaType.MOVIE:
        media_path = "movie"
    elif mtype == MediaType.TV:
        media_path = "tv"
    else:
        return ""

    res = RequestUtils(timeout=5).get_res(
        url="https://www.themoviedb.org/%s/%s" % (media_path, int(tmdbid))
    )
    if not res or res.status_code != 200 or not res.text:
        return ""
    return _extract_tmdb_og_image(res.text)


def _extract_tmdb_og_image(html_text):
    if not html_text:
        return ""
    html = etree.HTML(html_text)
    if html is None:
        return ""
    images = html.xpath(__OG_IMAGE_XPATH)
    if not images:
        return ""
    return images[0].replace("https://media.themoviedb.org/t/p/",
                             "https://image.tmdb.org/t/p/")
