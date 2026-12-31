// The ADS-B feed (adsb.lol) and its daily allowance, in one Durable Object, so everyone shares one fetch of a place
// whichever Cloudflare location they're at. adsb.lol allows 500 requests a day per address without a key (asked through
// livescope's relay, relay.ts: Cloudflare's own addresses are shared and used up), or a key's own allowance
// (ADSBLOL_KEY, asked directly). To make that last:
// - a fetch covers more than was asked (a 1° grid, 45 nm wider), so nearby airports and other zooms are cut out of it
// - places on screen are refetched every 5 s at first, then ever more slowly as the day's allowance runs down, never
//   so fast that it would run out; the page carries aircraft on along their tracks between reports
import { DurableObject } from "cloudflare:workers";
import { gcNm, pyRound } from "../../scope/worker/src";
import { areaKey, convert, HEX_RE, type Hit, MAX_NM, type Raw } from "./adsb";
import { type RelayEnv, upstream } from "./relay";

export interface FeedEnv extends RelayEnv { ADSBLOL_KEY?: string }

const SRC = "adsb.lol", BASE = "https://api.adsb.lol/v2";
const FRESH_S = 5;          // a place is refetched at most this often
const GAP_S = 0.4;          // and upstream requests are spaced at least this far apart overall
const LATELY_S = 30;        // a place asked for within this long is being watched: answered at once, refetched meanwhile
const WAIT_S = 6;           // the longest an ask waits for a fetch: then it gets what there is
const RECORD_S = 120;       // one aircraft's record is asked for by itself only when no fetch had it for this long
const DAY = 86400, MAX_SPOTS = 24, MAX_RAW = 15000;
const now = () => Date.now() / 1000;
const sleep = (s: number) => new Promise<void>(r => setTimeout(r, s * 1000));
const msg = (e: unknown) => (e instanceof Error ? e.message : String(e)).slice(0, 120);

type Key = [number, number, number];
type Spot = { key: Key; at: number; asked: number; t: number; acs: Raw[]; ok: boolean; busy?: Promise<void> };

/** the place fetched for an area: a 1° grid, wide enough to hold the area wherever it is in its square */
export function spotKey([lat, lon, nm]: Key): Key {
  return [pyRound(lat, 0), ((pyRound(lon, 0) + 540) % 360) - 180, Math.min(MAX_NM, nm + 45)];
}
const covers = (s: Key, [lat, lon, nm]: Key) => gcNm(s[0], s[1], lat, lon) + nm <= s[2] + 0.5 || (nm === MAX_NM && s[2] === MAX_NM && gcNm(s[0], s[1], lat, lon) < 1);

/** The day's allowance (adsb.lol counts days from 00:00 UTC): our own count, corrected by what its answers say. */
export class Allowance {
  day = 0;
  used = 0;
  constructor(public limit: number) {}

  private roll() { const d = Math.floor(now() / DAY); if (d !== this.day) { this.day = d; this.used = 0; } }
  get left() { this.roll(); return Math.max(0, this.limit - this.used); }
  get reset() { return DAY - (now() % DAY); }
  spend() { this.roll(); this.used++; }

  /** x-ratelimit-limit "500, 500;w=86400", -remaining, -reset (s): of the window nearest its end of allowance */
  note(h: Headers) {
    for (const m of (h.get("x-ratelimit-limit") ?? "").matchAll(/(\d+);w=(\d+)/g)) if (Number(m[2]) === DAY) this.limit = Number(m[1]);
    const left = parseInt(h.get("x-ratelimit-remaining") ?? "", 10), reset = parseInt(h.get("x-ratelimit-reset") ?? "", 10);
    if (Number.isFinite(left) && Math.abs(reset - this.reset) < 120) this.used = Math.max(this.used, this.limit - left);   // the day's window
  }

  /** seconds between refetches, all places together: 5 with the day's allowance whole, more in proportion as it goes, and
   *  below half of it more and more what spreads the rest over what's left of the day, so it lasts until the reset */
  get gap() {
    const l = this.left, low = Math.max(0, 1 - l / (this.limit / 2));
    return l ? Math.max(FRESH_S, Math.min(FRESH_S * this.limit, this.reset) / l, (low * low * this.reset) / l) : Infinity;
  }
}

export class LiveFeeds extends DurableObject<FeedEnv> {
  private spots = new Map<string, Spot>();
  private raw = new Map<string, Hit>();                   // hex -> the feed's latest record, for one aircraft's card
  private day: Allowance;
  private slot = 0;                                       // when the next upstream request may go
  private until = 0;                                      // refused (429, 401, 403): left alone until
  private err = "";

  constructor(ctx: DurableObjectState, env: FeedEnv) {
    super(ctx, env);
    this.day = new Allowance(env.ADSBLOL_KEY ? 1000 : 500);
    ctx.blockConcurrencyWhile(async () => {
      const s = await ctx.storage.get<{ day: number; used: number; limit: number; until: number; keyed: boolean }>("day");
      if (s && s.keyed === !!env.ADSBLOL_KEY) { this.day.day = s.day; this.day.used = s.used; this.day.limit = s.limit; this.until = s.until; }
    });
  }

  private save() {
    const { day, used, limit } = this.day;
    this.ctx.waitUntil(this.ctx.storage.put("day", { day, used, limit, until: this.until, keyed: !!this.env.ADSBLOL_KEY }));
  }

  private why() { return this.day.left ? this.err : "today's adsb.lol allowance is used up"; }

  /** [records, feed time] from the feed, or an error */
  private async ask(path: string): Promise<[Raw[], number]> {
    const refuse = (e: string) => { this.err = `${SRC}: ${e}`; throw new Error(e); };
    if (!this.day.left) refuse("allowance used up");
    if (now() < this.until) throw new Error("left alone");
    const wait = this.slot - now();
    this.slot = Math.max(now(), this.slot) + GAP_S;
    this.day.spend();
    if (wait > 0) await sleep(wait);
    const headers: Record<string, string> = { "User-Agent": "livescope/1 (livescope.kyleboas.com)" };
    const key = this.env.ADSBLOL_KEY, init: RequestInit = { headers, signal: AbortSignal.timeout(5000), redirect: "manual" };
    if (key) headers["x-api-key"] = key;
    try {
      const r = await (key ? fetch(BASE + path, init) : upstream(this.env, BASE + path, init));
      this.day.note(r.headers);
      if (!r.ok) {
        await r.body?.cancel();
        const retry = (r.headers.get("Retry-After") || r.headers.get("X-RateLimit-Reset") || "").trim();
        const pause = r.status === 429 ? (/^\d+$/.test(retry) ? Math.min(DAY, Math.max(5, Number(retry))) : 60)
          : r.status === 401 || r.status === 403 ? 600 : 0;            // a bad key, or refused: try again in 10 minutes
        if (pause) { this.until = now() + pause; console.log(`livescope: ${SRC} answered HTTP ${r.status}, left alone for ${pause} s`); }
        throw new Error("HTTP " + r.status);
      }
      const d = (await r.json()) as any, t = d.now || now(), at = t > 1e11 ? t / 1000 : t;      // ms or s
      this.err = "";
      this.keepRaw(d.ac || [], at);
      return [d.ac || [], at];
    } catch (e) {
      return refuse(msg(e)) as never;
    } finally { this.save(); }
  }

  /** seconds a place waits between fetches: the allowance's gap, times the places being watched */
  private every() {
    let n = 0;
    for (const s of this.spots.values()) if (now() - s.asked < LATELY_S) n++;
    return Math.max(FRESH_S, this.day.gap * Math.max(1, n));
  }

  /** an area's traffic, cut out of a place fetched lately: at once while it's being watched, else after WAIT_S at most */
  async area(lat: number, lon: number, nm: number): Promise<Raw> {
    const key = areaKey(lat, lon, nm);
    let s: Spot | undefined;
    for (const o of this.spots.values()) if (covers(o.key, key) && (!s || o.at > s.at)) s = o;   // the latest that holds it
    if (!s) {
      s = { key: spotKey(key), at: 0, asked: 0, t: now(), acs: [], ok: false };
      this.spots.set(s.key.join(","), s);
      if (this.spots.size > MAX_SPOTS) {
        const old = [...this.spots].filter(([, o]) => o !== s && !o.busy).sort((a, b) => a[1].asked - b[1].asked)[0];
        if (old) this.spots.delete(old[0]);
      }
    }
    const watched = s.at > 0 && now() - s.asked < LATELY_S;
    s.asked = now();
    if (!s.busy && now() - s.at >= (s.ok || !s.at ? this.every() : Math.min(60, this.every())) && now() >= this.until) {
      const p = s;
      p.busy = this.fetchSpot(p).finally(() => { p.busy = undefined; });
      this.ctx.waitUntil(p.busy);
    }
    if (s.busy && !watched) await Promise.race([s.busy, sleep(WAIT_S)]);
    return this.cut(s, key);
  }

  private async fetchSpot(s: Spot) {
    const str = (x: number) => x.toFixed(1);
    try {
      [s.acs, s.t] = await this.ask(`/point/${str(s.key[0])}/${str(s.key[1])}/${s.key[2]}`);
      s.ok = true;
    } catch { s.ok = false; }
    s.at = now();
  }

  private cut(s: Spot, key: Key): Raw {
    const seen = new Map<string, Raw>();
    for (const a of s.acs) {
      const o = convert(a, s.t, key[0], key[1]);
      if (o && o.dist <= key[2] && (!seen.has(o.id) || o.ts > seen.get(o.id)!.ts)) seen.set(o.id, o);
    }
    const st: Raw = { ok: s.ok, t: s.t, src: s.acs.length || s.ok ? SRC : null, center: [key[0], key[1]], nm: key[2], aircraft: [...seen.values()] };
    if (!s.ok) st.err = this.why();
    return st;
  }

  private keepRaw(acs: Raw[], t: number) {
    for (const a of acs) {
      const hx = String(a.hex || "").toLowerCase(), at = t - (a.seen || 0), old = this.raw.get(hx);
      if (hx && (!old || at >= old[0])) { this.raw.delete(hx); this.raw.set(hx, [at, SRC, a]); }
    }
    for (const hx of this.raw.keys()) { if (this.raw.size <= MAX_RAW) break; this.raw.delete(hx); }   // the longest unseen first
  }

  /** [feed time, feed name, the feed's whole record] for one aircraft; asked for by itself when no fetch had it lately */
  async record(hx: string): Promise<Hit | null> {
    if (!HEX_RE.test(hx)) return null;
    const hit = this.raw.get(hx);
    if (hit && now() - hit[0] <= RECORD_S) return hit;
    if (now() >= this.until && this.day.left) await this.ask("/hex/" + encodeURIComponent(hx)).catch(() => {});
    return this.raw.get(hx) ?? null;
  }
}
