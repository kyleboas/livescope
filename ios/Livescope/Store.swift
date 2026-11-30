import SwiftUI

let POLL_S = 2.0, WORLD_S = 30.0, WX_S = 300.0, RADAR_S = 300.0, BOAT_S = 15.0
let MAX_LIVE_NM = 250.0, HALF_MIN = 0.05, HALF_GLOBE = R_NM * 1.12, APT_FAR = 150.0
let FAA_CC: Set<String> = ["US", "PR", "VI", "GU", "AS", "MP"]

struct Got { let id: String; let at = now(); let j: Obj }
struct Popup: Identifiable {
    enum Kind { case pick([Airport], [Aircraft]), menu([Aircraft]), wx([WxItem]), center(CenterArea, Int) }
    let id = UUID()
    let at: CGPoint                                       // in the window
    let kind: Kind
    let scope: Scope
}
enum Layout: String, CaseIterable { case one, big, even }

/// Everything the app knows: the live feed, the airport and aircraft picked, the filters, and what's been fetched.
/// What the scopes draw from isn't observed (they redraw every frame); the panels watch `tick`.
@MainActor @Observable final class Store {
    static let shared = Store()

    // ---------------------------------------------------------------- what the interface shows
    var tick = 0
    var home: Airport?
    var homeInfo: Airport?
    var homeCardShut = false
    var sel: String?
    var listOpen = false
    var small = true                                      // the phone layout (a sheet or drawer rather than a side panel)
    var flt = Flt(rawValue: UserDefaults.standard.string(forKey: "livescope.flt") ?? "") ?? .all
    var oth = Oth(rawValue: UserDefaults.standard.string(forKey: "livescope.oth") ?? "") ?? .tag
    var altOth = Oth(rawValue: UserDefaults.standard.string(forKey: "livescope.altoth") ?? "") ?? .tag
    var altLoText = UserDefaults.standard.string(forKey: "livescope-altlo") ?? "" { didSet { if altLoText != oldValue { altOff = false; setAltFilter() } } }
    var altHiText = UserDefaults.standard.string(forKey: "livescope-althi") ?? "" { didSet { if altHiText != oldValue { altOff = false; setAltFilter() } } }
    var altOff = UserDefaults.standard.bool(forKey: "livescope-altoff")
    var layout = Layout(rawValue: UserDefaults.standard.string(forKey: "livescope-tiles") ?? "") ?? .one { didSet { UserDefaults.standard.set(layout.rawValue, forKey: "livescope-tiles") } }
    var tagPx = UserDefaults.standard.integer(forKey: "livescope-tagpx")       // 0: the default
    var othPct = UserDefaults.standard.object(forKey: "livescope-othpct") as? Int ?? 50
    var procSel: ProcPick? { didSet { mapDirty() } }
    var follow: Follow?
    var status = ""
    var groundNote = ""
    var popup: Popup?
    var boatSel: Int?
    var atis: [String: Atis] = [:]
    var charts: [String: Loaded<Charts>] = [:]
    var plan: FiledPlan?
    var detail: Got?
    var acars: Got?
    var history: (id: String, hex: String, at: Double, ok: Bool, j: Obj, flights: [Flight])?
    var rp: Replay?
    var tl: Obj = [:]
    var recs: [Rec] = []
    var tlErr = ""
    var prefGen = 0                                       // the replay's saved choices changed
    var tlShown = false
    var menu: MenuPage?                                   // the phone's menu, and the page it opens at
    var boardShown = false
    var board = Board()
    var link: WebLink?

    // ---------------------------------------------------------------- what the scopes draw from
    @ObservationIgnored var scopes: [Scope] = []
    var main: Scope { scopes[0] }
    @ObservationIgnored var S: Feed?
    @ObservationIgnored var areas: [(LL, Double)] = []
    @ObservationIgnored var feedAge = 0.0
    @ObservationIgnored var motion: [String: Moving] = [:]
    @ObservationIgnored var hist: [String: [HistPt]] = [:]
    @ObservationIgnored var lastHistT = 0.0
    @ObservationIgnored var world: World?
    @ObservationIgnored var worldErr = ""
    @ObservationIgnored var worldFetchT = 0.0
    @ObservationIgnored var boats: [Boat] = []
    @ObservationIgnored private var boatsT = 0.0
    @ObservationIgnored private var boatsKey: [Int] = []
    @ObservationIgnored var wxAreas: [WxArea] = []
    @ObservationIgnored var pireps: [Pirep] = []
    @ObservationIgnored private var wxT = 0.0
    @ObservationIgnored var wxHi: [ObjectIdentifier] = []
    @ObservationIgnored var lines: MapLines?
    @ObservationIgnored var centers: Centers?
    @ObservationIgnored var airspace: Airspace?
    @ObservationIgnored var ksfo: (arp: LL, finals: [[LL]])?
    @ObservationIgnored var centerHi: CenterArea? { didSet { if centerHi !== oldValue { mapDirty() } } }
    @ObservationIgnored var major: [Airport] = []
    @ObservationIgnored var areaAps: [String: Airport] = [:]
    @ObservationIgnored var procs: [String: ProcSet] = [:]
    @ObservationIgnored var ground: [String: Loaded<GroundMap>] = [:]
    @ObservationIgnored private var groundAsked: [String: Double] = [:]
    @ObservationIgnored var diags: [String: Loaded<Diagram>] = [:]
    @ObservationIgnored var diagAsked: [String: Double] = [:]
    @ObservationIgnored var diagBusy = false
    @ObservationIgnored var routes: [String: Route] = [:]
    @ObservationIgnored private var routeAsked: [String: Double] = [:]
    @ObservationIgnored private var routeGot: [String: Double] = [:]
    @ObservationIgnored private var flowMem: [String: (Flow, Double)] = [:]
    @ObservationIgnored private var flowCs: [String: Flow] = [:]
    @ObservationIgnored var useCache: [String: (key: String, u: ProcUse?)] = [:]
    @ObservationIgnored var altLo: Double?
    @ObservationIgnored var altHi: Double?
    @ObservationIgnored var mapGen = 0
    @ObservationIgnored var measure: Measure?
    @ObservationIgnored var hover: String?
    @ObservationIgnored var interacting = false
    @ObservationIgnored var touched = 0.0                 // when the map was last touched (frames come faster just after)
    @ObservationIgnored var radar = Radar()
    @ObservationIgnored let tiles = TileStore()
    @ObservationIgnored var active = true                 // the app is on screen

    @ObservationIgnored private var wantSel: String?
    @ObservationIgnored private var autoOpen = false
    @ObservationIgnored private var asked: [String: Double] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var pollAgain = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var searchWorldT = 0.0

    enum Flow { case arr, dep, gnd, other }

    init() {
        scopes = [Scope(0, ViewPos(lat: 37.62, lon: -122.38, half: 52)), Scope(1, ViewPos(lat: 37.62, lon: -122.38, half: 3))]
        setAltFilter()
    }
    @ObservationIgnored private(set) var boxes: [String: CGRect] = [:]   // the controls on screen, in the window
    @ObservationIgnored private(set) var boxGen = 0
    func setBox(_ k: String, _ r: CGRect?) { if boxes[k] != r { boxes[k] = r; boxGen &+= 1 } }
    /// A touch on a map closes whatever is open over it.
    func closeMenus() {
        closePopup()
        for s in scopes { if s.layersOpen { s.layersOpen = false }; if s.aptOpen { s.aptOpen = false } }
        if tlShown { tlShown = false }
    }
    func mapDirty() { mapGen &+= 1 }
    func worldChanged() { for s in scopes { s.worldPtsT = 0; if world == nil { s.worldPts = [] } } }
    var shown: [Scope] { layout == .one ? [scopes[0]] : scopes }
    func mine(_ id: String, _ s: Scope) -> Bool { home?.id == id || s.apt?.id == id }

    // ---------------------------------------------------------------- start
    func start() {
        guard !started else { return }
        started = true
        Task {
            while true {
                try? await Task.sleep(for: .seconds(1))
                if active { if rp == nil { sampleHist() }; tick &+= 1 }
            }
        }
        Task {
            let got = await Task.detached(priority: .userInitiated) {
                (MapLines.load(), Centers.load(), Airspace.load(), API.bundled("ksfo").map { obj($0) })
            }.value
            lines = got.0; centers = got.1; airspace = got.2
            if let k = got.3 { ksfo = (ll(k["arp"]), arr(k["finals"]).map { lls($0) }) }
            mapDirty()
        }
        Task {
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("major.json")
            if let d = try? Data(contentsOf: cache), let j = try? JSONSerialization.jsonObject(with: d) { major = arr(j).compactMap { Airport($0) }; mapDirty() }
            let id = UserDefaults.standard.string(forKey: "livescope-home") ?? "KSFO"
            if let a = await find(id) { setHome(a, fly: true, half: UserDefaults.standard.string(forKey: "livescope-home") == nil ? 52 : 40) }
            schedule(0)
            if let id = UserDefaults.standard.string(forKey: "livescope-apt-1"), let a = await find(id) { setApt(scopes[1], a) }
            if let (d, r) = try? await API.data(URL(string: API.host + "/live/major.json")!), r.statusCode == 200,
               let j = try? JSONSerialization.jsonObject(with: d) {
                let list = arr(j).compactMap { Airport($0) }
                if !list.isEmpty { major = list; mapDirty(); try? d.write(to: cache) }
            }
        }
    }
    private func find(_ id: String) async -> Airport? {
        if let a = major.first(where: { $0.id == id || $0.iata == id }) { return a }
        let found = (try? await searchAirports(id)) ?? []
        return found.first { $0.id == id } ?? found.first
    }
    func searchAirports(_ q: String) async throws -> [Airport] {
        try await API.get("search", [("q", q)]) { arr($0).compactMap { Airport($0) } }
    }
    func setActive(_ on: Bool) {
        active = on
        if on { worldFetchT = 0; schedule(0) } else { pollTask?.cancel() }
    }

    // ---------------------------------------------------------------- one frame
    func frame() {
        if rp != nil { tlStep() }
        followStep()
        for s in shown { s.canvas?.frame() }
    }

    // ---------------------------------------------------------------- the feed
    func viewChanged(_ soon: Bool = false) { schedule(soon ? 0.05 : 0.35) }
    func schedule(_ s: Double) {
        guard active, started else { return }
        pollTask?.cancel()
        pollTask = Task {
            if s > 0 { try? await Task.sleep(for: .seconds(s)) }
            if Task.isCancelled { return }
            Task { await poll() }                          // a poll that has started isn't cut off by the next schedule
        }
    }
    private func live(_ la: Double, _ lo: Double, _ nm: Double) async throws -> Feed {
        try await API.get("", [("lat", fix(la, 3)), ("lon", fix(lo, 3)), ("nm", fix(nm, 0))]) { Feed(obj($0)) }
    }
    func worldShown(_ s: Scope) -> Bool { s.has("world") && (rp != nil ? rp!.isWorld : s.viewNm > MAX_LIVE_NM * 1.05) }
    func estShown(_ s: Scope) -> Bool { s.has("world") && s.has("est") && rp == nil }
    func worldDrawn(_ s: Scope) -> Bool { worldShown(s) || estShown(s) }

    private func poll() async {
        if polling { pollAgain = true; return }
        if main.size.width < 1 { schedule(0.2); return }
        polling = true
        let vn = main.viewNm, v = main.view
        let aroundHome = fltOn && vn > MAX_LIVE_NM * 1.05
        // zoomed out on the worldwide picture with nothing picked: the dots are all there is to see, so the feed isn't asked
        let worldOnly = rp == nil && world != nil && sel == nil && !aroundHome && shown.allSatisfy { worldShown($0) }
        if rp != nil { loadRoutes(); loadGround(); loadDiagrams() }
        else if worldOnly {
            let s = Feed(); s.t = now(); s.src = S?.src ?? ""
            S = s
            ingest(); loadAround()
        } else {
            let at = aroundHome ? LL(home!.lat, home!.lon) : LL(v.lat, v.lon), nm0 = aroundHome ? MAX_LIVE_NM : clamp(vn * 1.05, 10, 250)
            // a split scope showing somewhere past that: its area is asked too, and merged in
            let more = shown.dropFirst().compactMap { s -> (LL, Double)? in
                s.viewNm <= MAX_LIVE_NM * 1.05 && gc(s.view.lat, s.view.lon, at.lat, at.lon) + s.viewNm > nm0
                    ? (LL(s.view.lat, s.view.lon), clamp(s.viewNm * 1.05, 10, 250)) : nil
            }
            async let extra = fetchMore(more)
            let first = try? await live(at.lat, at.lon, nm0)
            let others = await extra
            if let s = first, rp == nil { take(s, at: (at, nm0), more, others) }
            else if first == nil, rp == nil { status = "feed down, retrying" }
        }
        await loadAreas()
        polling = false
        schedule(pollAgain ? 0 : POLL_S)
        pollAgain = false
    }
    private func fetchMore(_ more: [(LL, Double)]) async -> [Feed?] {
        var out: [Feed?] = []
        for m in more { out.append(try? await live(m.0.lat, m.0.lon, m.1)) }
        return out
    }
    private func take(_ s: Feed, at: (LL, Double), _ more: [(LL, Double)], _ extra: [Feed?]) {
        areas = [at]
        if s.ok {
            for (i, x) in extra.enumerated() {
                guard let x, x.ok else { continue }
                areas.append(more[i])
                let ids = Set(s.aircraft.map(\.id))
                s.aircraft += x.aircraft.filter { !ids.contains($0.id) }
            }
        }
        if let old = S {
            if s.t != old.t {
                for a in s.aircraft { if let o = old.by(a.id), o.ts != a.ts { newReport(o, a) } }
                if motion.count > s.aircraft.count + 500 { let ids = Set(s.aircraft.map(\.id)); motion = motion.filter { ids.contains($0.key) } }
            }
            // a report that stops still glides for its 20 s of dead reckoning, then coasts on if it may
            if s.ok {
                let ids = Set(s.aircraft.map(\.id)), t = now()
                let ages = s.aircraft.filter { !$0.ground }.map { t - $0.ts }.sorted()
                feedAge = ages.count >= 5 ? max(0, ages[ages.count / 2]) : 0
                for o in old.aircraft where !ids.contains(o.id) && late(o, t) < STALE_S + (coastable(o) ? COAST_S : 0)
                    && areas.contains(where: { gc(o.lat, o.lon, $0.0.lat, $0.0.lon) < $0.1 }) { s.aircraft.append(o) }
                let all = s.aircraft
                s.aircraft = all.filter { keepCoast($0, all, t) }
            }
        }
        s.changed()
        S = s
        ingest(); loadAround(); loadAtis(); loadSelected()
    }
    private func loadAround() { loadRoutes(); loadWorld(); loadBoats(); loadWx(); loadRadar(); loadGround(); loadDiagrams() }
    func loadSelected() { loadFlight(); loadDetail(); loadAcars(); loadHistory() }

    func ingest() {
        guard let S else { return }
        updateFlow()
        sampleHist()
        if let w = wantSel, S.by(w) != nil { wantSel = nil; select(w) }
        if rp == nil {
            let errs = ["no API key": "no API key on the server yet", "busy": "over the API rate limit, retrying", "rate limited": "rate limited, retrying"]
            var t = S.ok ? "" : errs[S.err] ?? (S.err.isEmpty ? "feed down, retrying" : S.err)
            if let w = world, worldShown(main) {
                let age = now() - w.t
                if age > 2 * w.every + 60 {
                    t += (t.isEmpty ? "" : " · ") + "worldwide picture \(age < 5400 ? "\(Int((age / 60).rounded())) min" : "\(Int((age / 3600).rounded())) h") old" + (worldErr.isEmpty ? "" : " (\(worldErr))")
                }
            }
            if status != t { status = t }
        }
        tick &+= 1
    }

    /// Airports with runways (and procedures) near what each scope shows.
    private func loadAreas() async {
        for s in shown where s.view.half < 80 {
            let v = s.view, vn = s.viewNm, r = clamp(vn * 1.2, 5, 150), step = r < 30 ? 0.1 : 0.5
            let key = "\(Int((v.lat / step).rounded())),\(Int((v.lon / step).rounded())),\(Int((r / 10).rounded()))"
            if key == s.areaKey { continue }
            s.areaKey = key
            do {
                let aps = try await API.get("area", [("lat", fix(v.lat, 3)), ("lon", fix(v.lon, 3)), ("nm", fix(r, 0))]) { arr($0).compactMap { Airport($0) } }
                if areaAps.count > 4000 { areaAps = [:] }
                for a in aps { areaAps[a.id] = a }
                mapDirty()
            } catch { s.areaKey = "" }
            if v.half < 30 { loadProcs(LL(v.lat, v.lon), min(60, vn * 1.2)) }
        }
    }
    func loadProcs(_ at: LL, _ nm: Double, _ want: String? = nil) {
        Task {
            var q = [("lat", fix(at.lat, 3)), ("lon", fix(at.lon, 3)), ("nm", fix(nm, 0))]
            if let want { q.append(("id", want)) }
            guard let got = try? await API.get("procs", q, { obj($0).compactMapValues { ProcSet($0, center: nil) } }) else { return }
            if procs.count > 300 { procs = [:] }
            for (id, d) in got where procs[id] == nil {
                if let a = areaAps[id] ?? (home?.id == id ? home : nil) { d.center = LL(a.lat, a.lon) }
                procs[id] = d
            }
            mapDirty(); tick &+= 1
        }
    }

    // ---------------------------------------------------------------- routes, and the arrivals / departures filter
    var fltOn: Bool { flt != .all && home != nil }
    func fltWant(_ f: Flow?) -> Bool { (f == .arr && flt != .dep) || (f == .dep && flt != .arr) }
    func othOf(_ fo: Bool, _ ao: Bool) -> Oth {
        let i = max(fo ? oth.rank : -1, ao ? altOth.rank : -1)
        return i < 0 ? .tag : Oth.allCases[i]
    }
    func route(_ a: Aircraft) -> Route? { routes[a.key] }
    /// A route is only believed when the aircraft is roughly between its two airports and isn't descending away from
    /// where it left or climbing near where it's going.
    func routeFits(_ a: Aircraft, _ r: Route) -> Bool {
        guard let o = r.a, let d = r.b else { return false }
        let dO = gc(a.lat, a.lon, o.lat, o.lon), dD = gc(a.lat, a.lon, d.lat, d.lon), tot = gc(o, d)
        if dO + dD > tot * 1.3 + 80 { return false }
        if tot > 150 && dO < dD && dO < 120 && a.vs < -500 { return false }
        if tot > 150 && dD < dO && dD < 120 && a.vs > 500 { return false }
        return true
    }
    /// Taxiing: its type, and where it's going (or ARR, just landed), as on ASDE-X.
    func groundTag(_ a: Aircraft) -> String {
        var end = ""
        if let r = route(a), routeFits(a, r), let o = r.a, let d = r.b {
            end = gc(a.lat, a.lon, d.lat, d.lon) < gc(a.lat, a.lon, o.lat, o.lon) ? "ARR" : r.to
        }
        return [a.type, end].filter { !$0.isEmpty }.joined(separator: " ")
    }
    private func loadRoutes() {
        guard let S else { return }
        let t = now()
        var want: [String] = []
        var list = S.aircraft.map { a in (home.map { gc(a.lat, a.lon, $0.lat, $0.lon) } ?? 0, a) }
        if home != nil { list.sort { $0.0 < $1.0 } }
        for (d, a) in list {
            let cs = a.key
            if (a.ground && a.gs <= 2) || cs.count < 2 || cs.count > 8 || cs == a.hex.uppercased() || !cs.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) }) { continue }
            let r = routes[cs]
            if r?.filed == true || (r != nil && t - (routeGot[cs] ?? 0) <= 600) { continue }
            if r == nil && t - (routeGot[cs] ?? 0) <= 120 { continue }
            if t - (routeAsked[cs] ?? 0) < 8 { continue }
            if a.id != sel && !(home != nil && d < 220) { continue }
            want.append(cs)
            if want.count >= 80 { break }
        }
        if want.isEmpty { return }
        for cs in want { routeAsked[cs] = t }
        Task { await fetchRoutes(want, t) }
    }
    private func fetchRoutes(_ want: [String], _ t: Double) async {
        guard let got = try? await API.get("routes", [("cs", want.joined(separator: ","))], { obj($0).mapValues { Route($0) } }) else { return }
        for (cs, r) in got { routes[cs] = r; routeGot[cs] = t; routeAsked[cs] = nil }
        if routes.count > 20000 { routes = [:]; routeGot = [:] }
        if routeAsked.count > 20000 { routeAsked = [:] }
        updateFlow(); tick &+= 1
    }
    private func guessFlow(_ a: Aircraft, _ h: Airport) -> Flow? {
        if a.ground { return gc(a.lat, a.lon, h.lat, h.lon) < 4 ? .gnd : nil }
        guard let r = route(a), routeFits(a, r) else { return nil }
        return r.to == h.id ? .arr : r.from == h.id ? .dep : .other
    }
    private func updateFlow() {
        guard let h = home, let S else { flowMem = [:]; flowCs = [:]; return }
        let t = now()
        for a in S.aircraft {
            let m = flowMem[a.id]
            switch guessFlow(a, h) {
            case .other: flowMem[a.id] = nil; flowCs[a.key] = nil
            case let f?: flowMem[a.id] = (f, t); if f != .gnd { flowCs[a.key] = f }
            case nil: if let m, t - m.1 > 120 || gc(a.lat, a.lon, h.lat, h.lon) > 170 { flowMem[a.id] = nil; flowCs[a.key] = nil }
            }
        }
        if flowMem.count > 3000 { flowMem = [:] }
        if flowCs.count > 3000 { flowCs = [:] }
    }
    func flow(_ a: Aircraft) -> Flow? { home == nil ? nil : flowMem[a.id]?.0 }
    func flow(cs: String) -> Flow? { flowCs[cs.trimmingCharacters(in: .whitespaces).uppercased()] }
    func fltOk(_ a: Aircraft) -> Bool {
        if !fltOn { return true }
        let f = flow(a)
        return f == .gnd || fltWant(f)
    }
    func matches(_ a: Aircraft) -> Bool { altOk(a.alt, a.ground) && fltOk(a) }
    func setFlt(_ f: Flt) { flt = f; UserDefaults.standard.set(f.rawValue, forKey: "livescope.flt"); worldChanged() }
    func nextOth() { oth = oth.next; UserDefaults.standard.set(oth.rawValue, forKey: "livescope.oth"); worldChanged() }

    // the altitude filter: feet, or a flight level
    static func parseAlt(_ s: String) -> Double? {
        let t = s.uppercased().filter { $0 != " " && $0 != "," }, fl = t.hasPrefix("FL")
        guard let n = Double(fl ? String(t.dropFirst(2)) : t), n.isFinite else { return nil }
        return fl || n < 1000 ? n * 100 : n
    }
    var altSet: Bool { Store.parseAlt(altLoText) != nil || Store.parseAlt(altHiText) != nil }
    func altOk(_ alt: Double, _ ground: Bool) -> Bool {
        let v = ground ? 0 : alt
        return (altLo == nil || v >= altLo!) && (altHi == nil || v <= altHi!)
    }
    func setAltFilter() {
        let lo = Store.parseAlt(altLoText), hi = Store.parseAlt(altHiText)
        if lo == nil && hi == nil { altOff = false }
        altLo = altOff ? nil : lo; altHi = altOff ? nil : hi
        let d = UserDefaults.standard
        d.set(altLoText, forKey: "livescope-altlo"); d.set(altHiText, forKey: "livescope-althi"); d.set(altOff, forKey: "livescope-altoff")
        worldChanged()
    }
    /// "Any", "50–100", "from 50" or "to 100"
    var altSummary: String {
        guard altSet else { return "Any" }
        if altOff { return "Off" }
        let lo = Store.parseAlt(altLoText) == nil ? "" : altLoText.uppercased(), hi = Store.parseAlt(altHiText) == nil ? "" : altHiText.uppercased()
        return lo.isEmpty ? "to " + hi : hi.isEmpty ? "from " + lo : lo + "–" + hi
    }
    func nextAltOth() { setAltOth(altOth.next) }
    func setAltOth(_ o: Oth) { altOth = o; UserDefaults.standard.set(altOth.rawValue, forKey: "livescope.altoth"); worldChanged() }

    // ---------------------------------------------------------------- settings
    var tagSize: Double { Double(tagPx > 0 ? tagPx : small ? 8 : 11) }
    func TAG(_ px: Double) -> Double { max(4, px - 11 + tagSize) }
    func setTagPx(_ v: Int?) { tagPx = v.map { clamp($0, 4, 18) } ?? 0; UserDefaults.standard.set(tagPx, forKey: "livescope-tagpx") }
    func setOthPct(_ v: Int) { othPct = clamp(v, 10, 100); UserDefaults.standard.set(othPct, forKey: "livescope-othpct") }
    func setLayer(_ s: Scope, _ k: String, _ on: Bool) {
        if on { s.layers.insert(k) } else { s.layers.remove(k) }
        s.save()
        s.worldPtsT = 0
        loadWorld(); loadGround(); loadDiagrams()
        if k == "boats" { boatsT = 0; loadBoats() }
        if WX_KEYS.contains(k) { loadWx(); closePopup() }
        if k == "radar" { loadRadar() }
    }
    func nextBasemap(_ s: Scope) { s.basemap = ["": "map", "map": "sat"][s.basemap] ?? ""; s.save() }
    func setDiagram(_ on: Bool) { for s in scopes { setLayer(s, "diagram", on) } }

    // ---------------------------------------------------------------- what else is fetched
    private func stale(_ k: String, _ s: Double) -> Bool {     // not asked in the last s seconds; asking now
        if now() - (asked[k] ?? 0) < s { return false }
        asked[k] = now()
        return true
    }
    func loadWorld() {
        guard rp == nil, shown.contains(where: { worldDrawn($0) }), now() - worldFetchT >= WORLD_S else { return }
        worldFetchT = now()
        Task { await fetchWorld() }
    }
    private func fetchWorld() async {
        let got = try? await API.get("world", [], { v -> (World?, String) in
            let o = obj(v)
            guard flag(o["ok"]) else { return (nil, str(o["err"])) }
            return (World(t: dbl(o["t"]), every: num(o["every"]) ?? 90, ac: arr(o["ac"]).compactMap { WorldAc($0, est: false) },
                          est: arr(o["est"]).compactMap { WorldAc($0, est: true) }), str(o["err"]))
        })
        guard rp == nil else { return }
        worldErr = got?.1 ?? worldErr
        if let w = got?.0 { world = w; worldChanged(); mapDirty() } else { worldFetchT = now() - 25 }
    }
    func loadBoats() {
        guard rp == nil, let s = shown.first(where: { $0.has("boats") }) else { if !boats.isEmpty { boats = [] }; return }
        let v = s.view, nm = clamp(s.viewNm * 1.05, 10, 1500)
        let key = [Int((v.lat * 4).rounded()), Int((v.lon * 4).rounded()), Int((log2(nm) * 2).rounded())]
        if key == boatsKey && now() - boatsT < BOAT_S { return }
        boatsKey = key; boatsT = now()
        Task {
            let got = try? await API.get("boats", [("lat", fix(v.lat, 3)), ("lon", fix(v.lon, 3)), ("nm", fix(nm, 0))]) { v in
                flag(obj(v)["ok"]) ? arr(obj(v)["v"]).compactMap { Boat($0) } : nil
            }
            if let b = got ?? nil { if rp == nil, shown.contains(where: { $0.has("boats") }) { boats = b } } else if got == nil { boatsT = now() - BOAT_S + 3 }
        }
    }
    func loadWx() {
        guard rp == nil, shown.contains(where: { s in WX_KEYS.contains { s.has($0) } }), now() - wxT >= WX_S else { return }
        wxT = now()
        Task {
            let got = try? await API.get("wx", []) { v -> ([WxArea], [Pirep])? in
                let o = obj(v)
                return flag(o["ok"]) ? (arr(o["areas"]).map { WxArea($0) }, arr(o["pireps"]).compactMap { Pirep($0) }) : nil
            }
            if let g = got ?? nil { wxAreas = g.0; pireps = g.1 } else { wxT = now() - WX_S + 20 }
        }
    }
    func loadRadar() {
        guard rp == nil, shown.contains(where: { $0.has("radar") }) else { return }
        radar.load { [weak self] in self?.mapDirty() }
    }
    func loadGround() {
        var ids: [String] = []
        for s in shown where s.has("taxi") && s.view.half < 4 {
            let vn = s.viewNm + 3
            for h in [s.apt, home].compactMap({ $0 }) where !ids.contains(h.id) && gc(s.view.lat, s.view.lon, h.lat, h.lon) < vn { ids.append(h.id) }
            for a in areaAps.values where (a.kind == "L" || a.kind == "M") && !ids.contains(a.id) && abs(a.lat - s.view.lat) < 1 && gc(s.view.lat, s.view.lon, a.lat, a.lon) < vn { ids.append(a.id) }
        }
        for id in ids.prefix(3) {
            if let g = ground[id], !g.isPending { continue }
            if now() - (groundAsked[id] ?? 0) < 6 { continue }
            groundAsked[id] = now()
            Task {
                guard let g = try? await API.get("ground", [("id", id)], { v -> Loaded<GroundMap> in
                    let o = obj(v), st = str(o["state"])
                    return st.isEmpty ? .ready(GroundMap(o)) : st == "pending" ? .pending : .none
                }) else { return }
                ground[id] = g
                mapDirty(); setGroundNote()
            }
        }
        setGroundNote()
    }
    func setGroundNote() {
        let waiting = ground.filter { $0.value.isPending && !(diags[$0.key]?.value != nil && shown.allSatisfy { $0.has("diagram") }) }.keys.sorted()
        let t = !waiting.isEmpty && shown.contains { $0.view.half < 4 && $0.has("taxi") } ? "loading \(waiting.joined(separator: ", ")) ground map from OpenStreetMap…" : ""
        if groundNote != t { groundNote = t }
    }
    func onApron(_ p: LL) -> Bool { ground.values.contains { $0.value?.onApron(p.lat, p.lon) ?? false } }

    func loadAtis() {
        guard let id = home?.id else { return }
        if let d = atis[id], now() - d.got.timeIntervalSince1970 <= 120 { return }
        guard stale("atis" + id, 30) else { return }
        Task {
            guard let a = try? await API.get("atis", [("id", id)], { Atis(obj($0)) }) else { return }
            atis[id] = a
            mapDirty()
        }
    }
    func loadCharts(_ id: String) {
        if charts[id]?.value != nil { return }
        guard stale("charts" + id, 7) else { return }
        if charts[id] == nil { charts[id] = .pending }
        Task {
            let c = try? await API.get("charts", [("id", id)]) { v -> Loaded<Charts> in
                let o = obj(v), cycle = str(o["cycle"])
                if cycle.isEmpty { return str(o["state"]) == "failed" ? .none : .pending }
                return .ready(Charts(cycle: cycle, base: str(o["base"]), list: arr(o["charts"]).map { let c = arr($0)
                    return Chart(code: str(c[safe: 0]), name: str(c[safe: 1]), pdf: str(c[safe: 2])) }))
            }
            charts[id] = c ?? Loaded<Charts>.none
            if charts[id]!.isPending {
                try? await Task.sleep(for: .seconds(8))
                if home?.id == id { loadCharts(id) }
            }
        }
    }
    private func loadFlight() {
        guard let id = sel, !(plan?.id == id && now() - plan!.got.timeIntervalSince1970 < 60), let a = S?.by(id) else { return }
        let cs = a.key
        guard cs.count >= 2, cs.count <= 8, cs.allSatisfy({ $0.isLetter || $0.isNumber }), stale("fplan" + id, 5) else { return }
        Task { if let p = try? await API.get("fplan", [("cs", cs)], { FiledPlan(obj($0), id: id) }), sel == id { plan = p } }
    }
    private func loadDetail() {
        guard rp == nil, let id = sel, let a = S?.by(id), !a.hex.isEmpty, !(detail?.id == id && now() - detail!.at < 3), stale("aircraft" + id, 2.5) else { return }
        Task { if let j = try? await API.object("aircraft", [("hex", a.hex)]), sel == id { detail = Got(id: id, j: j) } }
    }
    private func loadAcars() {
        guard rp == nil, let id = sel, let a = S?.by(id), !a.hex.isEmpty, !a.hex.hasPrefix("~"), !(acars?.id == id && now() - acars!.at < 60), stale("acars" + id, 3) else { return }
        Task { if let j = try? await API.object("acars", [("hex", a.hex)]), sel == id { acars = Got(id: id, j: j) } }
    }
    private func loadHistory() {
        guard rp == nil, let id = sel, let a = S?.by(id), a.hex.count == 6, a.hex.allSatisfy(\.isHexDigit),
              !(history?.id == id && now() - history!.at < 60), stale("history" + id, 3) else { return }
        Task {
            guard let (j, fs) = try? await API.get("history", [("hex", a.hex)], { v in (obj(v), arr(obj(v)["flights"]).map { Flight($0) }) }), sel == id else { return }
            history = (id, a.hex, now(), flag(j["ok"]), j, fs)
        }
    }

    // ---------------------------------------------------------------- selection
    var selected: Aircraft? { S?.by(sel) }
    var hasCard: Bool { tick >= 0 && selected != nil || (home != nil && !homeCardShut) }
    /// The side panel's content is on screen.
    var sideOpen: Bool { (hasCard || boardShown) && (!small || listOpen) }

    func select(_ id: String?) {
        if id != sel { plan = nil }
        if id != nil && small && !listOpen { listOpen = true; autoOpen = true }
        if id == nil && autoOpen { listOpen = boardShown; autoOpen = false }
        sel = id
        if home == nil && id == nil && !boardShown { listOpen = false }
        tick &+= 1
        loadSelected(); loadRoutes()
    }
    func setHome(_ a: Airport, fly: Bool, half: Double? = nil) {
        home = a; homeCardShut = false
        select(nil)
        UserDefaults.standard.set(a.id, forKey: "livescope-home")
        procSel = nil; flowMem = [:]; flowCs = [:]
        updateFlow()
        if procs[a.id] == nil { loadProcs(LL(a.lat, a.lon), 30, a.id) }
        Task {
            if let i = try? await API.get("airport", [("id", a.id)], { Airport($0) }), home?.id == a.id { homeInfo = i; mapDirty() }
        }
        if fly { main.view = ViewPos(lat: a.lat, lon: a.lon, half: half ?? 40) }
        for s in scopes.dropFirst() where s.apt == nil { s.view = ViewPos(lat: a.lat, lon: a.lon, half: a.kind == "L" ? 3 : 2) }
        loadAtis(); worldChanged(); mapDirty(); viewChanged(true)
        if boardShown { board.homeChanged() }
    }
    func setApt(_ s: Scope, _ a: Airport?) {
        s.apt = a; s.areaKey = ""
        UserDefaults.standard.set(a?.id, forKey: "livescope-apt-\(s.n)")
        if let c = a ?? home { s.view = ViewPos(lat: c.lat, lon: c.lon, half: c.kind == "L" ? 3 : 2) }
        if let a, procs[a.id] == nil { loadProcs(LL(a.lat, a.lon), 30, a.id) }
        viewChanged(true)
    }
    func pickAirport(_ a: Airport, on s: Scope) {
        // on a split scope: its own airport opens its airport box; another airport becomes its own
        if s.n > 0 && layout != .one {
            if a.id == (s.apt ?? home)?.id { s.aptOpen = true } else { setApt(s, a) }
            return
        }
        if a.id == home?.id { homeCardShut = false; select(nil); return }
        setHome(a, fly: false)
    }
    func closeCard() {
        if selected != nil { select(nil) } else { homeCardShut = true; listOpen = false }
    }
    /// The header's airport button: phones open or close the panel; wider screens show or close the airport's card.
    func info() {
        if small {
            guard home != nil || sel != nil else { return }
            listOpen.toggle()
            if listOpen && homeCardShut { homeCardShut = false }
            autoOpen = false
            return
        }
        if sel != nil { homeCardShut = false; select(nil) } else { homeCardShut.toggle() }
    }
    var infoOn: Bool { small ? listOpen : home != nil && !homeCardShut && sel == nil }

    /// A search result or worldwide dot: centre on it and select it, once the live feed there has it.
    func go(id: String, at: LL) {
        main.view.lat = at.lat; main.view.lon = at.lon
        if main.view.half > 60 { main.view.half = 40 }
        if S?.by(id) != nil { wantSel = nil; select(id) } else { wantSel = id }
        viewChanged(true)
    }
    func setView(_ s: Scope, half: Double, globe: Bool = false) {
        s.view.half = half
        if !globe, let h = s.apt ?? home, gc(s.view.lat, s.view.lon, h.lat, h.lon) < 600 { s.view.lat = h.lat; s.view.lon = h.lon }
        viewChanged(true)
    }

    // ---------------------------------------------------------------- following
    func setFollow(_ id: String?, _ s: Scope? = nil) {
        follow = id.map { i in Follow(id: i, scope: s ?? main, cs: S?.by(i).map { $0.cs.isEmpty ? i : $0.cs } ?? i) }
        followStep()
    }
    private func followStep() {
        guard let f = follow else { return }
        let t = now()
        guard let a = S?.by(f.id) else {
            if f.lost == 0 { follow?.lost = t } else if t - f.lost > 60 { follow = nil }
            return
        }
        let p = pos(a).at
        f.scope.view.lat = p.lat; f.scope.view.lon = p.lon
        if f.lost != 0 { follow?.lost = 0 }
        if t - f.vc > 1 { follow?.vc = t; viewChanged() }
    }

    // ---------------------------------------------------------------- popups
    func closePopup() { if popup != nil { popup = nil }; hover = nil; wxHi = [] }
    func openWx(_ items: [WxItem], _ at: CGPoint, _ s: Scope) {
        popup = Popup(at: at, kind: .wx(items), scope: s)
        wxHi = items.map { switch $0 { case .area(let a): ObjectIdentifier(a); case .pirep(let p): ObjectIdentifier(p) } }
    }

    // ---------------------------------------------------------------- search
    enum Hit: Identifiable {
        case airport(Airport)
        case aircraft(AcHit)
        var id: String { switch self { case .airport(let a): "p" + a.id; case .aircraft(let a): "a" + a.id } }
    }
    struct AcHit { let rank: Int; let id, cs, reg, type: String; let alt: Double; let ground: Bool; let at: LL }

    private func acMatches(_ q: String) -> [AcHit] {
        let n = norm(q)
        if n.count < 2 { return [] }
        func rank(_ vs: String...) -> Int {
            var r = 9
            for v in vs { let x = norm(v); if x.isEmpty { continue }; if x == n { return 0 }; if x.hasPrefix(n) { r = min(r, 1) } else if x.contains(n) { r = min(r, 2) } }
            return r
        }
        var out: [AcHit] = [], seen = Set<String>()
        for a in S?.aircraft ?? [] {
            let r = rank(a.cs, a.reg, a.hex, a.id)
            if r > 2 { continue }
            seen.insert(a.id)
            out.append(AcHit(rank: r, id: a.id, cs: a.cs, reg: a.reg, type: a.type, alt: a.alt, ground: a.ground, at: pos(a).at))
        }
        let t = now()
        for w in world?.ac ?? [] where !seen.contains(w.hex) {
            let r = rank(w.cs, w.hex)
            if r > 2 { continue }
            seen.insert(w.hex)
            let at = !w.gnd && w.gs > 30 ? dest(w.lat, w.lon, w.trk, w.gs / 3600 * clamp(t - w.ts, 0, 1200)) : LL(w.lat, w.lon)
            out.append(AcHit(rank: r, id: w.hex, cs: w.cs, reg: "", type: "", alt: w.alt * 100, ground: w.gnd, at: at))
        }
        return Array(out.sorted { ($0.rank, $0.cs) < ($1.rank, $1.cs) }.prefix(12))
    }
    /// An exact airport code first, then aircraft (the closest matches first), then the other airports.
    func search(_ q: String) async -> [Hit] {
        if rp == nil && (world == nil || now() - world!.t > 120) && now() - searchWorldT > 60 { searchWorldT = now(); Task { await fetchWorld() } }
        let aps = (try? await searchAirports(q)) ?? [], acs = acMatches(q), n = norm(q)
        let exact = aps.filter { norm($0.id) == n || norm($0.iata) == n }, rest = aps.filter { a in !exact.contains { $0 === a } }
        var out: [Hit] = exact.map { .airport($0) }
        out += acs.filter { $0.rank == 0 }.map { .aircraft($0) }
        out += acs.filter { $0.rank > 0 }.prefix(aps.isEmpty ? 12 : 6).map { .aircraft($0) }
        out += rest.map { .airport($0) }
        return out
    }

    // ---------------------------------------------------------------- play: the screen's traffic, worked in playscope
    var canPlay: Bool { home?.id == "KSFO" || home?.id == "SFO" }
    func playURL() async -> URL? {
        guard canPlay, let h = home, S != nil else { return nil }
        // routes not loaded yet are asked for now, so playscope knows who's landing and who left
        let want = Set((S?.aircraft ?? []).filter { a in !a.ground && (2...8).contains(a.key.count) && a.key.allSatisfy { $0.isLetter || $0.isNumber }
            && routes[a.key] == nil && gc(h.lat, h.lon, a.lat, a.lon) < 60 }.map(\.key)).prefix(80)
        if !want.isEmpty {
            await withTaskGroup(of: Void.self) { tg in
                tg.addTask { await self.fetchRoutes(Array(want), now()) }
                tg.addTask { try? await Task.sleep(for: .seconds(2.5)) }
                await tg.next()
                tg.cancelAll()
            }
        }
        let nm = clamp(main.viewNm, 20, 60), v = main.view
        var ac: [[Any]] = []
        for a in S?.aircraft ?? [] where a.sq != "1200" {
            let p = pos(a)
            if gc(h.lat, h.lon, p.at.lat, p.at.lon) > nm || gc(v.lat, v.lon, p.at.lat, p.at.lon) > main.viewNm * 1.1 { continue }
            let r = route(a).flatMap { routeFits(a, $0) ? $0 : nil }
            ac.append([a.cs.isEmpty ? a.id : a.cs, a.type, (p.at.lat * 1e4).rounded() / 1e4, (p.at.lon * 1e4).rounded() / 1e4, Int(a.alt.rounded()), Int(a.gs.rounded()),
                       Int(p.trk.rounded()), Int(a.vs.rounded()), a.ground ? 1 : 0, a.cat, r?.from ?? "", r?.to ?? ""])
        }
        guard let d = try? JSONSerialization.data(withJSONObject: ["ap": "KSFO", "t": Int(S?.t ?? now()), "ac": ac] as Obj),
              let s = String(data: d, encoding: .utf8)?.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))) else { return nil }
        return URL(string: "https://playscope.kyleboas.com/#sit=" + s)
    }
}
struct WebLink: Identifiable { let url: URL; var id: URL { url } }
