"""Fixed Jackett site links using only the passive TRAWL browser endpoint."""

import logging
import re
from collections import OrderedDict
from threading import Lock
from urllib.parse import parse_qsl, quote, unquote, urlencode

from bs4 import BeautifulSoup
from flask import Response, abort, request

# Jackett resolves root-relative paths against Site Link, so each site has its
# own listener. Neither Host nor any other request field supplies an origin.
ORIGINS = {
    "1337x": "https://1337x.to",
    "uindex": "https://uindex.org",
    "torrentdownload": "https://www.torrentdownload.info",
}
_LISTS = {
    "1337x": 'tr td[class^="coll-1"] a[href^="/torrent/"]',
    "uindex": 'table.sr-table tr a[href^="/details.php?id="]',
    "torrentdownload": 'table.table2 tr div.tt-name > a[href^="/"]',
}
_SEARCH_1337X = re.compile(
    r"/(?:cat/(?:Movies|TV|Music|Other)/1"
    r"|search/[^/]+/[1-4]"
    r"|sort-search/[^/]+/(?:time|seeders|size)/(?:asc|desc)/[1-4])/"
)
_CHALLENGE = re.compile(
    rb"cf-chl-|_cf_chl_opt|/cdn-cgi/challenge-platform/|cf-turnstile|challenges\.cloudflare\.com/"
    rb"|g-recaptcha|h-captcha|<title[^>]*>\s*(?:just a moment|attention required|verify you are human)",
    re.IGNORECASE,
)


def _path(value):
    if (
        not value.startswith("/")
        or "//" in value
        or re.search(r"[\x00-\x1f\x7f\\%?#\ufffd]", value)
        or any(part in (".", "..") for part in value.split("/"))
    ):
        raise ValueError("invalid path")
    return quote(value, safe="/+-._~()")


def _target(site):
    raw = request.environ.get("RAW_URI", request.path).split("?", 1)[0]
    if (
        len(raw) + len(request.query_string) > 4096
        or re.search(r"%2f", raw, re.IGNORECASE)
        or re.search(rb"%(?![0-9A-Fa-f]{2})", request.query_string)
    ):
        abort(400)
    try:
        path = _path(request.path)
        pairs = (
            parse_qsl(
                request.query_string.decode("ascii"),
                keep_blank_values=True,
                strict_parsing=True,
                errors="strict",
                max_num_fields=2,
            )
            if request.query_string
            else []
        )
    except ValueError:
        abort(400)
    args = dict(pairs)
    if len(args) != len(pairs) or any(re.search(r"[\x00-\x1f\x7f]", v) for v in args.values()):
        abort(400)
    if site == "1337x":
        listing = not args and _SEARCH_1337X.fullmatch(path)
    elif site == "uindex":
        listing = path == "/search.php" and set(args) == {"search", "c"} and args["c"] == "0"
    else:
        listing = (path == "/" and not args) or (
            path in ("/search", "/searchd") and set(args) == {"q"} and args["q"].strip()
        )
    return path + ("?" + urlencode(pairs) if pairs else ""), bool(listing)


def _detail(site, href):
    # Only accept exact links from the site's result rows. TorrentDownload's
    # definition supplies no fixed detail prefix, so do not allow arbitrary slugs.
    if len(href) > 2048 or re.search(r"%2f", href, re.IGNORECASE):
        return None
    if site == "uindex":
        return href if re.fullmatch(r"/details\.php\?id=[0-9]+", href) else None
    try:
        decoded = unquote(href, errors="strict")
        path = _path(decoded)
    except ValueError:
        return None
    if site == "1337x":
        return path if re.fullmatch(r"/torrent/[0-9]+/[^/]+/?", path) else None
    if re.fullmatch(
        r"/[\w.+()~ -]+(?:/[\w.+()~ -]+){0,2}/?", decoded
    ) and not path.lower().startswith(("/cdn-cgi/", "/search")):
        return path
    return None


class _Pause(Exception):
    pass


def _check_response(response, read_body):
    if response.headers.get("X-Row9-Renderer") != "trawl-passive-v1":
        abort(502)
    if response.status_code == 428:
        reason = response.headers.get("X-Row9-Stop")
        if reason in ("manual_verification_required", "access_denied", "rate_limited"):
            raise _Pause(reason)
        abort(502)
    if (
        response.headers.get("cf-mitigated", "").strip().lower() == "challenge"
        or "/cdn-cgi/challenge" in response.headers.get("Location", "").lower()
    ):
        raise _Pause("manual_verification_required")
    if response.status_code in (401, 403, 429):
        raise _Pause("access_denied" if response.status_code != 429 else "rate_limited")
    if response.headers.get("Content-Type", "").split(";")[0].strip().lower() != "text/html":
        abort(502)
    # A 503 can be either a temporary outage or a verification page. The
    # latter must stop subsequent pages even when the header is missing.
    if response.status_code == 503 and _CHALLENGE.search(read_body(response)):
        raise _Pause("manual_verification_required")


def register(app, site, fetch, browser):
    origin = ORIGINS[site]
    details = OrderedDict()
    slot = Lock()
    paused = None

    @app.get("/")
    @app.get("/<path:subpath>")
    def read(subpath=None):
        nonlocal paused
        target, listing = _target(site)
        if not slot.acquire(blocking=False):
            abort(503)
        try:
            if paused:
                return {"error": paused, "site": site}, 428
            if not listing and target not in details:
                abort(404)
            data = fetch(
                browser,
                {"url": origin + target, "listing": listing},
                check_response=_check_response,
            )
            if _CHALLENGE.search(data):
                raise _Pause("manual_verification_required")
            doc = BeautifulSoup(data.decode("utf-8", errors="replace"), "html.parser")
            for tag in doc.select("base, script, iframe, meta[http-equiv]"):
                tag.decompose()
            for form in doc.find_all("form"):
                form.unwrap()
            for link in doc.select("a[href]"):
                href = link["href"]
                if (
                    not href.startswith(("/", "magnet:?xt="))
                    or href.startswith("//")
                    or "\\" in href
                ):
                    del link["href"]
            if listing:
                for link in doc.select(_LISTS[site]):
                    path = _detail(site, link["href"])
                    if not path:
                        del link["href"]
                        continue
                    link["href"] = path
                    details[path] = None
                    details.move_to_end(path)
                    if len(details) > 512:
                        details.popitem(last=False)
            return Response(str(doc), mimetype="text/html")
        except _Pause as exc:
            paused = str(exc)
            details.clear()
            logging.getLogger(__name__).warning("Jackett 站点 %s 已暂停 (%s)", site, paused)
            return {"error": paused, "site": site}, 428
        finally:
            slot.release()
