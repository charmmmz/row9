# -*- coding: utf-8 -*-

import json
import time

from app.helper import DictHelper
from app.media.tmdb_locale import display_language

MOBILE_MEDIA_DETAIL_CACHE_TYPE = "MobileMediaDetailCache"
MOBILE_MEDIA_DETAIL_CACHE_TTL = 7 * 24 * 60 * 60


class MobileMediaDetailCache:
    def __init__(self, dict_helper=None, ttl_seconds=MOBILE_MEDIA_DETAIL_CACHE_TTL, now=None):
        self._dict_helper = dict_helper or DictHelper()
        self._ttl_seconds = int(ttl_seconds or 0)
        self._now = now or time.time

    def get(self, media_type, tmdbid):
        key = self.key(media_type, tmdbid)
        if not key:
            return None

        value = self._dict_helper.get(MOBILE_MEDIA_DETAIL_CACHE_TYPE, key)
        if not value:
            return None

        try:
            payload = json.loads(value)
        except (TypeError, ValueError):
            return None

        expires_at = payload.get("expires_at")
        if expires_at and float(expires_at) <= self._now():
            try:
                self._dict_helper.delete(MOBILE_MEDIA_DETAIL_CACHE_TYPE, key)
            except Exception:
                pass
            return None

        detail = payload.get("detail")
        if not isinstance(detail, dict):
            return None
        return detail

    def set(self, media_type, tmdbid, detail):
        key = self.key(media_type, tmdbid)
        if not key or not isinstance(detail, dict) or not detail:
            return False

        payload = {
            "expires_at": int(self._now()) + self._ttl_seconds,
            "detail": detail
        }
        return self._dict_helper.set(
            MOBILE_MEDIA_DETAIL_CACHE_TYPE,
            key,
            json.dumps(payload, ensure_ascii=False)
        )

    @staticmethod
    def key(media_type, tmdbid):
        media_value = getattr(media_type, "value", media_type)
        media_text = str(media_value or "").strip()
        tmdb_text = str(tmdbid or "").strip()
        if not media_text or not tmdb_text:
            return ""
        return "mobile_detail:%s:%s:%s" % (display_language(), media_text, tmdb_text)
