import Foundation

// Where each aircraft is drawn between reports: carried on from its last report at its ground speed, still turning at the
// rate it turned between its last two reports (easing off over TURN_TAU s). A new report doesn't jump the path: the drawn
// aircraft blends from the path it was on onto the new one.
let STALE_S = 20.0, COAST_S = 90.0, CST_AFTER = 12.0, TURN_TAU = 8.0, MAX_TURN = 4.0, HIST_S = 32.0

struct Fix { var at: LL; var trk: Double }
struct Rep { let lat, lon, hdg, gs, ts: Double }
struct Moving { var rate = 0.0; var from: Rep?; var fromRate = 0.0; var t0 = 0.0, T = 1.0 }
struct HistPt { let at: LL; let t: Double }

/// Report r carried on to time t, for at most `limit` seconds.
func carry(_ r: Rep, _ rate: Double, _ t: Double, _ limit: Double) -> Fix {
    let dt = clamp(t - r.ts, 0, limit)
    if !(r.gs > 2) || dt == 0 { return Fix(at: LL(r.lat, r.lon), trk: r.hdg) }
    if rate == 0 { return Fix(at: dest(r.lat, r.lon, r.hdg, r.gs / 3600 * dt), trk: r.hdg) }
    func turned(_ s: Double) -> Double { rate * TURN_TAU * (1 - exp(-s / TURN_TAU)) }
    let n = min(16, Int(dt.rounded(.up))), step = dt / Double(n), v = r.gs / 3600 * step
    var no = 0.0, ea = 0.0
    for i in 0..<n { let h = (r.hdg + turned((Double(i) + 0.5) * step)) * D2R; no += cos(h) * v; ea += sin(h) * v }
    let lat = r.lat + no / 60
    return Fix(at: LL(lat, wrap180(r.lon + ea / (60 * cos((r.lat + lat) / 2 * D2R)))), trk: fmodPos(r.hdg + turned(dt), 360))
}

extension Store {
    func late(_ a: Aircraft, _ t: Double = now()) -> Double { t - a.ts - feedAge }
    /// May this report be carried on past STALE_S? Not one low near an airport.
    func coastable(_ a: Aircraft) -> Bool {
        if rp != nil || a.ground || !(a.gs >= 50) { return false }
        if let l = a.low { return !l }
        let low = areaAps.values.contains { a.alt - $0.elev < 3500 && abs($0.lat - a.lat) < 0.3 && gc(a.lat, a.lon, $0.lat, $0.lon) < 15 }
        a.low = low
        return !low
    }
    func coasting(_ a: Aircraft, _ t: Double = now()) -> Bool { late(a, t) > CST_AFTER && coastable(a) }
    /// Does a report past STALE_S stay, as a coast track? Dropped once two aircraft near where it's guessed to be, no
    /// higher than 1,000 ft above it, are still being reported: the receivers there would see it too.
    func keepCoast(_ a: Aircraft, _ all: [Aircraft], _ t: Double) -> Bool {
        let dt = late(a, t)
        if a.ground || dt < STALE_S { return true }
        if !coastable(a) || dt >= STALE_S + COAST_S { return false }
        if dt < 30 { return true }
        let p = pos(a, t).at
        var n = 0
        for b in all where b !== a && !b.ground && late(b, t) < 10 && b.alt <= a.alt + 1000 && abs(b.lat - p.lat) < 0.14 && gc(b.lat, b.lon, p.lat, p.lon) < 8 {
            n += 1
            if n >= 2 { return false }
        }
        return true
    }
    private func deadReckon(_ a: Aircraft, _ t: Double) -> Fix {
        carry(Rep(lat: a.lat, lon: a.lon, hdg: a.hdg, gs: a.gs, ts: a.ts), motion[a.id]?.rate ?? 0, t, STALE_S + (coastable(a) ? COAST_S + feedAge : 0))
    }
    /// Where an aircraft is drawn now.
    func pos(_ a: Aircraft, _ t: Double = now()) -> Fix {
        if rp != nil { return Fix(at: LL(a.lat, a.lon), trk: a.hdg) }
        let q = deadReckon(a, t)
        guard let m = motion[a.id], let from = m.from else { return q }
        var f = (t - m.t0) / m.T
        if f >= 1 { motion[a.id]?.from = nil; return q }
        f = max(0, f); f = f * f * (3 - 2 * f)
        let p = carry(from, m.fromRate, t, STALE_S)
        return Fix(at: LL(p.at.lat + (q.at.lat - p.at.lat) * f, wrap180(p.at.lon + wrap180(q.at.lon - p.at.lon) * f)),
                   trk: fmodPos(p.trk + wrap180(q.trk - p.trk) * f, 360))
    }
    /// a replaces o (the same aircraft, a later report): its turn rate and the blend onto it.
    func newReport(_ o: Aircraft, _ a: Aircraft) {
        let t = now(), gap = a.ts - o.ts, m = motion[a.id], was = pos(o, t)
        let rate = !a.ground && !o.ground && a.gs > 30 && gap > 0 && gap <= 30 ? clamp(wrap180(a.hdg - o.hdg) / gap, -MAX_TURN, MAX_TURN) : 0
        motion[a.id] = Moving(rate: rate, t0: t, T: clamp(gap * 0.8, 2, 10))
        let q = deadReckon(a, t)
        if gc(was.at, q.at) > 3 { return }                  // too far off: jump
        motion[a.id]?.from = Rep(lat: was.at.lat, lon: was.at.lon, hdg: was.trk, gs: o.gs, ts: t)
        if let m { motion[a.id]?.fromRate = m.rate * exp(-max(0, t - o.ts) / TURN_TAU) }
    }

    // ---------------------------------------------------------------- history trails
    /// Where each aircraft was drawn, sampled every second and kept for 32 s.
    func sampleHist() {
        guard let S else { return }
        let t = rp != nil ? S.t : now(), every = 1.0
        if t - lastHistT < every && t >= lastHistT { return }
        lastHistT = t
        var next: [String: [HistPt]] = [:]
        next.reserveCapacity(S.aircraft.count)
        for a in S.aircraft {
            let p = pos(a)
            var h: [HistPt]
            if let old = hist[a.id] { h = old } else {
                // first seen, live: the trail starts as where it would have been at its present track and speed
                h = []
                if rp == nil && !a.ground && a.gs > 30 {
                    for k in stride(from: Int((HIST_S - every) / 4), through: 1, by: -1) {
                        h.append(HistPt(at: dest(p.at.lat, p.at.lon, p.trk + 180, a.gs / 3600 * 4 * Double(k)), t: t - 4 * Double(k)))
                    }
                }
            }
            h.removeAll { $0.t <= t - HIST_S + every || $0.t > t }
            h.append(HistPt(at: p.at, t: t))
            next[a.id] = h
        }
        hist = next
    }
    /// The trail's dots: where it was 4, 8, … 20 s ago, so they follow it evenly.
    func trailDots(_ a: Aircraft, _ at: LL, _ t: Double) -> [LL] {
        if let rp {
            if rp.rec.every <= 5 && !rp.frames.isEmpty { return rp.trail(a.id) }
            return (hist[a.id] ?? []).suffix(6).dropLast().map(\.at)
        }
        var pts = (hist[a.id] ?? []).filter { $0.t < t }
        pts.append(HistPt(at: at, t: t))
        var out: [LL] = []
        for k in stride(from: 5, through: 1, by: -1) {
            let tt = t - 4 * Double(k)
            var j = pts.count - 1
            while j > 0 && pts[j - 1].t > tt { j -= 1 }
            if j == 0 { continue }
            let p = pts[j - 1], q = pts[j], f = (tt - p.t) / (q.t - p.t == 0 ? 1 : q.t - p.t)
            out.append(LL(p.at.lat + (q.at.lat - p.at.lat) * f, p.at.lon + wrap180(q.at.lon - p.at.lon) * f))
        }
        return out
    }
}
