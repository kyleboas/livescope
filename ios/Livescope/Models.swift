import Foundation

// The server's answers are compact arrays of mixed values, so they are read through these rather than Codable.
typealias Obj = [String: Any]
func arr(_ v: Any?) -> [Any] { v as? [Any] ?? [] }
func obj(_ v: Any?) -> Obj { v as? Obj ?? [:] }
func str(_ v: Any?) -> String { v as? String ?? (v as? NSNumber)?.stringValue ?? "" }
func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
func dbl(_ v: Any?) -> Double { num(v) ?? 0 }
func int(_ v: Any?) -> Int { dbl(v).isFinite ? Int(dbl(v).rounded()) : 0 }
func flag(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
func ll(_ v: Any?) -> LL { let a = arr(v); return a.count >= 2 ? LL(dbl(a[0]), dbl(a[1])) : LL(0, 0) }
func lls(_ v: Any?) -> [LL] { arr(v).map { ll($0) } }
extension Array { subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil } }

struct Localizer {
    let type, ident: String
    let freq, course: Double
    let at: LL
    let gs: Double?
    init?(_ v: Any?) {
        let a = arr(v); guard a.count >= 6 else { return nil }
        type = str(a[0]); ident = str(a[1]); freq = dbl(a[2]); course = dbl(a[3]); at = LL(dbl(a[4]), dbl(a[5])); gs = num(a[safe: 6])
    }
}

struct Runway {
    let e1, e2: String
    let a, b: LL
    let width: Double
    let loc1, loc2: Localizer?
    init?(_ v: Any) {
        let r = arr(v); guard r.count >= 7 else { return nil }
        e1 = str(r[0]); e2 = str(r[1]); a = LL(dbl(r[2]), dbl(r[3])); b = LL(dbl(r[4]), dbl(r[5])); width = dbl(r[6])
        loc1 = Localizer(r[safe: 7]); loc2 = Localizer(r[safe: 8])
    }
}

struct Freq: Hashable { let kind, name: String; let mhz: Double }

final class Airport: Identifiable {
    let id, iata, name, city, country, kind: String       // kind: L, M, S, or W (a seaplane base)
    let lat, lon, elev: Double
    let runways: [Runway]
    let freqs: [Freq]
    init?(_ v: Any?) {
        let a = arr(v); guard a.count >= 9, num(a[5]) != nil, num(a[6]) != nil else { return nil }
        id = str(a[0]); iata = str(a[1]); name = str(a[2]); city = str(a[3]); country = str(a[4])
        lat = dbl(a[5]); lon = dbl(a[6]); elev = dbl(a[7]); kind = str(a[8])
        runways = arr(a[safe: 9]).compactMap { Runway($0) }
        freqs = arr(a[safe: 10]).map { let f = arr($0); return Freq(kind: str(f[safe: 0]), name: str(f[safe: 1]), mhz: dbl(f[safe: 2])) }
    }
}

final class Aircraft: Identifiable {
    let id, cs, hex, type, reg, sq, emer, cat: String
    let lat, lon, alt, gs, hdg, vs, ts: Double
    let ground: Bool
    private(set) lazy var key = cs.trimmingCharacters(in: .whitespaces).uppercased()   // as routes and flows are looked up by
    var low: Bool?                        // near an airport and low: worked out once per report (coasting)

    init(id: String, cs: String, hex: String, lat: Double, lon: Double, alt: Double, gs: Double, hdg: Double, vs: Double,
         type: String, reg: String, sq: String, emer: String, cat: String, ground: Bool, ts: Double) {
        self.id = id; self.cs = cs; self.hex = hex; self.lat = lat; self.lon = lon; self.alt = alt; self.gs = gs
        self.hdg = hdg; self.vs = vs; self.type = type; self.reg = reg; self.sq = sq; self.emer = emer; self.cat = cat
        self.ground = ground; self.ts = ts
    }
    convenience init?(_ v: Any) {
        let o = obj(v); guard let la = num(o["lat"]), let lo = num(o["lon"]) else { return nil }
        self.init(id: str(o["id"]), cs: str(o["cs"]), hex: str(o["hex"]), lat: la, lon: lo, alt: dbl(o["alt"]), gs: dbl(o["gs"]),
                  hdg: dbl(o["hdg"]), vs: dbl(o["vs"]), type: str(o["type"]), reg: str(o["reg"]), sq: str(o["sq"]), emer: str(o["emer"]),
                  cat: str(o["cat"]), ground: flag(o["ground"]), ts: dbl(o["ts"]))
    }
}

/// What the live feed (or a replay) has at one moment.
final class Feed {
    var ok = true, t = 0.0, src = "", err = ""
    var center: LL?
    var nm = 0.0
    var aircraft: [Aircraft] = []
    private var index: [String: Aircraft]?
    func by(_ id: String?) -> Aircraft? {
        guard let id else { return nil }
        if index == nil { index = Dictionary(aircraft.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        return index?[id]
    }
    func changed() { index = nil }
    init() {}
    init(_ o: Obj) {
        ok = flag(o["ok"]); t = dbl(o["t"]); src = str(o["src"]); err = str(o["err"]); nm = dbl(o["nm"])
        if arr(o["center"]).count == 2 { center = ll(o["center"]) }
        aircraft = arr(o["aircraft"]).compactMap { Aircraft($0) }
    }
}

/// One row of the worldwide picture; an estimate (out of every receiver's range) also has where it is going and when it was last seen.
struct WorldAc {
    let hex: String
    var lat, lon, trk, gs, alt, ts: Double                // alt in hundreds of feet
    let cs: String
    let gnd: Bool
    let to: String
    var seen: Double
    init?(_ v: Any, est: Bool) {
        let r = arr(v); guard r.count >= 8 else { return nil }
        hex = str(r[0]); lat = dbl(r[1]); lon = dbl(r[2]); trk = dbl(r[3]); gs = dbl(r[4]); alt = dbl(r[5]); ts = dbl(r[6]); cs = str(r[7])
        gnd = est ? false : int(r[safe: 8]) == 1
        to = est ? str(r[safe: 8]) : ""
        seen = est ? dbl(r[safe: 9]) : 0
    }
}
struct World {
    var t = 0.0, every = 90.0
    var ac: [WorldAc] = [], est: [WorldAc] = []
}
struct WorldPt { let p: LL; let r: WorldAc; let m: Oth; let k: Int; let est: Bool }

struct Boat {
    let mmsi: Int
    let lat, lon, sog, cog, hdg, ts: Double
    let name, dest: String
    let type, nav: Int
    init?(_ v: Any) {
        let b = arr(v); guard b.count >= 11 else { return nil }
        mmsi = int(b[0]); lat = dbl(b[1]); lon = dbl(b[2]); sog = dbl(b[3]); cog = dbl(b[4]); hdg = num(b[5]) ?? -1; ts = dbl(b[6])
        name = str(b[7]); type = int(b[8]); dest = str(b[9]); nav = int(b[10])
    }
    /// Where it is now: carried on along its course, for at most 10 minutes.
    func pos(_ t: Double) -> (LL, Double) {
        let h = hdg >= 0 ? hdg : cog
        if !(sog > 0.5) || cog < 0 { return (LL(lat, lon), h) }
        return (dest(at: t), h)
    }
    private func dest(at t: Double) -> LL { Livescope.dest(lat, lon, cog, sog / 3600 * clamp(t - ts, 0, 600)) }
    var kind: String {
        let k = [30: "Fishing", 31: "Towing", 32: "Towing", 33: "Dredging", 34: "Diving", 35: "Military", 36: "Sailing", 37: "Pleasure craft",
                 50: "Pilot", 51: "Search and rescue", 52: "Tug", 53: "Port tender", 55: "Law enforcement", 58: "Medical"]
        if let n = k[type] { return n }
        switch type {
        case 40..<50: return "High-speed craft"
        case 60..<70: return "Passenger"
        case 70..<80: return "Cargo"
        case 80..<90: return "Tanker"
        case 20..<30: return "Wing in ground"
        default: return ""
        }
    }
}

final class WxArea {
    struct Ring { let r: [LL]; let q: Poly; let wrap: Bool; let mid: LL }
    let k, name, hz, alt, text: String
    let from, to: Double
    let rings: [Ring]
    init(_ v: Any) {
        let o = obj(v)
        k = str(o["k"]); name = str(o["name"]); hz = str(o["hz"]); alt = str(o["alt"]); text = str(o["text"])
        from = dbl(o["from"]); to = dbl(o["to"])
        // each ring with its longitudes shifted past 180 when it crosses the antimeridian, and a spot for its label
        rings = arr(o["poly"]).compactMap { v in
            let r = lls(v); guard !r.isEmpty else { return nil }
            let lons = r.map(\.lon), wrap = lons.max()! - lons.min()! > 180
            let q = wrap ? r.map { LL($0.lat, $0.lon < 0 ? $0.lon + 360 : $0.lon) } : r
            let n = Double(q.count)
            return Ring(r: r, q: Poly(q), wrap: wrap, mid: LL(q.reduce(0) { $0 + $1.lat } / n, wrap180(q.reduce(0) { $0 + $1.lon } / n)))
        }
    }
    var layer: String { k == "airmet" ? "airmet" : k == "cwa" ? "cwa" : "sigmet" }
    var kindName: String { ["sigmet": "SIGMET", "csigmet": "Convective SIGMET", "isigmet": "SIGMET", "airmet": "G-AIRMET", "cwa": "CWA"][k] ?? k.uppercased() }
}
final class Pirep {
    let at: LL
    let fl, kind: Int                     // fl -1 when not given; kind 0 AIREP, 1 PIREP, 2 urgent
    let ts: Double
    let raw, turb, ice: String
    init?(_ v: Any) {
        let p = arr(v); guard p.count >= 6 else { return nil }
        at = LL(dbl(p[0]), dbl(p[1])); fl = int(p[2]); kind = clamp(int(p[3]), 0, 2); ts = dbl(p[4]); raw = str(p[5])
        turb = str(p[safe: 6]); ice = str(p[safe: 7])
    }
}
enum WxItem { case area(WxArea), pirep(Pirep) }

struct ProcRow { let kind, name, trans: String; let pts, missed: [LL] }
final class ProcSet {
    let rows: [ProcRow]
    let fixes: [String: LL]
    var center: LL
    init?(_ v: Any, center c: LL?) {
        let o = obj(v)
        rows = arr(o["p"]).map { let r = arr($0)
            return ProcRow(kind: str(r[safe: 0]), name: str(r[safe: 1]), trans: str(r[safe: 2]), pts: lls(r[safe: 3]), missed: lls(r[safe: 4])) }
        fixes = obj(o["f"]).mapValues { ll($0) }
        guard let q = c ?? rows.first?.pts.first ?? rows.first?.missed.first else { return nil }
        center = q
    }
}
struct ProcPick: Equatable { let apt, kind, name: String }

final class GroundMap {
    struct Named { let name: String; let pts: [LL] }
    let tw, tl: [Named]
    let ap: [Poly]
    let tm: [(String, Poly)]
    let pp: [(String, LL)]
    let hp: [[LL]]
    init(_ o: Obj) {
        func named(_ k: String) -> [Named] { arr(o[k]).map { let a = arr($0); return Named(name: str(a[safe: 0]), pts: lls(a[safe: 1])) } }
        tw = named("tw"); tl = named("tl")
        ap = arr(o["ap"]).map { Poly(lls($0)) }
        tm = named("tm").map { ($0.name, Poly($0.pts)) }
        pp = arr(o["pp"]).map { let a = arr($0); return (str(a[safe: 0]), LL(dbl(a[safe: 1]), dbl(a[safe: 2]))) }
        hp = arr(o["hp"]).map { lls($0) }
    }
    func onApron(_ la: Double, _ lo: Double) -> Bool { ap.contains { $0.has(la, lo) } || tm.contains { $0.1.has(la, lo) } }
}
enum Loaded<T> { case pending, none, noFit, ready(T)
    var value: T? { if case .ready(let v) = self { return v }; return nil }
    var isPending: Bool { if case .pending = self { return true }; return false }
}

struct Route {
    let from, to: String
    let a, b: LL?
    let filed: Bool
    init?(_ v: Any) {
        let r = arr(v); guard r.count >= 6 else { return nil }
        from = str(r[0]); to = str(r[3])
        a = num(r[1]).flatMap { la in num(r[2]).map { LL(la, $0) } }
        b = num(r[4]).flatMap { la in num(r[5]).map { LL(la, $0) } }
        filed = str(r[safe: 6]) == "filed"
    }
}

struct FiledPlan {
    let id: String
    let got: Date
    let dep, arr, route: String
    let pts: [(String, LL)]
    let line: [LL]
    init(_ o: Obj, id: String) {
        self.id = id; got = Date()
        dep = str(o["dep"]); arr = str(o["arr"]); route = str(o["route"])
        let p = obj(o["plan"])
        pts = Livescope.arr(p["pts"]).map { let a = Livescope.arr($0); return (str(a[safe: 0]), LL(dbl(a[safe: 1]), dbl(a[safe: 2]))) }
        line = lls(p["line"])
    }
}

final class Flight: Identifiable {
    struct Pt { let t, lat, lon, alt, gs, trk: Double; let k: Int }      // k: 0 airborne, 1 on the ground, 2 estimated
    let t0, t1, top: Double
    let cs, from, to: String
    let gnd, live: Bool
    let pts: [Pt]
    var id: Double { t0 }
    init(_ v: Any) {
        let o = obj(v)
        t0 = dbl(o["t0"]); t1 = dbl(o["t1"]); top = dbl(o["top"]); cs = str(o["cs"]); from = str(o["from"]); to = str(o["to"])
        gnd = flag(o["gnd"]); live = flag(o["live"])
        pts = arr(o["pts"]).compactMap { let p = arr($0); guard p.count >= 7 else { return nil }
            return Pt(t: dbl(p[0]), lat: dbl(p[1]), lon: dbl(p[2]), alt: dbl(p[3]), gs: dbl(p[4]), trk: dbl(p[5]), k: int(p[6])) }
    }
}

enum Oth: String, CaseIterable {          // how the aircraft a filter leaves out are drawn, from most to least
    case tag, short, dot, hide
    var rank: Int { Oth.allCases.firstIndex(of: self)! }
    var next: Oth { Oth.allCases[(rank + 1) % 4] }
    var others: String { ["Others: tags", "Others: short", "Others: dots", "Others: hidden"][rank] }
    var altText: String { ["Tags", "Short", "Dots", "Hide"][rank] }
}
enum Flt: String { case all, arr, dep, both }

struct AtisItem { let type, code, text, time: String }
struct Atis {
    let items: [AtisItem]
    let metar, cat: String
    let got = Date()
    init(_ o: Obj) {
        items = arr(o["atis"]).map { let a = obj($0); return AtisItem(type: str(a["type"]), code: str(a["code"]), text: str(a["text"]), time: str(a["time"])) }
        let m = obj(o["metar"]); metar = str(m["raw"]); cat = str(m["cat"])
    }
}
struct Chart: Hashable { let code, name, pdf: String }
struct Charts { let cycle, base: String; let list: [Chart] }

struct LayerItem { let key, title: String; var up: String = "" }
let LAYERS: [LayerItem] = [
    .init(key: "#", title: "Procedures"), .init(key: "star", title: "STARs"), .init(key: "approach", title: "Approaches"), .init(key: "sid", title: "SIDs"),
    .init(key: "allproc", title: "Not in use per the ATIS"), .init(key: "nearby", title: "At nearby airports"),
    .init(key: "#", title: "Navigation"), .init(key: "fixes", title: "Fixes"), .init(key: "fixnames", title: "Names", up: "fixes"),
    .init(key: "rings", title: "Range rings"), .init(key: "finals", title: "Extended finals and ILS"),
    .init(key: "ilsnames", title: "ILS names and frequencies", up: "finals"),
    .init(key: "#", title: "Airports"), .init(key: "airports", title: "Airports"), .init(key: "aptnames", title: "Names", up: "airports"),
    .init(key: "small", title: "Small airports and strips"), .init(key: "runways", title: "Runways"),
    .init(key: "airspace", title: "Class B, C and D airspace (US)"), .init(key: "asalt", title: "Floors and ceilings", up: "airspace"),
    .init(key: "diagram", title: "FAA airport diagrams (US)"), .init(key: "taxi", title: "Ground maps"),
    .init(key: "taxinames", title: "Taxiway names", up: "taxi"), .init(key: "gatenames", title: "Gate and terminal names", up: "taxi"),
    .init(key: "#", title: "Map"), .init(key: "states", title: "State and province lines"), .init(key: "borders", title: "Borders"),
    .init(key: "coast", title: "Coastlines"), .init(key: "centers", title: "Center airspaces (ARTCCs and FIRs)"),
    .init(key: "ctrnames", title: "Names", up: "centers"),
    .init(key: "#", title: "Traffic"), .init(key: "tags", title: "Data tags"), .init(key: "aprontags", title: "On aircraft on aprons", up: "tags"),
    .init(key: "plan", title: "Selected flight's route"), .init(key: "trails", title: "History trails"),
    .init(key: "ptl", title: "One-minute track lines"), .init(key: "fltrails", title: "On filtered-out aircraft", up: "trails ptl"),
    .init(key: "othop", title: "Filtered-out aircraft opacity"), .init(key: "ground", title: "Ground traffic"), .init(key: "boats", title: "Boats (AIS)"),
    .init(key: "world", title: "Worldwide when zoomed out"), .init(key: "est", title: "Estimated over the oceans"),
    .init(key: "#", title: "Weather"), .init(key: "radar", title: "Radar"), .init(key: "sigmet", title: "SIGMETs"),
    .init(key: "airmet", title: "G-AIRMETs (US)"), .init(key: "cwa", title: "Center weather advisories (US)"),
    .init(key: "pirep", title: "PIREPs"), .init(key: "airep", title: "With airline position reports (AIREPs)", up: "pirep"),
]
let WX_KEYS = ["sigmet", "airmet", "cwa", "pirep", "airep"]
let LAYERS_ON: Set<String> = ["star", "approach", "sid", "rings", "airports", "small", "runways", "finals", "taxi", "states", "borders", "coast",
                              "ctrnames", "asalt", "plan", "trails", "ptl", "fltrails", "tags", "ground", "world", "est"]

/// The FAA's wake category (A heaviest to I lightest) by ICAO type, for the short tags.
let CWT: [String: String] = {
    let src: [(String, String)] = [
        ("A", "A388 A124 A225"),
        ("B", "A332 A333 A337 A338 A339 A342 A343 A345 A346 A359 A35K B744 B748 B74F B772 B773 B77L B77W B778 B779 B788 B789 B78X AN22 C5M"),
        ("C", "A306 A30B A310 B762 B763 B764 MD11 DC10 KC10 C17 IL76 K35R C135 E3TF E3CF"),
        ("D", "A400 B703 B712 C130 C30J"),
        ("E", "B752 B753"),
        ("F", "A318 A319 A320 A321 A19N A20N A21N B731 B732 B733 B734 B735 B736 B737 B738 B739 B37M B38M B39M B3XM BCS1 BCS3 MD81 MD82 MD83 MD87 MD88 MD90 B721 B722 C2 P8"),
        ("G", "CRJ1 CRJ2 CRJ7 CRJ9 CRJX E135 E145 E35L E170 E75L E75S E190 E195 E290 E295 DH8A DH8B DH8C DH8D AT43 AT45 AT72 AT75 AT76 SF34 SB20 F70 F100 RJ85 RJ1H GLF4 GLF5 GLF6 G280 GLEX GL5T GL7T GA6C GA7C GA8C F2TH F900 FA7X FA8X CL60 C750 C68A"),
        ("H", "CL30 CL35 C560 C56X C650 C680 C700 LJ45 LJ60 LJ75 H25B E55P E545 E550 GALX ASTR B350 PC12 C208 PC24 BE40"),
        ("I", "C150 C152 C162 C170 C172 C175 C177 C180 C182 C185 C206 C210 C310 C340 C414 C421 C510 C525 C25A C25B C25C C25M E50P SF50 PA18 PA22 PA24 PA28 P28A P28B P28R PA32 PA34 PA44 PA46 P46T SR20 SR22 S22T BE20 BE33 BE35 BE36 BE55 BE58 BE9L DA40 DA42 DA62 DV20 M20P M20T TBM7 TBM8 TBM9 AA5 RV7 RV8 RV10 EC35 EC45 R22 R44 R66 AS50 B06 B407 H60 S76"),
    ]
    var out: [String: String] = [:]
    for (k, l) in src { for t in l.split(separator: " ") { out[String(t)] = k } }
    return out
}()

// ---------------------------------------------------------------- text
func pad(_ v: Int, _ n: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, n - s.count)) + s }
func a3(_ ft: Double) -> String { pad(max(0, Int((ft / 100).rounded())), 3) }
private let grouped: NumberFormatter = {
    let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US"); f.maximumFractionDigits = 0; return f
}()
func commas(_ v: Double) -> String { grouped.string(from: NSNumber(value: v)) ?? String(Int(v)) }
func fix(_ v: Double, _ n: Int) -> String { String(format: "%.\(n)f", v) }
func g(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v) }

private var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
struct UTC {
    let mo, d, h, m, s: Int
    init(_ t: Double) {
        let c = utc.dateComponents([.month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: t))
        mo = c.month ?? 1; d = c.day ?? 1; h = c.hour ?? 0; m = c.minute ?? 0; s = c.second ?? 0
    }
    var hm: String { pad(h, 2) + ":" + pad(m, 2) }
    var hms: String { hm + ":" + pad(s, 2) }
    var hhmmZ: String { pad(h, 2) + pad(m, 2) + "Z" }
    var md: String { pad(mo, 2) + "/" + pad(d, 2) }
    var dayMon: String { pad(d, 2) + " " + ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][mo - 1] }
}
func tlDur(_ s: Double) -> String {
    s < 3600 ? "\(max(1, Int((s / 60).rounded()))) min" : fix(s / 3600, s < 36000 ? 1 : 0) + " h"
}
func norm(_ s: String) -> String { s.uppercased().filter { !$0.isWhitespace && $0 != "-" } }
func now() -> Double { Date().timeIntervalSince1970 }
