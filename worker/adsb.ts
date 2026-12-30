// adsb.py's Traffic in TypeScript: a public ADS-B aggregator (readsb JSON, at most 250 nm around a point; adsb.lol)
// for an area of the scope's grid, and one aircraft's whole record for its card. An area's answer is
// shared from each Cloudflare location's cache for 2 s (scope's `edge`), so everyone looking at the same place there
// shares one upstream request; each isolate keeps the feeds' records it has seen, for the aircraft card.
import { type Ctx, gcNm, Lookup, pyRound } from "../../scope/worker/src";
import { type RelayEnv, upstream } from "./relay";

export const MAX_NM = 250;
const SOURCES: [string, string][] = [["adsb.lol", "https://api.adsb.lol/v2/point/{lat}/{lon}/{nm}"]];
const HEX_URLS: [string, string][] = [["adsb.lol", "https://api.adsb.lol/v2/hex/{}"]];
const OWNER_URL = "https://api.adsbdb.com/v0/aircraft/";
export const HEX_RE = /^~?[0-9a-f]{6}$/;
const DB_KEYS = ["desc", "ownOp", "year"];     // the aircraft card's database fields: a feed record may carry them, else adsbdb.com
const EMERG = ["7500", "7600", "7700"];
const AREAS: [number, number][] = [[15, 0.05], [30, 0.1], [60, 0.2], [90, 0.25], [120, 0.4], [180, 0.5], [MAX_NM, 1.0]];
const UA = { "User-Agent": "livescope/1 (livescope.kyleboas.com)" };
const now = () => Date.now() / 1000;
const mod = (a: number, n: number) => ((a % n) + n) % n;
const has = (o: any, k: string) => o != null && Object.hasOwn(o, k);
const pyStr = (x: number) => (Number.isInteger(x) ? x.toFixed(1) : String(x));   // str(float), as adsb.py put it in the URL

type Raw = Record<string, any>;
type Hit = [number, string, Raw];              // feed time, feed name, the feed's whole record

export function areaKey(lat: number, lon: number, nm: number): [number, number, number] {
  const [n, step] = AREAS.find(a => nm <= a[0] || a[0] === MAX_NM)!;
  const la = Math.max(-89, Math.min(89, pyRound(lat / step) * step));
  const lo = mod(pyRound(lon / step) * step + 540, 360) - 180;
  return [pyRound(la, 3), pyRound(lo, 3), n];
}

export function convert(a: Raw, t: number, lat0: number, lon0: number): Raw | null {
  const lat = a.lat, lon = a.lon;
  if (lat == null || lon == null || (a.seen_pos || 0) > 60) return null;
  const ground = a.alt_baro === "ground";
  let alt = ground ? (has(a, "alt_geom") ? a.alt_geom : 0) : has(a, "alt_baro") ? a.alt_baro : a.alt_geom;
  if (typeof alt !== "number") alt = ground ? 0 : null;
  if (alt == null) return null;
  const sq = a.squawk || "", em = a.emergency || "none";
  const emer = EMERG.includes(sq) ? sq : em !== "none" ? String(em).toUpperCase() : "";
  const hex = String(a.hex || "").toLowerCase();
  const cs = String(a.flight || "").trim() || a.r || hex.toUpperCase();
  const hdg = (has(a, "track") ? a.track : has(a, "true_heading") ? a.true_heading : 0) || 0;
  const vs = (has(a, "baro_rate") ? a.baro_rate : has(a, "geom_rate") ? a.geom_rate : 0) || 0;
  return {
    id: hex || cs, cs, hex, lat: pyRound(lat, 5), lon: pyRound(lon, 5), alt: Math.trunc(alt),
    gs: pyRound(a.gs || 0), hdg: pyRound(hdg, 1), vs: Math.trunc(vs), type: a.t || "", reg: a.r || "",
    sq, air: !ground, ground, emer, cat: a.category || "",
    ts: pyRound(t - (a.seen_pos || 0), 2), dist: pyRound(gcNm(lat0, lon0, lat, lon), 1),
  };
}

async function getJson(env: RelayEnv | undefined, url: string, ms = 5000): Promise<any> {
  const r = await upstream(env, url, { headers: UA, signal: AbortSignal.timeout(ms) });
  if (!r.ok) throw new Error("HTTP " + r.status);
  return r.json();
}

const feedTime = (d: any) => { const t = d.now || now(); return t > 1e11 ? t / 1000 : t; };   // ms (adsb.lol) or s

export class Traffic {
  private last = new Map<string, Raw>();      // area -> its last good answer, for when the feeds fail
  private raw = new Map<string, Hit>();       // hex -> the feed's latest record, for one aircraft's card
  private db = new Map<string, [number, Raw | null]>();   // hex -> {desc, ownOp, year} (null: being asked)
  private dbNext = Promise.resolve();          // adsbdb.com lookups, one at a time, 1.1 s apart
  private dbLast = 0;
  private lookup?: Lookup;

  constructor(private env?: RelayEnv) {}

  async get(lat: number, lon: number, nm: number): Promise<Raw> {
    const key = areaKey(lat, lon, nm);
    const k = key.join(","), errs: string[] = [];
    for (const [name, url] of SOURCES) {
      try {
        const d = await getJson(this.env, url.replace("{lat}", pyStr(key[0])).replace("{lon}", pyStr(key[1])).replace("{nm}", String(key[2])));
        const t = feedTime(d), acs: Raw[] = d.ac || d.aircraft || [];
        const seen = new Map<string, Raw>();
        for (const a of acs) {
          const o = convert(a, t, key[0], key[1]);
          if (o && (!seen.has(o.id) || o.ts > seen.get(o.id)!.ts)) seen.set(o.id, o);
        }
        this.keepRaw(name, acs, t);
        const st = { ok: true, t, src: name, center: [key[0], key[1]], nm: key[2], aircraft: [...seen.values()] };
        this.last.delete(k);
        this.last.set(k, st);
        if (this.last.size > 64) this.last.delete(this.last.keys().next().value!);
        return st;
      } catch (e) {
        errs.push(`${name}: ${e instanceof Error ? e.message : String(e)}`.slice(0, 120));
        continue;                                // the next feed
      }
    }
    const old = this.last.get(k);
    return { ...(old || { aircraft: [], t: now(), src: null }), ok: false, err: errs.join("; ") };
  }

  private keepRaw(src: string, acs: Raw[], t: number) {
    for (const a of acs) {
      const hx = String(a.hex || "").toLowerCase(), at = t - (a.seen || 0), old = this.raw.get(hx);
      if (hx && (!old || at >= old[0])) this.raw.set(hx, [at, src, a]);
      if (DB_KEYS.slice(1).every(k => a[k])) this.db.set(hx, [now(), pick(a)]);
    }
    if (this.raw.size > 30000) { const cut = now() - 300; for (const [k, v] of this.raw) if (v[0] <= cut) this.raw.delete(k); }
    if (this.db.size > 30000) this.db.clear();
  }

  /** [feed time, feed name, record] for one aircraft straight from a feed, or null */
  private async byHex(hx: string, sources = HEX_URLS): Promise<Hit | null> {
    for (const [name, url] of sources) {
      let d: any;
      try { d = await getJson(this.env, url.replace("{}", encodeURIComponent(hx))); } catch { continue; }
      const t = feedTime(d);
      for (const a of d.ac || d.aircraft || []) if (String(a.hex || "").toLowerCase() === hx) return [t - (a.seen || 0), name, a];
      return null;
    }
    return null;
  }

  /** desc and ownOp from adsbdb.com's aircraft database, looked up after answering (a second at most between
   *  lookups), so the card doesn't wait for it: it fills in on the page's next ask. Kept a day in this location's cache. */
  private async owner(c: Ctx, hx: string, rec: Raw): Promise<Raw> {
    if (DB_KEYS.slice(1).every(k => rec[k])) return pick(rec);
    if (hx.startsWith("~")) return {};             // no ICAO address: nothing to look up
    const hit = this.db.get(hx);
    if (hit && (hit[1] === null || now() - hit[0] < (Object.keys(hit[1]).length ? 86400 : 600))) return hit[1] || {};
    const key = new Request("https://cache.livescope/owner/" + hx);
    const kept = await caches.default.match(key);
    if (kept) { const d = await kept.json<Raw>(); this.db.set(hx, [now(), d]); return d; }
    this.db.set(hx, [now(), null]);                // asking
    const ask = this.dbNext.then(async () => {
      await new Promise(r => setTimeout(r, Math.max(0, this.dbLast + 1100 - Date.now())));
      this.dbLast = Date.now();
      const d = await getJson(undefined, OWNER_URL + encodeURIComponent(hx)).then(adsbdbOwner, () => ({}));   // 404: unknown
      this.db.set(hx, [now(), d]);
      await caches.default.put(key, new Response(JSON.stringify(d), { headers: { "cache-control": `max-age=${Object.keys(d).length ? 86400 : 600}` } }));
    }).catch(() => { this.db.delete(hx); });
    this.dbNext = ask;
    c.ctx.waitUntil(ask);
    return {};
  }

  /** /api/live/aircraft?hex=: everything the feed says about one aircraft, for its card */
  async detail(c: Ctx, hexArg: string): Promise<Raw> {
    const hx = hexArg.toLowerCase();
    if (!HEX_RE.test(hx)) return { ok: false, error: "bad hex" };
    let hit = this.raw.get(hx);
    if (!hit || now() - hit[0] > 20) {             // not in an area this isolate fetched lately: ask a feed for it
      const got = await this.byHex(hx);
      if (got) this.raw.set(hx, (hit = got));
    }
    if (!hit) return { ok: false, hex: hx };
    const [t, src, a] = hit;
    const ac: Raw = {};
    for (const [k, v] of Object.entries(a)) if (!["dst", "dir", "lat", "lon", "desc", "ownOp", "year"].includes(k)) ac[k] = v;
    this.lookup ??= new Lookup(c.data);
    const [db, country, typeinfo] = await Promise.all([
      this.owner(c, hx, a), hx.startsWith("~") ? null : this.lookup.country(hx), this.lookup.type(a.t),
    ]);
    return { ok: true, hex: hx, t: pyRound(t, 1), src, ac, db, country, typeinfo };
  }
}

/** {desc, ownOp} from an adsbdb.com /v0/aircraft answer */
function adsbdbOwner(d: any): Raw {
  const a = d?.response?.aircraft;
  if (!a || typeof a !== "object") return {};
  const o: Raw = {}, desc = [a.manufacturer, a.type].filter(Boolean).join(" ");
  if (desc) o.desc = desc;
  if (a.registered_owner) o.ownOp = a.registered_owner;
  return o;
}

function pick(a: Raw): Raw {
  const o: Raw = {};
  for (const k of DB_KEYS) if (a[k]) o[k] = a[k];
  return o;
}
