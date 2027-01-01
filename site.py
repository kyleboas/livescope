"""livescope (https://livescope.kyleboas.com): real-world traffic from public ADS-B feeds."""
import acars
import adsb
import hazards
import liveatc
from scope.weather import Atis

SITE = {
    "name": "livescope",
    "title": "livescope",
    "url": "https://livescope.kyleboas.com",
    "old_hosts": ["liveatc."],            # the site's first name, 301-redirected here
    "port": 8799,
    "about": "real ADS-B traffic anywhere, on a STARS-style scope that zooms out to the globe",
    # links shown in the page: the feed by name, and an aircraft's page by its ICAO hex
    "src_links": {"Flight data: adsb.fi": "https://adsb.fi",
                  "FlyItalyADSB (flyitalyadsb.com), CC BY-SA 4.0": "https://flyitalyadsb.com", "adsb.lol": "https://adsb.lol"},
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


def providers():
    """The site's data: traffic is required; world, routes and atis are optional (left out = feature off)."""
    routes = adsb.Routes()
    traffic, world = adsb.Traffic(routes), adsb.World(routes)
    wx, ac, la, atis = hazards.Hazards(), acars.Acars(), liveatc.LiveAtc(), Atis()
    return {"traffic": traffic, "world": world, "routes": routes, "atis": atis,
            "max_nm": adsb.MAX_NM, "features": ["aircraft", "acars", "wx", "listen", "liveatc"],
            "endpoints": {"aircraft": traffic.detail, "wx": wx.get, "acars": ac.endpoint, "liveatc": la.endpoint}}
