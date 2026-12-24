"""Exercise the three built-in Jackett definitions through Row 9 and TRAWL."""

from urllib.error import HTTPError
from xml.etree import ElementTree

from check import TORZNAB, fetch, wait_until_ready

SITES = {
    "1337x": (8714, "/torrent/123/demo/"),
    "uindex": (8715, "/details.php?id=123"),
    "torrentdownload": (8716, "/sample/demo-123"),
}


def main():
    for name, (port, detail) in SITES.items():
        endpoint = TORZNAB.format(indexer=name)
        wait_until_ready(endpoint + "&t=caps")
        xml = ElementTree.fromstring(fetch(endpoint + "&t=search&q=row9%20demo"))
        rows = [
            (r.findtext("title"), r.findtext("comments")) for r in xml.findall("./channel/item")
        ]
        print(name, rows)
        assert rows == [("row9 demo", f"http://row9lab:{port}{detail}")], rows
        print("SITE", rows[0][1], flush=True)

    # The shell checks the number of browser navigations in TRAWL's own log.
    try:
        result = fetch(TORZNAB.format(indexer="1337x") + "&t=search&q=row9%20hold")
    except HTTPError as exc:
        assert exc.code in (400, 500, 502), exc.code
    else:
        assert not ElementTree.fromstring(result).findall("./channel/item")
    print("PASS: three JS-only site definitions and synthetic challenge")


if __name__ == "__main__":
    main()
