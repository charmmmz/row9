"""Opt-in internal renderer, separate from Row 9's public web application."""

import ipaddress
import json
import logging
import re
import socket
from contextlib import contextmanager
from threading import BoundedSemaphore, Thread
from urllib.parse import urlencode, urlsplit

import requests
import soupsieve
from bs4 import BeautifulSoup
from flask import Flask, Response, abort, request
from werkzeug.serving import WSGIRequestHandler, make_server

from config import Config

_LOCAL = tuple(
    ipaddress.ip_network(s)
    for s in ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
)
_MAX_BYTES = 4 * 1024 * 1024


def _local_ip(value):
    address = ipaddress.IPv4Address(str(value))
    if not any(address in network for network in _LOCAL):
        raise ValueError("expected an internal IPv4 address")
    return str(address)


def _private_peer(value):
    address = _local_ip(value)
    if ipaddress.IPv4Address(address).is_loopback:
        raise ValueError("a shared loopback address does not identify Jackett")
    return address


def _jackett_peer(peer, pin):
    # Only direct peers on the trusted bridge. Re-resolve the configured service
    # on every connection so a recycled container IP does not retain access.
    if pin and peer != pin:
        return False
    try:
        peer = _private_peer(peer)
        saved = Config().get_config("jackett")
        if not isinstance(saved, dict):
            return False
        host = urlsplit(_root(saved.get("host"), service=True)).hostname
        if re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]*", host):
            entries = socket.getaddrinfo(host, None, socket.AF_INET, socket.SOCK_STREAM)
            return {entry[4][0] for entry in entries} == {peer}
        return host == peer
    except (ValueError, OSError):
        return False


def _root(value, *, service=False):
    # The JS origin must be a fixed internal address, never supplied by a request.
    if not isinstance(value, str) or not re.fullmatch(
        r"(?:https?://)?[a-zA-Z0-9._-]+(?::[0-9]+)?/?", value
    ):
        raise ValueError("expected a service root")
    parts = urlsplit(value if "://" in value else "http://" + value)
    if not parts.hostname or parts.port == 0:
        raise ValueError("invalid origin")
    if not (service and re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]*", parts.hostname)):
        _local_ip(parts.hostname)
    return f"{parts.scheme}://{parts.netloc}"


def _fetch(url, payload=None):
    # Do not forward request headers, cookies, proxy settings or dashboard credentials.
    with requests.Session() as client:
        client.trust_env = False
        method = "GET" if payload is None else "POST"
        with client.request(
            method, url, json=payload, stream=True, allow_redirects=False, timeout=(3, 25)
        ) as response:
            if response.status_code != 200:
                abort(502)
            data = bytearray()
            for chunk in response.iter_content(65536):
                data.extend(chunk)
                if len(data) > _MAX_BYTES:
                    abort(502)
            return bytes(data)


def create_app(config):
    proxy = config["render_proxy"]
    pin = proxy.get("client")
    if pin is not None:
        pin = _private_peer(pin)
    origin = _root(proxy.get("origin"))
    service = _root(config.get("host"), service=True)
    selector = proxy.get("ready_selector")
    if not isinstance(selector, str) or not selector.strip() or len(selector) > 512:
        raise ValueError("missing ready selector")
    try:
        ready = soupsieve.compile(selector)
    except (soupsieve.SelectorSyntaxError, NotImplementedError, RecursionError) as exc:
        raise ValueError("invalid ready selector") from exc
    app = Flask(__name__, static_folder=None)
    slot = BoundedSemaphore(1)

    @app.before_request
    def restrict():
        if any(h in request.headers for h in ("Forwarded", "X-Forwarded-For", "X-Real-IP")):
            abort(403)
        if not _jackett_peer(request.remote_addr, pin):
            abort(403)
        if request.method != "GET":
            abort(405)

    @app.after_request
    def protect(response):
        response.headers["Cache-Control"] = "no-store"
        response.headers["Content-Security-Policy"] = (
            "sandbox; default-src 'none'; frame-ancestors 'none'"
        )
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response

    @app.errorhandler(requests.RequestException)
    def upstream_error(error):
        return Response(status=504 if isinstance(error, requests.Timeout) else 502)

    @app.get("/search")
    def search():
        if (
            len(request.query_string) > 4096
            or set(request.args) != {"q"}
            or len(request.args.getlist("q")) != 1
        ):
            abort(400)
        target = origin + "/search?" + urlencode({"q": request.args["q"]})
        if not slot.acquire(blocking=False):
            abort(503)
        try:
            raw = _fetch(
                service + "/scrape",
                {
                    "url": target,
                    "skipHttp": True,
                    "maxTimeout": 20000,
                    "contentWaitForSelector": selector,
                },
            )
            try:
                doc = json.loads(raw)
            except (ValueError, RecursionError):
                abort(502)
            if (
                not isinstance(doc, dict)
                or doc.get("statusCode") != 200
                or doc.get("tier") not in (2, 3, 4)
                or doc.get("url") != target
                or not isinstance(doc.get("html"), str)
            ):
                abort(502)
            html = doc["html"]
            # A completed HTTP request may still contain only the unrendered shell.
            if not ready.select_one(BeautifulSoup(html, "html.parser")):
                abort(502)
            return Response(html, mimetype="text/html")
        finally:
            slot.release()

    @app.get("/item/<int:item_id>")
    def detail(item_id):
        if request.query_string:
            abort(400)
        return Response(_fetch(f"{origin}/item/{item_id}"), mimetype="text/plain")

    return app


class _QuietHandler(WSGIRequestHandler):
    timeout = 10

    def log_request(self, *args, **kwargs):
        # Search terms should not appear in access logs.
        pass


@contextmanager
def serve(config, web_port):
    """Start and tear down the optional listener with the main Row 9 process."""
    proxy = config.get("render_proxy") if isinstance(config, dict) else None
    if not isinstance(proxy, dict) or proxy.get("enabled") is not True:
        yield None
        return
    try:
        bind = _private_peer(proxy.get("bind"))
        port = proxy.get("port", 8713)
        if type(port) is not int or not 1024 <= port <= 65535 or port == web_port:
            raise ValueError("invalid listener port")
        app = create_app(config)
        server = make_server(bind, port, app, threaded=True, request_handler=_QuietHandler)
    except (ValueError, OSError):
        logging.getLogger(__name__).error("TRAWL 内网渲染代理未启动，请检查地址、端口和就绪选择器")
        yield None
        return
    thread = Thread(target=server.serve_forever, name="row9-render-proxy", daemon=True)
    with server:
        thread.start()
        try:
            yield app
        finally:
            server.shutdown()
            thread.join()
