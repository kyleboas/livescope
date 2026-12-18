// The few upstream requests Cloudflare's addresses can't make (adsb.lol rate-limits them, adsb.fi and OpenSky's login
// refuse them) go through livescope's relay on coding (relay/relay.py), reached over Workers VPC: the RELAY binding,
// a VPC service on the existing Cloudflare Tunnel, so the relay has no public hostname. Every request carries the
// shared key (the RELAY_KEY secret). Without the binding (wrangler dev on a laptop) they go straight out.
export interface RelayEnv {
  RELAY?: Fetcher;
  RELAY_KEY?: string;
}

export function upstream(env: RelayEnv | undefined, url: string, init: RequestInit = {}): Promise<Response> {
  if (!env?.RELAY || !env.RELAY_KEY) return fetch(url, init);
  const headers = new Headers(init.headers);
  headers.set("X-Relay-Key", env.RELAY_KEY);
  return env.RELAY.fetch("http://relay/?u=" + encodeURIComponent(url), { ...init, headers });
}
