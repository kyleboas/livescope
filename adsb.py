"""Real-world traffic for livescope: public ADS-B aggregators (readsb JSON, at most 250 nm around a
point, from FlyItalyADSB, else adsb.lol), cached per area so everyone looking at the same place shares one
upstream request; OpenSky's worldwide snapshot with ocean estimates (along the day's North Atlantic Tracks
where they fit); callsign routes (Virtual Radar Server's standing data, else adsbdb.com); and adsbdb.com aircraft owners.
(ATIS and METARs come from scope.weather.)
"""
import calendar
import gzip
import json
import math
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from scope.aircraft import Lookup
from scope.core import R_NM, gc_brg, gc_dest, gc_nm

MAX_NM = 250
FRESH_S = 5.0          # an area's traffic is refetched at most this often
GAP_S = 0.4            # and upstream requests are spaced at least this far apart overall
STALE_S = 30.0         # an area asked within this long is answered at once from its last answer while it's refetched
SOON_S = 0.3           # a new area whose first feed can't be asked this soon is asked of its stand-in instead (Feed.standin)
WAIT_S = 6.0           # the longest an ask waits for a fetch (about one feed's timeout): then it gets what there is
EMERG = ("7500", "7600", "7700")
OWNER_URL = "https://api.adsbdb.com/v0/aircraft/{}"
HEX_RE = re.compile(r"~?[0-9a-f]{6}")
DB_KEYS = ("desc", "ownOp", "year")      # the aircraft card's database fields: a feed record may carry them, else adsbdb.com


def credential(name):
    """A secret from a systemd credential file (LoadCredential=<name>, see deploy/), else the environment
    variable of the same name (opensky-client-id -> OPENSKY_CLIENT_ID)."""
    d = os.environ.get("CREDENTIALS_DIRECTORY")
    if d:
        try:
            with open(os.path.join(d, name), encoding="utf-8") as f:
                return f.read().strip()
        except OSError:
            pass
    return os.environ.get(name.upper().replace("-", "_"), "").strip()


class Feed:
    """One ADS-B aggregator and its request budget: at most `per_min` requests in any minute, of which refetches of
    areas already on screen may use `refetch` (the rest is kept for new areas and aircraft cards). Refetches slow down
    while the month's use runs ahead of its quota (FlyItalyADSB says both in each answer's X-FIA- headers), and a feed
    that answers 429 is left alone until its Retry-After."""

    def __init__(self, name, area, hexurl, per_min, refetch, headers=None, gap=0.0, standin=False):
        self.gap, self.slot = gap, -1e9     # seconds between its requests, and when the next may go (monotonic)
        self.standin = standin     # may answer a new area while the first feed is only waiting its turn
        self.name, self.area, self.hexurl = name, area, hexurl
        self.per_min, self.refetch = per_min, refetch
        self.headers = {"User-Agent": "livescope/1", **(headers or {})}
        self.lock = threading.Lock()
        self.sent = []             # monotonic times of the last minute's requests
        self.until = -1e9          # paused until (monotonic)
        self.ahead = False         # this month's use is ahead of its quota

    def take(self, refetch=False):
        """book one request; False when the feed is paused or its budget is spent for now"""
        with self.lock:
            now = time.monotonic()
            self.sent = [t for t in self.sent if now - t < 60]
            most = (self.refetch // 4 if self.ahead else self.refetch) if refetch else self.per_min
            if now < self.until or len(self.sent) >= most:
                return False
            self.sent.append(now)
            return True

    def month(self, headers):
        try:
            used, quota = int(headers["X-FIA-Used-Month"]), int(headers["X-FIA-Quota-Month"])
        except (KeyError, TypeError, ValueError):
            return
        d = time.gmtime()
        gone = (d.tm_mday - 1 + d.tm_hour / 24) / calendar.monthrange(d.tm_year, d.tm_mon)[1]
        self.ahead = used > quota * min(0.98, gone + 0.1)          # a tenth of the month's quota in hand

    def ask(self, url, timeout=5):
        """(records, feed time) from one of this feed's URLs"""
        with self.lock:
            at = max(time.monotonic(), self.slot)
            self.slot = at + self.gap
        time.sleep(max(0.0, at - time.monotonic()))
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=self.headers), timeout=timeout) as r:
                self.month(r.headers)
                d = json.load(r)
        except urllib.error.HTTPError as e:
            pause = 0
            if e.code == 429:
                retry = (e.headers.get("Retry-After") or e.headers.get("X-RateLimit-Reset") or "").strip()
                pause = min(86400, max(5, int(retry))) if retry.isdigit() else 60
            elif e.code in (401, 403):                             # a bad key, or refused: try again in 10 minutes
                pause = 600
            if pause:
                self.until = time.monotonic() + pause
                print(f"livescope: {self.name} answered HTTP {e.code}, left alone for {pause} s", file=sys.stderr, flush=True)
            raise
        now = d.get("now") or time.time()
        return d.get("ac") or d.get("aircraft") or [], now / 1000 if now > 1e11 else now      # ms or s


def feeds():
    """the feeds in the order they're asked: adsb.fi (a request a second; personal, non-commercial use only, so the site is
    private), then, for when it's down, FlyItalyADSB when there's a key for it (30 requests a minute and 300,000 a month on
    its free plan; most aircraft on the ground come without speed and heading), then adsb.lol (500 a day without a key)"""
    key, base = credential("flyitalyadsb-key"), "https://opendata.adsb.fi/api"
    out = [Feed("adsb.fi", base + "/v3/lat/{lat}/lon/{lon}/dist/{nm}", base + "/v2/hex/{}", 50, 45, gap=1.1)]
    if key:
        base = "https://api.flyitalyadsb.com/api/aircraft/v2"
        out.append(Feed("FlyItalyADSB", base + "/lat/{lat}/lon/{lon}/dist/{nm}", base + "/hex/{}", 28, 22, {"X-Api-Key": key}, standin=True))
    out.append(Feed("adsb.lol", "https://api.adsb.lol/v2/point/{lat}/{lon}/{nm}", "https://api.adsb.lol/v2/hex/{}", 30, 30))
    return out


AREAS = ((15, 0.05), (30, 0.1), (60, 0.2), (90, 0.25), (120, 0.4), (180, 0.5), (MAX_NM, 1.0))   # radius nm, grid step °
# (scope's page asks on this grid, its LIVE_GRID, so its asks repeat and Cloudflare can answer most of them)


def area_key(lat, lon, nm):
    nm, step = next(a for a in AREAS if nm <= a[0] or a[0] == MAX_NM)
    lat = max(-89.0, min(89.0, round(lat / step) * step))
    lon = (round(lon / step) * step + 540) % 360 - 180
    return round(lat, 3), round(lon, 3), nm


def pointing(a):
    """the direction to draw an aircraft in, or None when the feed gives none: its track, but stopped (2 kt or less, where
    the page doesn't move it on either) its heading. Many parked aircraft send neither"""
    trk, head = a.get("track"), a.get("true_heading")
    return head if head is not None and (trk is None or round(a.get("gs") or 0) <= 2) else trk


def convert(a, now, lat0, lon0):
    lat, lon = a.get("lat"), a.get("lon")
    if lat is None or lon is None or (a.get("seen_pos") or 0) > 60:
        return None
    ground = a.get("alt_baro") == "ground"
    alt = a.get("alt_geom", 0) if ground else a.get("alt_baro", a.get("alt_geom"))
    if not isinstance(alt, (int, float)):
        alt = 0 if ground else None
    if alt is None:
        return None
    sq = a.get("squawk") or ""
    em = a.get("emergency") or "none"
    emer = sq if sq in EMERG else (em.upper() if em != "none" else "")
    hexid = (a.get("hex") or "").lower()
    hdg = pointing(a)
    cs = (a.get("flight") or "").strip() or a.get("r") or hexid.upper()
    return {"id": hexid or cs, "cs": cs, "hex": hexid, "lat": round(lat, 5), "lon": round(lon, 5), "alt": int(alt),
            "gs": round(a.get("gs") or 0), "hdg": round(hdg or 0, 1), **({"nohdg": 1} if hdg is None else {}),
            "vs": int(a.get("baro_rate", a.get("geom_rate", 0)) or 0), "type": a.get("t") or "", "reg": a.get("r") or "",
            "sq": sq, "air": not ground, "ground": ground, "emer": emer, "cat": a.get("category") or "",
            "ts": round(now - (a.get("seen_pos") or 0), 2), "dist": round(gc_nm(lat0, lon0, lat, lon), 1)}


class Traffic:
    def __init__(self, routes=None):
        self.routes = routes       # told where aircraft are, to pick each one's leg
        self.feeds = feeds()
        self.lock = threading.Lock()
        self.cache = {}            # key -> (monotonic time, state)
        self.inflight = {}         # key -> Event, set when that area's fetch is done
        self.last = -1e9
        self.raw = {}              # hex -> (feed time, feed name, the feed's whole record): for one aircraft's card
        self.db = {}               # hex -> (time, {desc, ownOp, year}) looked up on adsbdb.com
        self.db_lock, self.db_last = threading.Lock(), -1e9
        self.lookup = Lookup()

    def fetch(self, lat, lon, nm):
        """a new area's traffic, from the first feed that answers. Several asked at once (a split scope opening) don't queue
        for adsb.fi's request a second: FlyItalyADSB answers those, and adsb.fi's own answer follows with the refetch"""
        feeds = self.feeds
        if feeds[0].slot - time.monotonic() > SOON_S and len(feeds) > 1 and feeds[1].standin and not feeds[1].ahead:
            feeds = [feeds[1], feeds[0], *feeds[2:]]
        for f in feeds:
            if not f.take():
                continue
            try:
                return f.name, *f.ask(f.area.format(lat=lat, lon=lon, nm=nm))
            except Exception:  # noqa: BLE001 - try the next feed
                continue
        return None, None, None

    def refetch(self, lat, lon, nm):
        """fetch() for an area answered lately. While the first feed is only pacing itself, the area keeps its last
        answer (("", None, None)): the backup's small daily budget is for when the first one is down"""
        f = self.feeds[0]
        if time.monotonic() < f.until:
            return self.fetch(lat, lon, nm)
        if not f.take(refetch=True):
            return "", None, None
        try:
            return f.name, *f.ask(f.area.format(lat=lat, lon=lon, nm=nm))
        except Exception:  # noqa: BLE001 - try the others
            for f in self.feeds[1:]:
                if f.take():
                    try:
                        return f.name, *f.ask(f.area.format(lat=lat, lon=lon, nm=nm))
                    except Exception:  # noqa: BLE001
                        continue
        return None, None, None

    def get(self, lat, lon, nm):
        """an area's traffic. The lock is held only to look at the cache and book an upstream slot, and the feeds
        are asked in the background, so an area asked lately (within STALE_S) is answered at once from its last
        answer whatever the feeds are doing, and a new one (or one gone stale) waits WAIT_S at most for its fetch"""
        key = area_key(lat, lon, nm)
        with self.lock:
            hit = self.cache.get(key)
            age = time.monotonic() - hit[0] if hit else 1e9
            if age < FRESH_S:
                return hit[1]
            busy = self.inflight.get(key)
            if busy is None:
                wait = self.last + GAP_S - time.monotonic()
                if wait > 0 and age < STALE_S:                   # no upstream slot free: a later ask refetches it
                    return hit[1]
                self.last = time.monotonic() + max(0.0, wait)    # this area's upstream slot
                busy = self.inflight[key] = threading.Event()
                threading.Thread(target=self.refresh, args=(key, max(0.0, wait), busy, age < STALE_S), daemon=True).start()
            if age < STALE_S:
                return hit[1]
        busy.wait(WAIT_S)                                        # new (or stale): wait for the fetch, a while
        hit = self.cache.get(key)
        return hit[1] if hit else {"ok": False, "aircraft": [], "t": time.time(), "src": None}

    def refresh(self, key, wait, busy, again=False):
        """fetch an area into the cache (its booked slot first), in the background: whoever asked doesn't wait on it"""
        try:
            time.sleep(wait)
            src, acs, now = (self.refetch if again else self.fetch)(*key)
            if src == "":                                        # no budget for it just now: a later ask refetches it
                return
            if acs is None:
                with self.lock:
                    hit = self.cache.get(key)
                st = {**(hit[1] if hit else {"aircraft": [], "t": time.time(), "src": None}), "ok": False}
            else:
                seen = {}
                for o in (convert(a, now, key[0], key[1]) for a in acs):
                    if o and (o["id"] not in seen or o["ts"] > seen[o["id"]]["ts"]):
                        seen[o["id"]] = o
                if self.routes:
                    self.routes.note((o["cs"], o["lat"], o["lon"], o["hdg"], o["alt"], o["vs"]) for o in seen.values() if o["air"])
                st = {"ok": True, "t": now, "src": src, "center": [key[0], key[1]], "nm": key[2], "aircraft": list(seen.values())}
            with self.lock:
                if acs is not None:
                    self.keep_raw(src, acs, now)
                self.cache[key] = (time.monotonic(), st)
                if len(self.cache) > 64:
                    for k in sorted(self.cache, key=lambda k: self.cache[k][0])[:16]:
                        del self.cache[k]
        except Exception as e:  # noqa: BLE001 - the next ask tries again
            print("livescope: traffic:", type(e).__name__, e, file=sys.stderr, flush=True)
        finally:
            with self.lock:
                self.inflight.pop(key, None)
            busy.set()

    def keep_raw(self, src, acs, now):
        for a in acs:
            hx = (a.get("hex") or "").lower()
            t = now - (a.get("seen") or 0)
            old = self.raw.get(hx)
            if hx and (not old or t >= old[0]):
                self.raw[hx] = (t, src, a)
            if all(a.get(k) for k in DB_KEYS[1:]):
                self.db[hx] = (time.time(), {k: a[k] for k in DB_KEYS if a.get(k)})
        if len(self.raw) > 30000:
            cut = time.time() - 300
            self.raw = {k: v for k, v in self.raw.items() if v[0] > cut}
        if len(self.db) > 30000:
            self.db.clear()

    def get_json(self, url, timeout=5):
        req = urllib.request.Request(url, headers={"User-Agent": "livescope/1"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.load(r)

    def by_hex(self, hx):
        """(feed time, feed name, record) for one aircraft straight from a feed, or None"""
        for f in self.feeds:
            if not f.take():
                continue
            try:
                acs, now = f.ask(f.hexurl.format(urllib.parse.quote(hx)))
            except Exception:  # noqa: BLE001 - try the next feed
                continue
            for a in acs:
                if (a.get("hex") or "").lower() == hx:
                    return now - (a.get("seen") or 0), f.name, a
            return None
        return None

    def owner(self, hx, rec):
        """desc and ownOp from adsbdb.com's aircraft database (a second at most between lookups),
        looked up in the background so the card doesn't wait for it: it fills in on the page's next ask"""
        if all(rec.get(k) for k in DB_KEYS[1:]):
            return {k: rec[k] for k in DB_KEYS if rec.get(k)}
        if hx.startswith("~"):                           # no ICAO address: nothing to look up
            return {}
        hit = self.db.get(hx)
        if hit and (hit[1] is None or time.time() - hit[0] < (86400 if hit[1] else 600)):
            return hit[1] or {}
        self.db[hx] = (time.time(), None)                # asking

        def ask():
            with self.db_lock:
                time.sleep(max(0.0, self.db_last + 1.1 - time.monotonic()))
                self.db_last = time.monotonic()
                try:
                    got = self.get_json(OWNER_URL.format(urllib.parse.quote(hx)))
                except Exception:  # noqa: BLE001 - unknown (404) or no answer: asked again in 10 minutes
                    got = {}
            self.db[hx] = (time.time(), adsbdb_owner(got))
        threading.Thread(target=ask, daemon=True).start()
        return {}

    def detail(self, s):
        """/api/live/aircraft?hex=: everything the feed says about one aircraft, for its card"""
        hx = s("hex", 7).lower()
        if not HEX_RE.fullmatch(hx):
            return {"ok": False, "error": "bad hex"}
        hit = self.raw.get(hx)
        if not hit or time.time() - hit[0] > 20:         # not in anyone's area lately: ask a feed for it
            got = self.by_hex(hx)
            if got:
                self.raw[hx] = hit = got
        if not hit:
            return {"ok": False, "hex": hx}
        t, src, a = hit
        ac = {k: v for k, v in a.items() if k not in ("dst", "dir", "lat", "lon", "desc", "ownOp", "year")}
        c = self.lookup.country(hx.lstrip("~")) if not hx.startswith("~") else None
        return {"ok": True, "hex": hx, "t": round(t, 1), "src": src, "ac": ac, "db": self.owner(hx, a),
                "country": c, "typeinfo": self.lookup.type(a.get("t"))}



def adsbdb_owner(d):
    """{desc, ownOp} from an adsbdb.com /v0/aircraft answer"""
    a = (d.get("response") or {}).get("aircraft") if isinstance(d.get("response"), dict) else None
    if not a:
        return {}
    desc = " ".join(x for x in (a.get("manufacturer"), a.get("type")) if x)
    return {k: v for k, v in (("desc", desc), ("ownOp", a.get("registered_owner") or "")) if v}


class World:
    """Every aircraft on Earth (airborne and on the ground) for the zoomed-out globe, from OpenSky's /states/all (the free ADS-B
    feeds above only answer for 250 nm around a point). Anonymous use allows ~100 snapshots a day, so one
    every 15 minutes; with a free OpenSky API client (opensky-client-id / opensky-client-secret from agent-secrets
    via deploy/install-service.sh, or OPENSKY_CLIENT_ID / OPENSKY_CLIENT_SECRET in the environment) one every 90 s. Fetched only while someone is looking, shared by everyone.
    The last good snapshot is kept in the service's state directory ($STATE_DIRECTORY/world.json.gz) and read back on
    start, so a restart (each deploy) still has the world to show while OpenSky is rate-limiting (HTTP 429). So are the
    aircraft being estimated over the oceans (world-lost.json.gz), which otherwise only come back as aircraft newly
    leave coverage, hours after a restart."""
    KEEP_S = 12 * 3600     # an older saved snapshot isn't worth showing
    URL = "https://opensky-network.org/api/states/all"
    TOKEN_URL = "https://auth.opensky-network.org/auth/realms/opensky-network/protocol/openid-connect/token"

    def __init__(self, routes):
        self.routes = routes
        self.nat = NatTracks()
        self.lock = threading.Lock()
        self.cid, self.secret = credential("opensky-client-id") or None, credential("opensky-client-secret")
        self.every = 90 if self.cid else 900
        self.body = json.dumps({"ok": False, "t": 0, "every": self.every, "ac": []}).encode()
        self.gz = gzip.compress(self.body)
        self.next_at = 0.0
        self.busy = False
        self.prev, self.lost = {}, {}
        self.token, self.token_exp = None, 0.0
        self.err, self.auth_retry = None, 0.0     # why the last fetch failed; when to try a rejected client again
        state = (os.environ.get("STATE_DIRECTORY") or "").split(":")[0]
        self.path = os.path.join(state, "world.json.gz") if state else None
        self.lost_path = os.path.join(state, "world-lost.json.gz") if state else None
        self.load()

    def load(self):
        """The snapshot saved before the last restart, if it's recent; the next fetch waits out the rest of its interval."""
        try:
            with open(self.path, "rb") as f:
                gz = f.read()
            d = json.loads(gzip.decompress(gz))
        except (OSError, TypeError, ValueError):
            return
        age = time.time() - (d.get("t") or 0)
        if d.get("ok") and 0 <= age < self.KEEP_S:
            d["every"] = self.every
            self.body = json.dumps(d, separators=(",", ":")).encode()
            self.gz = gzip.compress(self.body, 6)
            self.prev = {r[0]: r for r in d.get("ac") or []}
            self.next_at = time.time() + max(0, self.every - age)
            try:
                with open(self.lost_path, "rb") as f:
                    lost = json.loads(gzip.decompress(f.read()))
                if isinstance(lost, dict):
                    self.lost = lost
            except (OSError, TypeError, ValueError):
                pass

    def save(self, gz):
        if not self.path:
            return
        try:
            lost = gzip.compress(json.dumps(self.lost, separators=(",", ":")).encode(), 6)
            for path, data in ((self.path, gz), (self.lost_path, lost)):
                with open(path + ".tmp", "wb") as f:
                    f.write(data)
                os.replace(path + ".tmp", path)
        except OSError as e:
            print("livescope: couldn't save the world snapshot:", e, file=sys.stderr, flush=True)

    def auth(self):
        """The OpenSky client's bearer header. If OpenSky turns the client down (a wrong id or secret), fetch
        anonymously (every 15 min) and say so in the world body's err, trying the client again hourly."""
        if not self.cid or time.time() < self.auth_retry:
            return {}
        if time.time() > self.token_exp - 60:
            data = urllib.parse.urlencode({"grant_type": "client_credentials", "client_id": self.cid, "client_secret": self.secret}).encode()
            try:
                with urllib.request.urlopen(urllib.request.Request(self.TOKEN_URL, data=data), timeout=10) as r:
                    j = json.load(r)
            except urllib.error.HTTPError as e:
                if e.code not in (400, 401, 403):
                    raise
                self.auth_retry, self.every = time.time() + 3600, 900
                self.err = f"OpenSky turned down the API client (HTTP {e.code}): check opensky-client-id and -secret"
                print("livescope:", self.err, file=sys.stderr, flush=True)
                return {}
            self.token, self.token_exp = j["access_token"], time.time() + j.get("expires_in", 1800)
            self.every = 90
        return {"Authorization": "Bearer " + self.token}

    def fetch(self):
        wait = self.every
        try:
            req = urllib.request.Request(self.URL, headers={"User-Agent": "livescope/1", **self.auth()})
            with urllib.request.urlopen(req, timeout=30) as r:
                d = json.load(r)
            t = d.get("time") or time.time()
            ac = []
            for st in d.get("states") or []:
                if st[5] is None or st[6] is None or not st[3] or t - st[3] > (600 if st[8] else 120):
                    continue
                alt = 0 if st[8] else st[7] if st[7] is not None else st[13]
                ac.append([st[0], round(st[6], 4), round(st[5], 4), round(st[10] or 0), round((st[9] or 0) * 1.94384),
                           round((alt or 0) * 3.28084 / 100), int(st[3]), (st[1] or "").strip(), 1 if st[8] else 0])
            est = self.estimate(t, ac)
            self.routes.ends(ac)                          # r[9], r[10]: where each is from and going, when known
            body = json.dumps({"ok": True, "t": t, "every": self.every, "src": "OpenSky", "ac": ac, "est": est,
                               **({"err": self.err} if self.err else {})}, separators=(",", ":")).encode()
            gz = gzip.compress(body, 6)
            with self.lock:
                self.body, self.gz = body, gz
            self.save(gz)
            if not self.auth_retry or time.time() >= self.auth_retry:
                self.err = None
        except urllib.error.HTTPError as e:
            retry = e.headers.get("X-Rate-Limit-Retry-After-Seconds") if e.headers else None
            wait = max(self.every, int(retry)) if retry and retry.isdigit() else self.every
            self.fail(f"OpenSky answered HTTP {e.code}")
        except Exception as e:  # noqa: BLE001 - try again next time round
            wait = 120
            self.fail(f"OpenSky fetch failed: {type(e).__name__}: {e}")
        with self.lock:
            self.next_at = time.time() + wait
            self.busy = False

    def fail(self, msg):
        """Keep the last good snapshot, but tag the body with why the latest fetch failed (and log it). The same
        failure again keeps the very same body and gzip objects, so their ETag (and everyone's copy) holds."""
        print("livescope:", msg, file=sys.stderr, flush=True)
        with self.lock:
            d = json.loads(self.body)
            if d.get("err") == msg:
                return
            d["err"] = msg
            self.body = json.dumps(d, separators=(",", ":")).encode()
            self.gz = gzip.compress(self.body, 6)

    def estimate(self, t, ac):
        """Aircraft that were cruising and then dropped out of every receiver's range (mostly over the oceans,
        where there's no free ADS-B), carried on at their last ground speed: along the North Atlantic Track
        they were lined up on (then to their scheduled destination, or straight on), else toward their
        scheduled destination (adsbdb route, when it fits their track), else straight on. A guess, drawn as
        such; dropped when the aircraft is seen again, reaches its destination, comes over an area with
        coverage, or after 4 hours without a route or track (an hour past a track's end; 13 with a route)."""
        seen = {r[0] for r in ac}
        cells = {}
        for r in ac:
            if not r[8]:
                k = (int(r[1] // 2), int(r[2] // 2))
                cells[k] = cells.get(k, 0) + 1
        for hx, r in self.prev.items():
            if hx not in seen and hx not in self.lost and not r[8] and r[5] >= 200 and r[4] >= 250:
                self.lost[hx] = {"cs": r[7], "lat": r[1], "lon": r[2], "trk": r[3], "gs": r[4], "alt": r[5], "ts": r[6]}
        self.prev = {r[0]: r for r in ac}
        routes = self.routes.get([v["cs"] for v in self.lost.values() if v["cs"]], background=True)
        tracks = self.nat.get()
        out = []
        for hx in list(self.lost):
            v = self.lost[hx]
            dt = t - v["ts"]
            if hx in seen or dt > 13 * 3600:
                del self.lost[hx]
                continue
            if "nat" not in v and tracks is not None:      # matched once, as it was when lost (the tracks change)
                v["nat"] = NatTracks.match(tracks, v["lat"], v["lon"], v["trk"], v["alt"], v["ts"])
            dist = v["gs"] * dt / 3600
            rt, to, nat = routes.get((v["cs"] or "").upper()), "", v.get("nat")
            dst = (rt[3], rt[4], rt[5]) if rt and rt[4] is not None and rt[5] is not None else None
            if nat:
                path = [(v["lat"], v["lon"])] + nat[1]
                end = path[-1]
                if dst and gc_nm(*end, dst[1], dst[2]) > 30 and \
                        abs((gc_brg(*end, dst[1], dst[2]) - gc_brg(*path[-2], *end) + 540) % 360 - 180) < 90:
                    path.append((dst[1], dst[2]))
                    to = f"{dst[0]} via NAT {nat[0]}"
                else:
                    to = f"NAT {nat[0]}"
                pos = along_path(path, dist)
                if pos is None:                            # past the end
                    total = sum(gc_nm(*a, *b) for a, b in zip(path, path[1:]))
                    if len(path) > len(nat[1]) + 1 or dist > total + v["gs"]:   # at its destination, or an hour on
                        del self.lost[hx]
                        continue
                    brg = gc_brg(*path[-2], *end)
                    la, lo = gc_dest(*end, brg, dist - total)
                    trk = gc_brg(la, lo, *gc_dest(*end, brg, dist - total + 10))
                elif len(path) > len(nat[1]) + 1 and pos[3] < 40:   # nearly there: it'll be seen on approach
                    del self.lost[hx]
                    continue
                else:
                    la, lo, trk = pos[:3]
            elif dst:
                left = gc_nm(v["lat"], v["lon"], dst[1], dst[2])
                if left > 150 and abs((gc_brg(v["lat"], v["lon"], dst[1], dst[2]) - v["trk"] + 540) % 360 - 180) < 50:
                    if dist >= left - 40:                # it has got there (or nearly: it'll be seen on approach)
                        del self.lost[hx]
                        continue
                    to = dst[0]
                    la, lo = gc_dest(v["lat"], v["lon"], gc_brg(v["lat"], v["lon"], dst[1], dst[2]), dist)
                    trk = gc_brg(la, lo, dst[1], dst[2])
            if not to:
                if dt > 4 * 3600:
                    del self.lost[hx]
                    continue
                la, lo = gc_dest(v["lat"], v["lon"], v["trk"], dist)
                la2, lo2 = gc_dest(v["lat"], v["lon"], v["trk"], dist + 10)
                trk = gc_brg(la, lo, la2, lo2)
            if dt > 1200 and cells.get((int(la // 2), int(lo // 2)), 0) >= 3:   # receivers there would see it
                del self.lost[hx]
                continue
            out.append([hx, round(la, 3), round(lo, 3), round(trk % 360), v["gs"], v["alt"], int(t), v["cs"], to, int(v["ts"])])
        return out

    def get(self):
        with self.lock:
            if not self.busy and time.time() >= self.next_at:
                self.busy = True
                threading.Thread(target=self.fetch, daemon=True).start()
            return self.body, self.gz


def along_path(path, nm):
    """(lat, lon, track, nm left) nm along a path of (lat, lon) points (great circles between them), or None past its end"""
    for i, (a, b) in enumerate(zip(path, path[1:])):
        seg = gc_nm(*a, *b)
        if nm <= seg:
            la, lo = gc_dest(*a, gc_brg(*a, *b), nm)
            return la, lo, gc_brg(la, lo, *b), seg - nm + sum(gc_nm(*p, *q) for p, q in zip(path[i + 1:], path[i + 2:]))
        nm -= seg
    return None


def xt_at(lat, lon, brg, plat, plon):
    """(cross-track, along-track) nm of a point from the great circle through (lat, lon) on bearing brg"""
    d = gc_nm(lat, lon, plat, plon) / R_NM
    a = math.radians(gc_brg(lat, lon, plat, plon) - brg)
    xt = math.asin(max(-1.0, min(1.0, math.sin(d) * math.sin(a))))
    at = math.acos(max(-1.0, min(1.0, math.cos(d) / max(1e-9, math.cos(xt)))))
    return xt * R_NM, (at if math.cos(a) >= 0 else -at) * R_NM


class NatTracks:
    """The North Atlantic Tracks (the day's organised routes across the North Atlantic, which most crossings fly:
    westbound in the day, eastbound at night), as published by NAV CANADA / NATS and relayed by VATSIM's natTrak.
    Only their lat/lon waypoints are kept (the oceanic part; the named fixes at the ends are on land's doorstep,
    where ADS-B sees the aircraft anyway). Fetched in the background every 30 minutes; a failed fetch keeps the
    last tracks."""
    URL = "https://nattrak.vatsim.net/api/tracks"
    EVERY, SLACK = 1800, 3600        # refetch; a track is still matched this long after it stops being valid

    def __init__(self):
        self.lock = threading.Lock()
        self.tracks, self.next_at, self.busy = None, 0.0, False

    @staticmethod
    def parse(d):
        out = []
        for tr in d if isinstance(d, list) else []:
            if not isinstance(tr, dict) or not tr.get("active"):
                continue
            pts = []
            for w in str(tr.get("last_routeing") or "").split():
                m = re.fullmatch(r"(\d{2})(\d{2})?/(\d{2,3})", w)    # 58/20 = 58N 20W, 5530/20 = 55°30'N 20W
                if m:
                    pts.append((int(m[1]) + int(m[2] or 0) / 60, -float(m[3])))
            if len(pts) < 2:
                continue
            fls = [f // 100 for f in tr.get("flight_levels") or [] if isinstance(f, int)]
            def ts(k):
                try:
                    return calendar.timegm(time.strptime(tr[k][:19], "%Y-%m-%dT%H:%M:%S"))
                except Exception:  # noqa: BLE001 - no usable time: don't limit by it
                    return None
            way = {"west": -1, "east": 1}.get(str(tr.get("direction") or "").lower())   # waypoints in flying order
            if way and (pts[-1][1] - pts[0][1]) * way < 0:
                pts.reverse()
            out.append({"id": str(tr.get("identifier") or "?"), "pts": pts, "way": way, "fl": (min(fls), max(fls)) if fls else (290, 410),
                        "from": ts("valid_from"), "to": ts("valid_to")})
        return out

    def fetch(self):
        try:
            req = urllib.request.Request(self.URL, headers={"User-Agent": "livescope/1"})
            with urllib.request.urlopen(req, timeout=15) as r:
                tracks = self.parse(json.load(r))
            with self.lock:
                self.tracks, self.next_at = tracks, time.time() + self.EVERY
        except Exception as e:  # noqa: BLE001 - keep the last tracks, try again in 5 minutes
            print(f"livescope: NAT tracks fetch failed: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
            with self.lock:
                self.next_at = time.time() + 300
        with self.lock:
            self.busy = False

    def get(self):
        """the tracks (None until the first fetch); starts a refetch in the background when due"""
        with self.lock:
            if not self.busy and time.time() >= self.next_at:
                self.busy = True
                threading.Thread(target=self.fetch, daemon=True).start()
            return self.tracks

    @staticmethod
    def match(tracks, lat, lon, trk, alt, ts):
        """(track id, its waypoints still ahead) for an aircraft lined up on a track when it was last seen (on
        it, or heading for its first waypoint within 500 nm, the way the track is flown, at one of its levels
        give or take 2000 ft), the closest such; else None."""
        best = None
        for tr in tracks:
            if tr["from"] and ts < tr["from"] - 1800 or tr["to"] and ts > tr["to"] + NatTracks.SLACK:
                continue
            if not tr["fl"][0] - 20 <= alt <= tr["fl"][1] + 20:
                continue
            for pts in (tr["pts"],) if tr.get("way") else (tr["pts"], tr["pts"][::-1]):   # no direction given: the heading picks
                i = next((i for i, p in enumerate(pts) if xt_at(lat, lon, trk, *p)[1] > 30), None)
                if i is None:
                    continue
                a, b = (pts[i - 1], pts[i]) if i else (pts[0], pts[1])
                seg = gc_brg(*a, *b)
                if abs((seg - trk + 540) % 360 - 180) > 30:
                    continue
                if i:                                    # on the track: off it by
                    off = abs(xt_at(*a, seg, lat, lon)[0])
                else:                                    # short of its start: heading for it within
                    if gc_nm(lat, lon, *pts[0]) > 500:
                        continue
                    off = abs(xt_at(lat, lon, trk, *pts[0])[0])
                if off < 40 and (best is None or off < best[0]):
                    best = (off, tr["id"], list(pts[i:]))
        return best and (best[1], best[2])


AIRLINE_CS = re.compile(r"[A-Z]{3}\d[A-Z0-9]{0,4}$")    # an airline's ICAO callsign (adsbdb has no routes for the rest)


def leg_fit(leg, p):
    """how far out of its way an aircraft at p (lat, lon, track, alt ft, vs) would be flying this leg [orig, olat, olon, dest,
    dlat, dlon]: 1 is right on it; None when it can't be on it: off to one side, flying away from its destination, too high to
    be landing there or to have just left, descending where it left or climbing where it lands (the page's tests, and more)"""
    if None in (leg[1], leg[2], leg[4], leg[5]):
        return None
    lat, lon, trk, alt, vs = p
    do, dd, tot = gc_nm(lat, lon, leg[1], leg[2]), gc_nm(lat, lon, leg[4], leg[5]), gc_nm(leg[1], leg[2], leg[4], leg[5])
    if do + dd > tot * 1.3 + 80:
        return None
    if alt > 9000 + 400 * dd or alt > 9000 + 700 * do:
        return None
    if tot > 150 and (do < dd and do < 120 and vs < -500 or dd < do and dd < 120 and vs > 500):
        return None
    if dd > 40 and do > 40 and abs((gc_brg(lat, lon, leg[4], leg[5]) - trk + 540) % 360 - 180) > 100:
        return None
    return (do + dd + 20) / (tot + 20)


class Routes:
    """Routes by callsign: the scheduled route from Virtual Radar Server's standing data (updated daily, as adsb.lol serves
    it), else from adsbdb.com. A callsign often flies several legs a day (A-B-C, A-B-A), so every leg is kept, and the one given
    is the one that fits where the aircraft is (see note()); None when none does, so a wrong route isn't passed on.
    Looked up in the background, a few a second, and kept for 6 hours (unknown callsigns for 1)."""
    VRS_URL = "https://vrs-standing-data.adsb.lol/routes/{}/{}.json"
    URL = "https://api.adsbdb.com/v0/callsign/{}"
    TTL, TTL_NONE, PER_S = 6 * 3600, 3600, 4

    def __init__(self):
        self.lock = threading.Lock()
        self.cache = {}            # callsign -> (time, [leg, ...] or None); a leg: [orig, olat, olon, dest, dlat, dlon]
        self.at = {}               # callsign -> (time, (lat, lon, track, alt ft, vs)): where it was last seen
        self.queue = []
        self.wake = threading.Event()
        threading.Thread(target=self.worker, daemon=True).start()

    def note(self, rows):
        """where aircraft are now, [(callsign, lat, lon, track, alt ft, vs), ...], for picking the leg each is on"""
        now = time.time()
        at = {cs.strip().upper(): (now, tuple(p)) for cs, *p in rows if cs}
        with self.lock:
            self.at.update(at)
            if len(self.at) > 40000:
                self.at = {k: v for k, v in self.at.items() if now - v[0] < 3600}

    def leg(self, cs, legs):
        """the leg an aircraft is on, or None when it's on none of them; its first when it hasn't been seen lately"""
        hit = self.at.get(cs)
        if not legs or not hit or time.time() - hit[0] > 6 * 3600:
            return legs[0] if legs else None
        fits = [(f, i) for i, f in enumerate(leg_fit(x, hit[1]) for x in legs) if f is not None]
        return legs[min(fits)[1]] if fits else None

    def lookup(self, cs):
        """a callsign's legs, None when it has no known route, "retry" on network trouble"""
        req = urllib.request.Request(self.VRS_URL.format(cs[:2], cs), headers={"User-Agent": "livescope/1"})
        try:
            with urllib.request.urlopen(req, timeout=6) as r:
                aps = [[a.get("icao"), a.get("lat"), a.get("lon")] for a in json.load(r).get("_airports") or []]
            legs = [a + b for a, b in zip(aps, aps[1:]) if a[0] and b[0] and a[0] != b[0]]
            if legs:
                return legs
        except urllib.error.HTTPError as e:
            if e.code != 404:
                return "retry"
        except Exception:  # noqa: BLE001 - network trouble: try again later
            return "retry"
        return self.lookup_adsbdb(cs)

    def lookup_adsbdb(self, cs):
        req = urllib.request.Request(self.URL.format(cs), headers={"User-Agent": "livescope/1"})
        try:
            with urllib.request.urlopen(req, timeout=6) as r:
                fr = (json.load(r).get("response") or {}).get("flightroute")
        except urllib.error.HTTPError as e:
            return None if e.code == 404 else "retry"
        except Exception:  # noqa: BLE001 - network trouble: try again later
            return "retry"
        if not isinstance(fr, dict):
            return None
        o, d = fr.get("origin") or {}, fr.get("destination") or {}
        if not o.get("icao_code") or not d.get("icao_code"):
            return None
        return [[o["icao_code"], o.get("latitude"), o.get("longitude"), d["icao_code"], d.get("latitude"), d.get("longitude")]]

    def worker(self):
        while True:
            self.wake.wait()
            with self.lock:
                cs = self.queue.pop(0) if self.queue else None
                if not self.queue:
                    self.wake.clear()
            if cs is None:
                continue
            r = self.lookup(cs)
            with self.lock:
                if r == "retry":
                    self.cache.pop(cs, None)
                else:
                    self.cache[cs] = (time.time(), r)
            time.sleep(1 / self.PER_S)

    def ends(self, ac):
        """The worldwide snapshot's airborne airline rows (World) get their route's origin and destination appended
        (r[9], r[10]) when it's known and the aircraft is roughly between the two (the page's fit test), so the airport's
        arrivals list has every flight going there, not only those near it. Unknown ones are looked up in the background
        (after the page's asks), so a fresh start fills in over the first half hour or so."""
        self.note((r[7], r[1], r[2], r[3], r[5] * 100, 0) for r in ac if not r[8])
        known = self.get([r[7] for r in ac if not r[8] and AIRLINE_CS.match(r[7])], background=True)
        for r in ac:
            rt = not r[8] and known.get(r[7].upper())
            if not rt or None in (rt[1], rt[2], rt[4], rt[5]):
                continue
            if gc_nm(r[1], r[2], rt[1], rt[2]) + gc_nm(r[1], r[2], rt[4], rt[5]) <= gc_nm(rt[1], rt[2], rt[4], rt[5]) * 1.3 + 80:
                r += [rt[0], rt[3]]
        return ac

    def get(self, callsigns, background=False):
        """known routes now; unknown ones are queued (a page's asks ahead of background ones) and show up on a later call"""
        now, out = time.time(), {}
        with self.lock:
            for cs in callsigns:
                cs = cs.strip().upper()
                if not cs.isalnum() or len(cs) > 8:
                    continue
                hit = self.cache.get(cs)
                if hit and hit[0] and now - hit[0] < (self.TTL if hit[1] else self.TTL_NONE):
                    out[cs] = self.leg(cs, hit[1])
                elif not (hit and hit[0] == 0):          # not already queued
                    self.cache[cs] = (0, None)
                    if background:
                        self.queue.append(cs)
                    else:
                        self.queue.insert(0, cs)
                elif not background and cs in self.queue:  # queued behind the world's background asks: a page's goes first
                    self.queue.remove(cs)
                    self.queue.insert(0, cs)
            if len(self.queue) > 3000:                    # too far behind: drop the background tail
                for cs in self.queue[3000:]:
                    self.cache.pop(cs, None)
                del self.queue[3000:]
            if self.queue:
                self.wake.set()
            if len(self.cache) > 50000:
                for k in [k for k, v in self.cache.items() if v[0] and now - v[0] > self.TTL_NONE]:
                    del self.cache[k]
        return out


