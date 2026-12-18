// acars.py in TypeScript: the datalink messages an aircraft has sent and received lately (VHF ACARS, VDL2, HFDL and
// SATCOM), as heard by airframes.io's volunteer feeders. Anonymous use of their API is allowed at 60 requests a minute
// per IP, so each aircraft's answer is kept a minute in this Cloudflare location's cache, and each isolate keeps to 30 a
// minute. Attribution, as airframes.io asks: "Data provided by Airframes.io and its community of feeders".
import { pyRound } from "../../scope/worker/src";
import { HEX_RE } from "./adsb";

const URL_MSGS = "https://api.airframes.io/v1/messages?";
const FRESH_S = 60, BUDGET = 30, SINCE_H = 12, KEEP = 60, TEXT_MAX = 2000;
const LINKS: Record<string, string> = { acars: "VHF ACARS", vdl: "VDL2", hfdl: "HFDL", "aero-acars": "SATCOM", satcom: "SATCOM", iridium: "Iridium" };
const LABELS: Record<string, string> = {
  H1: "FMS / airline", AA: "CPDLC (uplink)", BA: "CPDLC (downlink)", A6: "ADS-C request", B6: "ADS-C report",
  A9: "ATIS", B9: "ATIS request", A0: "FANS application", B0: "ATC logon", AB: "ATC", BB: "ATC", A7: "clearance",
  B3: "departure clearance request", A3: "departure clearance", A1: "oceanic clearance", B2: "oceanic clearance request",
  A4: "PDC acknowledgement", C1: "free text to crew", SA: "media advisory", Q0: "link test", _d: "general response",
  "5Z": "airline (out of range)", "80": "airline report", "10": "airline", "15": "airline", "16": "airline", "20": "airline",
  "21": "airline", "22": "airline", "2Z": "airline", "30": "airline", "37": "airline", "39": "airline", "44": "airline", "4A": "airline",
  QA: "OUT report", QB: "OFF report", QC: "ON report", QD: "IN report", QE: "OUT / fuel", QF: "OFF / destination",
  QG: "OUT / return in", QH: "OUT report", QK: "landing", QL: "arrival", QM: "arrival", QN: "diversion",
  QP: "OUT", QQ: "OFF", QR: "ON", QS: "IN", QT: "OUT / return in", "54": "voice contact request", "57": "position report",
  "58": "position report", RA: "printer (to crew)", SQ: "ground station squitter",
};
const UP = ["AA", "A6", "A9", "A7", "A3", "A1", "A4", "AB", "C1", "RA"];
const TAGS: [string, string][] = [[".AT1.", "CPDLC (encoded)"], [".CR1.", "CPDLC connect request"], [".CC1.", "CPDLC connect confirm"],
  [".DR1.", "CPDLC disconnect"], [".ADS.", "ADS-C (encoded)"], [".TI2/", "ATIS request"]];
const UA = { "User-Agent": "livescope/1 (livescope.kyleboas.com)", Accept: "application/json" };
const get = (o: Record<string, string>, k: string) => (Object.hasOwn(o, k) ? o[k] : undefined);

/** '2026-11-14T17:26:31.558Z' -> unix seconds */
function isoT(s: unknown): number | null {
  if (typeof s !== "string" || s.length < 19) return null;
  const t = Date.parse(s.slice(0, 19) + "Z"), f = Number("0" + s.slice(19).replace(/Z+$/, ""));
  return Number.isFinite(t) && Number.isFinite(f) ? t / 1000 + f : null;
}

type Msg = { t: number; label: string; what: string; up: boolean; link: string; freq: unknown; flight: string; near: string; text: string };

export function tidy(m: any): Msg | null {
  if (!m || typeof m !== "object") return null;
  const t = isoT(m.timestamp || m.createdAt);
  const text = String(m.text || "").replace(/\r\n/g, "\n").replace(/\r/g, "\n").replace(/^\n+|\n+$/g, "");
  if (t === null || !text) return null;
  const label = m.label || "", kind = m.sourceType || "", d = m.linkDirection;
  const up = d === "uplink" || d === "downlink" ? d === "uplink" : UP.includes(label);
  const st = m.station || {};
  let what = get(LABELS, label) || "";
  for (const [tag, w] of TAGS) if (text.slice(0, 40).includes(tag)) { what = w; break; }
  return { t: pyRound(t, 1), label, what, up, link: get(LINKS, kind) ?? kind, freq: m.frequency ?? null, flight: m.flightNumber || "",
           near: st.nearestAirportIcao || "", text: [...text].slice(0, TEXT_MAX).join("") };
}

/** several feeders often hear the same message: keep its first copy. Newest first. */
export function dedupe(msgs: Msg[]): Msg[] {
  const out: Msg[] = [], seen = new Map<string, number>();
  for (const m of [...msgs].sort((a, b) => a.t - b.t)) {
    const k = JSON.stringify([m.label, m.text]);
    if (seen.has(k) && m.t - seen.get(k)! < 300) continue;
    seen.set(k, m.t);
    out.push(m);
  }
  return out.reverse().slice(0, KEEP);
}

export class Acars {
  private calls: number[] = [];
  private busy = new Map<string, Promise<unknown>>();

  async endpoint(ctx: ExecutionContext, hexArg: string): Promise<unknown> {
    const hx = hexArg.toLowerCase();
    if (!HEX_RE.test(hx) || hx.startsWith("~")) return { ok: false, error: "bad hex" };
    const key = new Request("https://cache.livescope/acars/" + hx);
    const kept = await caches.default.match(key);
    if (kept) return kept.json();
    const going = this.busy.get(hx);
    if (going) return going;
    const t = Date.now() / 1000;
    this.calls = this.calls.filter(c => t - c < 60);
    if (this.calls.length >= BUDGET) return { ok: false, hex: hx, error: "busy, try again in a minute" };
    this.calls.push(t);
    const p = this.fetch(hx).then(body => {
      ctx.waitUntil(caches.default.put(key, new Response(JSON.stringify(body), { headers: { "cache-control": `max-age=${FRESH_S}` } })));
      return body;
    }, e => ({ ok: false, hex: hx, error: "airframes.io: " + (e instanceof Error ? e.name : "error") }))
      .finally(() => this.busy.delete(hx));
    this.busy.set(hx, p);
    return p;
  }

  private async fetch(hx: string) {
    const since = new Date(Date.now() - SINCE_H * 3600e3).toISOString().slice(0, 19) + "Z";
    const q = new URLSearchParams({ icao: hx.toUpperCase(), limit: "100", since });
    const r = await fetch(URL_MSGS + q, { headers: UA, signal: AbortSignal.timeout(8000) });
    if (!r.ok) throw new Error("HTTP " + r.status);
    const raw = await r.json();
    const msgs = dedupe((Array.isArray(raw) ? raw : []).map(tidy).filter((m): m is Msg => m !== null));
    return { ok: true, hex: hx, t: pyRound(Date.now() / 1000, 1), since_h: SINCE_H, msgs };
  }
}
