import UIKit

struct MapLines {
    let coast, borders, states: [PrepLine]
    static func load() -> MapLines? {
        guard let j = API.bundled("lines") else { return nil }
        func get(_ k: String) -> [PrepLine] { arr(obj(j)[k]).map { PrepLine($0 as? [Double] ?? []) } }
        return MapLines(coast: get("coast"), borders: get("borders"), states: get("states"))
    }
}
/// A Center's airspace (an ARTCC or FIR).
final class CenterArea {
    let id: String, oceanic: Bool, at: LL, rings: [Poly], lines: [PrepLine]
    init(_ v: Any) {
        let r = arr(v), flat = arr(r[safe: 4]).map { $0 as? [Double] ?? [] }
        id = str(r[safe: 0]); oceanic = flag(r[safe: 1]); at = LL(dbl(r[safe: 2]), dbl(r[safe: 3]))
        lines = flat.map { PrepLine($0) }
        rings = flat.map { f in Poly(stride(from: 0, to: f.count - 1, by: 2).map { LL(f[$0 + 1], f[$0]) }) }
    }
    func has(_ la: Double, _ lo: Double) -> Bool { rings.reduce(0) { $0 + ($1.has(la, lo) ? 1 : 0) } % 2 == 1 }
}
struct Centers {
    let all: [CenterArea], land, ocean: [PrepLine]
    static func load() -> Centers? {
        guard let j = API.bundled("centers") else { return nil }
        let all = arr(j).map { CenterArea($0) }
        return Centers(all: all, land: all.filter { !$0.oceanic }.flatMap(\.lines), ocean: all.filter(\.oceanic).flatMap(\.lines))
    }
}
/// US Class B, C and D airspace.
struct Airspace {
    struct Label { let cls: String; let lo, hi: Int; let at: LL }
    var lines: [String: [PrepLine]] = [:]
    var labels: [Label] = []
    static func load() -> Airspace? {
        guard let j = API.bundled("airspace") else { return nil }
        var a = Airspace()
        for v in arr(j) {
            let r = arr(v), cls = str(r[safe: 1])
            a.lines[cls, default: []] += arr(r[safe: 6]).map { PrepLine($0 as? [Double] ?? []) }
            a.labels.append(Label(cls: cls, lo: int(r[safe: 2]), hi: int(r[safe: 3]), at: LL(dbl(r[safe: 4]), dbl(r[safe: 5]))))
        }
        return a
    }
}

private let PROC: [String: (UInt32, [Double]?)] = ["star": (0x2e2e2e, [2, 5]), "transition": (0x2e2e2e, [2, 5]), "approach": (0x555555, nil), "sid": (0x262626, [8, 6])]
private let PROC_HOME: [String: (UInt32, [Double]?)] = ["star": (0x4a4a4a, [2, 5]), "transition": (0x4a4a4a, [2, 5]), "approach": (0x6a6a6a, nil), "sid": (0x3c3c3c, [8, 6])]

/// Everything under the traffic, redrawn only when the view or something on it changes.
extension Store {
    func drawMap(_ s: Scope, _ g: Gfx) {
        let P = g.P, half = P.half, ppn = P.pxPerNm
        if let B = BASEMAPS[s.basemap] { g.tiles(B, tiles) }
        if rp == nil, s.has("radar"), let B = radar.source(P.view) {
            g.c.saveGState(); g.c.setAlpha(B.alpha)
            g.tiles(B, tiles)
            g.c.restoreGState()
        }
        if half > 400 {                                    // the globe's edge and a 15° graticule
            g.stroke(0x222222); g.ring(P.w / 2, P.h / 2, P.k)
            for lo in stride(from: -180.0, to: 180, by: 15) { g.geoLine(stride(from: -90.0, through: 90, by: 3).map { LL($0, lo) }, COL.grat) }
            for la in stride(from: -75.0, through: 75, by: 15) { g.geoLine(stride(from: -180.0, through: 180, by: 3).map { LL(la, $0) }, COL.grat) }
        }
        if let lines {
            if s.has("states") && half < 1500 { g.lines(lines.states, COL.state) }
            if s.has("borders") { g.lines(lines.borders, COL.border) }
            if s.has("coast") { g.lines(lines.coast, COL.coast) }
        }
        if s.has("centers"), half >= 8, let centers { drawCenters(s, g, centers) }
        if let c = centerHi, half >= 8 { g.lines(c.lines, 0x5ac8fa, 2) }
        if s.has("airspace"), half <= 250, let airspace { drawAirspace(s, g, airspace) }
        // traffic is only fetched this far from the centre: show the edge when the view is bigger
        if let S, let c = S.center, rp?.fh == nil, P.viewNm > S.nm * 1.05, !(world != nil && s.has("world")) {
            g.geoCircle(c, S.nm, COL.cover, [6, 6])
            let p = P(dest(c.lat, c.lon, 0, S.nm))
            if p.z > 0 {
                g.text("traffic within \(Int(S.nm)) nm of the centre" + (!worldErr.isEmpty && s.has("world") && rp == nil ? " · worldwide traffic unavailable: \(worldErr)" : ""),
                       p.x, p.y - 6, 10, COL.cover, align: .center)
            }
        }
        if s.has("finals") && half < 80 { drawFinals(s, g) }
        if half < 150 { drawProcs(s, g) }
        if s.has("diagram") && half < 4 { drawDiagrams(g) }
        if s.has("taxi") && half < 4 { drawGround(s, g) }
        if s.has("rings"), half < 150, let rc = s.apt ?? home {
            for r in stride(from: 10.0, through: 50, by: 10) { g.geoCircle(LL(rc.lat, rc.lon), r, r == 50 ? 0x555555 : COL.ring) }
        }
        drawAirports(s, g, ppn)
        let credit = [BASEMAPS[s.basemap]?.credit, rp == nil && s.has("radar") ? radar.source(P.view)?.credit : nil].compactMap { $0 }.joined(separator: " · ")
        if !credit.isEmpty {
            g.c.saveGState()
            g.c.setShadow(offset: .zero, blur: 3, color: C(0))
            let px = min(10, (P.w - 16) / (Double(credit.count) * 0.62))
            g.text(credit, P.w - 8, P.h - creditUp(s), px, 0x9a9a9a, align: .right)
            g.c.restoreGState()
        }
    }
    /// Above the buttons along the bottom of the scope.
    func creditUp(_ s: Scope) -> Double {
        let top = s.uiBoxes.filter { $0.key.hasPrefix("views") || $0.key.hasPrefix("flt") || $0.key.hasPrefix("bar") }.values.filter { $0.minY > s.size.height / 2 }.map(\.minY).min()
        return top.map { s.size.height - $0 + 6 } ?? 8
    }
    /// Airports shown at this zoom: the big ones from afar, every strip close in.
    func airportsShown(_ s: Scope) -> [Airport] {
        let half = s.view.half, close = half < 80
        return (close ? Array(areaAps.values) : major).filter { a in
            let me = mine(a.id, s)
            if !close && (half > 400 ? a.kind != "L" : a.kind != "L" && a.kind != "M") { return false }
            if (a.kind == "S" || a.kind == "W") && (half > 25 || !s.has("small")) { return false }
            return me || (s.has("airports") && half <= APT_FAR)
        }
    }
    private func drawAirports(_ s: Scope, _ g: Gfx, _ ppn: Double) {
        let P = g.P, half = P.half, close = half < 80
        for a in airportsShown(s) {
            let big = a.kind == "L" || a.kind == "M"
            // a seaplane base's water lanes aren't drawn: to scale they're big grey slabs over the water
            let rw = a.kind == "W" || !close || !s.has("runways") ? [] : a.runways
            let p = P(a.lat, a.lon)
            if !P.on(p, 40 + (rw.isEmpty ? 0 : 4 * ppn)) { continue }
            let runways = !rw.isEmpty && ppn > 6, ends = runways && ppn > 120
            if runways {
                for r in rw {
                    let q = P(r.a), z = P(r.b)
                    g.stroke(big ? COL.rwy : 0x555555, max(1.5, r.width / 6076.12 * ppn)); g.seg(q.x, q.y, z.x, z.y)
                    if ends { g.text(r.e1, q.x + 4, q.y + 10, 9, 0x5a5a5a); g.text(r.e2, z.x + 4, z.y + 10, 9, 0x5a5a5a) }
                }
            } else if half > 400 { g.stroke(0x3a3a3a); g.c.stroke(CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)) }
            else { g.stroke(a.kind == "L" ? COL.apt : COL.aptDim); g.c.stroke(CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)) }
            let label = half < (a.kind == "L" ? 1200 : a.kind == "M" ? 150 : 25)
            if label && (s.has("aptnames") || mine(a.id, s)) && !ends { g.text(a.id, p.x + 5, p.y - 5, 10, a.kind == "L" ? COL.apt : COL.aptDim) }
        }
    }
    private func drawCenters(_ s: Scope, _ g: Gfx, _ cs: Centers) {
        g.lines(cs.land, COL.ctr)
        g.lines(cs.ocean, COL.ctr, 1, [4, 4])
        if !s.has("ctrnames") || g.P.half > 1500 { return }
        var placed: [Projection.Pt] = []
        for a in cs.all {
            let p = g.P(a.at)
            if !g.P.on(p) || placed.contains(where: { abs($0.x - p.x) < 40 && abs($0.y - p.y) < 14 }) { continue }
            placed.append(p)
            g.text(a.id, p.x, p.y, 10, COL.ctrTxt, align: .center)
        }
    }
    private func drawAirspace(_ s: Scope, _ g: Gfx, _ a: Airspace) {
        g.lines(a.lines["B"] ?? [], 0x2f5b94, 1.5)
        g.lines(a.lines["C"] ?? [], 0x7c3f74, 1.5)
        g.lines(a.lines["D"] ?? [], 0x2f5b94, 1, [5, 3])
        if !s.has("asalt") || g.P.half > 45 { return }
        var placed: [Projection.Pt] = []
        for l in a.labels {
            let p = g.P(l.at)
            if !g.P.on(p) || placed.contains(where: { abs($0.x - p.x) < 30 && abs($0.y - p.y) < 26 }) { continue }
            placed.append(p)
            let col: UInt32 = l.cls == "C" ? 0xa8669e : 0x5a86c0
            g.text(String(l.hi), p.x, p.y - 2, 10, col, align: .center)
            g.text(l.lo > 0 ? String(l.lo) : "SFC", p.x, p.y + 10, 10, col, align: .center)
            g.stroke(col); g.seg(p.x - 9, p.y + 0.5, p.x + 9, p.y + 0.5)
        }
    }
    /// Extended finals, 10 nm with ticks at 5 and 10: along the localizer's course from each end that has one, and along
    /// the runway on long runways with none on file.
    private func drawFinals(_ s: Scope, _ g: Gfx) {
        let P = g.P, v = P.view, vn = P.viewNm + 12
        let sfo = ksfo.map { gc(v.lat, v.lon, $0.arp.lat, $0.arp.lon) < 400 } ?? false
        if sfo { for f in ksfo!.finals { g.geoLine(f, COL.final, [10, 6]) } }
        var aps = Array(areaAps.values)
        if let i = homeInfo, i.id == home?.id, areaAps[i.id] == nil { aps.append(i) }
        for a in aps {
            let mine = a.id == home?.id
            if !(mine || a.kind == "L" || a.kind == "M") || (sfo && a.id == "KSFO") || gc(v.lat, v.lon, a.lat, a.lon) > vn { continue }
            for r in a.runways {
                for (end, t, o, loc) in [(r.e1, r.a, r.b, r.loc1), (r.e2, r.b, r.a, r.loc2)] {
                    let b: Double, s0: LL
                    if let loc {
                        b = fmodPos(loc.course + 180, 360)
                        s0 = dest(loc.at.lat, loc.at.lon, b, gc(loc.at, t))
                    } else if r.loc1 == nil && r.loc2 == nil && !end.isEmpty && (mine || gc(t, o) > 0.8) {
                        b = brg(o.lat, o.lon, t.lat, t.lon); s0 = t
                    } else { continue }
                    g.geoLine([s0, dest(s0.lat, s0.lon, b, 10)], COL.final, [10, 6])
                    for n in [5.0, 10] {
                        let m = dest(s0.lat, s0.lon, b, n)
                        g.geoLine([dest(m.lat, m.lon, b + 90, 0.3), dest(m.lat, m.lon, b - 90, 0.3)], COL.final)
                    }
                    if let loc, s.has("ilsnames"), P.half < (mine ? 20 : 8) {
                        let p = P(dest(s0.lat, s0.lon, b, 10.6))
                        if p.z > 0 { g.text("\(loc.type) \(end) \(fix(loc.freq, 2))", p.x, p.y + 3, 9, COL.finalTxt, align: .center) }
                    }
                }
            }
        }
    }
    private func fixMark(_ g: Gfx, _ n: String, _ at: LL, _ col: UInt32, _ px: Double, label: Bool) {
        let p = g.P(at)
        if !g.P.on(p, 20) { return }
        g.stroke(col)
        g.c.beginPath()
        g.c.move(to: CGPoint(x: p.x, y: p.y - 3)); g.c.addLine(to: CGPoint(x: p.x + 3, y: p.y + 2.2)); g.c.addLine(to: CGPoint(x: p.x - 3, y: p.y + 2.2))
        g.c.closePath(); g.c.strokePath()
        if label { g.text(n, p.x + 5, p.y + 3, px, col) }
    }
    /// SIDs, STARs and approaches: the picked airport's, faint for its neighbours close in (a layer), and the one picked
    /// in the card bright with its fixes named.
    private func drawProcs(_ s: Scope, _ g: Gfx) {
        let P = g.P, v = P.view, u = s.has("allproc") ? nil : procUse(home?.id)
        func picked(_ r: ProcRow) -> Bool {
            guard let k = procSel else { return false }
            return r.name == k.name && (r.kind == k.kind || (k.kind == "approach" && r.kind == "transition"))
        }
        for (id, ap) in procs {
            let mine = id == home?.id
            if !mine && (P.half > 15 || !s.has("nearby")) { continue }
            if gc(v.lat, v.lon, ap.center.lat, ap.center.lon) > P.viewNm + 150 { continue }
            for r in ap.rows {
                if procSel?.apt == id && picked(r) { continue }
                if !s.has(r.kind == "transition" ? "approach" : r.kind) { continue }
                if mine, let u, !u.row(r) { continue }
                let (col, dash) = (mine ? PROC_HOME : PROC)[r.kind] ?? PROC["approach"]!
                g.geoLine(r.pts, col, dash)
                if mine && !r.missed.isEmpty { g.geoLine(r.missed, 0x2c2c2c, [6, 4]) }
            }
            if mine && s.has("fixes") && P.half < 60 {
                for (n, f) in ap.fixes { fixMark(g, n, f, 0x4a4a4a, 9, label: s.has("fixnames") && P.half < 25) }
            }
        }
        guard let k = procSel, let ap = procs[k.apt] else { return }
        var on = Set<LL>()
        for r in ap.rows where picked(r) {
            g.geoLine(r.pts, COL.procSel, nil, 1.5)
            if !r.missed.isEmpty { g.geoLine(r.missed, COL.procSel, [6, 4]) }
            on.formUnion(r.pts); on.formUnion(r.missed)
        }
        for (n, f) in ap.fixes where on.contains(f) { fixMark(g, n, f, COL.procSel, 10, label: true) }
    }
    private func drawGround(_ s: Scope, _ g: Gfx) {
        let P = g.P, v = P.view, ppn = P.pxPerNm, vn = P.viewNm + 3, half = P.half
        for (id, l) in ground {
            guard let m = l.value else { continue }
            if let a = areaAps[id] ?? (home?.id == id ? home : s.apt?.id == id ? s.apt : nil), gc(v.lat, v.lon, a.lat, a.lon) > vn { continue }
            if s.has("diagram") && diags[id]?.value != nil { continue }      // its FAA diagram is drawn instead
            for p in m.ap { g.poly(p.p, 0x121212) }
            for (_, p) in m.tm { g.poly(p.p, 0x242424) }
            let tw = max(1.5, 23 / 1852 * ppn), tl = max(1, 12 / 1852 * ppn)
            g.c.setLineJoin(.round)
            for p in m.tl { g.geoLine(p.pts, 0x262626, nil, tl) }
            for p in m.tw { g.geoLine(p.pts, 0x363636, nil, tw) }
            g.c.setLineJoin(.miter)
            for p in m.hp { g.geoLine(p, 0x7a6528, nil, max(1.5, 4 / 1852 * ppn)) }
            if s.has("taxinames") && half < 1.6 {          // taxiway letters, once per letter per ~400 m
                var placed: [(String, Double, Double)] = []
                for t in m.tw where !t.name.isEmpty && t.name.count <= 6 && !t.pts.isEmpty {
                    let p = P(t.pts[t.pts.count / 2])
                    if !P.on(p) || placed.contains(where: { let d = hypot($0.1 - p.x, $0.2 - p.y); return d < 14 || ($0.0 == t.name && d < 0.2 * ppn) }) { continue }
                    placed.append((t.name, p.x, p.y))
                    g.text(t.name, p.x, p.y + 3, half < 0.8 ? 10 : 9, 0x7a7a7a, align: .center)
                }
            }
            if s.has("gatenames") && half < 1.6 {
                var seen = Set<String>()
                for (n, p) in m.tm where !n.isEmpty && !p.p.isEmpty && seen.insert(n).inserted {
                    let k = Double(p.p.count), q = P(p.p.reduce(0) { $0 + $1.lat } / k, p.p.reduce(0) { $0 + $1.lon } / k)
                    if q.z > 0 { g.text(n, q.x, q.y, 9, 0x5a5a5a, align: .center) }
                }
            }
            if half < 0.7 {
                for (n, at) in m.pp {
                    let p = P(at)
                    if !P.on(p) { continue }
                    g.fill(0x4a4a4a); g.c.fill(CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2))
                    if s.has("gatenames") { g.text(n, p.x + 3, p.y + 3, 8, 0x4a4a4a) }
                }
            }
        }
    }
    private func drawDiagrams(_ g: Gfx) {
        let P = g.P, v = P.view, vn = P.viewNm + 3
        for l in diags.values {
            guard let d = l.value else { continue }
            if gc(v.lat, v.lon, d.mid.lat, d.mid.lon) > vn { continue }
            let a = P(d.tl), b = P(d.tr), e = P(d.bl), w = Double(d.img.width), h = Double(d.img.height)
            if a.z < 0 { continue }
            g.c.saveGState()
            g.c.concatenate(CGAffineTransform(a: (b.x - a.x) / w, b: (b.y - a.y) / w, c: (e.x - a.x) / h, d: (e.y - a.y) / h, tx: a.x, ty: a.y))
            g.c.interpolationQuality = .high
            g.image(d.img)
            g.c.restoreGState()
        }
    }
    /// The Center whose name is drawn here.
    func hitCenter(_ s: Scope, _ x: Double, _ y: Double) -> CenterArea? {
        guard let centers, s.has("centers"), s.has("ctrnames"), s.view.half >= 8, s.view.half <= 1500 else { return nil }
        let P = s.proj
        var best: CenterArea?, bd = 1e9
        for a in centers.all {
            let p = P(a.at), dx = abs(p.x - x), dy = abs(p.y - 4 - y)
            if p.z > 0 && dx < 30 && dy < 14 && dx + dy < bd { bd = dx + dy; best = a }
        }
        guard let best else { return nil }
        return centers.all.first { $0.id == best.id && !$0.oceanic } ?? best
    }
    func centerCount(_ a: CenterArea) -> Int {
        if let world { return world.ac.lazy.filter { !$0.gnd && a.has($0.lat, $0.lon) }.count }
        return S?.aircraft.filter { !$0.ground && a.has($0.lat, $0.lon) }.count ?? 0
    }
}
