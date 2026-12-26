# -*- coding: utf-8 -*-

import copy
import json
import time
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, datetime, timedelta, timezone

import log
from app.media.media import Media
from app.media.tmdb_locale import display_language, using_language
from app.utils.types import MediaType
from config import TMDB_IMAGE_ORIGINAL_URL


UP_NEXT_CACHE_TYPE = "UpNextCache"
UP_NEXT_CACHE_TTL = 6 * 60 * 60
UP_NEXT_REGIONS = ("US", "CN", "HK", "TW", "JP", "GB")
UP_NEXT_DAY_OPTIONS = (7, 14, 30, 45, 60, 90)
UP_NEXT_DEFAULT_REGION = "US"
UP_NEXT_DEFAULT_DAYS = 45
UP_NEXT_DEFAULT_LIMIT = 30
UP_NEXT_MAX_PER_DAY = 5
UP_NEXT_RELEASE_LOOKUP_WORKERS = 6


class UpNextCache:
    def __init__(self, dict_helper=None, ttl_seconds=UP_NEXT_CACHE_TTL, now=None):
        if dict_helper:
            self._dict_helper = dict_helper
        else:
            from app.helper import DictHelper
            self._dict_helper = DictHelper()
        self._ttl_seconds = int(ttl_seconds or 0)
        self._now = now or time.time

    def get(self, key, start_date, end_date):
        value = self._dict_helper.get(UP_NEXT_CACHE_TYPE, key)
        if not value:
            return None
        try:
            payload = json.loads(value)
        except (TypeError, ValueError):
            return None
        if payload.get("start_date") != start_date or payload.get("end_date") != end_date:
            return None
        expires_at = payload.get("expires_at")
        if expires_at and float(expires_at) <= self._now():
            try:
                self._dict_helper.delete(UP_NEXT_CACHE_TYPE, key)
            except Exception:
                pass
            return None
        return payload.get("events") or []

    def set(self, key, start_date, end_date, events):
        payload = {
            "start_date": start_date,
            "end_date": end_date,
            "expires_at": int(self._now()) + self._ttl_seconds,
            "events": events or []
        }
        self._dict_helper.set(UP_NEXT_CACHE_TYPE,
                              key,
                              json.dumps(payload, ensure_ascii=False))


class UpNextService:
    _release_types = {
        3: {
            "key": "theatrical",
            "name": "影院上映",
            "class": "up-next-event-theatrical",
            "weight": 16
        },
        4: {
            "key": "digital",
            "name": "数字发行",
            "class": "up-next-event-digital",
            "weight": 30
        },
        5: {
            "key": "physical",
            "name": "实体发行",
            "class": "up-next-event-physical",
            "weight": 26
        }
    }

    _source_specs = (
        {
            "key": "upcoming",
            "label": "即将上映",
            "weight": 36,
            "method": "get_tmdb_upcoming_movies",
            "args": ()
        },
        {
            "key": "trending",
            "label": "热度趋势",
            "weight": 44,
            "method": "get_tmdb_trending",
            "args": (MediaType.MOVIE, "week")
        },
        {
            "key": "popular",
            "label": "热门电影",
            "weight": 26,
            "method": "get_tmdb_hot_movies",
            "args": ()
        }
    )

    def __init__(self,
                 media_factory=None,
                 filetransfer_factory=None,
                 cache=None,
                 now=None):
        self._media_factory = media_factory or Media
        self._filetransfer_factory = filetransfer_factory or self.__default_filetransfer
        self._cache = UpNextCache(now=lambda: self.__timestamp()) if cache is None else cache
        self._now = now or datetime.now

    @staticmethod
    def __default_filetransfer():
        from app.filetransfer import FileTransfer
        return FileTransfer()

    def get_up_next(self, data=None):
        data = data or {}
        region = self.normalize_region(data.get("region"))
        if region is None:
            return {"code": 1, "msg": "地区代码无效"}
        days = self.normalize_days(data.get("days"))
        if days is None:
            return {"code": 1, "msg": "时间窗口无效"}
        limit = self.__normalize_limit(data.get("limit"))
        today = self.__today()
        end_date = today + timedelta(days=days)
        cache_key = self.__cache_key(region, days, limit)
        start_text = today.isoformat()
        end_text = end_date.isoformat()

        events = self.__read_cache(cache_key, start_text, end_text)
        cached = events is not None
        if events is None:
            events = self.__build_movie_events(region=region,
                                               start_date=today,
                                               end_date=end_date,
                                               limit=limit)
            self.__write_cache(cache_key, start_text, end_text, events)
        events = copy.deepcopy(events)
        self.__append_library_state(events)
        return {
            "code": 0,
            "region": region,
            "regions": list(UP_NEXT_REGIONS),
            "days": days,
            "day_options": list(UP_NEXT_DAY_OPTIONS),
            "start_date": start_text,
            "end_date": end_text,
            "limit": limit,
            "cached": cached,
            "Items": events,
            "events": events
        }

    @staticmethod
    def normalize_region(region):
        region = (region or UP_NEXT_DEFAULT_REGION).strip().upper()
        if region not in UP_NEXT_REGIONS:
            return None
        return region

    @staticmethod
    def normalize_days(days):
        try:
            days = int(days or UP_NEXT_DEFAULT_DAYS)
        except (TypeError, ValueError):
            return None
        return days if days in UP_NEXT_DAY_OPTIONS else None

    @staticmethod
    def __normalize_limit(limit):
        try:
            limit = int(limit or UP_NEXT_DEFAULT_LIMIT)
        except (TypeError, ValueError):
            return UP_NEXT_DEFAULT_LIMIT
        return max(1, min(60, limit))

    def __build_movie_events(self, region, start_date, end_date, limit):
        media = self._media_factory()
        candidates = self.__fetch_movie_candidates(media)
        events = []
        if not candidates:
            return events
        max_workers = min(UP_NEXT_RELEASE_LOOKUP_WORKERS, len(candidates))
        with ThreadPoolExecutor(max_workers=max_workers) as executor:
            futures = []
            candidate_events = using_language(display_language())(self.__candidate_events)
            for candidate in candidates:
                release_media = self._media_factory()
                futures.append(executor.submit(candidate_events,
                                               media=release_media,
                                               candidate=candidate,
                                               region=region,
                                               start_date=start_date,
                                               end_date=end_date))
            for future in as_completed(futures):
                try:
                    events.extend(future.result())
                except Exception as err:
                    log.warn("【UpNext】处理电影发行事件失败：%s" % err)
        return self.__select_events(events, limit=limit)

    def __fetch_movie_candidates(self, media):
        candidates = {}
        for spec in self._source_specs:
            fetcher = getattr(media, spec["method"], None)
            if not fetcher:
                continue
            try:
                items = fetcher(*spec["args"], page=1) if spec["args"] else fetcher(page=1)
            except Exception as err:
                log.warn("【UpNext】获取%s失败：%s" % (spec["label"], err))
                continue
            for index, item in enumerate(items or []):
                if not isinstance(item, dict):
                    continue
                tmdbid = self.__movie_id(item)
                if not tmdbid or not item.get("image"):
                    continue
                candidate = candidates.setdefault(tmdbid, self.__base_candidate(item, tmdbid))
                candidate["source_keys"].add(spec["key"])
                candidate["source_labels"].add(spec["label"])
                candidate["source_weight"] = max(candidate["source_weight"], spec["weight"])
                candidate["source_rank"] = min(candidate["source_rank"], index)
        result = list(candidates.values())
        for item in result:
            item["source_keys"] = sorted(item["source_keys"])
            item["source_labels"] = sorted(item["source_labels"], key=self.__source_label_sort)
        return result

    @staticmethod
    def __base_candidate(item, tmdbid):
        candidate = dict(item)
        candidate.update({
            "id": tmdbid,
            "tmdbid": tmdbid,
            "type": "MOV",
            "media_type": MediaType.MOVIE.value,
            "source_keys": set(),
            "source_labels": set(),
            "source_weight": 0,
            "source_rank": 999
        })
        return candidate

    def __candidate_events(self, media, candidate, region, start_date, end_date):
        release_info = self.__plain(media.get_tmdb_movie_release_dates(candidate["tmdbid"]))
        releases = self.__region_releases(release_info, region)
        if not releases:
            return []
        selected = {}
        for release in releases:
            release_type = self.__int_value(release.get("type"))
            spec = self._release_types.get(release_type)
            if not spec:
                continue
            release_date = self.__parse_release_date(release.get("release_date"))
            if not release_date or release_date < start_date or release_date > end_date:
                continue
            previous = selected.get(spec["key"])
            if previous is None or release_date < previous:
                selected[spec["key"]] = release_date
        events = []
        for event_type, release_date in selected.items():
            spec = self.__release_spec(event_type)
            event = self.__event(candidate=candidate,
                                 event_type=event_type,
                                 release_date=release_date,
                                 release_spec=spec,
                                 start_date=start_date)
            events.append(event)
        return events

    @staticmethod
    def __release_spec(event_type):
        for spec in UpNextService._release_types.values():
            if spec["key"] == event_type:
                return spec
        return {}

    @staticmethod
    def __region_releases(release_info, region):
        for region_info in (release_info or {}).get("results") or []:
            if (region_info.get("iso_3166_1") or "").upper() == region:
                return region_info.get("release_dates") or []
        return []

    def __event(self, candidate, event_type, release_date, release_spec, start_date):
        vote = self.__float_value(candidate.get("vote"))
        days_until = (release_date - start_date).days
        score = candidate.get("source_weight", 0) \
            + release_spec.get("weight", 0) \
            + max(0, UP_NEXT_DEFAULT_DAYS - days_until) * 0.55 \
            + vote * 1.4 \
            - candidate.get("source_rank", 0) * 0.25
        event_date = release_date.isoformat()
        return {
            "event_id": "movie:%s:%s:%s" % (candidate.get("tmdbid"), event_type, event_date),
            "event_type": event_type,
            "event_type_name": release_spec.get("name") or event_type,
            "event_class": release_spec.get("class") or "",
            "event_date": event_date,
            "days_until": days_until,
            "score": round(score, 3),
            "id": candidate.get("tmdbid"),
            "tmdbid": candidate.get("tmdbid"),
            "title": candidate.get("title") or "",
            "year": candidate.get("year") or "",
            "type": "MOV",
            "media_type": MediaType.MOVIE.value,
            "image": candidate.get("image") or "",
            "backdrop": candidate.get("backdrop") or self.__backdrop_url(candidate.get("backdrop_path")),
            "overview": candidate.get("overview") or "",
            "vote": candidate.get("vote") or 0,
            "ratings": candidate.get("ratings") or [],
            "source": "tmdb",
            "source_keys": candidate.get("source_keys") or [],
            "source_labels": candidate.get("source_labels") or [],
            "reason": self.__reason(candidate, release_spec)
        }

    @staticmethod
    def __reason(candidate, release_spec):
        source_labels = candidate.get("source_labels") or []
        if source_labels:
            return "%s · %s" % (source_labels[0], release_spec.get("name"))
        return "TMDB · %s" % release_spec.get("name")

    @staticmethod
    def __select_events(events, limit):
        unique = {}
        for event in events:
            key = (event.get("tmdbid"), event.get("event_type"), event.get("event_date"))
            previous = unique.get(key)
            if previous is None or event.get("score", 0) > previous.get("score", 0):
                unique[key] = event
        ordered = sorted(unique.values(),
                         key=lambda item: (item.get("event_date") or "",
                                           -float(item.get("score") or 0),
                                           item.get("title") or ""))
        per_day = defaultdict(int)
        selected = []
        for event in ordered:
            event_date = event.get("event_date") or ""
            if per_day[event_date] >= UP_NEXT_MAX_PER_DAY:
                continue
            selected.append(event)
            per_day[event_date] += 1
            if len(selected) >= limit:
                break
        return selected

    def __append_library_state(self, events):
        if not events:
            return
        try:
            filetransfer = self._filetransfer_factory()
        except Exception as err:
            log.warn("【UpNext】读取订阅状态失败：%s" % err)
            return
        for event in events:
            try:
                fav, rssid = filetransfer.get_media_exists_flag(mtype="MOV",
                                                                 title=event.get("title"),
                                                                 year=event.get("year"),
                                                                 mediaid=event.get("tmdbid"))
            except Exception:
                fav, rssid = "0", ""
            event["fav"] = fav
            event["rssid"] = rssid

    def __read_cache(self, cache_key, start_date, end_date):
        if not self._cache:
            return None
        try:
            cached = self._cache.get(cache_key, start_date, end_date)
        except Exception as err:
            log.warn("【UpNext】读取缓存失败：%s" % err)
            return None
        return copy.deepcopy(cached) if cached is not None else None

    def __write_cache(self, cache_key, start_date, end_date, events):
        if not self._cache:
            return
        cache_events = copy.deepcopy(events or [])
        for event in cache_events:
            event.pop("fav", None)
            event.pop("rssid", None)
        try:
            self._cache.set(cache_key, start_date, end_date, cache_events)
        except Exception as err:
            log.warn("【UpNext】写入缓存失败：%s" % err)

    @staticmethod
    def __cache_key(region, days, limit):
        return "movie:%s:%s:%s:%s:v1" % (display_language(), region, days, limit)

    def __today(self):
        now = self._now()
        if isinstance(now, datetime):
            return now.date()
        if isinstance(now, date):
            return now
        return datetime.now().date()

    def __timestamp(self):
        now = self._now()
        if isinstance(now, datetime):
            return now.timestamp()
        return time.time()

    @staticmethod
    def __movie_id(item):
        tmdbid = item.get("tmdbid") or item.get("tmdb_id") or item.get("id")
        try:
            return int(tmdbid)
        except (TypeError, ValueError):
            return None

    @staticmethod
    def __source_label_sort(label):
        order = {
            "热度趋势": 0,
            "即将上映": 1,
            "热门电影": 2
        }
        return order.get(label, 99)

    @staticmethod
    def __parse_release_date(value):
        if not value:
            return None
        text = str(value).strip()
        try:
            return datetime.strptime(text[:10], "%Y-%m-%d").date()
        except ValueError:
            pass
        try:
            if text.endswith("Z"):
                text = text[:-1] + "+00:00"
            return datetime.fromisoformat(text).astimezone(timezone.utc).date()
        except ValueError:
            return None

    @staticmethod
    def __int_value(value):
        try:
            return int(value)
        except (TypeError, ValueError):
            return None

    @staticmethod
    def __float_value(value):
        try:
            return float(value)
        except (TypeError, ValueError):
            return 0

    @staticmethod
    def __backdrop_url(backdrop_path):
        if not backdrop_path:
            return ""
        if str(backdrop_path).startswith("http"):
            return backdrop_path
        return TMDB_IMAGE_ORIGINAL_URL % backdrop_path

    @staticmethod
    def __plain(value):
        if value is None:
            return {}
        if isinstance(value, list):
            return [UpNextService.__plain(item) for item in value]
        if isinstance(value, tuple):
            return [UpNextService.__plain(item) for item in value]
        if isinstance(value, dict):
            return {key: UpNextService.__plain(item) for key, item in value.items()}
        if hasattr(value, "items"):
            return {key: UpNextService.__plain(item) for key, item in value.items()}
        return value
