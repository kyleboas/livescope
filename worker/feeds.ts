// The ADS-B feeds and their allowances, in one Durable Object, so everyone shares one fetch of a place whichever
// Cloudflare location they're at: adsb.fi (a request a second; personal, non-commercial use only, so the site is private).
// While it's down or refusing, FlyItalyADSB (FLYITALYADSB_KEY; 30 requests a minute and 300,000 a month on its free plan;
// most aircraft on the ground come without speed and heading), then adsb.lol (500 requests a day per address). adsb.fi and
// adsb.lol are asked through livescope's relay (relay.ts): they refuse or limit Cloudflare's own addresses.
// - a fetch covers more than was asked (a 1° grid, 45 nm wider), so nearby airports and other zooms are cut out of it
// - places on screen are refetched every 5 s, slower when many are watched or an allowance runs short; the page carries
//   aircraft on along their tracks between reports
import { DurableObject } from "cloudflare:workers";
import { gcNm, pyRound } from "../../scope/worker/src";
import { areaKey, convert, HEX_RE, type Hit, MAX_NM, type Raw } from "./adsb";
import { type RelayEnv, upstream } from "./relay";

export interface FeedEnv extends RelayEnv { FLYITALYADSB_KEY?: string }

const FRESH_S = 5;          // a place is refetched at most this often
const GAP_S = 0.4;          // a feed's requests are spaced at least this far apart
const SOON_S = 0.3;         // a new place whose first feed can't be asked this soon is asked of its stand-in instead
const LATELY_S = 30;        // a place asked for within this long is being watched: answered at once, refetched meanwhile
const WAIT_S = 6;           // the longest an ask waits for a fetch: then it gets what there is
const RECORD_S = 120;       // one aircraft's record is asked for by itself only when no fetch had it for this long
const DAY = 86400, MAX_SPOTS = 24, MAX_RAW = 15000;
const now = () => Date.now() / 1000;
const sleep = (s: number) => new Promise<void>(r => setTimeout(r, s * 1000));
const msg = (e: unknown) => (e instanceof Error ? e.message : String(e)).slice(0, 120);

type Key = [number, number, number];
type Spot = { key: Key; at: number; asked: number; t: number; src: string | null; acs: Raw[]; ok: boolean; busy?: Promise<void> };

/** the place fetched for an area: a 1° grid, wide enough to hold the area wherever it is in its square */
export function spotKey([lat, lon, nm]: Key): Key {
  return [pyRound(lat, 0), ((pyRound(lon, 0) + 540) % 360) - 180, Math.min(MAX_NM, nm + 45)];
}
const covers = (s: Key, [lat, lon, nm]: Key) => gcNm(s[0], s[1], lat, lon) + nm <= s[2] + 0.5 || (nm === MAX_NM && s[2] === MAX_NM && gcNm(s[0], s[1], lat, lon) < 1);

/** what a feed may still be asked */
interface Budget {
  readonly left: number;                   // requests that may go now
  readonly gap: number;                    // seconds between refetches, all places together; Infinity when it's used up
  spend(): void;
  note(h: Headers): void;
  save(): unknown;
  load(d: any): void;
}

/** adsb.fi's: a request a second (Feed spaces them), 50 a minute used, 45 of them for refetches */
export class Minute implements Budget {
  private sent: number[] = [];
  readonly gap = 60 / 45;
  get left() { const t = now(); this.sent = this.sent.filter(s => t - s < 60); return 50 - this.sent.length; }
  spend() { this.sent.push(now()); }
  note() {}
  save() { return null; }
  load() {}
}

/** FlyItalyADSB's: 30 requests a minute (28 used, 22 of them for refetches), 300,000 a month as its X-FIA- headers say.
 *  While the month's use is ahead of the calendar (with a tenth of it in hand), what's left is spread over the rest. */
export class Monthly implements Budget {
  private sent: number[] = [];
  private month = "";
  private used = 0;
  private quota = 300000;

  private roll() { const m = new Date().toISOString().slice(0, 7); if (m !== this.month) { this.month = m; this.used = 0; } }
  get left() {
    this.roll();
    const t = now();
    this.sent = this.sent.filter(s => t - s < 60);
    return Math.max(0, Math.min(28 - this.sent.length, this.quota - this.used));
  }
  spend() { this.roll(); this.sent.push(now()); this.used++; }
  note(h: Headers) {
    const used = parseInt(h.get("X-FIA-Used-Month") ?? "", 10), quota = parseInt(h.get("X-FIA-Quota-Month") ?? "", 10);
    if (Number.isFinite(used) && quota > 0) { this.roll(); this.used = used; this.quota = quota; }
  }
  get gap() {
    this.roll();
    if (this.used >= this.quota) return Infinity;
    const d = new Date(), start = Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1) / 1000, end = Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 1) / 1000;
    const ahead = this.used > this.quota * Math.min(0.98, (now() - start) / (end - start) + 0.1);
    return Math.max(60 / 22, ahead ? (end - now()) / (this.quota - this.used) : 0);
  }
  save() { return { month: this.month, used: this.used, quota: this.quota }; }
  load(d: any) { this.month = d.month; this.used = d.used; this.quota = d.quota; }
}

/** adsb.lol's day (from 00:00 UTC): our own count, corrected by what its answers say. */
export class Allowance implements Budget {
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
  save() { return { day: this.day, used: this.used, limit: this.limit }; }
  load(d: any) { this.day = d.day; this.used = d.used; this.limit = d.limit; }
}

class Feed {
  until = 0;                               // refused or failing: left alone until
  private fails = 0;                       // in a row
  err = "";
  private slot = 0;                        // when its next request may go
  constructor(public name: string, private area: string, private hex: string, public budget: Budget,
              private headers: Record<string, string>, private get: (url: string, init: RequestInit) => Promise<Response>, private space = GAP_S,
              readonly standin = false) {}            // standin: may answer a new place while the first feed is only waiting its turn

  /** seconds until its next request may go */
  get wait() { return this.slot - now(); }

  get up() { return now() >= this.until && this.budget.left > 0; }
  areaUrl([lat, lon, nm]: Key) { return this.area.replace("{lat}", lat.toFixed(1)).replace("{lon}", lon.toFixed(1)).replace("{nm}", String(nm)); }
  hexUrl(hx: string) { return this.hex + encodeURIComponent(hx); }

  /** [records, feed time], or an error */
  async ask(url: string): Promise<[Raw[], number]> {
    const wait = this.slot - now();
    this.slot = Math.max(now(), this.slot) + this.space;
    this.budget.spend();
    if (wait > 0) await sleep(wait);
    try {
      const r = await this.get(url, { headers: { "User-Agent": "livescope/1 (livescope.kyleboas.com)", ...this.headers }, signal: AbortSignal.timeout(5000), redirect: "manual" });
      this.budget.note(r.headers);
      if (!r.ok) {
        await r.body?.cancel();
        const retry = (r.headers.get("Retry-After") || r.headers.get("X-RateLimit-Reset") || "").trim();
        if (r.status === 429) this.until = now() + (/^\d+$/.test(retry) ? Math.min(DAY, Math.max(5, Number(retry))) : 60);
        if (r.status === 401 || r.status === 403) this.until = now() + 600;      // a bad key, or refused
        throw new Error("HTTP " + r.status);
      }
      const d = (await r.json()) as any, t = d.now || now();
      this.err = "";
      this.fails = 0;
      return [d.ac || d.aircraft || [], t > 1e11 ? t / 1000 : t];      // ms or s
    } catch (e) {
      this.err = msg(e);
      this.until = Math.max(this.until, now() + Math.min(300, 5 * 2 ** this.fails++));   // 5 s, 10 s … 5 min
      console.log(`livescope: ${this.name}: ${this.err}, left alone for ${Math.round(this.until - now())} s`);
      throw e;
    }
  }
}

export class LiveFeeds extends DurableObject<FeedEnv> {
  private spots = new Map<string, Spot>();
  private raw = new Map<string, Hit>();                   // hex -> the feed's latest record, for one aircraft's card
  private feeds: Feed[] = [];                             // in the order they're asked

  constructor(ctx: DurableObjectState, env: FeedEnv) {
    super(ctx, env);
    const fi = "https://opendata.adsb.fi/api";
    this.feeds.push(new Feed("adsb.fi", fi + "/v3/lat/{lat}/lon/{lon}/dist/{nm}", fi + "/v2/hex/", new Minute(), {},
      (u, i) => upstream(env, u, i), 1.1));
    if (env.FLYITALYADSB_KEY) {
      const base = "https://api.flyitalyadsb.com/api/aircraft/v2";
      this.feeds.push(new Feed("FlyItalyADSB", base + "/lat/{lat}/lon/{lon}/dist/{nm}", base + "/hex/", new Monthly(),
        { "X-Api-Key": env.FLYITALYADSB_KEY.trim() }, (u, i) => fetch(u, i), GAP_S, true));
    }
    this.feeds.push(new Feed("adsb.lol", "https://api.adsb.lol/v2/point/{lat}/{lon}/{nm}", "https://api.adsb.lol/v2/hex/", new Allowance(500),
      {}, (u, i) => upstream(env, u, i)));
    ctx.blockConcurrencyWhile(async () => {               // the counts and pauses outlive the object, which stops when nobody looks
      for (const f of this.feeds) {
        const d = await ctx.storage.get<{ until: number; budget: unknown }>("feed:" + f.name);
        if (d) { f.until = d.until; f.budget.load(d.budget); }
      }
    });
  }

  /** the feed in use: the first neither left alone nor used up. One only out of requests for this minute still counts: the
   *  backup's small allowance is for when it's down */
  private get inUse() { return this.feeds.find(f => now() >= f.until && f.budget.gap < Infinity); }

  private why() {
    return this.feeds.map(f => `${f.name}: ${f.err || (f.budget.left ? "left alone for now" : "allowance used up")}`).join("; ");
  }

  /** from the first feed that answers: [its name, records, feed time], or null; undefined when none did and one wasn't asked
   *  because `due` says it's too soon for its allowance */
  private async ask(url: (f: Feed) => string, due = (_f: Feed) => true, feeds = this.feeds): Promise<[string, Raw[], number] | null | undefined> {
    let early = false;
    for (const f of feeds) {
      if (!f.up) continue;
      if (!due(f)) { early = true; continue; }
      try {
        const [acs, t] = await f.ask(url(f));
        this.keepRaw(f.name, acs, t);
        return [f.name, acs, t];
      } catch { /* the next feed */ } finally {
        this.ctx.waitUntil(this.ctx.storage.put("feed:" + f.name, { until: f.until, budget: f.budget.save() }));
      }
    }
    return early ? undefined : null;
  }

  /** seconds a place waits between fetches: the gap of the feed in use, times the places being watched */
  private every(f = this.inUse) {
    let n = 0;
    for (const s of this.spots.values()) if (now() - s.asked < LATELY_S) n++;
    return Math.max(FRESH_S, (f?.budget.gap ?? 0) * Math.max(1, n));
  }

  /** an area's traffic, cut out of a place fetched lately: at once while it's being watched, else after WAIT_S at most */
  async area(lat: number, lon: number, nm: number): Promise<Raw> {
    const key = areaKey(lat, lon, nm);
    let s: Spot | undefined;
    for (const o of this.spots.values()) if (covers(o.key, key) && (!s || o.at > s.at)) s = o;   // the latest that holds it
    if (!s) {
      s = { key: spotKey(key), at: 0, asked: 0, t: now(), src: null, acs: [], ok: false };
      this.spots.set(s.key.join(","), s);
      if (this.spots.size > MAX_SPOTS) {
        const old = [...this.spots].filter(([, o]) => o !== s && !o.busy).sort((a, b) => a[1].asked - b[1].asked)[0];
        if (old) this.spots.delete(old[0]);
      }
    }
    const watched = s.at > 0 && now() - s.asked < LATELY_S;
    s.asked = now();
    if (!s.busy && now() - s.at >= (s.ok || !s.at ? this.every() : Math.min(60, this.every())) && this.feeds.some(f => f.up)) {
      const p = s;
      p.busy = this.fetchSpot(p).finally(() => { p.busy = undefined; });
      this.ctx.waitUntil(p.busy);
    }
    if (s.busy && !watched) await Promise.race([s.busy, sleep(WAIT_S)]);
    return this.cut(s, key);
  }

  /** the feeds in the order a new place asks them: several asked at once (a split scope opening) don't queue for adsb.fi's
   *  request a second: FlyItalyADSB answers those, and adsb.fi's own answer follows with the refetch */
  private forNew() {
    const [a, b, ...rest] = this.feeds;
    return a.up && a.wait > SOON_S && b.standin && b.up && b.budget.gap < 5 ? [b, a, ...rest] : this.feeds;
  }

  private async fetchSpot(s: Spot) {
    const f = this.inUse;
    if (s.ok && f && !f.up) return;        // it has an answer: it waits for the minute's next request
    // (a feed tried again that's still down doesn't bring the next one's turn forward)
    const age = s.ok ? now() - s.at : Infinity, got = await this.ask(f => f.areaUrl(s.key), f => age >= this.every(f), s.ok ? this.feeds : this.forNew());
    if (got === undefined) return;
    s.ok = !!got;
    if (got) [s.src, s.acs, s.t] = got;
    s.at = now();
  }

  private cut(s: Spot, key: Key): Raw {
    const seen = new Map<string, Raw>();
    for (const a of s.acs) {
      const o = convert(a, s.t, key[0], key[1]);
      if (o && o.dist <= key[2] && (!seen.has(o.id) || o.ts > seen.get(o.id)!.ts)) seen.set(o.id, o);
    }
    const st: Raw = { ok: s.ok, t: s.t, src: s.src, center: [key[0], key[1]], nm: key[2], aircraft: [...seen.values()] };
    if (!s.ok) st.err = this.why();
    return st;
  }

  private keepRaw(src: string, acs: Raw[], t: number) {
    for (const a of acs) {
      const hx = String(a.hex || "").toLowerCase(), at = t - (a.seen || 0), old = this.raw.get(hx);
      if (hx && (!old || at >= old[0])) { this.raw.delete(hx); this.raw.set(hx, [at, src, a]); }
    }
    for (const hx of this.raw.keys()) { if (this.raw.size <= MAX_RAW) break; this.raw.delete(hx); }   // the longest unseen first
  }

  /** [feed time, feed name, the feed's whole record] for one aircraft; asked for by itself when no fetch had it lately */
  async record(hx: string): Promise<Hit | null> {
    if (!HEX_RE.test(hx)) return null;
    const hit = this.raw.get(hx);
    if (hit && now() - hit[0] <= RECORD_S) return hit;
    await this.ask(f => f.hexUrl(hx));
    return this.raw.get(hx) ?? null;
  }
}
