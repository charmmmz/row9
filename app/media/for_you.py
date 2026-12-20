# -*- coding: utf-8 -*-

import datetime
import hashlib
import json
import re
import threading
import time
import uuid
from collections import Counter

import log
from app.helper import DictHelper
from app.media.library_lineup import WEEK, plan_week
from app.media.library_recommendation import LibraryRecommendationService, media_timestamp
from app.media.media import Media
from app.media.ratings import build_rating
from app.utils.types import MediaType


FOR_YOU_FEEDBACK_TYPE = "ForYouFeedback"
FOR_YOU_UNDO_TTL = 15 * 60
FOR_YOU_DEFAULT_LIMIT = 10
FOR_YOU_MAX_LIMIT = 20
_lineup_locks = [threading.Lock() for _ in range(32)]


class ForYouStore:
    def __init__(self, dict_helper=None, now=None):
        self._dict_helper = dict_helper or DictHelper()
        self._now = now or time.time

    def hidden_keys(self, scope):
        payload = self.__get("hidden:%s" % scope)
        if not isinstance(payload, dict):
            return set()
        return {
            str(key)
            for key, value in payload.items()
            if key and isinstance(value, dict)
        }

    def lineup(self, scope):
        raw = self._dict_helper.get("ForYouLineup", "v1:" + scope)
        try:
            data = json.loads(raw) if raw else {}
            if not isinstance(data, dict) or not isinstance(data.get("days"), list):
                return {}
            for day in data["days"]:
                if (not isinstance(day, dict) or not isinstance(day.get("day"), int)
                        or any(not isinstance(day.get(k), str) for k in ("ref", "person"))
                        or any(not isinstance(day.get(k), list) or len(day[k]) != 10
                               or not all(isinstance(s, str) for s in day[k]) for k in ("ids", "reasons"))):
                    return {}
            return data
        except (ValueError, TypeError):
            return {}

    def save_lineup(self, scope, data):
        self._dict_helper.set("ForYouLineup", "v1:" + scope, json.dumps(data, ensure_ascii=False))

    def hide(self, scope, item_key, section=""):
        if not re.fullmatch(r"(local|tmdb):[A-Za-z0-9-]+", item_key or ""):
            return None
        hidden = self.__get("hidden:%s" % scope)
        hidden = hidden if isinstance(hidden, dict) else {}
        previous = hidden.get(item_key)
        hidden[item_key] = {
            "hidden_at": int(self._now()),
            "section": str(section or "")
        }
        self.__set("hidden:%s" % scope, hidden)
        token = uuid.uuid4().hex
        self.__set(
            "undo:%s:%s" % (scope, token),
            {
                "expires_at": int(self._now()) + FOR_YOU_UNDO_TTL,
                "item_key": item_key,
                "previous": previous
            }
        )
        return token

    def undo(self, scope, token):
        if not re.fullmatch(r"[a-f0-9]{32}", str(token or "")):
            return False
        undo_key = "undo:%s:%s" % (scope, token)
        payload = self.__get(undo_key)
        if not isinstance(payload, dict):
            return False
        if int(payload.get("expires_at") or 0) < int(self._now()):
            self._dict_helper.delete(FOR_YOU_FEEDBACK_TYPE, undo_key)
            return False
        item_key = payload.get("item_key")
        hidden_key = "hidden:%s" % scope
        hidden = self.__get(hidden_key)
        hidden = hidden if isinstance(hidden, dict) else {}
        if payload.get("previous") is None:
            hidden.pop(item_key, None)
        else:
            hidden[item_key] = payload.get("previous")
        self.__set(hidden_key, hidden)
        self._dict_helper.delete(FOR_YOU_FEEDBACK_TYPE, undo_key)
        return True

    def __get(self, key):
        value = self._dict_helper.get(FOR_YOU_FEEDBACK_TYPE, key)
        if not value:
            return None
        try:
            return json.loads(value)
        except (TypeError, ValueError):
            return None

    def __set(self, key, value):
        return self._dict_helper.set(
            FOR_YOU_FEEDBACK_TYPE,
            key,
            json.dumps(value, ensure_ascii=False)
        )


class ForYouService:
    def __init__(self, media_server=None, media=None, store=None, now=None, ranker=None):
        if media_server is None:
            from app.mediaserver import MediaServer
            media_server = MediaServer()
        self._media_server = media_server
        self._media = media or Media()
        self._now = now or time.time
        self._store = store or ForYouStore(now=self._now)
        self._ranker = ranker

    def get_page(self, user_id=None, limit=FOR_YOU_DEFAULT_LIMIT, library_home=False, *, scope=None):
        server_type = self.__server_type()
        if server_type not in ("Emby", "Jellyfin"):
            return {"code": 1, "msg": "当前媒体服务器暂不支持为你推荐"}
        try:
            limit = max(4, min(int(limit or FOR_YOU_DEFAULT_LIMIT),
                               FOR_YOU_MAX_LIMIT))
        except (TypeError, ValueError):
            limit = FOR_YOU_DEFAULT_LIMIT

        user_id = str(user_id or "").strip()
        scope = scope or "%s:%s" % (server_type.lower(), user_id or "global")
        try:
            source = self._media_server.get_library_recommendation_data(
                user_id=user_id or None,
                history_limit=100
            ) or {}
        except Exception as err:
            log.error("【ForYou】读取媒体库推荐数据失败：%s" % err)
            return {"code": 1, "msg": "暂时无法读取媒体库推荐数据"}

        candidates = source.get("candidates") or []
        history = (source.get("history") or []) if user_id else []
        # Both clients request IsPlayed history. It can contain movies missing from
        # the current candidate list. A second copy must not undo a completed play.
        watched = {
            str(item["tmdbid"]).strip()
            for item in candidates
            if item.get("played") and item.get("tmdbid")
        }
        watched.update(
            str(item["tmdbid"]).strip() for item in history if item.get("tmdbid")
        )
        hidden = self._store.hidden_keys(scope)
        now = self._now()
        day = datetime.date.fromtimestamp(now)
        ranker = self._ranker or LibraryRecommendationService(
            media_server=self._media_server,
            media=self._media,
            now=self._now
        )
        ranked = ranker.rank_candidates(
            candidates=candidates,
            history=history,
            seed="%s:%s:for-you" % (scope, day)
        )
        ranked = [
            item for item in ranked
            if self.__local_key(item) not in hidden
        ]
        in_progress = [
            item for item in ranked
            if self.__position_ticks(item) > 0
        ]
        excluded = watched | {
            str(item.get("tmdbid") or "").strip() for item in candidates
            if item.get("playback_position_ticks") not in (None, "", 0, "0")
            or self.__local_key(item) in hidden
        }
        fresh = {}
        for item in ranked:
            key = str(item.get("tmdbid") or "").strip()
            if key and key not in excluded and "tmdb:" + key not in hidden:
                fresh.setdefault(key, item)

        used = set()
        local_sections = []
        continue_items = sorted(
            in_progress,
            key=lambda item: (
                media_timestamp(item.get("last_played_date")) or 0,
                item.get("score") or 0
            ),
            reverse=True
        )[:limit]
        if continue_items:
            local_sections.append({
                "id": "continue",
                "title": "继续观看",
                "subtitle": "",
                "items": continue_items
            })

        top_picks = self.__lineup(fresh, history, user_id, scope, now, day.toordinal())[:limit]
        used.update(str(item["id"]) for item in top_picks)
        fresh = list(fresh.values())
        if top_picks:
            local_sections.append({
                "id": "top_picks",
                "title": "片库精选",
                "subtitle": "",
                "items": top_picks
            })

        anchor = self.__history_anchor(history)
        because_items = []
        if anchor:
            anchor_genres = {
                str(genre).strip().lower()
                for genre in anchor.get("genres") or []
                if str(genre).strip()
            }
            related = sorted(
                fresh,
                key=lambda item: (
                    self.__genre_overlap(item, anchor_genres),
                    item.get("score") or 0
                ),
                reverse=True
            )
            related = [
                item for item in related
                if self.__genre_overlap(item, anchor_genres) > 0
            ]
            because_items = self.__take_unique(related, used, limit)
        if because_items:
            anchor_title = anchor.get("title") or anchor.get("original_title")
            local_sections.append({
                "id": "because_watched",
                "title": "同类影片",
                "subtitle": "《%s》" % anchor_title,
                "items": because_items
            })

        recent = sorted(
            fresh,
            key=lambda item: (
                media_timestamp(item.get("date_created")) or 0,
                item.get("score") or 0
            ),
            reverse=True
        )
        recent = self.__take_unique(recent, used, limit)
        if recent:
            local_sections.append({
                "id": "recent",
                "title": "最近入库",
                "subtitle": "",
                "items": recent
            })

        high_rated = sorted(
            fresh,
            key=lambda item: (
                self.__quality_value(item),
                item.get("score") or 0
            ),
            reverse=True
        )
        high_rated = [
            item for item in high_rated
            if self.__quality_value(item) >= 7.5
        ]
        high_rated = self.__take_unique(high_rated, used, limit)
        if high_rated:
            local_sections.append({
                "id": "high_rated",
                "title": "高分电影",
                "subtitle": "片库评分 ≥ 7.5",
                "items": high_rated
            })

        sections = []
        for section in local_sections:
            if library_home and section["id"] not in ("continue", "recent"):
                continue
            cards = self.__enrich_local_items(
                server_type,
                section.get("items") or []
            )
            if cards:
                result = dict(section)
                result["items"] = cards
                sections.append(result)

        if not library_home:
            trending = self.__trending_section(
                candidates=candidates,
                watched=watched,
                hidden=hidden,
                limit=limit
            )
            if trending:
                sections.append(trending)

        return {
            "code": 0,
            "personalized": bool(user_id),
            "scope": scope,
            "sections": sections
        }

    def __lineup(self, fresh, history, user_id, scope, now, today):
        if not fresh:
            return []
        # Web and mobile can open concurrently with different shelf limits.
        # Persist the same ten identities, never stale cards or playback state.
        with _lineup_locks[hash(scope) % len(_lineup_locks)]:
            state = self._store.lineup(scope)
            records = state.get("days") or []
            current = next((d for d in records if d["day"] == today), None)
            past = [d for d in records if 0 < today - d["day"] <= WEEK]
            signature = hashlib.sha256(json.dumps([
                sorted(fresh), [h.get("tmdbid") for h in history[:50]]
            ]).encode()).hexdigest()
            new_day = state.get("served") != today
            if not current or (new_day and (state.get("signature") != signature or state.get("pending"))):
                items = list(fresh.values())
                pending = False
                loader = getattr(self._media_server, "get_lineup_credits", None)
                if loader and history:
                    keys = [i["id"] for i in history[:50] + items if i.get("id")]
                    try:
                        credits = loader(user_id, scope, keys)
                    except Exception as err:
                        log.warn("【片库精选】演职员暂不可用：%s" % type(err).__name__)
                        credits = {}
                    if isinstance(credits, dict):
                        pending = not credits or any(k not in credits for k in keys)
                        items = [dict(i, people=credits.get(i["id"], i.get("people"))) for i in items]
                        history = [dict(h, people=credits.get(h.get("id"), h.get("people"))) for h in history]
                week = plan_week(items, history, now, past)
                current = week[0]
                state = {"days": past + week, "signature": signature, "pending": pending}
                new_day = True

            anchors = {str(i.get("tmdbid")): i.get("title") for i in history}
            selected = []
            retained = [fresh[k] for k in current["ids"] if k in fresh]
            recent = {k for d in past for k in d["ids"] + d.get("extras", [])}
            spare = set(fresh).difference(current["ids"])
            changed = False
            for index, key in enumerate(current["ids"]):
                reason = current["reasons"][index]
                if key not in fresh:
                    if not spare:
                        continue
                    key = self.__replacement(fresh, spare, retained, recent, index)
                    spare.remove(key)
                    retained.append(fresh[key])
                    reason = "片库精选"
                    if key not in current.setdefault("extras", []):
                        current["extras"].append(key)
                        state["pending"] = True
                        changed = True
                elif index == 5 and current["ref"]:
                    title = anchors.get(current["ref"])
                    reason = f"看过《{title}》" if title else "片库精选"
                selected.append(dict(fresh[key], reason=reason))
            if new_day or changed:
                state["served"] = today
                self._store.save_lineup(scope, state)
            return selected

    @staticmethod
    def __replacement(fresh, spare, retained, recent, index):
        # Preserve unaffected positions and the original plan for undo.
        def genre(item):
            return (item.get("genres") or [""])[0]

        counts = Counter(genre(i) for i in retained)
        series = {i["collection_id"] for i in retained if i.get("collection_id")}

        def preference(key):
            item = fresh[key]
            return (key in recent, item.get("collection_id") in series, counts[genre(item)] >= 2,
                    index == 5 and ForYouService.__quality_value(item) < 7,
                    -(item.get("score") or 0), key)

        return min(spare, key=preference)

    def hide(self, user_id, item_key, section="", *, scope=None):
        scope = scope or "%s:%s" % (
            self.__server_type().lower(),
            str(user_id or "").strip() or "global"
        )
        token = self._store.hide(scope, str(item_key or ""), section)
        if not token:
            return {"code": 1, "msg": "推荐反馈参数无效"}
        return {"code": 0, "undo_token": token}

    def undo(self, user_id, token, *, scope=None):
        scope = scope or "%s:%s" % (
            self.__server_type().lower(),
            str(user_id or "").strip() or "global"
        )
        if not self._store.undo(scope, str(token or "")):
            return {"code": 1, "msg": "撤销已失效，请刷新推荐"}
        return {"code": 0}

    def __enrich_local_items(self, server_type, items):
        return [
            self.__merge_live_state(
                self.__enrich_local_item(server_type, item),
                item
            )
            for item in items or []
        ]

    def __enrich_local_item(self, server_type, item):
        item_id = str(item.get("id") or "")
        tmdbid = item.get("tmdbid")
        rating = build_rating(
            "vote",
            item.get("community_rating"),
            label="媒体库"
        )
        card = {
            "key": self.__local_key(item),
            "local": True,
            "item_id": item_id,
            "tmdbid": tmdbid,
            "title": item.get("original_title")
                     or item.get("title")
                     or "",
            "display_title": item.get("title") or "",
            "year": item.get("year") or "",
            "overview": item.get("overview") or "",
            "genres": item.get("genres") or [],
            "runtime_minutes": self.__runtime_minutes(item),
            "image": "/mediaserver/image?item_id=%s&image_type=Primary"
                     % item_id,
            "backdrop": "",
            "rating": rating,
            "media_server": server_type.lower(),
            "media_server_url": self.__media_server_item_url(item_id),
            "detail_route": "/discover?kind=MOV&film=%s" % tmdbid
        }
        return card

    def __merge_live_state(self, card, item):
        card = dict(card)
        position = self.__position_ticks(item)
        card.update({
            "key": self.__local_key(item),
            "reason": item.get("reason") or "片库精选",
            "playback_position_ticks": position,
            "progress_percent": self.__progress_percent(item),
            "last_played_date": item.get("last_played_date") or ""
        })
        if position > 0:
            card["backdrop"] = "/mediaserver/image?item_id=%s&image_type=Backdrop" % card["item_id"]
        return card

    def __trending_section(self, candidates, watched, hidden, limit):
        try:
            trending = self._media.get_tmdb_trending(
                MediaType.MOVIE,
                "week",
                page=1
            ) or []
        except Exception as err:
            log.warn("【ForYou】读取TMDB热门电影失败：%s" % err)
            return None
        library_by_tmdb = {
            str(item.get("tmdbid")).strip(): item
            for item in candidates or []
            if item.get("tmdbid")
        }
        cards = []
        for item in trending:
            tmdbid = str(item.get("tmdbid") or item.get("id") or "").strip()
            if not tmdbid or tmdbid in watched:
                continue
            local = library_by_tmdb.get(tmdbid)
            key = self.__local_key(local) if local else "tmdb:%s" % tmdbid
            if key in hidden:
                continue
            title = item.get("title") or item.get("original_title") or ""
            card = {
                "key": key,
                "local": bool(local),
                "item_id": str(local.get("id")) if local else "",
                "tmdbid": tmdbid,
                "title": title,
                "original_title": item.get("original_title") or "",
                "display_title": item.get("title") or "",
                "year": item.get("year") or "",
                "overview": item.get("overview") or "",
                "genres": (local or {}).get("genres") or [],
                "runtime_minutes": self.__runtime_minutes(local or {}),
                "image": self.__image_proxy(item.get("image")),
                "backdrop": self.__image_proxy(item.get("backdrop")),
                "rating": (item.get("ratings") or [None])[0],
                "reason": "本周热门%s" % (" · 已入库" if local else ""),
                "media_server": self.__server_type().lower() if local else "",
                "media_server_url": self.__media_server_item_url(
                    local.get("id")
                ) if local else "",
                "detail_route": "/discover?kind=MOV&film=%s" % tmdbid,
                "progress_percent": self.__progress_percent(local or {})
            }
            cards.append(card)
            if len(cards) >= limit:
                break
        if not cards:
            return None
        return {
            "id": "trending",
            "title": "本周热门",
            "subtitle": "TMDB 电影周榜",
            "items": cards
        }

    def __media_server_item_url(self, item_id):
        if not item_id or not hasattr(self._media_server, "get_web_item_url"):
            return ""
        try:
            return self._media_server.get_web_item_url(item_id) or ""
        except Exception:
            return ""

    def __server_type(self):
        server_type = self._media_server.get_type()
        return getattr(server_type, "value", server_type) or ""

    @staticmethod
    def __take_unique(items, used, limit):
        selected = []
        for item in items or []:
            key = str(item.get("id") or "")
            if not key or key in used:
                continue
            used.add(key)
            selected.append(item)
            if len(selected) >= limit:
                break
        return selected

    @staticmethod
    def __history_anchor(history):
        for item in history or []:
            if item.get("title") and item.get("genres"):
                return item
        return None

    @staticmethod
    def __genre_overlap(item, anchor_genres):
        genres = {
            str(genre).strip().lower()
            for genre in item.get("genres") or []
            if str(genre).strip()
        }
        return len(genres.intersection(anchor_genres))

    @staticmethod
    def __quality_value(item):
        try:
            return float(item.get("community_rating") or 0)
        except (TypeError, ValueError):
            return 0.0

    @staticmethod
    def __position_ticks(item):
        try:
            return max(0, int(item.get("playback_position_ticks") or 0))
        except (AttributeError, TypeError, ValueError):
            return 0

    @classmethod
    def __progress_percent(cls, item):
        position = cls.__position_ticks(item)
        try:
            runtime = int(item.get("runtime_ticks") or 0)
        except (AttributeError, TypeError, ValueError):
            runtime = 0
        if not position or not runtime:
            return 0
        return round(min(position / runtime * 100.0, 99.0), 1)

    @staticmethod
    def __runtime_minutes(item):
        try:
            runtime_ticks = int((item or {}).get("runtime_ticks") or 0)
        except (AttributeError, TypeError, ValueError):
            return 0
        return max(0, round(runtime_ticks / 600_000_000))

    @staticmethod
    def __local_key(item):
        return "local:%s" % str((item or {}).get("id") or "")

    @staticmethod
    def __image_proxy(url):
        if not url:
            return ""
        from urllib.parse import quote
        return "/tmdb/image?url=%s" % quote(str(url), safe="")
