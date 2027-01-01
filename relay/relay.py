"""livescope's relay: fetches the few upstream URLs Cloudflare's addresses can't (adsb.fi and OpenSky's login refuse
them, adsb.lol rate-limits them) for livescope's Worker, from this server's address. It is reached only through Workers VPC
(a Cloudflare Tunnel binding: no public hostname), listens on 127.0.0.1 only, and answers nothing without the shared key.

It is not a general proxy: the Worker names the upstream URL in ?u=, and only these exact shapes are fetched:
  GET  adsb.fi /api/v3/lat/<lat>/lon/<lon>/dist/<nm> and /api/v2/hex/<hex>
  GET  adsb.lol /v2/point/<lat>/<lon>/<nm> and /v2/hex/<hex>
  GET  OpenSky /api/states/all (passing on the Worker's bearer token)
  POST OpenSky's token URL (the client-credentials form the Worker sends, up to 2 KB)
No redirects are followed, nothing is stored or logged (not even the URLs), and no secret is kept but the shared key,
which systemd hands over as the credential relay-key (deploy/install-relay.sh).
"""
import hmac
import os
import re
import sys
import threading
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

NUM = r"-?\d{1,3}(?:\.\d{1,6})?"
HEX = r"~?[0-9a-f]{6}"
GETS = [re.compile(p) for p in (
    rf"https://opendata\.adsb\.fi/api/v3/lat/{NUM}/lon/{NUM}/dist/\d{{1,3}}",
    rf"https://opendata\.adsb\.fi/api/v2/hex/{HEX}",
    rf"https://api\.adsb\.lol/v2/point/{NUM}/{NUM}/\d{{1,3}}",
    rf"https://api\.adsb\.lol/v2/hex/{HEX}",
    r"https://opensky-network\.org/api/states/all",
)]
TOKEN_URL = "https://auth.opensky-network.org/auth/realms/opensky-network/protocol/openid-connect/token"
BEARER = re.compile(r"Bearer [A-Za-z0-9._~+/=-]{1,4000}")
MAX_BODY = 64 << 20
PASS = ("Content-Type", "Content-Encoding", "X-Rate-Limit-Retry-After-Seconds", "Retry-After",
        "X-RateLimit-Limit", "X-RateLimit-Remaining", "X-RateLimit-Reset")
SLOTS = threading.BoundedSemaphore(16)


def credential(name):
    d = os.environ.get("CREDENTIALS_DIRECTORY")
    if d:
        try:
            with open(os.path.join(d, name), encoding="utf-8") as f:
                return f.read().strip()
        except OSError:
            pass
    return os.environ.get(name.upper().replace("-", "_"), "").strip()


KEY = credential("relay-key").encode()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


class Handler(BaseHTTPRequestHandler):
    server_version = "relay"
    sys_version = ""
    timeout = 15

    def log_message(self, *a):      # nothing is logged
        pass

    def send(self, code, body=b"", headers=()):
        self.send_response(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def target(self):
        """the upstream URL, if the key is right and the URL is one of the allowed shapes for this method; else None"""
        if not KEY or not hmac.compare_digest(self.headers.get("X-Relay-Key", "").encode(), KEY):
            return None
        parts = urlsplit(self.path)
        u = parse_qs(parts.query).get("u", [""])
        if parts.path != "/" or len(u) != 1:
            return None
        u = u[0]
        if self.command == "GET":
            return u if any(p.fullmatch(u) for p in GETS) else None
        return u if u == TOKEN_URL else None

    def relay(self, data=None):
        url = self.target()
        if url is None:
            return self.send(404)
        headers = {"User-Agent": "livescope/1 (livescope.kyleboas.com)", "Accept": "application/json", "Accept-Encoding": "gzip"}
        auth = self.headers.get("Authorization", "")
        if data is None and url.startswith("https://opensky-network.org/") and BEARER.fullmatch(auth):
            headers["Authorization"] = auth
        if data is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        if not SLOTS.acquire(blocking=False):
            return self.send(503)
        try:
            try:
                r = OPENER.open(urllib.request.Request(url, data=data, headers=headers), timeout=30)
            except urllib.error.HTTPError as e:
                r = e
            with r:
                body = r.read(MAX_BODY + 1)
                if len(body) > MAX_BODY:
                    return self.send(502)
                self.send(r.status, body, [(k, r.headers[k]) for k in PASS if r.headers.get(k)])
        except Exception:  # noqa: BLE001 - the upstream didn't answer: the Worker tries the next source or later
            self.send(504)
        finally:
            SLOTS.release()

    def do_GET(self):
        self.relay()

    def do_POST(self):
        n = self.headers.get("Content-Length", "")
        if not n.isdigit() or int(n) > 2048 or self.headers.get("Content-Type", "") != "application/x-www-form-urlencoded":
            return self.send(404)
        self.relay(self.rfile.read(int(n)))

    def do_HEAD(self):
        self.send(405)

    do_PUT = do_DELETE = do_PATCH = do_OPTIONS = do_HEAD


def main():
    if len(KEY) < 32:
        sys.exit("relay: no relay-key credential (32+ characters); see deploy/install-relay.sh")
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8804
    srv = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    srv.daemon_threads = True
    print(f"relay: listening on 127.0.0.1:{port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
