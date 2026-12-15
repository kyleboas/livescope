"""The past two days of the world: the server records OpenSky's worldwide snapshot all the time (every 90 s with an
OpenSky API client, else every 15 min), keeping the last ROLL_H hours, for flight history (history.py) and the
departures and arrivals boards (board.py). Nothing here is served to the page directly.

On disk, in livedata/timelapse/ (or $LIVESCOPE_TIMELAPSE_DIR; the name is kept so the data already there carries on):
recent.json (when the recording's first and last snapshots are) and recent/<hour>.ndjson.gz, one line per snapshot,
each appended as its own gzip member: [t, ac, est] in OpenSky's compact form (see adsb.World: ac [hex, lat, lon, trk,
gs, alt/100, ts, cs, gnd]). Anything else left there by the old timelapses (recordings of areas) is deleted at start.
"""
import gzip
import json
import os
import shutil
import threading
import time
import zlib

from scope.core import HERE

ROLL_ID, ROLL_H = "recent", 48   # the recording's name on disk, and how many hours back it keeps
KEEP = {ROLL_ID, ROLL_ID + ".json", ROLL_ID + "-index", "recent-moves"}   # history's index and board's moves live here too


def first_line(path):
    """the first complete gzip member of a file of them"""
    try:
        raw = open(path, "rb").read()
        z = zlib.decompressobj(31)
        data = z.decompress(raw)
        return data.split(b"\n", 1)[0] if z.eof else b""
    except (OSError, zlib.error):
        return b""


class Recent:
    def __init__(self, world):
        self.world = world
        self.wbody = None
        self.dir = os.environ.get("LIVESCOPE_TIMELAPSE_DIR") or os.path.join(HERE, "livedata", "timelapse")
        os.makedirs(self.dir, exist_ok=True)
        for f in os.listdir(self.dir):               # the old timelapses' recordings of areas
            if f not in KEEP:
                p = os.path.join(self.dir, f)
                shutil.rmtree(p, ignore_errors=True) if os.path.isdir(p) else os.remove(p)
        try:
            self.rec = json.load(open(os.path.join(self.dir, ROLL_ID + ".json"), encoding="utf-8"))
        except (OSError, ValueError):
            self.rec = {"id": ROLL_ID, "first": None, "last": 0, "n": 0}
        self.lock = threading.Lock()
        threading.Thread(target=self.worker, daemon=True).start()

    def save(self):
        p = os.path.join(self.dir, ROLL_ID + ".json")
        with open(p + ".tmp", "w", encoding="utf-8") as f:
            json.dump(self.rec, f)
        os.replace(p + ".tmp", p)

    def worker(self):
        rolled = 0
        while True:
            t0 = time.time()
            try:
                if t0 - rolled > 600:
                    rolled = t0
                    self.roll(t0)
                self.snap()
            except Exception as e:  # noqa: BLE001 - one bad snapshot mustn't stop the recorder
                print("livescope: world recording:", type(e).__name__, e, flush=True)
            time.sleep(max(0.5, 5 - (time.time() - t0)))

    def snap(self):
        body, _ = self.world.get()                   # keeps OpenSky's snapshot coming with nobody looking
        if body is self.wbody:
            return
        self.wbody, w = body, json.loads(body)
        if not w.get("ok"):
            return
        t = round(w["t"], 1)
        if t <= self.rec.get("last", 0):
            return
        line = json.dumps([t, w["ac"], w.get("est") or []], separators=(",", ":")) + "\n"
        d = os.path.join(self.dir, ROLL_ID)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, f"{int(t // 3600)}.ndjson.gz"), "ab") as f:
            f.write(gzip.compress(line.encode(), 6))
        with self.lock:
            self.rec["first"] = self.rec.get("first") or t
            self.rec["last"] = t
            self.rec["n"] = self.rec.get("n", 0) + 1
            self.save()

    def roll(self, now):
        """Drop the hours older than ROLL_H."""
        d = os.path.join(self.dir, ROLL_ID)
        if not os.path.isdir(d):
            return
        cut = int((now - ROLL_H * 3600) // 3600)
        kept = []
        for f in os.listdir(d):
            if f.endswith(".ndjson.gz"):
                if int(f.split(".")[0]) < cut:
                    os.remove(os.path.join(d, f))
                else:
                    kept.append(int(f.split(".")[0]))
        if kept and self.rec.get("first") and self.rec["first"] < min(kept) * 3600:
            line = first_line(os.path.join(d, f"{min(kept)}.ndjson.gz"))
            if line:
                with self.lock:
                    self.rec["first"] = float(line[1:line.index(b",")])
                    self.save()
