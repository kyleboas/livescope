# livescope

A watch-only, STARS-style scope of real-world air traffic, live at https://livescope.kyleboas.com.

ADS-B positions come from FlyItalyADSB (with a free key), else adsb.lol. The feeds cover up to 250 nm around the
middle of the view, and positions are eased between reports. You can zoom out to an orthographic globe,
or search for any airport by ICAO, IATA or name. Close in, runways are drawn to scale.

### Features

- **Procedures:** US airports show their SIDs, STARs and approaches (FAA CIFP). Pick one in the airport
  card to highlight it with its fixes.
- **Airport card:** frequencies, the current ATIS (FAA D-ATIS through atis.info, US only) and the latest
  METAR (aviationweather.gov), plus LiveATC.net: its link opens LiveATC's page for the airport in a new tab,
  which follows the airport you pick and closes from the header (LiveATC ✕). You pick a feed
  there and it plays in LiveATC's own player; their terms rule out playing their streams on this page.
  Click a frequency instead and LiveATC's own player for it opens in a window, as their Listen button does. The server
  finds the feed by LiveATC's usual names (`kjfk_twr_1191`, `kjfk_twr`) through their playlist files (`liveatc.py`;
  their search pages are behind a Cloudflare check); feeds named otherwise (`kord1n2_gnd_meter`) get LiveATC's
  frequency search instead. Safari starts it with Play unless liveatc.net is allowed to auto-play (Settings for
  www.liveatc.net ▸ Auto-Play ▸ Allow All Auto-Play).
- **Listen:** LISTEN (header) turns an aircraft's tag white while it is on the radio. Play LiveATC (its tab or
  app) and let the page hear it: in any browser, Safari included, through an audio input (the mic hearing the speakers,
  or BlackHole carrying the Mac's sound for a clean feed); in Chrome / Edge also by sharing LiveATC's tab with its audio.
  Safari, clean: `brew install --cask blackhole-2ch`, then `swift tools/listen-setup.swift` makes a "Speakers + BlackHole"
  output and switches the Mac's sound to it (`... off` switches back); the page picks BlackHole by itself.
  Whisper small.en fine-tuned on real ATC radio (TU Delft's ATCO2 model, as ONNX: `Japb62/whisper-atc-small-onnx`)
  writes each transmission down in the browser with transformers.js, on WebGPU where there is one (564 MB, else 290 MB
  on the CPU), downloaded once from Hugging Face. On real ATC clips it gets about 70% of words right where plain Whisper
  mostly invents sentences. The callsign heard ("Delta twelve thirty four", "November one two
  three alpha bravo", "three alpha bravo") is matched against the aircraft on the scope, whoever says it: the controller's call or the pilot's readback.
  Captions along the bottom show the last two transmissions in ATC shorthand (`DAL1234 cleared to land RWY 22L`,
  `FL350`, `HDG 270`, `121.0`), the callsign in white, and the one still being heard below them; LISTEN's panel turns them off. Nothing is sent anywhere.
- **Live audio:** airports listed in `SITE["audio"]` (`site.py`) get ▶ buttons in their card that play the
  stream on the page; it keeps playing as you move around, and the header's ■ button stops it. Any stream
  the browser can play works, e.g. your own receiver through Icecast. None are listed yet: LiveATC.net's
  streams play fine but their terms forbid third-party use, so add theirs only with their permission.
- **Ground maps:** zoomed in to an airport (GND / FLD), its taxiways, aprons, terminals and gates come
  from OpenStreetMap. The server fetches them once through Overpass, in the background, and caches them
  for 30 days in `livedata/ground/`. Zoomed in, the scope takes an ASDE-X look: a grey field, navy taxiways, blue buildings, black runways, airplanes pointing along their track (cargo orange, airport vehicles purple), and no trails behind aircraft on the ground.
- **Aircraft card:** click an aircraft for everything the feed has on it, as on ADS-B Exchange: type and
  its name, owner/operator, year built, country of registration, category, barometric and GPS altitude,
  ground/indicated/true speed and Mach, track and headings, roll, wind and air temperature, autopilot
  settings (selected altitude and heading, modes, QNH), signal (source, last seen, messages, RSSI) and
  accuracy (NACp, NIC, SIL ...). IAS, Mach, wind and the like only come
  from aircraft that send them (mostly over Europe).
- **ACARS:** the aircraft card also lists the datalink messages the aircraft sent and received over the last
  12 h (VHF ACARS, VDL2, HFDL and SATCOM), as heard by [airframes.io](https://app.airframes.io)'s volunteer
  feeders, newest first. Most are airline and FMS reports, but some are ATC: CPDLC (shown encoded, as sent),
  ATIS requests and oceanic or departure clearances. It only covers aircraft near a feeder or on SATCOM. The
  server asks airframes.io at most once a minute per aircraft (their anonymous API allows 60 requests a minute).
- **ALL / ARR / DEP / ARR+DEP** (bottom right) greys out and untags everything except the picked
  airport's arrivals and/or departures.
  - ADS-B has no flight plan, so these are guessed from track, altitude and climb/descent. Traffic goes
    to a nearby airport when it fits that one better.
  - Scheduled routes from adsbdb.com take precedence when the aircraft's position fits them.
- **ALT min–max** (header) greys out and untags traffic outside the band. It takes hundreds of feet,
  feet or FL350.
- **Worldwide traffic:** zoomed out past the 250 nm the live feeds cover, the globe shows every
  airborne aircraft as a dot, from OpenSky's `/states/all`.
  - Anonymously, that's one snapshot every 15 min. Set `OPENSKY_CLIENT_ID` / `OPENSKY_CLIENT_SECRET`
    (a free OpenSky API client) to get one every 90 s.
  - Each airline flight's dot carries where it's from and going (its adsbdb.com route, looked up in the background
    for every airline callsign, 4 a second), when the aircraft is roughly between the two. So the airport's
    arrivals list (BOARD under ARR / DEP) has every flight known to end there, however far out.
  - No free feed covers the oceans, so airliners that leave every receiver's range at cruise are
    carried on as estimates (hollow rings). Over the North Atlantic, one lined up on one of the day's North
    Atlantic Tracks (from natTrak, refreshed every 30 min) follows that track's waypoints, then heads for its
    scheduled destination. Hovering it shows e.g. `→ KJFK via NAT C`. Anything else heads straight for its
    scheduled destination, or carries straight on.
  - The estimates are drawn zoomed in too (where the live feed doesn't have the aircraft), so the oceans aren't empty
    up close. The server saves them with the world snapshot, so a restart carries them on instead of starting over.
- **Weather:** the Layers menu's *Weather* group (all off by default) draws SIGMETs (US, convective ones in magenta, and
  international), G-AIRMETs (US: IFR, mountain obscuration, turbulence, icing, surface wind, low-level wind shear), Center
  Weather Advisories (US) and PIREPs from the last 2 h (triangles, filled when they report turbulence or icing, red when
  urgent; airline AIREPs as dots, a separate toggle). Click inside an area or on a report for its full text, times and
  altitudes. The server fetches it all, worldwide and keyless, every 5 min while someone has a layer on. No TFRs or other
  NOTAMs: tfr.faa.gov refuses the server's hosting network, and the FAA's only NOTAM feed now is its NMS API, which needs
  credentials the FAA hands out on request.
- **Split view:** the layout button (bottom left) cycles between one scope, big + small, and an even
  split. Each scope has its own view and layers; the second opens on the airport's field.
- **Measure:** right-drag or shift-drag (long-press then drag on touch) shows distance and bearing. If
  the line starts or ends on an aircraft, it also shows the time at that aircraft's ground speed.
- **Layers:** the stack button turns map layers on and off.
- **Views:** GND / FLD / APP / CTR / GLOBE set the zoom. The URL keeps the view (`#EGLL/40`,
  `#lat,lon,half-width-nm`).

## Run

It runs on [scope](https://github.com/kyleboas/scope), the shared scope server and client. Check both out side by side:

```
git clone https://github.com/kyleboas/scope
git clone https://github.com/kyleboas/livescope
python3 scope/server.py livescope --port 8799     # Python 3.10+, standard library only
```

Then open http://localhost:8799. Optional: `OPENSKY_CLIENT_ID` / `OPENSKY_CLIENT_SECRET` for the faster worldwide picture, and
`FLYITALYADSB_KEY` (free at https://flyitalyadsb.com/data/api/) for the traffic: without it only adsb.lol is asked, 500 times a day at most.

On a server, `deploy/install-service.sh` installs it as a locked-down system service that takes the FlyItalyADSB
key and OpenSky client from agent-secrets (`sudo secret livescope flyitalyadsb-key`, `opensky-client-id` and
`opensky-client-secret` the same way, then `sudo bash deploy/install-service.sh`) and pulls both repos every minute, so a
push to GitHub deploys.

## Cloudflare Workers

livescope also runs as a Cloudflare Worker (`worker/`, `wrangler.jsonc`): scope's Worker with livescope's providers in
TypeScript, giving the same answers as the Python. The ADS-B feed runs in one Durable Object
(`worker/feeds.ts`, `LiveFeeds`) and is adsb.lol alone, so everyone shares one fetch of a place and one daily allowance
(500 requests, or a key's own with the Worker secret `ADSBLOL_KEY`); refetches slow down from every 5 s as it runs down. The OpenSky world with its ocean estimates, and adsbdb routes, run in one
Durable Object (`worker/world.ts`, `LiveWorld`), so there is one snapshot and one budget for everyone; it keeps the
last snapshot and the estimated aircraft in its storage, so it starts with the world to show. ACARS and LiveATC are
`worker/acars.ts` and `worker/liveatc.ts`. adsb.lol rate-limits Cloudflare's shared addresses, and OpenSky's login refuses them, so
those requests go through a small relay on coding (`relay/relay.py`, installed with `sudo bash deploy/install-relay.sh`):
the Worker reaches it over Workers VPC (the `RELAY` binding, a VPC service on a tunnel of its own, livescope-relay, run on coding as livescope-relay-tunnel.service, so it has no
public hostname), every request carries a shared key (`RELAY_KEY`), and it only fetches those feeds' URLs. The OpenSky client is the Worker's secrets `OPENSKY_CLIENT_ID` and
`OPENSKY_CLIENT_SECRET` (set in the dashboard, never in the repo). Cloudflare's Workers Builds deploys it on a push to
`main` (`bash worker/build.sh`, then `npx wrangler deploy`). To try it (the OpenSky client, if any, in
`livescope/.dev.vars`, which git ignores):

```
python3 scope/tools/build_site.py livescope livescope/dist --no-charts
cd livescope && npx wrangler dev
```

## Files

```
deploy/        install-service.sh: the system service, its secrets and auto-deploy; install-relay.sh: the relay's service and its tunnel
relay/         relay.py: fetches the feeds that refuse Cloudflare, for the Worker (Workers VPC only, keyed, allowlisted)
site.py        the site's settings and which providers it uses
adsb.py        ADS-B traffic (FlyItalyADSB, adsb.lol), OpenSky world + ocean estimates (North Atlantic Tracks), routes
hazards.py     SIGMETs, G-AIRMETs, CWAs and PIREPs (aviationweather.gov) for the weather layers
acars.py       ACARS messages for the aircraft card, from airframes.io
liveatc.py     finds the LiveATC.net feed for a frequency in the airport card
worker/        the Cloudflare Worker: adsb.ts, world.ts (a Durable Object), acars.ts, liveatc.ts, relay.ts, build.sh
wrangler.jsonc its Cloudflare settings
ios/           the scope as a native iPhone and iPad app (see its README)
```

ATIS and METARs come from scope's `scope/weather.py`. Not for navigation. Data sources: [NOTICE.md](NOTICE.md). MIT ([LICENSE](LICENSE)).
