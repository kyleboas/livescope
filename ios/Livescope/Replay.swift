import SwiftUI

struct Rec: Identifiable {
    let id, name, kind: String
    let lat, lon, nm, start, until, first, last, every, keepH: Double
    let n, peak: Int
    let rec, rolling: Bool
    init(_ v: Any) {
        let o = obj(v)
        id = str(o["id"]); name = str(o["name"]); kind = str(o["kind"])
        lat = dbl(o["lat"]); lon = dbl(o["lon"]); nm = dbl(o["nm"])
        start = dbl(o["start"]); until = dbl(o["until"]); first = dbl(o["first"]); last = dbl(o["last"])
        every = max(1, dbl(o["every_s"])); keepH = dbl(o["keep_h"])
        n = int(o["n"]); peak = int(o["peak"]); rec = flag(o["rec"]); rolling = flag(o["rolling"])
    }
    init(flight id: String, name: String, at: LL, nm: Double, first: Double, last: Double) {
        self.id = id; self.name = name; kind = "flight"; lat = at.lat; lon = at.lon; self.nm = nm
        start = first; until = last; self.first = first; self.last = last; every = 60; keepH = 0; n = 0; peak = 0; rec = false; rolling = false
    }
    var ready: Bool { first > 0 && last > first }
    /// When its next snapshot is due.
    var next: String {
        let t = (last > 0 ? last : start) + every, m = Int(((t - now()) / 60).rounded())
        return m >= 2 ? "next at \(UTC(t).hm)Z (in \(m) min)" : "next any moment"
    }
}

struct RRow {
    let id, cs: String
    var lat, lon, alt, gs, hdg, vs: Double
    let gnd: Bool
    let type, reg, sq, emer: String
    init(id: String, cs: String, lat: Double, lon: Double, alt: Double, gs: Double, hdg: Double, vs: Double, gnd: Bool, type: String = "", reg: String = "") {
        self.id = id; self.cs = cs; self.lat = lat; self.lon = lon; self.alt = alt; self.gs = gs; self.hdg = hdg; self.vs = vs
        self.gnd = gnd; self.type = type; self.reg = reg; sq = ""; emer = ""
    }
    init?(_ v: Any) {
        let r = arr(v); guard r.count >= 9 else { return nil }
        id = str(r[0]); cs = str(r[1]); lat = dbl(r[2]); lon = dbl(r[3]); alt = dbl(r[4]); gs = dbl(r[5]); hdg = dbl(r[6]); vs = dbl(r[7])
        gnd = int(r[8]) != 0; type = str(r[safe: 9]); reg = str(r[safe: 10]); sq = str(r[safe: 11]); emer = str(r[safe: 12])
    }
}
final class RFrame {
    let t: Double
    var rows: [RRow] = []
    var ac: [WorldAc] = [], est: [WorldAc] = []
    lazy var byId: [String: Int] = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    init(_ t: Double, _ rows: [RRow]) { self.t = t; self.rows = rows }
    init(_ v: Any, world: Bool) {
        let f = arr(v); t = dbl(f[safe: 0])
        if world {
            ac = arr(f[safe: 1]).compactMap { WorldAc($0, est: false) }
            est = arr(f[safe: 2]).compactMap { WorldAc($0, est: true) }
        } else { rows = arr(f[safe: 1]).compactMap { RRow($0) } }
    }
}

/// A flight's own replay: the aircraft, its track, and the traffic that was around it.
final class FlightReplay {
    let hex, id: String
    let f: Flight
    let every: Double
    var solo: [RFrame] = []
    var around: (every: Double, frames: [RFrame])?
    lazy var line = f.pts.map { LL($0.lat, $0.lon) }
    init(hex: String, id: String, f: Flight, every: Double) { self.hex = hex; self.id = id; self.f = f; self.every = every }
}

/// A recording played back in place of the live feed, eased between its snapshots.
@MainActor @Observable final class Replay {
    var rec: Rec
    let every: Int
    let from: Double
    let pastH: Int
    var speed = 60
    var playing = false
    var loading = true
    var shown = 0.0                                       // the time the bar shows
    var follow = false
    var aroundLoading = false
    @ObservationIgnored var frames: [RFrame] = []
    @ObservationIgnored var t: Double
    @ObservationIgnored var last = CACurrentMediaTime()
    @ObservationIgnored var ing = 0.0
    @ObservationIgnored var barAt = 0.0
    @ObservationIgnored var hold = 0.0
    @ObservationIgnored var drag = false
    @ObservationIgnored let fh: FlightReplay?
    // the pair of snapshots either side of the moment, matched up once
    @ObservationIgnored private var pairAt = -1
    @ObservationIgnored private var pairN = 0
    @ObservationIgnored private var pairAc: [(WorldAc, WorldAc?)] = []
    @ObservationIgnored private var pairEst: [(WorldAc, WorldAc?)] = []

    init(_ rec: Rec, every: Int, from: Double, pastH: Int, fh: FlightReplay? = nil) {
        self.rec = rec; self.every = every; self.from = from; self.pastH = pastH; self.fh = fh
        t = from > 0 ? from : rec.first
        shown = t
        let saved = UserDefaults.standard.integer(forKey: speedKey)
        speed = speeds.contains(saved) ? saved : (isWorld ? 600 : 60)
    }
    var isWorld: Bool { rec.kind == "world" }
    var speeds: [Int] { isWorld ? [60, 120, 300, 600, 1800, 3600] : fh != nil ? [1, 10, 30, 60, 120, 300] : [10, 30, 60, 120, 300, 600] }
    var speedKey: String { "livescope-" + (isWorld ? "tlwsp" : fh != nil ? "fhsp" : "tlsp") }
    var t0: Double { frames.first?.t ?? rec.first }
    var t1: Double { frames.last?.t ?? rec.last }
    func resetPairs() { pairAt = -1 }

    private func index(_ t: Double) -> Int {
        var lo = 0, hi = frames.count - 1
        while lo < hi { let m = (lo + hi + 1) >> 1; if frames[m].t <= t { lo = m } else { hi = m - 1 } }
        return lo
    }
    func trail(_ id: String) -> [LL] {
        var out: [LL] = []
        for k in stride(from: 5, through: 1, by: -1) {
            let tt = t - 4 * Double(k)
            if tt < frames[0].t { continue }
            let lo = index(tt), a = frames[lo]
            guard let pi = a.byId[id] else { continue }
            let p = a.rows[pi]
            if let b = frames[safe: lo + 1], let qi = b.byId[id] {
                let q = b.rows[qi], f = (tt - a.t) / (b.t - a.t == 0 ? 1 : b.t - a.t)
                out.append(LL(p.lat + (q.lat - p.lat) * f, p.lon + wrap180(q.lon - p.lon) * f))
            } else { out.append(LL(p.lat, p.lon)) }
        }
        return out
    }
    /// The traffic at time t: each aircraft eased from one snapshot to the next, or carried along its track if it drops out.
    func traffic(_ when: Double) -> [Aircraft] {
        let t = max(when, frames[0].t), lo = index(t), a = frames[lo], b = frames[safe: lo + 1]
        let gap = b.map { $0.t - a.t } ?? 0, dt = t - a.t, f = gap > 0 ? min(1, dt / gap) : 0, ts = now()
        var out: [Aircraft] = []
        out.reserveCapacity(a.rows.count)
        for r in a.rows {
            var o = r
            let q = gap < 180 ? b.flatMap { b in b.byId[r.id].map { b.rows[$0] } } : nil
            if let q {
                if gc(r.lat, r.lon, q.lat, q.lon) < max(3, (r.gs + q.gs) / 2 * gap / 3600 * 2) {
                    o.lat += (q.lat - r.lat) * f; o.lon = wrap180(r.lon + wrap180(q.lon - r.lon) * f)
                    o.alt += (q.alt - r.alt) * f; o.gs += (q.gs - r.gs) * f; o.hdg = fmodPos(r.hdg + wrap180(q.hdg - r.hdg) * f, 360)
                }
            } else {
                if dt > max(20, rec.every * Double(every) * 1.5) { continue }
                if !r.gnd && r.gs > 2 { let p = dest(r.lat, r.lon, r.hdg, r.gs / 3600 * dt); o.lat = p.lat; o.lon = p.lon }
            }
            let hex = r.id.count == 6 && r.id.allSatisfy { $0.isHexDigit && !$0.isUppercase } ? r.id : ""
            out.append(Aircraft(id: r.id, cs: r.cs, hex: hex, lat: o.lat, lon: o.lon, alt: o.alt.rounded(), gs: o.gs.rounded(), hdg: o.hdg, vs: r.vs,
                                type: r.type, reg: r.reg, sq: r.sq, emer: r.emer, cat: "", ground: r.gnd, ts: ts))
        }
        return out
    }
    /// The world at time t, the same way.
    func world(_ t: Double) -> World {
        let lo = index(t), a = frames[lo], b = frames[safe: lo + 1]
        let gap = b.map { $0.t - a.t } ?? 0, dt = max(0, t - a.t), f = gap > 0 ? min(1, dt / gap) : 0
        let ts = now(), shift = ts - t
        if pairAt != lo || pairN != frames.count {
            pairAt = lo; pairN = frames.count
            func match(_ x: [WorldAc], _ y: [WorldAc]?) -> [(WorldAc, WorldAc?)] {
                guard let y, gap < 3600 else { return x.map { ($0, nil) } }
                let m = Dictionary(y.map { ($0.hex, $0) }, uniquingKeysWith: { a, _ in a })
                return x.map { ($0, m[$0.hex]) }
            }
            pairAc = match(a.ac, b?.ac); pairEst = match(a.est, b?.est)
        }
        func ease(_ pairs: [(WorldAc, WorldAc?)], est: Bool) -> [WorldAc] {
            var out: [WorldAc] = []
            out.reserveCapacity(pairs.count)
            for (r, q) in pairs {
                var o = r
                if let q {
                    if gc(r.lat, r.lon, q.lat, q.lon) < max(5, (r.gs + q.gs) / 2 * gap / 3600 * 1.5) {
                        o.lat = r.lat + (q.lat - r.lat) * f; o.lon = wrap180(r.lon + wrap180(q.lon - r.lon) * f)
                        o.trk = fmodPos(r.trk + wrap180(q.trk - r.trk) * f, 360)
                    }
                } else {
                    if b != nil ? dt > gap : dt > 1200 { continue }
                    if (est || !r.gnd) && r.gs > 30 { let p = dest(r.lat, r.lon, r.trk, r.gs / 3600 * dt); o.lat = p.lat; o.lon = p.lon }
                }
                o.ts = ts
                if est { o.seen = r.seen + shift }
                out.append(o)
            }
            return out
        }
        return World(t: t, every: rec.every, ac: ease(pairAc, est: false), est: ease(pairEst, est: true))
    }
}

func tlTime(_ t: Double) -> String { UTC(t).md + " " + UTC(t).hms + "Z" }
func fhDay(_ t: Double) -> String { UTC(t).dayMon }
func fhEvery(_ s: Double) -> String { s >= 600 ? "\(Int((s / 60).rounded())) min" : "\(Int(s)) s" }
func fhAlt(_ v: Double) -> String { v >= 18000 ? "FL\(Int((v / 100).rounded()))" : commas(v) + " ft" }

extension Store {
    func pref(_ k: String) -> Bool { UserDefaults.standard.object(forKey: "livescope-fh" + k) as? Bool ?? true }
    func setPref(_ k: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: "livescope-fh" + k); prefGen &+= 1 }

    // ---------------------------------------------------------------- recordings
    func tlList() async {
        guard let o = try? await API.object("timelapse", [("a", "list")]) else { return }
        tl = o
        recs = arr(o["recs"]).map { Rec($0) }
        if let rp, let r = recs.first(where: { $0.id == rp.rec.id }) { rp.rec = r }
    }
    /// What "record this view" would record: zoomed out past the live feed, the world.
    func tlHere() -> (world: Bool, at: LL, nm: Int, name: String) {
        let v = main.view, vn = main.viewNm
        if vn > MAX_LIVE_NM * 1.05 { return (true, LL(v.lat, v.lon), Int(MAX_LIVE_NM), "World") }
        let nm = clamp(vn * 1.05, 10, MAX_LIVE_NM).rounded()
        let name = home.flatMap { gc(v.lat, v.lon, $0.lat, $0.lon) < max(5, nm / 3) ? $0.id : nil } ?? fix(v.lat, 2) + ", " + fix(v.lon, 2)
        return (false, LL(v.lat, v.lon), Int(nm), name)
    }
    func tlRecord(name: String, hours: Double) async {
        let h = tlHere()
        var q = [("a", "start"), ("lat", fix(h.at.lat, 3)), ("lon", fix(h.at.lon, 3)), ("nm", String(h.nm)), ("h", g(hours)),
                 ("name", name.isEmpty ? h.name : name), ("key", "")]
        if h.world { q.append(("kind", "world")) }
        do { tlErr = str(try await API.object("timelapse", q)["error"]) } catch { tlErr = "server unreachable" }
        await tlList()
    }
    func tlStop(_ id: String) async {
        do { tlErr = str(try await API.object("timelapse", [("a", "stop"), ("id", id), ("key", "")])["error"]) } catch { tlErr = "server unreachable" }
        await tlList()
    }
    func tlOpen(_ id: String, fly: Bool, pastH: Int = 0) {
        guard let rec = recs.first(where: { $0.id == id }), rec.ready else { tlErr = "That timelapse is gone."; return }
        tlClose(quiet: true)
        // at most ~5000 snapshots in memory: long recordings are thinned (the easing covers the gaps)
        let from = pastH > 0 ? max(rec.first, now() - Double(pastH) * 3600) : rec.first
        let world = rec.kind == "world"
        let every = max(1, Int((((rec.last - from) / rec.every + 1) / (world ? 150 : 5000)).rounded(.up)))
        let r = Replay(rec, every: every, from: pastH > 0 ? from : 0, pastH: pastH)
        startReplay(r)
        if fly {
            main.view = ViewPos(lat: rec.lat, lon: rec.lon, half: world ? R_NM * 1.05 : max(5, rec.nm / 1.25))
            viewChanged(true)
        }
        Task { await tlLoad(r) }
    }
    private func startReplay(_ r: Replay) {
        setFollow(nil)
        rp = r
        S = nil; motion = [:]; hist = [:]; world = nil; worldChanged(); status = ""; mapDirty()
    }
    /// All of it, page by page, then (while it's still recording) whatever is new.
    private func tlLoad(_ r: Replay) async {
        let world = r.isWorld
        while true {
            let from = r.frames.last.map { $0.t + 0.05 } ?? r.from
            guard let (fs, more) = try? await API.get("timelapse", [("a", "frames"), ("id", r.rec.id), ("from", String(from)), ("every", String(r.every))], { v in
                (arr(obj(v)["frames"]).map { RFrame($0, world: world) }, flag(obj(v)["more"]))
            }) else { break }
            if rp !== r { return }
            let first = r.frames.count < 2
            r.frames += fs
            r.shown = r.t
            if first && r.frames.count > 1 { tlPlay(true) }          // it plays while the rest loads
            if !more || fs.isEmpty { break }
        }
        guard rp === r else { return }
        r.loading = false
        if r.rec.rec {
            Task {
                try? await Task.sleep(for: .seconds(15))
                guard rp === r else { return }
                await tlList()
                if rp === r { await tlLoad(r) }
            }
        }
    }
    func tlClose(quiet: Bool = false) {
        guard rp != nil else { return }
        rp = nil
        S = nil; world = nil; worldChanged(); worldFetchT = 0; motion = [:]; hist = [:]; status = ""; mapDirty()
        if !quiet { schedule(0) }
    }
    func tlPlay(_ on: Bool) {
        guard let rp else { return }
        if on, let l = rp.frames.last, rp.t >= l.t { rp.t = rp.frames[0].t }
        rp.playing = on; rp.last = CACurrentMediaTime()
    }
    func tlSeek(_ t: Double) {
        guard let rp else { return }
        rp.t = t; rp.shown = t; hist = [:]; rp.ing = 0
    }
    func tlSpeed(_ v: Int) { rp?.speed = v; if let rp { UserDefaults.standard.set(v, forKey: rp.speedKey) } }

    /// One frame of the replay.
    func tlStep() {
        guard let rp else { return }
        let t = CACurrentMediaTime(), el = min(0.25, t - rp.last)
        rp.last = t
        guard !rp.frames.isEmpty else { return }
        let end = rp.t1
        if rp.playing && !rp.drag {                        // plays on a loop: a second's pause at the end, then from the start
            if rp.t < end { rp.t = min(end, rp.t + el * Double(rp.speed)); rp.hold = 0 }
            else if rp.hold == 0 { rp.hold = t }
            else if t - rp.hold > 1.2 && !rp.loading {
                rp.hold = 0
                if rp.pastH > 0 {                          // the past stays the last n hours
                    let cut = now() - Double(rp.pastH) * 3600
                    if let i = rp.frames.firstIndex(where: { $0.t >= cut }), i > 0, rp.frames.count - i >= 2 { rp.frames.removeFirst(i); rp.resetPairs() }
                }
                rp.t = rp.frames[0].t; hist = [:]; rp.ing = 0
            }
        }
        rp.t = clamp(rp.t, rp.t0, end)
        if t - rp.barAt > 0.1 && !rp.drag { rp.barAt = t; rp.shown = rp.t }
        if rp.isWorld {
            let w = rp.world(rp.t)
            world = w
            for s in scopes { s.worldPtsT = 0 }
            if t - rp.ing > 0.4 {
                rp.ing = t
                status = "timelapse \(rp.rec.name) · \(commas(Double(w.ac.lazy.filter { !$0.gnd }.count))) airborne worldwide" +
                    (main.has("est") && !w.est.isEmpty ? ", \(commas(Double(w.est.count))) estimated over the oceans" : "") + " · OpenSky"
            }
            return
        }
        let s = Feed()
        s.t = rp.t; s.src = "timelapse"; s.center = LL(rp.rec.lat, rp.rec.lon); s.nm = rp.rec.nm
        s.aircraft = rp.traffic(rp.t)
        S = s
        if let fh = rp.fh, rp.follow, let me = s.by(fh.id), !interacting {
            main.view.lat = me.lat; main.view.lon = me.lon
            if t - rp.ing > 0.4 { viewChanged() }
        }
        if t - rp.ing > 0.4 {
            rp.ing = t
            ingest()
            status = rp.fh.map { "replay \(rp.rec.name) · OpenSky, a position every \(fhEvery($0.every))" } ?? "timelapse \(rp.rec.name)"
        }
    }

    // ---------------------------------------------------------------- a flight's replay
    func fhName(_ f: Flight, _ a: Aircraft?) -> String {
        let r = f.live ? a.flatMap { $0.cs.trimmingCharacters(in: .whitespaces) == f.cs ? route($0) : nil } : nil
        func or(_ x: String...) -> String { x.first { !$0.isEmpty } ?? "" }
        return "\(or(f.cs, "no callsign")) \(or(f.from, r?.from ?? "", "····")) → \(or(f.to, r?.to ?? "", "····"))\(f.live ? " (flying)" : "")"
    }
    func fhPlay(_ f: Flight, hex: String, a: Aircraft?, every: Double) {
        let P = f.pts
        guard P.count >= 2 else { return }
        let id = a?.id ?? hex, cs = !f.cs.isEmpty ? f.cs : a?.cs ?? hex.uppercased(), type = a?.type ?? "", reg = a?.reg ?? ""
        // frames of just this aircraft, a minute apart at most across the gaps, so the replay eases between them
        var frames: [RFrame] = []
        func put(_ t: Double, _ p: LL, _ alt: Double, _ gs: Double, _ trk: Double, _ vs: Double, _ k: Int) {
            frames.append(RFrame(t, [RRow(id: id, cs: cs, lat: p.lat, lon: p.lon, alt: alt.rounded(), gs: gs.rounded(), hdg: trk, vs: vs, gnd: k == 1, type: type, reg: reg)]))
        }
        for (i, p) in P.enumerated() {
            let q = P[safe: i + 1]
            var vs = 0.0
            if let q, q.t > p.t {
                let fpm: Double = (q.alt - p.alt) / (q.t - p.t) * 60
                vs = (fpm / 100).rounded() * 100
            }
            put(p.t, LL(p.lat, p.lon), p.alt, p.gs, p.trk, vs, p.k)
            guard let q else { break }
            let gap = q.t - p.t, n = Int(gap / 60), dist = gc(p.lat, p.lon, q.lat, q.lon), b = brg(p.lat, p.lon, q.lat, q.lon)
            if n > 1 {
                for j in 1..<n {
                    let fr = Double(j) / Double(n), m = dest(p.lat, p.lon, b, dist * fr), m2 = dest(p.lat, p.lon, b, dist * fr + 1)
                    put(p.t + gap * fr, m, p.alt + (q.alt - p.alt) * fr, dist / gap * 3600, dist > 0.5 ? brg(m.lat, m.lon, m2.lat, m2.lon) : p.trk, vs, p.k == 1 && q.k == 1 ? 1 : 0)
                }
            }
        }
        let lats = P.map(\.lat), lons = P.map(\.lon)
        let wide = lons.max()! - lons.min()! > 180, clat = (lats.min()! + lats.max()!) / 2
        let clon = wide ? P[P.count / 2].lon : (lons.min()! + lons.max()!) / 2
        let span = max(P.map { gc(clat, clon, $0.lat, $0.lon) }.max()!, 5)
        let name = fhName(f, a)
        tlClose(quiet: true)
        let fh = FlightReplay(hex: hex, id: id, f: f, every: every)
        fh.solo = frames
        let r = Replay(Rec(flight: "fh-\(hex)-\(Int(f.t0))", name: name, at: LL(clat, clon), nm: span, first: f.t0, last: f.t1), every: 1, from: 0, pastH: 0, fh: fh)
        r.frames = frames; r.loading = false
        startReplay(r)
        main.view = ViewPos(lat: clat, lon: clon, half: clamp(span * 1.15, 4, HALF_GLOBE))
        viewChanged(true)
        tlPlay(true)
        sel = id
        Task { await fhAround(r) }
    }
    /// The traffic within 60 nm of a replayed flight, from the world recording.
    private func fhAround(_ r: Replay) async {
        guard let fh = r.fh else { return }
        r.aroundLoading = true
        let got = try? await API.get("history", [("a", "around"), ("hex", fh.hex), ("t0", String(fh.f.t0)), ("t1", String(fh.f.t1)), ("nm", "60")], { v -> (Double, [RFrame])? in
            let o = obj(v)
            return flag(o["ok"]) ? (num(o["every_s"]) ?? 90, arr(o["frames"]).map { RFrame($0, world: true) }) : nil
        })
        guard rp === r else { return }
        r.aroundLoading = false
        if let g = got ?? nil { fh.around = (g.0, g.1); fhFrames(r) }
    }
    func fhFrames(_ r: Replay) {
        guard let fh = r.fh else { return }
        defer { hist = [:]; r.ing = 0; r.resetPairs() }
        guard pref("traffic"), let around = fh.around, !around.frames.isEmpty else { r.frames = fh.solo; return }
        let W = around.frames, every = around.every, gapMax = max(600, every * 2.5)
        var maps: [Int: [String: WorldAc]] = [:]
        func byHex(_ i: Int) -> [String: WorldAc] {
            if let m = maps[i] { return m }
            let m = Dictionary((W[i].ac + W[i].est).map { ($0.hex, $0) }, uniquingKeysWith: { _, b in b })
            maps[i] = m
            return m
        }
        func conv(_ r: WorldAc, _ q: WorldAc?, _ f: Double, _ gap: Double, _ est: Bool) -> RRow {
            var la = r.lat, lo = r.lon, alt = r.alt * 100, gs = r.gs, trk = r.trk, vs = 0.0
            if let q {
                la += (q.lat - r.lat) * f; lo = wrap180(r.lon + wrap180(q.lon - r.lon) * f)
                alt += (q.alt - r.alt) * 100 * f; gs += (q.gs - r.gs) * f; trk = fmodPos(r.trk + wrap180(q.trk - r.trk) * f, 360)
                vs = ((q.alt - r.alt) * 100 / gap * 60 / 100).rounded() * 100
            }
            return RRow(id: r.hex, cs: r.cs.isEmpty ? r.hex.uppercased() : r.cs, lat: la, lon: lo, alt: alt.rounded(), gs: gs.rounded(), hdg: trk, vs: vs, gnd: !est && r.gnd)
        }
        var w = 0
        r.frames = fh.solo.map { s in
            let t = s.t
            while w + 1 < W.count && W[w + 1].t <= t { w += 1 }
            let a = W[w], b = W[safe: w + 1]
            if a.t > t || t - a.t > gapMax { return RFrame(t, s.rows) }
            var out = s.rows
            let gap = b.map { $0.t - a.t } ?? 0, f = gap > 0 ? min(1, (t - a.t) / gap) : 0
            let bm = b != nil && gap < gapMax ? byHex(w + 1) : nil
            for (list, est) in [(a.ac, false), (a.est, true)] {
                for x in list {
                    let q = bm?[x.hex]
                    if q == nil && t - a.t > every { continue }
                    if let q, gc(x.lat, x.lon, q.lat, q.lon) > max(5, (x.gs + q.gs) / 2 * gap / 3600 * 1.5) {
                        if f < 0.5 { out.append(conv(x, nil, 0, gap, est)) }
                        continue
                    }
                    out.append(conv(x, q, f, gap, est))
                }
            }
            return RFrame(t, out)
        }
    }
}
