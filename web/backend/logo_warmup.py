"""Speculative, bounded work for the covers actually offered on the first page."""
import re
from concurrent.futures import ThreadPoolExecutor
from threading import Lock

from cacheout import Cache
from requests.exceptions import ConnectionError, Timeout

import log
from app.db.media_db import MediaDb
from app.media import Media
from app.media.tmdb_locale import display_language, using_language
from app.media.logo_cache import logo_cache
from app.mediaserver.client.jellyfin import Jellyfin
from app.utils import RequestUtils
from config import Config
from web.backend.clearlogo import FILM_EXTRAS, library_host, library_logo, tmdb_logo

_workers = ThreadPoolExecutor(max_workers=2, thread_name_prefix="clearlogo")
_guard = Lock()
_pending = set()
_recent = Cache(maxsize=512, ttl=300)


def _public_ref(kind, mid):
    app = Config().get_config("app") or {}
    return ("tmdb", kind, mid, display_language(), app.get("tmdb_domain"),
            bool((Config().get_config("laboratory") or {}).get("tmdb_proxy")))


def ready_logos(items, *, library):
    """Match prepared cards only. Never consult external services or start work from client IDs."""
    if not isinstance(items, list) or not 1 <= len(items) <= 16:
        raise ValueError
    server = None
    if library and (Config().get_config("media") or {}).get("media_server") == "jellyfin":
        server = Config().get_config("jellyfin") or {}
    choices = []
    for card in items:
        if not isinstance(card, list) or len(card) != 3 or not all(isinstance(v, str) for v in card):
            raise ValueError
        kind, mid, item = card
        if (kind not in ("MOV", "TV") or not (mid or item)
                or (mid and not re.fullmatch(r"[1-9][0-9]{0,15}", mid))
                or (item and not re.fullmatch(r"[A-Za-z0-9-]{1,128}", item))):
            raise ValueError
        refs = []
        if server and server.get("host") and server.get("api_key"):
            refs.append(("jellyfin", library_host(server["host"]), str(server["api_key"]).strip(), tuple(card)))
        if mid:
            refs.append(_public_ref(kind, mid))
        choices.append(refs)
    available = logo_cache().available(ref for refs in choices for ref in refs)
    return [next((available[ref] for ref in refs if ref in available), None) for refs in choices]


def _library_copies(cards):
    # Public charts only carry TMDB IDs. Use the same first synced edition as the detail page.
    copies = {}
    mids = {mid for _, mid, item_id in cards if mid and not item_id}
    if mids:
        db = MediaDb()
        with db.session:
            for row in db.search_candidates("Jellyfin", list(mids), []):
                kind = {"movie": "MOV", "series": "TV", "show": "TV"}.get(str(row.ITEM_TYPE).lower())
                if kind and re.fullmatch(r"[A-Za-z0-9-]{1,128}", row.ITEM_ID or ""):
                    copies.setdefault((kind, str(row.TMDBID)), row.ITEM_ID)
    return {(kind, mid, item): item or copies.get((kind, mid)) for kind, mid, item in cards}


def _warm_library(cards, handled):
    server = Config().get_config("jellyfin") or {}
    host = library_host(server.get("host"))
    token = str(server.get("api_key") or "").strip()
    if not host or not token:
        return
    copies = _library_copies(cards)
    def reference(card):
        return ("jellyfin", host, token, card)

    logo_cache().withdraw([reference(card) for card, item_id in copies.items() if not item_id])
    ids = list(dict.fromkeys(filter(None, copies.values())))
    if not ids:
        return
    # Recommendation queries omit images. Ask once for just these IDs, without user data.
    response = RequestUtils(timeout=5, headers=Jellyfin.auth_headers(token)).get_res(
        url=host + "Items", params={"Ids": ",".join(ids), "Fields": "ProviderIds",
                                    "EnableImageTypes": "Logo", "EnableUserData": "false",
                                    "EnableTotalRecordCount": "false", "Limit": len(ids)})
    if not response or response.status_code != 200:
        return
    rows = {row["Id"]: row for row in response.json().get("Items") or [] if row.get("Id") in ids}
    removed = []
    for card, item_id in copies.items():
        kind, mid, _ = card
        item = rows.get(item_id, {})
        tag = (item.get("ImageTags") or {}).get("Logo") or ""
        provider = (item.get("ProviderIds") or {}).get("Tmdb")
        if not item:
            if item_id:
                removed.append(reference(card))
            continue
        if item.get("Type") != ("Movie" if kind == "MOV" else "Series") or (
                mid and provider and str(provider) != mid):
            # A Jellyfin BoxSet can carry a collection ID in the same numeric range as a movie.
            # Never use it as a movie ID or follow a mismatched edition.
            handled.add(card)
            removed.append(reference(card))
            continue
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", tag):
            removed.append(reference(card))
        elif library_logo("jellyfin", host, token, item_id, tag, offer=reference(card)):
            handled.add(card)
    logo_cache().withdraw(removed)


def _warm_online(media, card):
    kind, mid, _ = card
    client = media.movie if kind == "MOV" else media.tv
    if not mid or not client:
        return True
    # Prime the exact public detail request used to obtain the logo URL as well.
    info = client.details(mid, FILM_EXTRAS)
    if not info or str(info.get("id")) != mid:
        return False
    return tmdb_logo(kind, mid, info.get("original_language"), media=media, offer=_public_ref(kind, mid)) is not None


def _warm(cards, scope):
    with using_language(scope[0]):
        _warm_cards(cards, scope)


def _warm_cards(cards, scope):
    failures = set()
    try:
        handled = set()
        _, _, library = scope
        if library:
            try:
                _warm_library(cards, handled)
            except Exception as exc:
                log.warn("【探索】无法预取馆藏标志 (%s)" % type(exc).__name__)
        media = Media()
        # Public charts also need the public rendition for viewers without library access.
        remaining = [card for card in cards if not card[2] or card not in handled]
        for attempt in range(2):
            retry = []
            for card in remaining:
                try:
                    if _warm_online(media, card):
                        continue
                except (ConnectionError, Timeout):
                    pass
                except Exception as exc:
                    log.warn("【探索】预取片名标志失败 (%s)" % type(exc).__name__)
                    failures.add(card)
                    continue
                # Retry transient network failures once, after the rest of the page.
                if attempt == 0:
                    retry.append(card)
                else:
                    failures.add(card)
            remaining = retry
    finally:
        with _guard:
            for card in cards:
                _pending.discard((scope, card))
                _recent.set((scope, card), True, ttl=30 if card in failures else 300)


def warm_logos(items, *, library=False):
    """Queue identifiers only. Never retain the account, ranking, history or decorated cards."""
    app = Config().get_config("app") or {}
    library = library and (Config().get_config("media") or {}).get("media_server") == "jellyfin"
    if not items or not (app.get("rmt_tmdbkey") or library):
        return
    scope = (display_language(), app.get("tmdb_domain"), library)
    cards = []
    with _guard:
        for item in items[:40]:
            if not isinstance(item, dict) or len(_pending) >= 96:
                continue
            kind = item.get("type") or "MOV"
            mid = str(item.get("tmdbid") or "")
            item_id = str(item.get("item_id") or "") if library and item.get("media_server") == "jellyfin" else ""
            if not re.fullmatch(r"[1-9][0-9]{0,15}", mid):
                mid = ""
            if not re.fullmatch(r"[A-Za-z0-9-]{1,128}", item_id):
                item_id = ""
            if kind not in ("MOV", "TV") or not (item_id or mid):
                continue
            card = (kind, mid, item_id)
            key = (scope, card)
            if key not in _pending and not _recent.get(key):
                cards.append(card)
                _pending.add(key)
    if cards:
        try:
            _workers.submit(_warm, cards, scope)
        except RuntimeError:
            with _guard:
                _pending.difference_update((scope, card) for card in cards)
