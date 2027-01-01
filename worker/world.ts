// adsb.py's World, NatTracks and Routes in TypeScript, run in one Durable Object (LiveWorld) so there is one OpenSky
// snapshot, one set of aircraft estimated over the oceans and one budget of route lookups for everyone, as on a server.
//
// World: every aircraft on Earth from OpenSky's /states/all, fetched only while someone is looking: every 90 s with a
// free OpenSky API client (OPENSKY_CLIENT_ID / OPENSKY_CLIENT_SECRET, Worker secrets), else every 15 min. The last
// good snapshot and the aircraft being estimated are kept in the object's storage (gzipped), so a fresh start still
// has the world to show while OpenSky is rate-limiting, and carries the estimates on.
import { DurableObject } from "cloudflare:workers";
import { gcBrg, gcDest, gcNm, pyRound, R_NM } from "../../scope/worker/src";
import { type RelayEnv, upstream } from "./relay";

export interface LiveEnv extends RelayEnv {
  OPENSKY_CLIENT_ID?: string;
  OPENSKY_CLIENT_SECRET?: string;
}

const KEEP_S = 12 * 3600;          // an older saved snapshot isn't worth showing
const URL_STATES = "https://opensky-network.org/api/states/all";
const TOKEN_URL = "https://auth.opensky-network.org/auth/realms/opensky-network/protocol/openid-connect/token";
const NAT_URL = "https://nattrak.vatsim.net/api/tracks";
const NAT_EVERY = 1800, NAT_SLACK = 3600;
const VRS_URL = "https://vrs-standing-data.adsb.lol/routes/", ROUTE_URL = "https://api.adsbdb.com/v0/callsign/";
const TTL = 6 * 3600, TTL_NONE = 3600, PER_S = 4;
const UA = { "User-Agent": "livescope/1 (livescope.kyleboas.com)" };
const now = () => Date.now() / 1000;
const mod = (a: number, n: number) => ((a % n) + n) % n;
const sleep = (ms: number) => new Promise(r => setTimeout(r, ms));

type Pt = [number, number];
type Leg = [string, number | null, number | null, string, number | null, number | null];
type Route = Leg | null;
type Place = [number, number, number, number, number];   // lat, lon, track, alt ft, vs
type Track = { id: string; pts: Pt[]; way: number | null; fl: [number, number]; from: number | null; to: number | null };
type Lost = { cs: string; lat: number; lon: number; trk: number; gs: number; alt: number; ts: number; nat?: [string, Pt[]] | null };
type Row = [string, number, number, number, number, number, number, string, number, string?, string?];   // [9], [10]: origin, destination (ends)
const AIRLINE_CS = /^[A-Z]{3}\d[A-Z0-9]{0,4}$/;    // an airline's ICAO callsign (adsbdb has no routes for the rest)

async function gzip(s: string): Promise<Uint8Array> {
  return new Uint8Array(await new Response(new Blob([s]).stream().pipeThrough(new CompressionStream("gzip"))).arrayBuffer());
}
async function gunzip(b: ArrayBuffer | Uint8Array): Promise<string> {
  return new Response(new Blob([b]).stream().pipeThrough(new DecompressionStream("gzip"))).text();
}

class HttpError extends Error {
  constructor(public status: number, public headers: Headers) { super("HTTP " + status); }
}

/** (lat, lon, track, nm left) nm along a path of points (great circles between them), or null past its end */
export function alongPath(path: Pt[], nm: number): [number, number, number, number] | null {
  for (let i = 0; i + 1 < path.length; i++) {
    const a = path[i], b = path[i + 1], seg = gcNm(...a, ...b);
    if (nm <= seg) {
      const [la, lo] = gcDest(...a, gcBrg(...a, ...b), nm);
      let rest = 0;
      for (let j = i + 1; j + 1 < path.length; j++) rest += gcNm(...path[j], ...path[j + 1]);
      return [la, lo, gcBrg(la, lo, ...b), seg - nm + rest];
    }
    nm -= seg;
  }
  return null;
}

/** [cross-track, along-track] nm of a point from the great circle through (lat, lon) on bearing brg */
export function xtAt(lat: number, lon: number, brg: number, plat: number, plon: number): [number, number] {
  const d = gcNm(lat, lon, plat, plon) / R_NM;
  const a = ((gcBrg(lat, lon, plat, plon) - brg) * Math.PI) / 180;
  const xt = Math.asin(Math.max(-1, Math.min(1, Math.sin(d) * Math.sin(a))));
  const at = Math.acos(Math.max(-1, Math.min(1, Math.cos(d) / Math.max(1e-9, Math.cos(xt)))));
  return [xt * R_NM, (Math.cos(a) >= 0 ? at : -at) * R_NM];
}

/** adsb.py's leg_fit: how far out of its way an aircraft at p would be flying this leg: 1 is right on it; null when it can't be
 *  on it: off to one side, flying away from its destination, too high to be landing there or to have just left, descending
 *  where it left or climbing where it lands */
export function legFit([, olat, olon, , dlat, dlon]: Leg, [lat, lon, trk, alt, vs]: Place): number | null {
  if (olat == null || olon == null || dlat == null || dlon == null) return null;
  const from = gcNm(lat, lon, olat, olon), to = gcNm(lat, lon, dlat, dlon), tot = gcNm(olat, olon, dlat, dlon);
  if (from + to > tot * 1.3 + 80) return null;
  if (alt > 9000 + 400 * to || alt > 9000 + 700 * from) return null;
  if (tot > 150 && ((from < to && from < 120 && vs < -500) || (to < from && to < 120 && vs > 500))) return null;
  if (to > 40 && from > 40 && Math.abs(mod(gcBrg(lat, lon, dlat, dlon) - trk + 540, 360) - 180) > 100) return null;
  return (from + to + 20) / (tot + 20);
}

/** the legs of a Virtual Radar Server standing-data route, one per pair of stops */
export function vrsLegs(d: any): Leg[] {
  const aps = (Array.isArray(d?._airports) ? d._airports : []).map((a: any) => [a?.icao, a?.lat ?? null, a?.lon ?? null]);
  return aps.slice(1).map((b: any[], i: number) => [...aps[i], ...b] as Leg).filter((l: Leg) => l[0] && l[3] && l[0] !== l[3]);
}

const isoT = (s: unknown) => { const t = Date.parse(String(s ?? "").slice(0, 19) + "Z"); return Number.isFinite(t) && String(s).length >= 19 ? t / 1000 : null; };

export function parseTracks(d: unknown): Track[] {
  const out: Track[] = [];
  for (const tr of Array.isArray(d) ? d : []) {
    if (!tr || typeof tr !== "object" || Array.isArray(tr) || !tr.active) continue;
    const pts: Pt[] = [];
    for (const w of String(tr.last_routeing ?? "").split(/\s+/)) {
      const m = /^(\d{2})(\d{2})?\/(\d{2,3})$/.exec(w);        // 58/20 = 58N 20W, 5530/20 = 55°30'N 20W
      if (m) pts.push([Number(m[1]) + Number(m[2] || 0) / 60, -Number(m[3])]);
    }
    if (pts.length < 2) continue;
    const fls = (Array.isArray(tr.flight_levels) ? tr.flight_levels : []).filter(Number.isInteger).map((f: number) => Math.floor(f / 100));
    const way = ({ west: -1, east: 1 } as Record<string, number>)[String(tr.direction || "").toLowerCase()] ?? null;
    if (way && (pts[pts.length - 1][1] - pts[0][1]) * way < 0) pts.reverse();
    out.push({ id: String(tr.identifier || "?"), pts, way, fl: fls.length ? [Math.min(...fls), Math.max(...fls)] : [290, 410],
               from: isoT(tr.valid_from), to: isoT(tr.valid_to) });
  }
  return out;
}

/** [track id, its waypoints still ahead] for an aircraft lined up on a track when it was last seen, the closest; else null */
export function matchTrack(tracks: Track[], lat: number, lon: number, trk: number, alt: number, ts: number): [string, Pt[]] | null {
  let best: [number, string, Pt[]] | null = null;
  for (const tr of tracks) {
    if ((tr.from && ts < tr.from - 1800) || (tr.to && ts > tr.to + NAT_SLACK)) continue;
    if (!(tr.fl[0] - 20 <= alt && alt <= tr.fl[1] + 20)) continue;
    for (const pts of tr.way ? [tr.pts] : [tr.pts, [...tr.pts].reverse()]) {
      const i = pts.findIndex(p => xtAt(lat, lon, trk, ...p)[1] > 30);
      if (i < 0) continue;
      const [a, b] = i ? [pts[i - 1], pts[i]] : [pts[0], pts[1]];
      const seg = gcBrg(...a, ...b);
      if (Math.abs(mod(seg - trk + 540, 360) - 180) > 30) continue;
      let off: number;
      if (i) off = Math.abs(xtAt(...a, seg, lat, lon)[0]);
      else {
        if (gcNm(lat, lon, ...pts[0]) > 500) continue;
        off = Math.abs(xtAt(lat, lon, trk, ...pts[0])[0]);
      }
      if (off < 40 && (best === null || off < best[0])) best = [off, tr.id, pts.slice(i)];
    }
  }
  return best && [best[1], best[2]];
}

export class LiveWorld extends DurableObject<LiveEnv> {
  private every: number;
  private body: string;
  private nextAt = 0;
  private busy: Promise<void> | null = null;
  private prev = new Map<string, Row>();
  private lost = new Map<string, Lost>();
  private token = "";
  private tokenExp = 0;
  private err: string | null = null;
  private authRetry = 0;
  private tracks: Track[] | null = null;
  private natAt = 0;
  private natBusy = false;
  private known = new Map<string, [number, Leg[] | null]>();   // callsign -> [time (0: queued), its legs or null]
  private at = new Map<string, [number, Place]>();      // callsign -> [time, where it was last seen], for picking its leg
  private queue: string[] = [];

  constructor(ctx: DurableObjectState, env: LiveEnv) {
    super(ctx, env);
    this.every = env.OPENSKY_CLIENT_ID ? 90 : 900;
    this.body = JSON.stringify({ ok: false, t: 0, every: this.every, ac: [] });
    ctx.blockConcurrencyWhile(() => this.load());
  }

  /** the snapshot saved before the object last stopped, if it's recent; the next fetch waits out the rest of its interval */
  private async load() {
    try {
      const gz = await this.ctx.storage.get<Uint8Array>("world");
      if (!gz) return;
      const d = JSON.parse(await gunzip(gz));
      const age = now() - (d.t || 0);
      if (d.ok && age >= 0 && age < KEEP_S) {
        d.every = this.every;
        this.body = JSON.stringify(d);
        this.prev = new Map((d.ac || []).map((r: Row) => [r[0], r]));
        this.nextAt = now() + Math.max(0, this.every - age);
        const lost = await this.ctx.storage.get<Uint8Array>("lost");
        if (lost) { const l = JSON.parse(await gunzip(lost)); if (Array.isArray(l)) this.lost = new Map(l); }
      }
    } catch (e) {
      console.log("livescope: couldn't read the saved world:", String(e));
    }
  }

  /** the world body (JSON text); fetches a newer one when due. With nothing at all yet, waits for that fetch a while. */
  async world(): Promise<string> {
    if (!this.busy && now() >= this.nextAt) this.busy = this.fetchWorld().finally(() => (this.busy = null));
    if (this.busy && this.body.startsWith('{"ok":false,"t":0')) await Promise.race([this.busy, sleep(25000)]);
    return this.body;
  }

  private async auth(): Promise<Record<string, string>> {
    const cid = this.env.OPENSKY_CLIENT_ID;
    if (!cid || now() < this.authRetry) return {};
    if (now() > this.tokenExp - 60) {
      const r = await upstream(this.env, TOKEN_URL, {
        method: "POST", signal: AbortSignal.timeout(10000),
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({ grant_type: "client_credentials", client_id: cid, client_secret: this.env.OPENSKY_CLIENT_SECRET || "" }),
      }).catch(e => { throw new Error("token: " + (e instanceof Error ? e.message : String(e))); });
      if ([400, 401, 403].includes(r.status)) {
        this.authRetry = now() + 3600;
        this.every = 900;
        this.err = `OpenSky turned down the API client (HTTP ${r.status}): check OPENSKY_CLIENT_ID and OPENSKY_CLIENT_SECRET`;
        console.log("livescope:", this.err);
        return {};
      }
      if (!r.ok) throw new Error("token: HTTP " + r.status);
      const j = await r.json<{ access_token: string; expires_in?: number }>();
      this.token = j.access_token;
      this.tokenExp = now() + (j.expires_in ?? 1800);
      this.every = 90;
    }
    return { Authorization: "Bearer " + this.token };
  }

  private async fetchWorld() {
    let wait = this.every;
    try {
      const r = await upstream(this.env, URL_STATES, { headers: { ...UA, ...(await this.auth()) }, signal: AbortSignal.timeout(30000) });
      if (!r.ok) throw new HttpError(r.status, r.headers);
      const d = await r.json<{ time?: number; states?: any[][] }>();
      const t = d.time || now();
      const ac: Row[] = [];
      for (const st of d.states || []) {
        if (st[5] == null || st[6] == null || !st[3] || t - st[3] > (st[8] ? 600 : 120)) continue;
        const alt = st[8] ? 0 : st[7] != null ? st[7] : st[13];
        ac.push([st[0], pyRound(st[6], 4), pyRound(st[5], 4), pyRound(st[10] || 0), pyRound((st[9] || 0) * 1.94384),
                 pyRound((alt || 0) * 3.28084 / 100), Math.trunc(st[3]), String(st[1] || "").trim(), st[8] ? 1 : 0]);
      }
      const est = this.estimate(t, ac);
      this.ends(ac);                                  // [9], [10]: where each is from and going, when known
      this.body = JSON.stringify({ ok: true, t, every: this.every, src: "OpenSky", ac, est, ...(this.err ? { err: this.err } : {}) });
      await this.save();
      if (!this.authRetry || now() >= this.authRetry) this.err = null;
    } catch (e) {
      if (e instanceof HttpError) {
        const retry = e.headers.get("X-Rate-Limit-Retry-After-Seconds");
        wait = retry && /^\d+$/.test(retry) ? Math.max(this.every, Number(retry)) : this.every;
        this.fail(`OpenSky answered HTTP ${e.status}`);
      } else {
        wait = 120;
        this.fail(`OpenSky fetch failed: ${e instanceof Error ? e.name + ": " + e.message : String(e)}`);
      }
    }
    this.nextAt = now() + wait;
  }

  private async save() {
    try {
      const [w, l] = await Promise.all([gzip(this.body), gzip(JSON.stringify([...this.lost]))]);
      await this.ctx.storage.put({ world: w, lost: l });
    } catch (e) {
      console.log("livescope: couldn't save the world snapshot:", String(e));
    }
  }

  /** keep the last good snapshot, tagged with why the latest fetch failed (the same failure again: the very same body) */
  private fail(msg: string) {
    console.log("livescope:", msg);
    const d = JSON.parse(this.body);
    if (d.err === msg) return;
    d.err = msg;
    this.body = JSON.stringify(d);
  }

  private natTracks(): Track[] | null {
    if (!this.natBusy && now() >= this.natAt) {
      this.natBusy = true;
      (async () => {
        try {
          const r = await fetch(NAT_URL, { headers: UA, signal: AbortSignal.timeout(15000) });
          if (!r.ok) throw new Error("HTTP " + r.status);
          this.tracks = parseTracks(await r.json());
          this.natAt = now() + NAT_EVERY;
        } catch (e) {
          console.log("livescope: NAT tracks fetch failed:", String(e));
          this.natAt = now() + 300;
        }
        this.natBusy = false;
      })();
    }
    return this.tracks;
  }

  /** adsb.py's World.estimate: aircraft that were cruising and then dropped out of every receiver's range, carried on */
  private estimate(t: number, ac: Row[]): unknown[] {
    const seen = new Set(ac.map(r => r[0]));
    const cells = new Map<string, number>();
    const cell = (la: number, lo: number) => Math.floor(la / 2) + "," + Math.floor(lo / 2);
    for (const r of ac) if (!r[8]) { const k = cell(r[1], r[2]); cells.set(k, (cells.get(k) || 0) + 1); }
    for (const [hx, r] of this.prev) {
      if (!seen.has(hx) && !this.lost.has(hx) && !r[8] && r[5] >= 200 && r[4] >= 250) {
        this.lost.set(hx, { cs: r[7], lat: r[1], lon: r[2], trk: r[3], gs: r[4], alt: r[5], ts: r[6] });
      }
    }
    this.prev = new Map(ac.map(r => [r[0], r]));
    const routes = this.routesGet([...this.lost.values()].map(v => v.cs).filter(Boolean), true);
    const tracks = this.natTracks();
    const out: unknown[] = [];
    for (const [hx, v] of [...this.lost]) {
      const dt = t - v.ts;
      if (seen.has(hx) || dt > 13 * 3600) { this.lost.delete(hx); continue; }
      if (!("nat" in v) && tracks !== null) v.nat = matchTrack(tracks, v.lat, v.lon, v.trk, v.alt, v.ts);
      const dist = (v.gs * dt) / 3600;
      const rt = routes[(v.cs || "").toUpperCase()], nat = v.nat;
      let to = "", la = 0, lo = 0, trk = 0;
      const dst: [string, number, number] | null = rt && rt[4] != null && rt[5] != null ? [rt[3], rt[4], rt[5]] : null;
      if (nat) {
        const path: Pt[] = [[v.lat, v.lon], ...nat[1]];
        const end = path[path.length - 1];
        if (dst && gcNm(...end, dst[1], dst[2]) > 30 &&
            Math.abs(mod(gcBrg(...end, dst[1], dst[2]) - gcBrg(...path[path.length - 2], ...end) + 540, 360) - 180) < 90) {
          path.push([dst[1], dst[2]]);
          to = `${dst[0]} via NAT ${nat[0]}`;
        } else to = `NAT ${nat[0]}`;
        const pos = alongPath(path, dist);
        if (pos === null) {                        // past the end
          let total = 0;
          for (let i = 0; i + 1 < path.length; i++) total += gcNm(...path[i], ...path[i + 1]);
          if (path.length > nat[1].length + 1 || dist > total + v.gs) { this.lost.delete(hx); continue; }
          const brg = gcBrg(...path[path.length - 2], ...end);
          [la, lo] = gcDest(...end, brg, dist - total);
          trk = gcBrg(la, lo, ...gcDest(...end, brg, dist - total + 10));
        } else if (path.length > nat[1].length + 1 && pos[3] < 40) { this.lost.delete(hx); continue; }
        else [la, lo, trk] = pos;
      } else if (dst) {
        const left = gcNm(v.lat, v.lon, dst[1], dst[2]);
        if (left > 150 && Math.abs(mod(gcBrg(v.lat, v.lon, dst[1], dst[2]) - v.trk + 540, 360) - 180) < 50) {
          if (dist >= left - 40) { this.lost.delete(hx); continue; }
          to = dst[0];
          [la, lo] = gcDest(v.lat, v.lon, gcBrg(v.lat, v.lon, dst[1], dst[2]), dist);
          trk = gcBrg(la, lo, dst[1], dst[2]);
        }
      }
      if (!to) {
        if (dt > 4 * 3600) { this.lost.delete(hx); continue; }
        [la, lo] = gcDest(v.lat, v.lon, v.trk, dist);
        const [la2, lo2] = gcDest(v.lat, v.lon, v.trk, dist + 10);
        trk = gcBrg(la, lo, la2, lo2);
      }
      if (dt > 1200 && (cells.get(cell(la, lo)) || 0) >= 3) { this.lost.delete(hx); continue; }
      out.push([hx, pyRound(la, 3), pyRound(lo, 3), pyRound(mod(trk, 360)), v.gs, v.alt, Math.trunc(t), v.cs, to, Math.trunc(v.ts)]);
    }
    return out;
  }

  /** adsb.py's Routes.ends: airborne airline rows get their route's origin and destination appended ([9], [10]) when it's
   * known and the aircraft is roughly between the two, so the airport's arrivals list has every flight going there;
   * unknown ones are looked up in the background (after the page's asks) */
  private ends(ac: Row[]) {
    this.note(ac.filter(r => !r[8]).map(r => [r[7], r[1], r[2], r[3], r[5] * 100, 0]));
    const known = this.routesGet(ac.filter(r => !r[8] && AIRLINE_CS.test(r[7])).map(r => r[7]), true);
    for (const r of ac) {
      const rt = !r[8] && known[r[7].toUpperCase()];
      if (!rt || rt[1] == null || rt[2] == null || rt[4] == null || rt[5] == null) continue;
      if (gcNm(r[1], r[2], rt[1], rt[2]) + gcNm(r[1], r[2], rt[4], rt[5]) <= gcNm(rt[1], rt[2], rt[4], rt[5]) * 1.3 + 80) r.push(rt[0], rt[3]);
    }
  }

  /** where aircraft are now, for picking the leg each is on (also sent by LiveFeeds) */
  note(rows: [string, ...Place][]) {
    const t = now();
    for (const [cs, ...p] of rows) if (cs) this.at.set(cs.trim().toUpperCase(), [t, p]);
    if (this.at.size > 40000) for (const [k, v] of this.at) if (t - v[0] >= 3600) this.at.delete(k);
  }

  /** the leg an aircraft is on, or null when it's on none of them, so a wrong route isn't passed on; its first when it
   *  hasn't been seen lately */
  private leg(cs: string, legs: Leg[] | null): Route {
    const hit = this.at.get(cs);
    if (!legs || !legs.length || !hit || now() - hit[0] > TTL) return legs?.[0] ?? null;
    let best: Route = null, least = Infinity;
    for (const l of legs) { const f = legFit(l, hit[1]); if (f !== null && f < least) { best = l; least = f; } }
    return best;
  }

  /** /api/live/routes: known routes now; unknown ones are queued (a page's asks ahead of background ones) */
  async routes(cs: string[]): Promise<Record<string, Route>> {
    return this.routesGet(cs, false);
  }

  private routesGet(callsigns: string[], background: boolean): Record<string, Route> {
    const t = now(), out: Record<string, Route> = {};
    for (let cs of callsigns) {
      cs = cs.trim().toUpperCase();
      if (!/^[A-Z0-9]+$/.test(cs) || cs.length > 8) continue;
      const hit = this.known.get(cs);
      if (hit && hit[0] && t - hit[0] < (hit[1] ? TTL : TTL_NONE)) out[cs] = this.leg(cs, hit[1]);
      else if (!(hit && hit[0] === 0)) {           // not already queued
        this.known.set(cs, [0, null]);
        if (background) this.queue.push(cs); else this.queue.unshift(cs);
      } else if (!background) {                     // queued behind the world's background asks: a page's goes first
        const i = this.queue.indexOf(cs);
        if (i > 0) { this.queue.splice(i, 1); this.queue.unshift(cs); }
      }
    }
    if (this.queue.length > 3000) {                // too far behind: drop the background tail
      for (const cs of this.queue.slice(3000)) this.known.delete(cs);
      this.queue.length = 3000;
    }
    if (this.known.size > 50000) for (const [k, v] of this.known) if (v[0] && t - v[0] > TTL_NONE) this.known.delete(k);
    if (this.queue.length) this.ctx.waitUntil(this.kick());
    return out;
  }

  private async kick() {
    if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Date.now());
  }

  /** works through the routes queue, PER_S lookups a second, 25 s at a time */
  async alarm() {
    const end = Date.now() + 25000;
    while (this.queue.length && Date.now() < end) {
      const cs = this.queue.shift()!;
      const r = await this.lookupRoute(cs);
      if (r === "retry") this.known.delete(cs);
      else this.known.set(cs, [now(), r]);
      await sleep(1000 / PER_S);
    }
    if (this.queue.length) await this.ctx.storage.setAlarm(Date.now());
  }

  /** a callsign's legs (often several a day, A-B-C or A-B-A): from Virtual Radar Server's standing data, as adsb.lol serves
   *  it, else adsbdb.com's route. null: none known; "retry": network trouble (when it's only the first, adsbdb's will do) */
  private async lookupRoute(cs: string): Promise<Leg[] | null | "retry"> {
    let missed = false;
    try {
      const r = await fetch(`${VRS_URL}${cs.slice(0, 2)}/${cs}.json`, { headers: UA, signal: AbortSignal.timeout(6000) });
      if (r.ok) { const legs = vrsLegs(await r.json()); if (legs.length) return legs; }
      else { await r.body?.cancel(); missed = r.status !== 404; }
    } catch {
      missed = true;
    }
    const legs = await this.lookupAdsbdb(cs);
    return legs === null && missed ? "retry" : legs;
  }

  private async lookupAdsbdb(cs: string): Promise<Leg[] | null | "retry"> {
    let fr: any;
    try {
      const r = await fetch(ROUTE_URL + cs, { headers: UA, signal: AbortSignal.timeout(6000) });
      if (r.status === 404) return null;
      if (!r.ok) return "retry";
      fr = ((await r.json<any>())?.response || {})?.flightroute;
    } catch {
      return "retry";
    }
    if (!fr || typeof fr !== "object" || Array.isArray(fr)) return null;
    const o = fr.origin || {}, d = fr.destination || {};
    if (!o.icao_code || !d.icao_code) return null;
    return [[o.icao_code, o.latitude ?? null, o.longitude ?? null, d.icao_code, d.latitude ?? null, d.longitude ?? null]];
  }
}
