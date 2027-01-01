// livescope on Cloudflare Workers: scope's worker with livescope's providers. Workers Builds deploys it on a push to
// main: `bash worker/build.sh` (scope beside this repo, its tools/build_site.py writing dist/), then `npx wrangler deploy`.
//
// - ADS-B areas (adsb.fi, else FlyItalyADSB, else adsb.lol) and aircraft cards: adsb.ts, the feeds and their allowances in one Durable
//   Object (feeds.ts), each area's answer also shared 2 s per Cloudflare location
// - the OpenSky world with its ocean estimates, and adsbdb routes: one Durable Object (world.ts), one budget for everyone
// - ACARS (airframes.io), LiveATC feeds, weather layers, ATIS and METARs
//
// Secrets (dashboard, Worker -> Settings -> Variables and Secrets): OPENSKY_CLIENT_ID and OPENSKY_CLIENT_SECRET, for a
// world snapshot every 90 s instead of 15 min; FLYITALYADSB_KEY, for the traffic while adsb.fi is down; RELAY_KEY, the relay's shared key (relay.ts).
import { atis, hazards, scope, type Env } from "../../scope/worker/src";
import { Acars } from "./acars";
import { MAX_NM, Traffic } from "./adsb";
import { LiveAtc } from "./liveatc";
import type { LiveFeeds } from "./feeds";
import type { LiveWorld } from "./world";

export { LiveFeeds } from "./feeds";
export { LiveWorld } from "./world";

const world = (env: Env) => (env.LIVE_WORLD as DurableObjectNamespace<LiveWorld>).getByName("world");

const feeds = (env: Env) => (env.LIVE_FEEDS as DurableObjectNamespace).getByName("feeds") as unknown as Pick<LiveFeeds, "area" | "record">;

export default scope(env => {
  const traffic = new Traffic(() => feeds(env)), acars = new Acars(), liveatc = new LiveAtc();
  return {
    maxNm: MAX_NM,
    features: ["aircraft", "acars", "wx", "listen", "liveatc"],
    edge: { traffic: 2, world: 5 },
    traffic: (_c, lat, lon, nm) => traffic.get(lat, lon, nm),
    world: c => world(c.env).world(),
    routes: (c, cs) => world(c.env).routes(cs),
    atis: (_c, id) => atis(id),
    endpoints: {
      aircraft: (c, s) => traffic.detail(c, s("hex", 7)),
      acars: (c, s) => acars.endpoint(c.ctx, s("hex", 7)),
      liveatc: (c, s) => liveatc.endpoint(c.ctx, s),
      wx: c => hazards(c.ctx),
    },
  };
});
