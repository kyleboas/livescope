import CoreText
import UIKit

private var colors: [UInt32: CGColor] = [:]
/// 0xRRGGBB, with an opacity.
@MainActor func C(_ v: UInt32, _ a: Double = 1) -> CGColor {
    let key = v | UInt32(clamp(a, 0, 1) * 255) << 24
    if let c = colors[key] { return c }
    let c = CGColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: clamp(a, 0, 1))
    colors[key] = c
    return c
}
enum COL {
    static let coast: UInt32 = 0x555555, border: UInt32 = 0x3a3a3a, state: UInt32 = 0x262626, grat: UInt32 = 0x161616, ring: UInt32 = 0x3a3a3a
    static let db: UInt32 = 0x6ee36e, dbDim: UInt32 = 0x3f8a3f, sel: UInt32 = 0xffffff, alert: UInt32 = 0xff3b30, hist: UInt32 = 0x2c46ff
    static let ptl: UInt32 = 0xbdbdbd, gnd: UInt32 = 0x8b949e, apt: UInt32 = 0x7a7a7a, aptDim: UInt32 = 0x4a4a4a, rwy: UInt32 = 0x8a8a8a
    static let cover: UInt32 = 0x2c4a6a, final: UInt32 = 0x2a2a2a, finalTxt: UInt32 = 0x4a4a4a, ctr: UInt32 = 0x2c4560, ctrTxt: UInt32 = 0x4d6f94
    static let ruler: UInt32 = 0xffd166, boat: UInt32 = 0x3fa9b5, boatDim: UInt32 = 0x2a5f66, procSel: UInt32 = 0x4fb3ff, estDim: UInt32 = 0x2c5a2c
}

/// The bold monospaced scope font at one size, with its glyphs looked up once.
final class ScopeFont {
    let ct: CTFont
    let adv: Double
    private var glyphs: [UniChar: CGGlyph] = [:]
    @MainActor private static var cache: [Double: ScopeFont] = [:]
    @MainActor static func at(_ px: Double) -> ScopeFont {
        if let f = cache[px] { return f }
        let f = ScopeFont(px)
        cache[px] = f
        return f
    }
    private init(_ px: Double) {
        ct = UIFont.monospacedSystemFont(ofSize: px, weight: .bold) as CTFont
        var ch: UniChar = 48, gl: CGGlyph = 0, size = CGSize.zero
        CTFontGetGlyphsForCharacters(ct, &ch, &gl, 1)
        CTFontGetAdvancesForGlyphs(ct, .horizontal, &gl, &size, 1)
        adv = size.width
    }
    /// The glyphs for a string, or nil when this font doesn't have one of them.
    func run(_ s: String) -> [CGGlyph]? {
        var out: [CGGlyph] = []
        out.reserveCapacity(s.utf16.count)
        for u in s.utf16 {
            if let gl = glyphs[u] { if gl == 0 { return nil }; out.append(gl); continue }
            var ch = u, gl: CGGlyph = 0
            if u < 0xD800 || u > 0xDFFF { CTFontGetGlyphsForCharacters(ct, &ch, &gl, 1) }
            glyphs[u] = gl
            if gl == 0 { return nil }
            out.append(gl)
        }
        return out
    }
    func width(_ s: String) -> Double {
        if let r = run(s) { return Double(r.count) * adv }
        return CTLineGetTypographicBounds(line(s, nil), nil, nil, nil)
    }
    func line(_ s: String, _ color: CGColor?) -> CTLine {
        var at: [NSAttributedString.Key: Any] = [.font: ct as UIFont]
        if let color { at[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: at))
    }
}

/// A drawing context with the frame's projection, and the canvas calls the web client uses.
@MainActor struct Gfx {
    let c: CGContext
    let P: Projection
    enum Align { case left, center, right }

    init(_ c: CGContext, _ P: Projection) {
        self.c = c; self.P = P
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    }
    func stroke(_ col: UInt32, _ w: Double = 1, _ a: Double = 1) { c.setStrokeColor(C(col, a)); c.setLineWidth(w) }
    func fill(_ col: UInt32, _ a: Double = 1) { c.setFillColor(C(col, a)) }
    func dash(_ d: [Double]?) { c.setLineDash(phase: 0, lengths: (d ?? []).map { CGFloat($0) }) }
    func seg(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        c.beginPath(); c.move(to: CGPoint(x: x0, y: y0)); c.addLine(to: CGPoint(x: x1, y: y1)); c.strokePath()
    }
    func dot(_ x: Double, _ y: Double, _ r: Double) { c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
    func ring(_ x: Double, _ y: Double, _ r: Double) { c.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
    func text(_ s: String, _ x: Double, _ y: Double, _ px: Double, _ col: UInt32, _ a: Double = 1, align: Align = .left) {
        if s.isEmpty { return }
        let f = ScopeFont.at(px)
        if let gl = f.run(s) {
            var x0 = x
            if align != .left { x0 -= Double(gl.count) * f.adv * (align == .center ? 0.5 : 1) }
            var pos: [CGPoint] = []
            pos.reserveCapacity(gl.count)
            for i in 0..<gl.count { pos.append(CGPoint(x: x0 + Double(i) * f.adv, y: -y)) }
            c.setFillColor(C(col, a))
            CTFontDrawGlyphs(f.ct, gl, pos, gl.count, c)
        } else {
            let w = align == .left ? 0 : f.width(s)
            c.textPosition = CGPoint(x: x - (align == .center ? w / 2 : align == .right ? w : 0), y: y)
            CTLineDraw(f.line(s, C(col, a)), c)
            c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        }
    }

    // a line in lat/lon, broken where it goes behind the globe
    func geoLine(_ pts: [LL], _ col: UInt32, _ d: [Double]? = nil, _ w: Double = 1, _ a: Double = 1) {
        stroke(col, w, a); dash(d)
        c.beginPath()
        var pen = false
        for q in pts {
            let p = P(q)
            if p.z < 0 { pen = false; continue }
            if pen { c.addLine(to: p.p) } else { c.move(to: p.p) }
            pen = true
        }
        c.strokePath()
        dash(nil)
    }
    func geoCircle(_ at: LL, _ nm: Double, _ col: UInt32, _ d: [Double]? = nil) {
        geoLine(stride(from: 0.0, through: 360, by: 3).map { dest(at.lat, at.lon, $0, nm) }, col, d)
    }
    func poly(_ pts: [LL], _ col: UInt32) {
        c.beginPath()
        for (i, q) in pts.enumerated() {
            let p = P(q)
            if p.z < 0 { c.beginPath(); return }
            if i > 0 { c.addLine(to: p.p) } else { c.move(to: p.p) }
        }
        c.closePath(); fill(col); c.fillPath()
    }
    func lines(_ ls: [PrepLine], _ col: UInt32, _ w: Double = 1, _ d: [Double]? = nil) {
        let v = P.view, vr = P.viewNm / 60 + 1, near = v.half < 900, vl = vr / max(0.05, P.cl)
        // points closer together than this on screen are skipped (the ends are kept)
        stroke(col, w); dash(d)
        c.beginPath()
        for L in ls {
            if near {
                if L.a > v.lat + vr || L.b < v.lat - vr { continue }
                if vl < 170 && L.d - L.c < 300 {
                    let d1 = wrap180(L.c - v.lon), d2 = wrap180(L.d - v.lon)
                    if d1 <= d2 && ((d1 > vl && d2 > vl) || (d1 < -vl && d2 < -vl)) { continue }
                }
            }
            L.t.withUnsafeBufferPointer { t in
                var pen = false, i = 0, lx = 0.0, ly = 0.0
                let n = t.count
                while i < n {
                    let p = P.sc(t[i], t[i + 1], t[i + 2])
                    i += 3
                    if p.z < 0 { pen = false; continue }
                    if pen {
                        if i < n && abs(p.x - lx) + abs(p.y - ly) < 0.5 { continue }
                        c.addLine(to: p.p)
                    } else { c.move(to: p.p) }
                    lx = p.x; ly = p.y; pen = true
                }
            }
        }
        c.strokePath()
        dash(nil)
    }
}
