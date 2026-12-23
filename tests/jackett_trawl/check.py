"""Compare direct and reverse-proxied searches on the same JS fixture. Run only via run.sh in the offline lab."""

import json
import secrets
import socket
import time
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Thread
from urllib.error import HTTPError
from urllib.request import urlopen

PROXY = "http://row9lab:8713"
TRAWL = "http://127.0.0.1:8191"
LAB_CONFIG = json.loads(Path(__file__).with_name("ServerConfig.json").read_text())
TORZNAB = (
    "http://jackett:9117/api/v2.0/indexers/{indexer}/results/torznab/api"
    f"?apikey={LAB_CONFIG['APIKey']}"
)
SHELL = b"""<!doctype html><title>Local list</title><ul id="results"></ul>
<script>
fetch('/items').then(r => r.json()).then(titles => {
  for (const [i, title] of titles.entries()) {
    const li = document.createElement('li');
    const a = document.createElement('a');
    a.href = '/item/' + i;
    a.textContent = title;
    li.append(a);
    document.getElementById('results').append(li);
  }
});
</script>"""


def fetch(url, timeout=60):
    with urlopen(url, timeout=timeout) as response:
        return response.read()


def wait_until_ready(url):
    for _ in range(90):
        try:
            fetch(url, timeout=2)
            return
        except OSError:
            time.sleep(0.5)
    raise RuntimeError(f"Not ready: {url.split('?')[0]}")


class LocalHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_body(self, body, kind="text/html"):
        self.send_response(200)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, data):
        self.send_body(json.dumps(data).encode(), "application/json")


class Fixture(LocalHandler):
    def do_GET(self):
        case = self.server.case
        if self.path == case.path:
            case.events.append("shell")
            self.send_body(SHELL)
        elif self.path == "/items":
            case.events.append("JS data")
            self.send_json(case.titles)
        elif self.path in case.details:
            self.send_body(case.details[self.path].encode(), "text/plain")
            case.remaining.discard(self.path)
            if not case.remaining:
                case.checked.set()
        else:
            self.send_error(404)


class Case:
    def __init__(self):
        token = secrets.token_hex(5)
        self.query = "list" + token
        self.path = "/search?q=" + self.query
        self.titles = [f"List {token} item {i:02}" for i in range(1, 11)]
        self.details = {f"/item/{i}": title for i, title in enumerate(self.titles)}
        self.remaining = set(self.details)
        self.checked = Event()
        self.events = []

    def search(self, indexer):
        self.events.clear()
        endpoint = TORZNAB.format(indexer=indexer)
        xml = ET.fromstring(fetch(endpoint + "&t=search&q=" + self.query))
        assert xml.tag == "rss" and xml.find("channel") is not None, xml.tag
        items = xml.findall("./channel/item")
        print(indexer, " -> ".join(self.events), f"Torznab={len(items)}")
        for item in items:
            assert item.find("jackettindexer").get("id") == indexer
            assert item.findtext("guid") == item.findtext("comments")
        return [(item.findtext("title"), item.findtext("comments")) for item in items]

    def check(self):
        control = self.search("row9lab")
        assert control == [], control
        assert self.events == ["shell"], self.events

        results = self.search("row9proxy")
        assert self.events == ["shell", "JS data"], self.events
        expected = [(title, PROXY + path) for path, title in self.details.items()]
        assert sorted(results) == sorted(expected), results
        print("DETAILS", self.query.removeprefix("list"), flush=True)
        assert self.checked.wait(15), self.remaining
        print(f"verified titles={len(results)} links={len(results)}")


def main():
    routes = Path("/proc/net/route").read_text().splitlines()[1:]
    if any(line.split()[1] == "00000000" for line in routes):
        raise RuntimeError("Use run.sh with an isolated Docker network")
    wait_until_ready(TRAWL + "/health")
    for indexer in ("row9lab", "row9proxy"):
        wait_until_ready(TORZNAB.format(indexer=indexer) + "&t=caps")
    wait_until_ready("http://127.0.0.1:3000/robots.txt")
    for path in ("/item/0", "/search?q=sample", "/dashboard", "/scrape"):
        try:
            fetch(PROXY + path)
        except HTTPError as error:
            assert error.code == 403, error.code
        else:
            raise AssertionError(f"Unexpected proxy route: {path}")
    print("Non-Jackett client: 403 for all four requests")
    with ThreadingHTTPServer((socket.gethostbyname("row9lab"), 8712), Fixture) as site:
        Thread(target=site.serve_forever, daemon=True).start()
        for i in range(3):
            case = Case()
            site.case = case
            print(f"Round {i + 1} query={case.query}")
            case.check()
        print(
            "PASS: 3 direct controls and 3 proxied searches. 30 titles and detail links verified."
        )


if __name__ == "__main__":
    main()
