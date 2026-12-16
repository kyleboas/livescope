"""livescope (https://livescope.kyleboas.com): real-world traffic from public ADS-B feeds."""
import acars
import adsb
import board
import boats
import hazards
import history
import liveatc
import memreport
import swim
import recent
from scope.weather import Atis

SITE = {
    "name": "livescope",
    "title": "livescope",
    "url": "https://livescope.kyleboas.com",
    "old_hosts": ["liveatc."],            # the site's first name, 301-redirected here
    "port": 8799,
    "about": "real ADS-B traffic anywhere, on a STARS-style scope that zooms out to the globe",
    # links shown in the page: the feed by name, and an aircraft's page by its ICAO hex
    "src_links": {"adsb.lol": "https://adsb.lol", "adsb.fi": "https://adsb.fi"},
    "hex_link": ["https://adsb.lol/?icao={hex}", "{HEX} on adsb.lol"],
    "world_link": ["https://opensky-network.org", "OpenSky"],
    # live audio in the airport card: ICAO -> [[label, stream URL], ...], any MP3/AAC/Ogg stream the browser can
    # play (an Icecast mount from your own receiver, say). LiveATC.net's streams need their permission first:
    # their terms forbid third-party use. e.g. {"KJFK": [["TWR 119.1", "https://…/kjfk_twr"]]}
    "audio": {},
    # an airborne aircraft that drops out of the feed (terrain, the edge of coverage) coasts on this many seconds past the
    # usual 20 s of dead reckoning, drawn as a guess (hollow, CST); not one low near an airport (see scope's coastable)
    "coast_s": 90,
    # trail dots where the aircraft was 4, 8, … s ago, following it evenly (not stopping, then catching up every 4 s)
    "smooth_trails": True,
}


def flights():
    """FAA TFMS flight data (swim.Flights) when its SCDS subscription is set up on this server, else None"""
    cfg = swim.config("tfms")
    if not cfg:
        return None
    if not swim.available():
        print("livescope: SWIM tfms is configured but the Solace library isn't installed (deploy/install-service.sh)", flush=True)
        return None
    fl = swim.Flights()
    swim.Feed("tfms", cfg, fl.on_message)
    return fl


def providers(airports=None):
    """The site's data: traffic is required; world, routes and atis are optional (left out = feature off)."""
    m = memreport.mark                        # where the memory goes: memreport.py, in the journal
    m("airports", airports)                    # scope's airports and runways (the page was loaded before this)
    fl = flights()
    m("swim", fl)
    routes, traffic = adsb.Routes(fl, airports), adsb.Traffic()
    m("routes", routes)
    m("traffic", traffic)
    world = adsb.World(routes, fl)
    m("world", world)
    tl = recent.Recent(world)
    m("recent", tl)
    ships = boats.Boats()
    m("boats", ships)
    hist = history.History(tl, airports)
    m("history", hist)
    wx, ac, la, atis = hazards.Hazards(), acars.Acars(), liveatc.LiveAtc(), Atis()
    brd = board.Board(hist, airports, fl, routes)
    for name, obj in (("wx", wx), ("acars", ac), ("liveatc", la), ("atis", atis), ("board", brd)):
        m(name, obj)
    memreport.start()
    return {"traffic": traffic, "world": world, "routes": routes, "atis": atis,
            "max_nm": adsb.MAX_NM, "features": ["aircraft", "acars", "boats", "wx", "history", "listen", "board", "liveatc"] + (["fplan"] if fl else []),
            "endpoints": {"aircraft": traffic.detail, "boats": ships.get, "wx": wx.get, "acars": ac.endpoint, "liveatc": la.endpoint,
                          "history": hist.endpoint, "board": brd.endpoint,
                          **({"fplan": lambda s: fl.plan(s("cs", 8))} if fl else {})}}
