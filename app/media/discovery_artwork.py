"""Refresh public discovery feeds and prime the same renditions the clients request."""
from concurrent.futures import ThreadPoolExecutor
from threading import BoundedSemaphore

import log
from app.media.framing import frame_cache
from app.media.tmdb_cache import image_url, tmdb_cache
from config import Config, TMDB_IMAGE_ORIGINAL_URL, TMDB_IMAGE_W500_URL

_workers = ThreadPoolExecutor(max_workers=2, thread_name_prefix="discovery-art")
_slots = BoundedSemaphore(4)


def _warm(cards, *, trakt=False):
    if trakt:
        # Only public IDs go to the existing poster resolver. Do not request or persist a user's list.
        from app.media.recommendation import RecommendationService
        resolver = RecommendationService(max_workers=1, hydrate_external_ratings=False)
    for card in cards:
        try:
            if trakt and not card.get("backdrop") and str(card.get("tmdbid") or "").isdigit():
                card = resolver.normalize_items([{"id": card["tmdbid"], "type": card["type"]}], source="trakt")[0]
            for field in ("image", "backdrop"):
                url = image_url(card.get(field), preview=field == "backdrop")
                if url:
                    image = tmdb_cache().image(url)
                    if field == "backdrop" and image:
                        frame_cache().lookup(image[1])
        except Exception as exc:
            log.warn("【探索】预取图片失败 (%s)" % type(exc).__name__)


def warm_first_screen(items, *, trakt=False):
    """Bound speculative work; a fast scroll or page response must never wait on it."""
    if not items or not (Config().get_config("app") or {}).get("rmt_tmdbkey"):
        return
    if not _slots.acquire(blocking=False):
        return
    try:
        cards = [{k: item.get(k) for k in ("tmdbid", "type", "image", "backdrop")} for item in items[:6]]
        job = _workers.submit(_warm, cards, trakt=trakt)
        job.add_done_callback(lambda _: _slots.release())
    except RuntimeError:
        _slots.release()


def refresh_discovery_artwork():
    """Refresh daily/weekly charts plus recently used first pages in the configured language."""
    from app.media import Media
    from web.backend.logo_warmup import warm_logos
    cache = tmdb_cache()
    recent = cache.recent()
    media = Media()
    if not media.trending:
        return
    feeds = [(f"/trending/{category}/{window}", "page=1")
             for category in ("movie", "tv") for window in ("day", "week")]
    feeds.append(("/trending/all/week", "page=1"))
    feeds.extend((action, query) for action, query, _ in recent)
    images = {}
    for action, query in dict.fromkeys(feeds):
        try:
            result = media.trending.public_feed(action, query, refresh=True)
            category = action.split("/")[2]
            cards = []
            for item in result["results"][:20]:
                kind = {"movie": "MOV", "tv": "TV"}.get(item.get("media_type") or category)
                if kind:
                    cards.append({"type": kind, "tmdbid": item.get("id")})
            warm_logos(cards, library=True)
            for item in result["results"][:6]:
                if item.get("media_type") == "person":
                    continue
                card = {"image": TMDB_IMAGE_W500_URL % item["poster_path"] if item.get("poster_path") else "",
                        "backdrop": TMDB_IMAGE_ORIGINAL_URL % item["backdrop_path"] if item.get("backdrop_path") else ""}
                images[card["image"], card["backdrop"]] = card
        except Exception as exc:
            log.warn("【探索】刷新 %s 失败 (%s)" % (action, type(exc).__name__))
    _warm(images.values())
    log.info("【探索】每日刷新完成，处理 %s 部作品的公开图片" % len(images))
