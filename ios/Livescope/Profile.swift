import SwiftUI

/// A replayed flight's altitude above its ground speed, on one time axis. Pressing or dragging on it moves the replay there.
struct Profile: View {
    let rp: Replay
    let fh: FlightReplay
    @Environment(Store.self) private var store
    @State private var held: Double?

    private static let L0 = 40.0, R0 = 10.0, axisH = 18.0, gapY = 14.0, top = 32.0
    private static let col = Color(hex: 0xd97706)
    private struct Part { let name, unit: String; let v: (Flight.Pt) -> Double }
    private static let parts = [Part(name: "Altitude", unit: "ft") { $0.alt }, Part(name: "Ground speed", unit: "kt") { $0.gs }]

    private var t0: Double { fh.f.pts.first?.t ?? 0 }
    private var t1: Double { max(fh.f.pts.last?.t ?? 0, t0 + 1) }

    /// The points either side of t, and how far between them it is.
    private func at(_ t: Double) -> (Flight.Pt, Flight.Pt, Double) {
        let P = fh.f.pts
        var lo = 0, hi = P.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if P[m].t <= t { lo = m } else { hi = m - 1 } }
        let a = P[lo], b = P[min(P.count - 1, lo + 1)]
        return (a, b, b.t > a.t ? clamp((t - a.t) / (b.t - a.t), 0, 1) : 0)
    }

    var body: some View {
        let t = clamp(rp.shown, t0, t1)
        GeometryReader { geo in
            let W = geo.size.width
            Canvas { c, size in draw(&c, size, t) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { e in
                    let h = t0 + clamp((e.location.x - Self.L0) / (W - Self.L0 - Self.R0), 0, 1) * (t1 - t0)
                    held = h
                    store.tlSeek(h)
                }.onEnded { _ in held = nil })
            Group {
                if let held { readout(held) }
                else { (tx(fh.f.cs.isEmpty ? fh.hex.uppercased() : fh.f.cs, UI.fg2) + tx("  press or drag to jump", UI.dim)).font(T.small) }
            }.padding(.leading, 10).padding(.top, 5).allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The flight's altitude and ground speed")
        .accessibilityValue(words(t))
    }
    private func readout(_ t: Double) -> some View {
        (tx(UTC(t).hms + "Z", UI.dim) + tx(" · " + words(t), UI.fg)).font(T.caption)
    }
    private func words(_ t: Double) -> String {
        let (a, b, f) = at(t), alt = a.alt + (b.alt - a.alt) * f, gs = a.gs + (b.gs - a.gs) * f
        return (a.k == 1 && b.k == 1 ? "on the ground" : fhAlt((alt / 25).rounded() * 25)) + " · \(Int(gs.rounded())) kt" + (a.k == 2 || b.k == 2 ? " · estimated" : "")
    }

    private func draw(_ c: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        let P = fh.f.pts, W = size.width, H = size.height, L0 = Self.L0, R0 = Self.R0, top = Self.top, bottom = H - Self.axisH
        guard P.count > 1 else { return }
        let h = (bottom - top - Self.gapY) / 2, grid = Color.white.opacity(0.1)
        func x(_ t: Double) -> Double { L0 + (t - t0) / (t1 - t0) * (W - L0 - R0) }
        func k(_ v: Double) -> String { v >= 10000 ? "\(Int((v / 1000).rounded()))K" : commas(v.rounded()) }

        // whole 5, 10, 15, 30… minutes along the bottom
        let span = t1 - t0, step = [300.0, 600, 900, 1800, 3600, 7200, 10800].first { span / $0 <= max(2, (W - L0) / 90) } ?? 21600
        var tt = (t0 / step).rounded(.up) * step
        while tt <= t1 {
            let X = x(tt)
            if X >= L0 + 14 && X <= W - R0 - 14 {
                c.label(UTC(tt).hm + "Z", UI.dim, at: CGPoint(x: X, y: H - 2), .bottom)
                c.rule(CGPoint(x: X.rounded() + 0.5, y: top), CGPoint(x: X.rounded() + 0.5, y: bottom), grid)
            }
            tt += step
        }
        let X = x(t).rounded() + 0.5, (a, b, f) = at(t)
        var dots: [CGPoint] = []
        for (i, part) in Self.parts.enumerated() {
            let y0 = top + Double(i) * (h + Self.gapY), most = roundUp((P.map(part.v).max() ?? 0) * 1.05)
            func y(_ v: Double) -> Double { y0 + h - v / most * (h - 12) }
            for v in [0, most / 2, most] {
                let yy = y(v).rounded() + 0.5
                c.rule(CGPoint(x: L0, y: yy), CGPoint(x: W - R0, y: yy), grid)
                c.label(k(v), UI.dim, at: CGPoint(x: L0 - 6, y: yy), .trailing)
            }
            c.label("\(part.name) (\(part.unit))", UI.fg2, at: CGPoint(x: L0 + 6, y: y0 + 6), .leading)
            func at(_ p: Flight.Pt) -> CGPoint { CGPoint(x: x(p.t), y: y(part.v(p))) }
            // estimated stretches (over an ocean) are fainter
            for est in [false, true] {
                var line = Path(), pen = false
                for j in 1..<P.count {
                    if (P[j - 1].k == 2 || P[j].k == 2) != est { pen = false; continue }
                    if !pen { line.move(to: at(P[j - 1])) }
                    line.addLine(to: at(P[j])); pen = true
                }
                c.stroke(line, with: .color(Self.col.opacity(est ? 0.4 : 1)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if i == 0 {
                var area = Path()
                area.move(to: CGPoint(x: x(P[0].t), y: y(0)))
                for p in P { area.addLine(to: at(p)) }
                area.addLine(to: CGPoint(x: x(P[P.count - 1].t), y: y(0)))
                area.closeSubpath()
                c.fill(area, with: .color(Self.col.opacity(0.1)))
            }
            dots.append(CGPoint(x: X, y: y(part.v(a) + (part.v(b) - part.v(a)) * f)))
        }
        c.rule(CGPoint(x: X, y: top), CGPoint(x: X, y: bottom), UI.fg2.opacity(0.6))
        for p in dots {
            func dot(_ r: Double, _ col: Color) { c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(col)) }
            dot(6, UI.bg); dot(4, Self.col)
        }
    }
}
