// liveatc.py in TypeScript: the LiveATC.net feed for an airport frequency, found through LiveATC's playlist files
// (/play/<mount>.pls; its search pages are behind a Cloudflare check) by the usual mount names: kjfk_twr_1191,
// kjfk_twr, kjfk_twr2. What each mount answered is kept a day in this Cloudflare location's cache; each isolate keeps to
// 60 playlist requests a minute, and a failed request isn't kept (a hiccup isn't "no feed").
const PLS = "https://www.liveatc.net/play/{}.pls";
const FRESH_S = 86400, BUDGET = 60;
const SUFFIX: Record<string, string> = { TWR: "twr", GND: "gnd", CLD: "del", DEL: "del", CLNC: "del", ATIS: "atis", "D-ATIS": "atis",
  APP: "app", DEP: "dep", CTAF: "ctaf", UNIC: "ctaf" };
const UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";

export class LiveAtc {
  private calls: number[] = [];
  private err = "";

  /** the feed's title, or null if LiveATC has no such mount (or the budget is used up) */
  private async title(ctx: ExecutionContext, mount: string): Promise<string | null> {
    const key = new Request("https://cache.livescope/liveatc/" + mount);
    const kept = await caches.default.match(key);
    if (kept) return (await kept.json<{ t: string | null }>()).t;
    const now = Date.now() / 1000;
    this.calls = this.calls.filter(c => now - c < 60);
    if (this.calls.length >= BUDGET) return null;
    this.calls.push(now);
    let t: string | null = null;
    try {
      const r = await fetch(PLS.replace("{}", mount), { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(8000) });
      if (!r.ok) { this.err = `${r.status}: ${r.statusText}`.slice(0, 120); return null; }
      const body = (await r.text()).slice(0, 2000);
      this.err = "";
      if (body.startsWith("[playlist]")) {
        const m = /^Title1=(.*)$/m.exec(body);
        t = m ? m[1].trim() : mount;
      }
    } catch (e) {
      this.err = (e instanceof Error ? `${e.name}: ${e.message}` : String(e)).slice(0, 120);
      return null;
    }
    ctx.waitUntil(caches.default.put(key, new Response(JSON.stringify({ t }), { headers: { "cache-control": `max-age=${FRESH_S}` } })));
    return t;
  }

  /** /api/live/liveatc?id=KJFK&t=TWR&f=119.100: {mount, title} of the feed, or {} when none is found */
  async endpoint(ctx: ExecutionContext, s: (k: string, n?: number) => string): Promise<unknown> {
    const icao = s("id", 4).toUpperCase(), kind = s("t", 8).toUpperCase(), fs = s("f", 8).trim();
    const mhz = Number(fs);
    if (!fs || !Number.isFinite(mhz)) return {};
    if (!/^[A-Z0-9]{3,4}$/.test(icao) || !Object.hasOwn(SUFFIX, kind) || !(mhz >= 108 && mhz < 137)) return {};
    const i = icao.toLowerCase(), suf = SUFFIX[kind], d = mhz.toFixed(3).replace(".", "");
    const fd = d.slice(0, Math.max(4, d.replace(/0+$/, "").length));    // 119.100 -> 1191, 121.875 -> 121875, 120.000 -> 1200
    for (const mount of [`${i}_${suf}_${fd}`, `${i}_${suf}`, `${i}_${suf}2`]) {
      const t = await this.title(ctx, mount);
      if (!t) continue;
      const other = (t.match(/\b1[1-3]\d\.\d{1,3}\b/g) || []).filter(x => Math.abs(Number(x) - mhz) > 0.003);
      if (other.length) continue;                  // its title names another frequency
      return { mount, title: t };
    }
    return this.err ? { error: this.err } : {};
  }
}
