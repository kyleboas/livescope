import UIKit

// The tags' declutter, as on the web: the tags are drawn only while every one of them fits (zoomed in to 60 nm or closer:
// always); one that doesn't turns them all off from the next frame, and they come back once all have fitted for 1.5 s.
// A forced one (selected, an emergency, the ARR / DEP filter's own) is always drawn; a soft one (a filtered-out aircraft's
// dim tag) never turns the others off, and is left off wherever it would cover another.
let TAG_ALL_NM = 60.0, TAG_EDGE_L = 160.0, TAG_EDGE_B = 40.0

struct TagState {
    enum Force: Int { case none, yes, soft }
    private struct Box { let x0, y0, x1, y1: Double; let f: Force }
    private static let CELL = 48.0
    private var boxes: [Box] = [], cells: [[Int32]] = [], cols = 0, rows = 0
    private(set) var was = Set<String>()
    private var nowOn = Set<String>()
    private var show = true, fitT = 0.0, w = 0.0, h = 0.0, half = 0.0
    var miss = 0

    mutating func reset(_ P: Projection, _ ui: [CGRect]) {
        w = P.w; h = P.h; half = P.half
        let c = Int(w / Self.CELL) + 1, r = Int(h / Self.CELL) + 1
        if c != cols || r != rows { cols = c; rows = r; cells = Array(repeating: [], count: c * r) }
        else { for i in cells.indices { cells[i].removeAll(keepingCapacity: true) } }
        boxes.removeAll(keepingCapacity: true)
        was = nowOn; nowOn.removeAll(keepingCapacity: true)
        miss = 0
        for b in ui { _ = fits(b.minX - 4, b.minY - 4, b.maxX + 4, b.maxY + 4, .yes) }
    }
    /// Whether to draw this tag (reserving its box).
    mutating func fits(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ force: Force) -> Bool {
        if bx <= 0 || by <= 0 || ax >= w || ay >= h { return false }
        let x0 = max(ax, 0), y0 = max(ay, 0), x1 = min(bx, w), y1 = min(by, h)
        let c0 = Int(x0 / Self.CELL), c1 = min(cols - 1, Int(x1 / Self.CELL)), r0 = Int(y0 / Self.CELL), r1 = min(rows - 1, Int(y1 / Self.CELL))
        guard c0 <= c1, r0 <= r1 else { return false }
        var hit = false
        if force != .yes {
            for r in r0...r1 { for c in c0...c1 { for i in cells[r * cols + c] {
                let b = boxes[Int(i)]
                if !(x0 < b.x1 && x1 > b.x0 && y0 < b.y1 && y1 > b.y0) { continue }
                if force == .soft { return false }
                if b.f == .soft { continue }
                if b.f == .none { miss += 1; return show && half <= TAG_ALL_NM }
                hit = true
            } } }
        }
        if hit { return false }
        let n = Int32(boxes.count)
        boxes.append(Box(x0: x0, y0: y0, x1: x1, y1: y1, f: force))
        for r in r0...r1 { for c in c0...c1 { cells[r * cols + c].append(n) } }
        return force == .yes || show
    }
    mutating func on(_ id: String) { nowOn.insert(id) }
    mutating func done() {
        let t = CACurrentMediaTime()
        if miss > 0 && half > TAG_ALL_NM { fitT = 0 } else if fitT == 0 { fitT = t }
        show = fitT > 0 && (show || t - fitT > 1.5)
    }
}

private let WX_COL: [String: UInt32] = ["sigmet": 0xe0892b, "csigmet": 0xe04fb0, "isigmet": 0xe0892b, "cwa": 0xd8c447, "IFR": 0x9a7cff, "MT_OBSC": 0xc48ad8,
    "TURB-HI": 0xc2a35a, "TURB-LO": 0xc2a35a, "ICE": 0x4aa8e0, "SFC_WND": 0x86b852, "LLWS": 0xb8b852, "M_FZLVL": 0x4ad0c0]
private let WX_DASH: [String: [Double]] = ["sigmet": [8, 4], "csigmet": [8, 4], "isigmet": [8, 4], "airmet": [3, 4], "cwa": [2, 3]]
let PIREP_COL: [UInt32] = [0x5f7f99, 0x8fc8f0, 0xff5a5a]
func wxCol(_ a: WxArea) -> UInt32 { WX_COL[a.k == "airmet" ? a.hz : a.k] ?? 0x999999 }
/// '1618Z', or '17 1618Z' on another UTC day.
func wxTime(_ t: Double) -> String {
    if t <= 0 { return "" }
    let u = UTC(t)
    return u.d == UTC(now()).d ? u.hhmmZ : "\(u.d) \(u.hhmmZ)"
}
private func knots(_ gs: Double) -> String { pad(Int((gs / 10).rounded()), 2) }

extension Store {
    private var othA: Double { Double(othPct) / 100 }
    private func tagInView(_ P: Projection, _ p: Projection.Pt) -> Bool { p.z >= 0 && p.x >= -TAG_EDGE_L && p.y >= -8 && p.x <= P.w && p.y <= P.h + TAG_EDGE_B }

    /// Everything over the map, every frame.
    func drawTop(_ s: Scope, _ g: Gfx) {
        s.tags.reset(g.P, Array(s.uiBoxes.values))
        drawWx(s, g); drawWorldTags(s, g); drawBoats(s, g); drawPlan(s, g); drawReplayTrack(g); drawAircraft(s, g)
        s.tags.done()
        if let m = measure, m.scope === s { drawMeasure(g) }
    }

    // ---------------------------------------------------------------- live aircraft
    private func drawAircraft(_ s: Scope, _ g: Gfx) {
        s.drawn.removeAll(keepingCapacity: true)
        guard let S else { return }
        let P = g.P, c = g.c, half = P.half, ppn = P.pxPerNm, worldOn = worldShown(s), far = half > 300 || worldOn, t = now(), fOn = fltOn
        let tagsOn = s.has("tags"), groundOn = s.has("ground"), trailsOn = s.has("trails") && !far, ptlOn = s.has("ptl"), outLines = s.has("fltrails"), apron = s.has("aprontags")
        struct One { let a: Aircraft; let f: Fix; let p: Projection.Pt; let pri: Int; let match: Bool }
        var list: [One] = []
        list.reserveCapacity(S.aircraft.count)
        for a in S.aircraft {
            if a.ground && !groundOn && a.id != sel { continue }
            let f = pos(a, t), p = P(f.at)
            if p.z < 0 || p.x < -TAG_EDGE_L || p.y < -80 || p.x > P.w + 80 || p.y > P.h + 80 { continue }   // its tag may still be on the map
            let m = matches(a), top = a.id == sel || a.id == hover || follow?.id == a.id || !a.emer.isEmpty
            list.append(One(a: a, f: f, p: p, pri: (top ? 4 : s.tags.was.contains(a.id) ? 2 : 0) + (m ? 1 : 0), match: m))
        }
        // a stable sort, so tags don't swap about between frames
        for o in list.enumerated().sorted(by: { ($1.element.pri, $0.offset) < ($0.element.pri, $1.offset) }).map(\.element) {
            let a = o.a, la = o.f.at.lat, lo = o.f.at.lon, trk = o.f.trk, px = o.p.x, py = o.p.y
            let isSel = sel == a.id, isHov = hover == a.id, emer = !a.emer.isEmpty, hot = isSel || isHov || emer
            let out = !o.match && !hot                     // filtered out: a grey dot, and how it's tagged by OTHERS and the altitude filter
            let om = out ? othOf(!fltOk(a), !altOk(a.alt, a.ground)) : .tag
            if om == .hide { continue }
            s.drawn.append(Drawn(a: a, x: px, y: py, dim: out))
            let oa = out ? othA : 1
            if !out || outLines {
                if trailsOn && (!a.ground || half <= 6) {
                    for (i, q) in trailDots(a, o.f.at, t).enumerated() {
                        let h = P(q)
                        if h.z < 0 { continue }
                        g.fill(COL.hist, (0.25 + Double(i) * 0.12) * oa); g.dot(h.x, h.y, a.ground ? 1.6 : 2.4)
                    }
                }
                if ptlOn && !a.ground && a.gs > 30 && ppn * a.gs / 60 > 4 {
                    let e = P(dest(la, lo, trk, a.gs / 60))
                    g.stroke(COL.ptl, 1, 0.5 * oa); g.seg(px, py, e.x, e.y)
                }
            }
            if out {
                g.fill(0x5a5a5a, oa); g.dot(px, py, far ? 1.4 : 2)
                if om != .tag {
                    let st = a3(a.alt) + (CWT[a.type].map { "  " + $0 } ?? ""), w = Double(st.count) * 0.62 * TAG(10)
                    if tagsOn && om == .short && !far && !a.ground && s.tags.fits(px - 3, py - 6, px + 14 + w, py + 6, .soft) {
                        s.tags.on(a.id); shortTag(g, px, py, st, COL.dbDim, oa)
                    }
                    continue
                }
            }
            let fl = fOn && tagsOn && o.match ? flow(a) : nil, keep = fl == .arr || fl == .dep   // the ARR / DEP filter's own: tagged whatever the zoom
            let blend = far && worldOn && !hot && !keep    // zoomed out with the worldwide dots: look like them
            let cst = coasting(a, t)                       // a coast track: a hollow ring and a dim tag with CST
            if !out {
                if cst { g.stroke(emer ? COL.alert : isSel ? COL.sel : COL.dbDim, 1.2); g.ring(px, py, far ? 2 : 3) }
                else {
                    g.fill(emer ? COL.alert : a.ground ? COL.gnd : isSel ? COL.sel : blend ? COL.dbDim : far ? COL.db : 0xd0d0d0)
                    g.dot(px, py, a.ground && !isSel && !isHov ? (far ? 1 : half > 6 ? 1.5 : 2.4) : blend ? 1.3 : far ? 1.6 : 2.4)
                }
            }
            if (far || !tagsOn) && !hot && !keep { continue }
            if a.ground && half > 1.5 && !hot { continue }
            if a.ground && !apron && !hot && onApron(o.f.at) { continue }
            // callsign, then altitude (hundreds of feet) with a climb / descent arrow and ground speed (tens of knots)
            let col = isSel ? COL.sel : out || cst ? COL.dbDim : COL.db
            let lx = px + 10, ly = py - 12, bx = lx + 3, fs = TAG(a.ground ? 10 : 11), lh = fs + 2
            if !s.tags.fits(px - 3, ly - 2 - fs, bx + Double(max(a.cs.count, 7)) * 0.62 * fs, max(py + 3, ly - 2 + lh + 3), hot || keep ? .yes : out ? .soft : .none) { continue }
            s.tags.on(a.id)
            g.stroke(col, 1, oa); g.seg(px + 4, py - 4, lx, ly)
            g.text(a.cs, bx, ly - 2, fs, col, oa)
            if emer { g.text(" " + a.emer, bx + ScopeFont.at(fs).width(a.cs), ly - 2, fs, COL.alert) }
            let l2 = a.ground ? (a.gs > 2 ? groundTag(a) : "")
                : a3(a.alt) + (a.vs > 300 ? "↑" : a.vs < -300 ? "↓" : " ") + " " + knots(a.gs) + (cst ? " CST" : "")
            g.text(l2, bx, ly - 2 + lh, fs, col, oa)
            if isSel || isHov {
                g.text([a.type.isEmpty ? "----" : a.type, a.sq].filter { !$0.isEmpty }.joined(separator: " "), bx, ly - 2 + 2 * lh, fs, col)
                g.text(a.reg, bx, ly - 2 + 3 * lh, fs, col)
            }
        }
        _ = c
    }
    private func shortTag(_ g: Gfx, _ x: Double, _ y: Double, _ t: String, _ col: UInt32, _ a: Double) {
        g.stroke(col, 1, a); g.seg(x + 4, y, x + 10, y)
        g.text(t, x + 13, y + 3.5 - (10 - TAG(10)) * 0.35, TAG(10), col, a)
    }

    // ---------------------------------------------------------------- the whole world
    /// The worldwide dots, carried on to now: worked out again at most once a second. True when they changed.
    func updateWorld(_ s: Scope) -> Bool {
        guard let world, worldDrawn(s) else {
            if s.worldPts.isEmpty { return false }
            s.worldPts = []; s.worldPtsT = 0
            return true
        }
        let t = now(), all = worldShown(s)
        if t - s.worldPtsT < 1 && all == s.worldPtsAll { return false }
        s.worldPtsT = t; s.worldPtsAll = all
        let fOn = fltOn, groundOn = s.has("ground"), cen = S?.center, nm = S?.nm ?? 0
        var out: [WorldPt] = []
        out.reserveCapacity(all ? world.ac.count : 0)
        if all {
            for r in world.ac {
                if r.gnd && !groundOn { continue }
                let p = !r.gnd && r.gs > 30 && t > r.ts ? dest(r.lat, r.lon, r.trk, r.gs / 3600 * min(1200, t - r.ts)) : LL(r.lat, r.lon)
                if let cen, abs(p.lat - cen.lat) * 60 < nm, gc(p, cen) < nm { continue }
                let fo = fOn && !fltWant(flow(cs: r.cs)), ok = altOk(r.alt * 100, false), m = othOf(fo, !r.gnd && !ok)
                if m == .hide { continue }
                out.append(WorldPt(p: p, r: r, m: m, k: fo ? 1 : r.gnd ? 2 : ok ? 0 : 1, est: false))
            }
        }
        if s.has("est") {                                  // out of every receiver's range (oceans), carried on by the server
            for r in world.est where S?.by(r.hex) == nil {
                let p = t > r.ts ? dest(r.lat, r.lon, r.trk, r.gs / 3600 * min(1200, t - r.ts)) : LL(r.lat, r.lon)
                let fo = fOn && !fltWant(flow(cs: r.cs)), ok = altOk(r.alt * 100, false), m = othOf(fo, !ok)
                if m == .hide { continue }
                out.append(WorldPt(p: p, r: r, m: m, k: ok && !fo ? 3 : 4, est: true))
            }
        }
        s.worldPts = out
        return true
    }
    func drawWorldDots(_ s: Scope, _ g: Gfx) {
        let P = g.P, rad = [1.3, 1.1, 1, 1.3, 1.3]
        var rects: [[CGRect]] = Array(repeating: [], count: 5)
        for w in s.worldPts {
            let p = P(w.p)
            if !P.on(p) { continue }
            let r = rad[w.k]
            rects[w.k].append(CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        func path(_ k: Int) { g.c.beginPath(); for r in rects[k] { g.c.addEllipse(in: r) } }
        for (k, col) in [(2, UInt32(0x5a5f66)), (1, 0x3a3a3a), (0, COL.dbDim)] { path(k); g.fill(col, k == 1 ? othA : 1); g.c.fillPath() }
        for (k, col) in [(4, UInt32(0x333333)), (3, COL.dbDim)] { path(k); g.stroke(col, 0.7, k == 4 ? othA : 1); g.c.strokePath() }   // estimated: hollow rings
    }
    private func drawWorldTags(_ s: Scope, _ g: Gfx) {
        let P = g.P, half = P.half, fOn = fltOn
        guard s.has("tags"), half <= 300 || fOn, !s.worldPts.isEmpty else { return }
        struct One { let w: WorldPt; let p: Projection.Pt; let key: String; let was: Bool }
        var list: [One] = []
        for w in s.worldPts {
            let dim = w.k == 1 || w.k == 4
            if dim ? w.m == .dot || (w.m == .tag && half > 300) : w.k == 2 { continue }
            let p = P(w.p)
            if !tagInView(P, p) { continue }
            let key = "w" + w.r.hex
            list.append(One(w: w, p: p, key: key, was: s.tags.was.contains(key)))
        }
        list = list.filter(\.was) + list.filter { !$0.was }
        let fs = TAG(11), lh = fs + 2
        var n = 0
        for dim in [false, true] {
            for o in list where (o.w.k == 1 || o.w.k == 4) == dim && !(dim && o.w.m != .tag) {
                let w = o.w, r = w.r, x = o.p.x, y = o.p.y, lx = x + 10, ly = y - 12, name = r.cs.isEmpty ? r.hex.uppercased() : r.cs
                if !s.tags.fits(x - 3, ly - 2 - fs, lx + 3 + Double(max(name.count, 7)) * 0.62 * fs, max(y + 3, ly - 2 + lh + 3), dim ? .soft : fOn ? .yes : .none) { continue }
                n += 1
                if n > 400 && (!fOn || dim) { if !dim { s.tags.miss += 1 }; break }
                s.tags.on(o.key)
                let col = dim ? (w.est ? COL.estDim : COL.dbDim) : w.est ? COL.dbDim : COL.db, a = dim ? othA : 1
                g.stroke(col, 1, a); g.seg(x + 4, y - 4, lx, ly)
                g.text(name, lx + 3, ly - 2, fs, col, a)
                g.text(a3(r.alt * 100) + "  " + knots(r.gs), lx + 3, ly - 2 + lh, fs, col, a)
            }
        }
        n = 0
        for o in list where (o.w.k == 1 || o.w.k == 4) && o.w.m == .short {
            if !s.tags.fits(o.p.x - 3, o.p.y - 6, o.p.x + 14 + 3 * 0.62 * TAG(10), o.p.y + 6, .soft) { continue }
            n += 1
            if n > 400 { break }
            s.tags.on(o.key)
            shortTag(g, o.p.x, o.p.y, a3(o.w.r.alt * 100), o.w.est ? COL.estDim : COL.dbDim, othA)
        }
    }

    // ---------------------------------------------------------------- boats
    private func drawBoats(_ s: Scope, _ g: Gfx) {
        if boats.isEmpty || rp != nil || !s.has("boats") { return }
        let P = g.P, c = g.c, close = P.half <= 60, t = now(), tags = s.has("tags") && P.half <= 12
        var pinned: (Boat, Double, Double)?
        for b in boats {
            let (at, h) = b.pos(t), p = P(at), x = p.x, y = p.y
            if !P.on(p, 20) { continue }
            let moving = b.sog > 0.5, hi = b.mmsi == boatSel, col = hi ? COL.sel : moving ? COL.boat : COL.boatDim
            if hi { pinned = (b, x, y) }
            g.fill(col); g.stroke(col)
            if !close && !hi { c.fill(CGRect(x: x - 1, y: y - 1, width: 2, height: 2)); continue }
            let r = hi ? 6 : 4.5
            c.beginPath()
            if h < 0 {
                for (i, q) in [(0, -0.7), (0.7, 0), (0, 0.7), (-0.7, 0)].enumerated() {
                    let z = CGPoint(x: x + q.0 * r, y: y + q.1 * r)
                    if i > 0 { c.addLine(to: z) } else { c.move(to: z) }
                }
                c.closePath(); c.strokePath()
            } else {                                       // a hull: pointed bow ahead, square stern
                let sn = sin(h * D2R), cs = cos(h * D2R)
                for (i, (f, w)) in [(1, 0), (0.3, 0.45), (-0.8, 0.45), (-0.8, -0.45), (0.3, -0.45)].enumerated() {
                    let z = CGPoint(x: x + sn * f * r + cs * w * r, y: y - cs * f * r + sn * w * r)
                    if i > 0 { c.addLine(to: z) } else { c.move(to: z) }
                }
                c.closePath()
                if moving { c.fillPath() } else { c.strokePath() }
            }
            if tags && !hi { g.text(b.name, x + 8, y + 3, TAG(9), col) }
        }
        if let (b, x, y) = pinned { boatTag(g, b, x, y, t) }
    }
    private func boatTag(_ g: Gfx, _ b: Boat, _ x: Double, _ y: Double, _ t: Double) {
        let lx = x + 10, ly = y - 12, fs = TAG(11), lh = fs + 2
        let nav = ["under way", "at anchor", "not under command", "restricted", "constrained by draught", "moored", "aground", "fishing", "sailing"]
        let sp = b.sog > 0.5 ? "\(fix(b.sog, b.sog < 10 ? 1 : 0)) kt \(pad(Int((b.cog >= 0 ? b.cog : b.hdg).rounded()), 3))°" : b.nav > 0 ? nav[safe: b.nav] ?? "stopped" : "stopped"
        let ago = Int((t - b.ts).rounded())
        let lines = [b.name.isEmpty ? "MMSI \(b.mmsi)" : b.name, [b.kind, sp].filter { !$0.isEmpty }.joined(separator: " · "), b.dest.isEmpty ? "" : "→ " + b.dest,
                     (b.name.isEmpty ? "" : "MMSI \(b.mmsi) · ") + (ago < 90 ? "\(ago) s" : "\(Int((Double(ago) / 60).rounded())) min") + " ago"].filter { !$0.isEmpty }
        let w = lines.map { ScopeFont.at(fs).width($0) }.max()! + 8
        g.fill(0, 0.75); g.c.fill(CGRect(x: lx, y: ly - lh + 2, width: w, height: lh * Double(lines.count) + 4))
        g.stroke(COL.sel); g.seg(x + 4, y - 4, lx, ly)
        for (i, l) in lines.enumerated() { g.text(l, lx + 4, ly - 2 + Double(i) * lh, fs, i > 0 ? COL.boat : COL.sel) }
    }

    // ---------------------------------------------------------------- weather
    private func wxShown(_ s: Scope, _ a: WxArea) -> Bool { s.has(a.layer) && !(a.to > 0 && a.to < now()) }
    private func pirepShown(_ s: Scope, _ p: Pirep) -> Bool { s.has("pirep") && (p.kind > 0 || s.has("airep")) }
    private func drawWx(_ s: Scope, _ g: Gfx) {
        if rp != nil || !WX_KEYS.contains(where: { s.has($0) }) { return }
        let P = g.P, c = g.c, t = now(), fs = TAG(9)
        for a in wxAreas where wxShown(s, a) {
            let col = wxCol(a), hi = wxHi.contains(ObjectIdentifier(a)), later = a.from > t, al = hi ? 1 : later ? 0.4 : 0.8
            for r in a.rings {
                let path = CGMutablePath()
                var pen = false, whole = true, any = false
                for q in r.r {
                    let p = P(q)
                    if p.z < 0 { pen = false; whole = false; continue }
                    if pen { path.addLine(to: p.p) } else { path.move(to: p.p) }
                    pen = true; any = true
                }
                if !any || !path.boundingBox.intersects(CGRect(x: 0, y: 0, width: P.w, height: P.h)) { continue }
                if whole {
                    path.closeSubpath()
                    c.addPath(path); g.fill(col, hi ? 0.16 : 0.05); c.fillPath()
                }
                g.stroke(col, hi ? 2.2 : 1.2, al); g.dash(WX_DASH[a.k])
                c.addPath(path); c.strokePath()
                g.dash(nil)
            }
            guard P.half < 900, let r = a.rings.first else { continue }
            let p = P(r.mid)
            if !P.on(p) { continue }
            let q = P(r.r[0])
            if hypot(q.x - p.x, q.y - p.y) < 30 && !hi { continue }
            let name = a.k == "airmet" ? a.hz.replacingOccurrences(of: "_", with: " ") : a.k == "csigmet" ? "CONV" : a.hz.split(separator: " ").last.map(String.init) ?? ""
            g.text(name + (a.alt.isEmpty ? "" : " " + a.alt) + (later ? " " + wxTime(a.from) : ""), p.x, p.y, fs, col, hi ? 1 : 0.9, align: .center)
        }
        guard s.has("pirep") else { return }
        let tags = s.has("tags") && P.half <= 80, r = 3.2
        for p in pireps where pirepShown(s, p) {
            let q = P(p.at)
            if !P.on(q, 10) { continue }
            let x = q.x, y = q.y, hi = wxHi.contains(ObjectIdentifier(p)), al = p.fl >= 0 && !altOk(Double(p.fl) * 100, false) && !hi ? 0.35 : 1
            let col = hi ? COL.sel : PIREP_COL[p.kind]
            g.fill(col, al); g.stroke(col, 1, al)
            if p.kind == 0 { c.fill(CGRect(x: x - 1, y: y - 1, width: 2, height: 2)); continue }
            c.beginPath()
            c.move(to: CGPoint(x: x, y: y - r)); c.addLine(to: CGPoint(x: x + r, y: y + r * 0.8)); c.addLine(to: CGPoint(x: x - r, y: y + r * 0.8)); c.closePath()
            if !p.turb.isEmpty || !p.ice.isEmpty || p.kind == 2 { c.fillPath() } else { c.strokePath() }     // filled: it reports turbulence or icing
            if tags || hi {
                g.text([p.fl >= 0 ? pad(p.fl, 3) : "", p.turb.isEmpty ? "" : "TB " + p.turb, p.ice.isEmpty ? "" : "IC " + p.ice].filter { !$0.isEmpty }.joined(separator: " "),
                       x + 6, y + 3, fs, col, al)
            }
        }
    }

    // ---------------------------------------------------------------- the selected flight's plan, a replayed flight's track, the ruler
    private func drawPlan(_ s: Scope, _ g: Gfx) {
        guard let plan, plan.id == sel, s.has("plan") else { return }
        if plan.line.count > 1 { g.geoLine(plan.line, 0x8e8e93, [6, 4]) }
        else if plan.pts.count > 1 { g.geoLine(plan.pts.map(\.1), 0x8e8e93, [6, 4]) }
        else { return }
        for (n, at) in plan.pts {
            let p = g.P(at)
            if !g.P.on(p) { continue }
            g.fill(0x8e8e93); g.c.fill(CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3))
            if g.P.half < 120 { g.text(n, p.x + 4, p.y - 3, 9, 0x8e8e93) }
        }
    }
    private func drawReplayTrack(_ g: Gfx) {
        guard let rp, let fh = rp.fh, let first = fh.line.first, let last = fh.line.last else { return }
        g.geoLine(fh.line, 0xff9f0a, nil, 1.5, 0.35)
        var done = fh.f.pts.prefix { $0.t <= rp.t }.map { LL($0.lat, $0.lon) }
        if done.isEmpty { done = [first] }
        if let a = S?.by(fh.id) { done.append(LL(a.lat, a.lon)) }
        if done.count > 1 { g.geoLine(done, 0xff9f0a, nil, 1.5) }
        for q in [first, last] {
            let p = g.P(q)
            if p.z >= 0 { g.fill(0xff9f0a); g.c.fill(CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)) }
        }
    }
    private func drawMeasure(_ g: Gfx) {
        guard var m = measure else { return }
        if let a = S?.by(m.a.id) { m.a.at = pos(a).at }
        if let a = S?.by(m.b.id) { m.b.at = pos(a).at }
        measure = m
        let P = g.P, a = m.a.at, b = m.b.at, nm = gc(a, b)
        if nm < 1e-4 { return }
        let n = clamp(Int((nm / 20).rounded(.up)), 2, 64), b0 = brg(a.lat, a.lon, b.lat, b.lon)
        g.geoLine((0...n).map { dest(a.lat, a.lon, b0, nm * Double($0) / Double(n)) }, COL.ruler, [6, 4], 1.2)
        let pa = P(a), pb = P(b)
        g.fill(COL.ruler)
        for p in [pa, pb] where p.z > 0 { g.dot(p.x, p.y, 3) }
        if pb.z <= 0 { return }
        let deg = Int(b0.rounded()) % 360
        var t = ["\(nm < 10 ? fix(nm, 2) : nm < 100 ? fix(nm, 1) : commas(nm)) nm  \(pad(deg == 0 ? 360 : deg, 3))°T",
                 nm < 5 ? "\(commas(nm * 1852)) m  \(commas(nm * 6076)) ft" : "\(commas(nm * 1.852)) km"]
        if let ac = S?.by(m.a.id) ?? S?.by(m.b.id), ac.gs > 40 {
            let min = nm / ac.gs * 60
            t.append("\(ac.cs.isEmpty ? ac.id : ac.cs): \(min < 60 ? fix(min, 1) + " min" : "\(Int(min) / 60)h\(pad(Int(min.rounded()) % 60, 2))") at \(Int(ac.gs.rounded())) kt")
        }
        let w = t.map { ScopeFont.at(11).width($0) }.max()! + 10, lh = 14.0
        let x = min(pb.x + 10, P.w - w - 4), y = max(pb.y - 10 - lh * Double(t.count), 4)
        g.fill(0, 0.8); g.c.fill(CGRect(x: x, y: y, width: w, height: lh * Double(t.count) + 6))
        for (i, l) in t.enumerated() { g.text(l, x + 5, y + lh * Double(i + 1), 11, COL.ruler) }
    }

    // ---------------------------------------------------------------- what's under a tap
    func hitAircraft(_ s: Scope, _ x: Double, _ y: Double, _ r: Double) -> [Aircraft] {      // nearest first
        s.drawn.map { (hypot($0.x - x, $0.y - y), $0.a) }.filter { $0.0 < r }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    func hitAirports(_ s: Scope, _ x: Double, _ y: Double, _ r: Double) -> [Airport] {
        let P = s.proj
        return airportsShown(s).compactMap { a -> (Double, Airport)? in
            let p = P(a.lat, a.lon), d = hypot(p.x - x, p.y - y)
            return p.z >= 0 && d < r ? (d, a) : nil
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    func hitBoat(_ s: Scope, _ x: Double, _ y: Double, _ r: Double) -> Boat? {
        if rp != nil || !s.has("boats") { return nil }
        let P = s.proj, t = now()
        return boats.compactMap { b -> (Double, Boat)? in
            let p = P(b.pos(t).0), d = hypot(p.x - x, p.y - y)
            return p.z >= 0 && d < r ? (d, b) : nil
        }.min { $0.0 < $1.0 }?.1
    }
    func hitWorld(_ s: Scope, _ x: Double, _ y: Double, _ r: Double) -> WorldPt? {
        let P = s.proj
        var best: WorldPt?, bd = r
        for w in s.worldPts { let p = P(w.p), d = hypot(p.x - x, p.y - y); if p.z >= 0 && d < bd { bd = d; best = w } }
        return best
    }
    /// The reports near a spot, then every area it's inside.
    func hitWx(_ s: Scope, _ x: Double, _ y: Double, _ r: Double) -> [WxItem] {
        if rp != nil { return [] }
        let P = s.proj
        var out: [WxItem] = []
        for p in pireps where pirepShown(s, p) { let q = P(p.at); if q.z >= 0 && hypot(q.x - x, q.y - y) < r { out.append(.pirep(p)) } }
        if let q = P.unproj(x, y) {
            for a in wxAreas where wxShown(s, a) && a.rings.contains(where: { $0.q.has(q.lat, $0.wrap && q.lon < 0 ? q.lon + 360 : q.lon) }) { out.append(.area(a)) }
        }
        return Array(out.prefix(30))
    }
}
