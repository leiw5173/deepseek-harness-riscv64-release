"""Check the installed Web page, assets, and bundled Node HTTP client."""

from html.parser import HTMLParser
from http.cookiejar import CookieJar
from pathlib import Path
import re
import socketserver
import subprocess
import sys
import threading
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


class ModelGatewayProbe(socketserver.StreamRequestHandler):
    def handle(self):
        while self.rfile.readline(4096) not in (b"", b"\r\n"):
            pass
        self.wfile.write(
            b"HTTP/1.1 401 Unauthorized\r\n"
            b"Date: Tue, 08 Dec 2026 02:30:00 GMT\r\n"
            b"Content-Type: application/json; charset=utf-8\r\n"
            b"Content-Length: 124\r\n"
            b"Connection: close\r\n"
            b"X-Oneapi-Request-Id: 20991208000000000000000000000000\r\n\r\n"
            + b"x" * 124
        )


def check_bundled_fetch(pid: int) -> None:
    worker = Path("/proc") / str(pid)
    settings = (worker / "environ").read_bytes().split(b"\0")
    if b"UNDICI_NO_WASM_SIMD=1" not in settings:
        raise SystemExit("The Web worker did not inherit the RISC-V HTTP parser setting")
    node = "/usr/lib/deepseek-harness/node/bin/node"
    if (worker / "exe").resolve() != Path(node).resolve():
        raise SystemExit("The Web worker is not using the bundled Node runtime")
    with socketserver.TCPServer(("127.0.0.1", 0), ModelGatewayProbe) as server:
        listener = threading.Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            subprocess.run(
                [
                    node, "-e",
                    """
                    fetch(process.argv[1], { signal: AbortSignal.timeout(5000) })
                      .then(async response => {
                        if (response.status !== 401 || await response.text() !== 'x'.repeat(124)) {
                          throw new Error('Unexpected loopback model gateway response');
                        }
                      })
                      .catch(error => {
                        console.error(error.cause ?? error);
                        process.exitCode = 1;
                      });
                    """,
                    f"http://127.0.0.1:{server.server_address[1]}/v1/models",
                ],
                env={"UNDICI_NO_WASM_SIMD": "1"},
                timeout=8,
                check=True,
            )
        finally:
            server.shutdown()
            listener.join()
    print("Bundled Node fetch verified on riscv64")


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
    check_bundled_fetch(int(sys.argv[3]))
