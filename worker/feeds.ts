// The ADS-B feeds and their request budgets (adsb.py's Feed and Traffic) in one Durable Object, so there is one budget
// and one cached answer per area for everyone, whichever Cloudflare location they're at: FlyItalyADSB when there's a key
// for it (30 requests a minute and 300,000 a month on its free plan), then adsb.lol (500 a day without a key), through
// livescope's relay (relay.ts).
import { DurableObject } from "cloudflare:workers";
import { areaKey, convert, HEX_RE, type Hit, type Raw } from "./adsb";
import { type RelayEnv, upstream } from "./relay";

export interface FeedEnv extends RelayEnv { FLYITALYADSB_KEY?: string }

const FRESH_S = 5;          // an area's traffic is refetched at most this often
const GAP_S = 0.4;          // and upstream requests are spaced at least this far apart overall
const STALE_S = 30;         // an area asked within this long is answered at once from its last answer while it's refetched
const WAIT_S = 6;           // the longest an ask waits for a fetch: then it gets what there is
const MAX_AREAS = 64, MAX_RAW = 15000;
const now = () => Date.now() / 1000;
const sleep = (s: number) => new Promise<void>(r => setTimeout(r, s * 1000));
const pyStr = (x: number) => (Number.isInteger(x) ? x.toFixed(1) : String(x));   // str(float), as adsb.py puts it in the URL
const msg = (e: unknown) => (e instanceof Error ? e.message : String(e)).slice(0, 120);

type Got = { src: string; acs: Raw[]; t: number };

/** One aggregator and its budget: at most perMin requests in any minute, of which refetches of areas already on screen
 *  may use `refetch`. Refetches slow down while the month's use runs ahead of its quota (FlyItalyADSB says both in each
 *  answer's X-FIA- headers), and a feed that answers 429 is left alone until its Retry-After. */
export class Feed {
  private sent: number[] = [];
  until = 0;
  ahead = false;
  err = "";

  constructor(public name: string, private area: string, private hex: string, private perMin: number, private refetch: number,
              private headers: Record<string, string>, private get: (url: string, init: RequestInit) => Promise<Response>,
              private paused: (until: number) => void = () => {}) {}

  /** book one request; false when the feed is paused or its budget is spent for now */
  take(refetch = false): boolean {
    const t = now();
    this.sent = this.sent.filter(s => t - s < 60);
    const most = refetch ? (this.ahead ? Math.floor(this.refetch / 4) : this.refetch) : this.perMin;
    if (t < this.until || this.sent.length >= most) return false;
    this.sent.push(t);
    return true;
  }

  month(h: Headers, at = new Date()) {
    const used = parseInt(h.get("X-FIA-Used-Month") ?? "", 10), quota = parseInt(h.get("X-FIA-Quota-Month") ?? "", 10);
    if (!Number.isFinite(used) || !Number.isFinite(quota)) return;
    const days = new Date(Date.UTC(at.getUTCFullYear(), at.getUTCMonth() + 1, 0)).getUTCDate();
    const gone = (at.getUTCDate() - 1 + at.getUTCHours() / 24) / days;
    this.ahead = used > quota * Math.min(0.98, gone + 0.1);          // a tenth of the month's quota in hand
  }

  private async ask(url: string): Promise<Got> {
    try {
      const r = await this.get(url, { headers: { "User-Agent": "livescope/1 (livescope.kyleboas.com)", ...this.headers }, signal: AbortSignal.timeout(5000) });
      this.month(r.headers);
      if (!r.ok) {
        await r.body?.cancel();
        let pause = 0;
        if (r.status === 429) {
          const retry = (r.headers.get("Retry-After") || r.headers.get("X-RateLimit-Reset") || "").trim();
          pause = /^\d+$/.test(retry) ? Math.min(86400, Math.max(5, Number(retry))) : 60;
        } else if (r.status === 401 || r.status === 403) pause = 600;   // a bad key, or refused: try again in 10 minutes
        if (pause) {
          this.until = now() + pause;
          this.paused(this.until);
          console.log(`livescope: ${this.name} answered HTTP ${r.status}, left alone for ${pause} s`);
        }
        throw new Error("HTTP " + r.status);
      }
      const d = (await r.json()) as any, t = d.now || now();
      this.err = "";
      return { src: this.name, acs: d.ac || d.aircraft || [], t: t > 1e11 ? t / 1000 : t };      // ms or s
    } catch (e) {
      this.err = msg(e);
      throw e;
    }
  }

  askArea([lat, lon, nm]: [number, number, number]) {
    return this.ask(this.area.replace("{lat}", pyStr(lat)).replace("{lon}", pyStr(lon)).replace("{nm}", String(nm)));
  }
  askHex(hx: string) { return this.ask(this.hex.replace("{}", encodeURIComponent(hx))); }
}

export class LiveFeeds extends DurableObject<FeedEnv> {
  private feeds: Feed[] = [];
  private cache = new Map<string, [number, Raw]>();       // area -> [time asked, state]
  private inflight = new Map<string, Promise<void>>();
  private raw = new Map<string, Hit>();                   // hex -> the feed's latest record, for one aircraft's card
  private last = 0;

  constructor(ctx: DurableObjectState, env: FeedEnv) {
    super(ctx, env);
    // a pause outlives the object, which stops when nobody is looking
    const paused = (name: string) => (until: number) => { ctx.waitUntil(ctx.storage.put("until:" + name, until)); };
    if (env.FLYITALYADSB_KEY) {
      const base = "https://api.flyitalyadsb.com/api/aircraft/v2";
      this.feeds.push(new Feed("FlyItalyADSB", base + "/lat/{lat}/lon/{lon}/dist/{nm}", base + "/hex/{}", 28, 22,
        { "X-Api-Key": env.FLYITALYADSB_KEY }, (u, i) => fetch(u, { ...i, redirect: "manual" }), paused("FlyItalyADSB")));
    }
    this.feeds.push(new Feed("adsb.lol", "https://api.adsb.lol/v2/point/{lat}/{lon}/{nm}", "https://api.adsb.lol/v2/hex/{}", 30, 30,
      {}, (u, i) => upstream(env, u, i), paused("adsb.lol")));
    ctx.blockConcurrencyWhile(async () => {
      for (const f of this.feeds) f.until = (await ctx.storage.get<number>("until:" + f.name)) ?? 0;
    });
  }

  /** from the feeds in order; null when none answers */
  private async first(ask: (f: Feed) => Promise<Got>, feeds = this.feeds): Promise<Got | null> {
    for (const f of feeds) {
      if (!f.take()) continue;
      try { return await ask(f); } catch { /* the next feed */ }
    }
    return null;
  }

  /** first() for an area answered lately. While the first feed is only pacing itself the area keeps its last answer
   *  (undefined): the backup's small daily budget is for when the first one is down */
  private async again(key: [number, number, number]): Promise<Got | null | undefined> {
    const f = this.feeds[0];
    if (now() < f.until) return this.first(g => g.askArea(key));
    if (!f.take(true)) return undefined;
    try { return await f.askArea(key); } catch { return this.first(g => g.askArea(key), this.feeds.slice(1)); }
  }

  /** an area's traffic: at once from its last answer when it was asked lately (refetched meanwhile), else after WAIT_S at most */
  async area(lat: number, lon: number, nm: number): Promise<Raw> {
    const key = areaKey(lat, lon, nm), k = key.join(",");
    const hit = this.cache.get(k), age = hit ? now() - hit[0] : Infinity;
    if (age < FRESH_S) return hit![1];
    let busy = this.inflight.get(k);
    if (!busy) {
      const wait = Math.max(0, this.last + GAP_S - now());
      if (wait > 0 && age < STALE_S) return hit![1];          // no upstream slot free: a later ask refetches it
      this.last = now() + wait;                               // this area's upstream slot
      busy = this.refresh(key, k, wait, age < STALE_S).catch(e => console.log("livescope: traffic:", msg(e))).finally(() => this.inflight.delete(k));
      this.inflight.set(k, busy);
      this.ctx.waitUntil(busy);
    }
    if (age < STALE_S) return hit![1];
    await Promise.race([busy, sleep(WAIT_S)]);
    return this.cache.get(k)?.[1] ?? { ok: false, aircraft: [], t: now(), src: null, err: this.why() };
  }

  private why() { return this.feeds.filter(f => f.err).map(f => `${f.name}: ${f.err}`).join("; "); }

  private async refresh(key: [number, number, number], k: string, wait: number, lately: boolean) {
    if (wait > 0) await sleep(wait);
    const got = lately ? await this.again(key) : await this.first(f => f.askArea(key));
    if (got === undefined) return;                            // no budget for it just now
    let st: Raw;
    if (got === null) {
      st = { ...(this.cache.get(k)?.[1] ?? { aircraft: [], t: now(), src: null }), ok: false, err: this.why() };
    } else {
      const seen = new Map<string, Raw>();
      for (const a of got.acs) {
        const o = convert(a, got.t, key[0], key[1]);
        if (o && (!seen.has(o.id) || o.ts > seen.get(o.id)!.ts)) seen.set(o.id, o);
      }
      this.keepRaw(got);
      st = { ok: true, t: got.t, src: got.src, center: [key[0], key[1]], nm: key[2], aircraft: [...seen.values()] };
    }
    this.cache.delete(k);
    this.cache.set(k, [now(), st]);
    if (this.cache.size > MAX_AREAS) this.cache.delete(this.cache.keys().next().value!);
  }

  private keepRaw({ src, acs, t }: Got) {
    for (const a of acs) {
      const hx = String(a.hex || "").toLowerCase(), at = t - (a.seen || 0), old = this.raw.get(hx);
      if (hx && (!old || at >= old[0])) { this.raw.delete(hx); this.raw.set(hx, [at, src, a]); }
    }
    for (const hx of this.raw.keys()) { if (this.raw.size <= MAX_RAW) break; this.raw.delete(hx); }   // the longest unseen first
  }

  /** [feed time, feed name, the feed's whole record] for one aircraft; asked for by itself when no area had it lately */
  async record(hx: string): Promise<Hit | null> {
    if (!HEX_RE.test(hx)) return null;
    const hit = this.raw.get(hx);
    if (hit && now() - hit[0] <= 20) return hit;
    const got = await this.first(f => f.askHex(hx));
    if (got) this.keepRaw({ ...got, acs: got.acs.filter(a => String(a.hex || "").toLowerCase() === hx) });
    return this.raw.get(hx) ?? null;
  }
}
