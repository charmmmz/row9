# -*- coding: utf-8 -*-

import datetime
import hashlib
import json
import math
import re
import threading
import time
from collections import OrderedDict
from urllib.parse import quote

import log
from app.helper import DictHelper
from app.media.media import Media
from app.media.ratings import build_rating, fetch_external_ratings, merge_ratings
from app.utils.types import MediaType
from config import TMDB_IMAGE_ORIGINAL_URL, TMDB_IMAGE_W500_URL


LIBRARY_RECOMMENDATION_CACHE_TYPE = "LibraryRecommendationCache"
LIBRARY_RECOMMENDATION_POOL_SIZE = 20
LIBRARY_RECOMMENDATION_HISTORY_DAYS = 14
LIBRARY_RECOMMENDATION_DETAIL_TTL = 7 * 24 * 60 * 60
LIBRARY_RECOMMENDATION_DETAIL_CACHE_SIZE = 256
LIBRARY_RECOMMENDATION_DETAIL_VERSION = 3
LIBRARY_RECOMMENDATION_ALGORITHM_VERSION = 4

GENERIC_TASTE_GENRES = {
    "drama",
    "剧情",
    "剧情片"
}

GENRE_REASON_LABELS = {
    "action": "动作片",
    "adventure": "冒险片",
    "animation": "动画片",
    "comedy": "喜剧片",
    "crime": "犯罪片",
    "documentary": "纪录片",
    "family": "家庭片",
    "fantasy": "奇幻片",
    "history": "历史片",
    "horror": "恐怖片",
    "music": "音乐片",
    "mystery": "悬疑片",
    "romance": "爱情片",
    "science fiction": "科幻片",
    "sci-fi": "科幻片",
    "thriller": "惊悚片",
    "war": "战争片",
    "western": "西部片",
    "动作": "动作片",
    "冒险": "冒险片",
    "动画": "动画片",
    "喜剧": "喜剧片",
    "犯罪": "犯罪片",
    "纪录": "纪录片",
    "纪录片": "纪录片",
    "家庭": "家庭片",
    "奇幻": "奇幻片",
    "历史": "历史片",
    "恐怖": "恐怖片",
    "音乐": "音乐片",
    "悬疑": "悬疑片",
    "爱情": "爱情片",
    "科幻": "科幻片",
    "惊悚": "惊悚片",
    "战争": "战争片",
    "西部": "西部片"
}


def media_timestamp(value):
    """Jellyfin and Emby can send seven fractional digits. Python 3.10 accepts six."""
    if not value:
        return None
    try:
        stamp = re.sub(r"(\.\d{6})\d+", r"\1", str(value).strip())
        return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except (TypeError, ValueError, OverflowError, OSError):
        return None


class LibraryRecommendationCache:
    _detail_memory = OrderedDict()
    _detail_lock = threading.RLock()

    def __init__(self, dict_helper=None, now=None):
        self._dict_helper = dict_helper or DictHelper()
        self._now = now or time.time

    def get_daily(self, scope, day):
        payload = self.__get("daily:%s" % scope)
        if not isinstance(payload, dict) or payload.get("day") != day:
            return None
        return payload.get("payload")

    def set_daily(self, scope, day, payload):
        return self.__set("daily:%s" % scope, {
            "day": day,
            "payload": payload
        })

    def get_recent(self, scope):
        payload = self.__get("recent:%s" % scope)
        return payload if isinstance(payload, list) else []

    def remember(self, scope, day, item_id):
        if not item_id:
            return False
        recent = [
            item for item in self.get_recent(scope)
            if isinstance(item, dict) and item.get("day") != day
        ]
        recent.insert(0, {"day": day, "item_id": str(item_id)})
        return self.__set(
            "recent:%s" % scope,
            recent[:LIBRARY_RECOMMENDATION_HISTORY_DAYS]
        )

    def get_detail(self, server_type, item_id):
        cache_key = (
            LIBRARY_RECOMMENDATION_DETAIL_VERSION,
            str(server_type or ""),
            str(item_id or "")
        )
        with self._detail_lock:
            payload = self._detail_memory.get(cache_key)
            if not isinstance(payload, dict):
                return None
            expires_at = payload.get("expires_at")
            if expires_at and float(expires_at) <= self._now():
                self._detail_memory.pop(cache_key, None)
                return None
            detail = payload.get("detail")
            if not isinstance(detail, dict):
                self._detail_memory.pop(cache_key, None)
                return None
            self._detail_memory.move_to_end(cache_key)
            return detail

    def set_detail(self, server_type, item_id, detail):
        if not isinstance(detail, dict) or not detail:
            return False
        cache_key = (
            LIBRARY_RECOMMENDATION_DETAIL_VERSION,
            str(server_type or ""),
            str(item_id or "")
        )
        with self._detail_lock:
            self._detail_memory[cache_key] = {
                "expires_at": None if detail.get("etag") else int(self._now()) + LIBRARY_RECOMMENDATION_DETAIL_TTL,
                "detail": detail
            }
            self._detail_memory.move_to_end(cache_key)
            while len(self._detail_memory) \
                    > LIBRARY_RECOMMENDATION_DETAIL_CACHE_SIZE:
                self._detail_memory.popitem(last=False)
        return True

    @classmethod
    def clear_detail_memory(cls):
        with cls._detail_lock:
            cls._detail_memory.clear()

    def __get(self, key):
        value = self._dict_helper.get(LIBRARY_RECOMMENDATION_CACHE_TYPE, key)
        if not value:
            return None
        try:
            return json.loads(value)
        except (TypeError, ValueError):
            return None

    def __set(self, key, value):
        return self._dict_helper.set(
            LIBRARY_RECOMMENDATION_CACHE_TYPE,
            key,
            json.dumps(value, ensure_ascii=False)
        )


class LibraryRecommendationService:
    def __init__(self,
                 media_server=None,
                 media=None,
                 ratings_provider=None,
                 cache=None,
                 now=None,
                 pool_size=LIBRARY_RECOMMENDATION_POOL_SIZE):
        if media_server is None:
            from app.mediaserver import MediaServer
            media_server = MediaServer()
        self._media_server = media_server
        self._media = media or Media()
        self._ratings_provider = ratings_provider or fetch_external_ratings
        self._now = now or time.time
        self._cache = cache or LibraryRecommendationCache(now=self._now)
        self._pool_size = max(1, int(pool_size or LIBRARY_RECOMMENDATION_POOL_SIZE))

    def get_featured_movie(self, user_id=None, offset=0, direction=1, *, scope=None):
        server_type = self.__server_type()
        if server_type not in ("Emby", "Jellyfin"):
            return {"code": 1, "msg": "当前媒体服务器暂不支持馆内电影推荐"}

        user_id = str(user_id or "").strip()
        personalized = bool(user_id)
        cache_namespace = scope or server_type
        language = getattr(getattr(self._media, "tmdb", None), "language", None)
        if language:
            cache_namespace = f"{cache_namespace}:{language}"
        scope = scope or "%s:%s" % (server_type.lower(), user_id or "global")
        day = datetime.datetime.fromtimestamp(self._now()).strftime("%Y-%m-%d")
        daily = self._cache.get_daily(scope, day)
        library_version = self.__library_version()

        if not isinstance(daily, dict) \
                or not daily.get("items") \
                or daily.get("algorithm_version") \
                != LIBRARY_RECOMMENDATION_ALGORITHM_VERSION \
                or daily.get("library_version") != library_version:
            try:
                source = self._media_server.get_library_recommendation_data(
                    user_id=user_id or None
                )
                ranked = self.rank_candidates(
                    candidates=(source or {}).get("candidates") or [],
                    history=(source or {}).get("history") or [],
                    seed="%s:%s" % (scope, day)
                )
            except Exception as err:
                log.error("【LibraryRecommend】查询馆内电影失败：%s" % err)
                return {"code": 1, "msg": "暂时无法读取媒体库推荐数据"}

            recent_ids = {
                str(item.get("item_id"))
                for item in self._cache.get_recent(scope)
                if isinstance(item, dict) and item.get("item_id")
            }
            unseen = [
                item for item in ranked
                if str(item.get("id")) not in recent_ids
            ]
            pool = self.__balanced_pool(
                unseen or ranked,
                self._pool_size
            )
            if not pool:
                return {"code": 1, "msg": "片库暂无符合条件的电影"}
            daily = {
                "personalized": personalized,
                "algorithm_version": LIBRARY_RECOMMENDATION_ALGORITHM_VERSION,
                "library_version": library_version,
                "items": pool
            }
            self._cache.set_daily(scope, day, daily)
            self._cache.remember(scope, day, pool[0].get("id"))

        items = daily.get("items") or []
        if not items:
            return {"code": 1, "msg": "媒体库中暂时没有符合条件的未看电影"}
        try:
            offset = max(0, int(offset or 0))
        except (TypeError, ValueError):
            offset = 0

        step_direction = -1 if direction == -1 else 1
        for step in range(len(items)):
            index = (offset + step * step_direction) % len(items)
            item = items[index]
            detail = self.__enrich_item(server_type=server_type, item=item, cache_namespace=cache_namespace)
            if detail and detail.get("backdrop"):
                detail = dict(detail)
                detail["media_server"] = server_type.lower()
                detail["media_server_url"] = self.__media_server_item_url(
                    item.get("id")
                )
                return {
                    "code": 0,
                    "personalized": bool(daily.get("personalized")),
                    "index": index,
                    "total": len(items),
                    "data": detail
                }

        return {"code": 1, "msg": "推荐候选暂时缺少可用的电影图片"}

    def rank_candidates(self, candidates, history, seed):
        taste = self.taste_profile(history)
        now = self._now()
        ranked = []
        for item in candidates or []:
            if not self.__is_candidate(item):
                continue
            genres = [
                str(genre).strip()
                for genre in item.get("genres") or []
                if str(genre).strip()
            ]
            quality = self.quality_score(item)
            taste_score, taste_genre = self.taste_score(genres, taste)
            recent = self.__recent_score(item.get("date_created"), now)
            favorite = 1.0 if item.get("is_favorite") else 0.0
            in_progress = self.__is_in_progress(item)
            exploration = self.__stable_random(seed, item.get("id"))
            score = (
                quality * 0.33
                + taste_score * 0.24
                + recent * 0.19
                + favorite * 0.10
                + in_progress * 0.06
                + exploration * 0.08
            )
            result = dict(item)
            result.update({
                "score": round(score, 6),
                "reason": self.__reason(
                    quality=quality,
                    taste_score=taste_score,
                    taste_genre=taste_genre,
                    recent=recent,
                    favorite=bool(favorite),
                    in_progress=bool(in_progress)
                )
            })
            ranked.append(result)
        return sorted(
            ranked,
            key=lambda item: (-item.get("score", 0), str(item.get("id") or ""))
        )

    @classmethod
    def __balanced_pool(cls, items, limit):
        """
        每四个推荐最多安排一个未完成影片，避免续播条目淹没正常未看推荐。
        """
        limit = max(1, int(limit or 1))
        fresh = [
            item for item in items or []
            if not cls.__is_in_progress(item)
        ]
        in_progress = [
            item for item in items or []
            if cls.__is_in_progress(item)
        ]
        if not fresh or not in_progress:
            return (fresh or in_progress)[:limit]

        pool = []
        fresh_index = 0
        progress_index = 0
        while len(pool) < limit \
                and (fresh_index < len(fresh)
                     or progress_index < len(in_progress)):
            for _ in range(3):
                if fresh_index >= len(fresh) or len(pool) >= limit:
                    break
                pool.append(fresh[fresh_index])
                fresh_index += 1
            if progress_index < len(in_progress) and len(pool) < limit:
                pool.append(in_progress[progress_index])
                progress_index += 1
            if fresh_index >= len(fresh):
                while progress_index < len(in_progress) \
                        and len(pool) < limit:
                    pool.append(in_progress[progress_index])
                    progress_index += 1
            if progress_index >= len(in_progress):
                while fresh_index < len(fresh) and len(pool) < limit:
                    pool.append(fresh[fresh_index])
                    fresh_index += 1
        return pool

    @staticmethod
    def __is_candidate(item):
        if not isinstance(item, dict):
            return False
        if item.get("played"):
            return False
        return bool(
            item.get("id")
            and item.get("title")
            and item.get("overview")
            and item.get("tmdbid")
        )

    @staticmethod
    def __is_in_progress(item):
        try:
            return 1.0 if int(
                item.get("playback_position_ticks") or 0
            ) > 0 else 0.0
        except (AttributeError, TypeError, ValueError):
            return 0.0

    @staticmethod
    def quality_score(item):
        scores = []
        try:
            community = float(item.get("community_rating"))
            if community > 0:
                scores.append((min(community / 10.0, 1.0), 0.7))
        except (TypeError, ValueError):
            pass
        try:
            critic = float(item.get("critic_rating"))
            if critic > 0:
                scores.append((min(critic / 100.0, 1.0), 0.3))
        except (TypeError, ValueError):
            pass
        if not scores:
            return 0.5
        total_weight = sum(weight for _, weight in scores)
        return sum(value * weight for value, weight in scores) / total_weight

    @staticmethod
    def taste_profile(history):
        genre_weights = {}
        for index, item in enumerate((history or [])[:50]):
            weight = max(0.2, 1.0 - index / 60.0)
            for genre in item.get("genres") or []:
                genre = str(genre).strip()
                if genre:
                    genre_weights[genre] = genre_weights.get(genre, 0.0) + weight
        maximum = max(genre_weights.values()) if genre_weights else 0
        if not maximum:
            return {}
        return {
            genre: value / maximum
            for genre, value in genre_weights.items()
        }

    @staticmethod
    def taste_score(genres, taste):
        matches = []
        for genre in genres or []:
            value = taste.get(genre, 0.0)
            if value <= 0:
                continue
            normalized = str(genre).strip().lower()
            if normalized in GENERIC_TASTE_GENRES:
                value *= 0.35
            matches.append((value, genre))
        if not matches:
            return 0.0, ""
        matches.sort(reverse=True)
        return (
            sum(value for value, _ in matches) / len(matches),
            matches[0][1]
        )

    @staticmethod
    def __recent_score(date_created, now):
        created_at = media_timestamp(date_created)
        if created_at is None:
            return 0.0
        age_days = max(0.0, (now - created_at) / 86400.0)
        return math.exp(-age_days / 365.0)

    @staticmethod
    def __stable_random(seed, item_id):
        digest = hashlib.sha256(
            ("%s:%s" % (seed, item_id)).encode("utf-8")
        ).digest()
        return int.from_bytes(digest[:8], "big") / float(2 ** 64 - 1)

    @staticmethod
    def __reason(quality, taste_score, taste_genre, recent, favorite,
                 in_progress):
        if in_progress:
            return "继续观看"
        if favorite:
            return "已收藏"
        if taste_score >= 0.55 and taste_genre:
            label = GENRE_REASON_LABELS.get(
                str(taste_genre).strip().lower(),
                str(taste_genre).strip()
            )
            return label
        if recent >= 0.75:
            return "最近入库"
        if quality >= 0.72:
            return "高分电影"
        return "片库精选"

    def __enrich_item(self, server_type, item, cache_namespace):
        jellyfin = server_type == "Jellyfin"
        etag = item.get("etag") if jellyfin else None
        cacheable = not jellyfin or bool(etag)
        cached = self._cache.get_detail(cache_namespace, item.get("id")) if cacheable else None
        if cached and (not jellyfin or cached.get("etag") == etag):
            detail = dict(cached)
            detail["reason"] = item.get("reason") or detail.get("reason")
            detail["score"] = item.get("score")
            detail["played"] = bool(item.get("played"))
            detail["playback_position_ticks"] = self.__position_ticks(item)
            return detail

        tmdbid = item.get("tmdbid")
        try:
            tmdb_info = self._media.get_tmdb_info(
                mtype=MediaType.MOVIE,
                tmdbid=tmdbid
            ) or {}
        except Exception as err:
            log.warn("【LibraryRecommend】补充TMDB详情失败，ID=%s：%s" % (tmdbid, err))
            tmdb_info = {}

        poster = self.__tmdb_image(tmdb_info.get("poster_path"), TMDB_IMAGE_W500_URL)
        backdrop = self.__tmdb_image(tmdb_info.get("backdrop_path"), TMDB_IMAGE_ORIGINAL_URL)
        imdbid = item.get("imdbid") \
                 or (tmdb_info.get("external_ids") or {}).get("imdb_id") \
                 or tmdb_info.get("imdb_id") \
                 or ""
        tmdb_url = "https://www.themoviedb.org/movie/%s" % tmdbid
        tmdb_rating = build_rating(
            "tmdb",
            tmdb_info.get("vote_average"),
            url=tmdb_url
        )
        try:
            external_ratings = self._ratings_provider(
                imdbid,
                MediaType.MOVIE
            ) if imdbid else []
        except Exception as err:
            log.warn("【LibraryRecommend】补充外部评分失败，IMDb=%s：%s" % (imdbid, err))
            external_ratings = []
        ratings = merge_ratings([tmdb_rating], external_ratings)
        if not ratings:
            library_rating = build_rating(
                "vote",
                item.get("community_rating"),
                label="媒体库"
            )
            ratings = [library_rating] if library_rating else []

        runtime_ticks = item.get("runtime_ticks")
        try:
            runtime_minutes = int(round(int(runtime_ticks or 0) / 600000000))
        except (TypeError, ValueError):
            runtime_minutes = 0

        detail = {
            "id": str(item.get("id")),
            "tmdbid": tmdbid,
            "imdbid": imdbid,
            "title": tmdb_info.get("title")
                     or tmdb_info.get("original_title")
                     or item.get("title")
                     or item.get("original_title"),
            "original_title": tmdb_info.get("original_title")
                              or item.get("original_title")
                              or "",
            "year": item.get("year") or "",
            "overview": tmdb_info.get("overview")
                        or item.get("overview")
                        or "",
            "genres": self.__genre_names(tmdb_info.get("genres"))
                      or self.__genre_names(item.get("genres")),
            "runtime_minutes": runtime_minutes,
            "poster": poster,
            "backdrop": backdrop,
            "poster_proxy": self.__image_proxy(poster),
            "backdrop_proxy": self.__image_proxy(backdrop),
            "ratings": ratings,
            "reason": item.get("reason"),
            "score": item.get("score"),
            "played": bool(item.get("played")),
            "playback_position_ticks": self.__position_ticks(item),
            "detail_route": "/discover?kind=MOV&film=%s" % tmdbid,
            "tmdb_url": tmdb_url
        }
        if jellyfin:
            if etag:
                detail["etag"] = etag
            for field in ("title", "original_title", "overview", "genres"):
                if item.get(field):
                    detail[field] = item[field]
            if not runtime_minutes:
                detail["runtime_minutes"] = tmdb_info.get("runtime") or 0
        if cacheable:
            self._cache.set_detail(cache_namespace, item.get("id"), detail)
        return detail

    def __server_type(self):
        server_type = self._media_server.get_type()
        return getattr(server_type, "value", server_type) or ""

    def __library_version(self):
        if not hasattr(self._media_server, "get_mediasync_status"):
            return ""
        try:
            status = self._media_server.get_mediasync_status() or {}
            return str(status.get("time") or "")
        except Exception:
            return ""

    def __media_server_item_url(self, item_id):
        if not hasattr(self._media_server, "get_web_item_url"):
            return ""
        try:
            return self._media_server.get_web_item_url(item_id) or ""
        except Exception as err:
            log.warn("【LibraryRecommend】生成媒体服务器详情地址失败：%s" % err)
            return ""

    @staticmethod
    def __position_ticks(item):
        try:
            return max(0, int(item.get("playback_position_ticks") or 0))
        except (AttributeError, TypeError, ValueError):
            return 0

    @staticmethod
    def __tmdb_image(path, template):
        if not path:
            return ""
        if str(path).startswith("http"):
            return str(path)
        return template % path

    @staticmethod
    def __image_proxy(url):
        if not url:
            return ""
        return "/tmdb/image?url=%s" % quote(url, safe="")

    @staticmethod
    def __genre_names(genres):
        names = []
        for genre in genres or []:
            if isinstance(genre, dict) or hasattr(genre, "get"):
                genre = genre.get("name")
            name = str(genre or "").strip()
            if name:
                names.append(name)
        return names
