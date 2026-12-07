"""Fetch the authenticated page and its Web assets without logging its token."""

from html.parser import HTMLParser
from http.cookiejar import CookieJar
from pathlib import Path
import re
import sys
import time
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPCookieProcessor, ProxyHandler, build_opener


class Assets(HTMLParser):
    def __init__(self):
        super().__init__()
        self.paths = {}

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        if tag == "script" and "src" in attributes:
            self.paths.setdefault("JavaScript", attributes["src"])
        if tag == "link" and attributes.get("rel") == "stylesheet" and "href" in attributes:
            self.paths.setdefault("CSS", attributes["href"])


def main(log: Path, port: int) -> None:
    deadline = time.monotonic() + 70
    while time.monotonic() < deadline:
        if log.exists():
            found = re.search(r"(?m)^dsh web: (http://127\.0\.0\.1:" + str(port) + r"/\?token=[\w-]+)\s*$",
                              log.read_text(errors="replace"))
            if found:
                break
        time.sleep(0.5)
    else:
        raise SystemExit("The Web server never advertised an authenticated loopback address")

    base = found[1]
    client = build_opener(HTTPCookieProcessor(CookieJar()), ProxyHandler({}))
    parser = Assets()
    with client.open(base, timeout=10) as response:
        if response.status != 200 or response.headers.get_content_type() != "text/html":
            raise SystemExit("Web did not return HTTP 200 and HTML")
        parser.feed(response.read().decode())
    for kind in ("JavaScript", "CSS"):
        address = urljoin(base, parser.paths[kind])
        parsed = urlsplit(address)
        if (parsed.scheme, parsed.hostname, parsed.port) != ("http", "127.0.0.1", port):
            raise SystemExit(f"Unexpected {kind} asset origin")
        with client.open(address, timeout=10) as response:
            if response.status != 200:
                raise SystemExit(f"The {kind} asset did not return HTTP 200")
    print("Authenticated HTML, JavaScript and CSS returned HTTP 200")


if __name__ == "__main__":
    main(Path(sys.argv[1]), int(sys.argv[2]))
