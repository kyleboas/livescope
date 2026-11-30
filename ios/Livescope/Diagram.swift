import UIKit

// FAA airport diagrams (US, public domain) under the scope: the page is placed from what's on it, its runway bars matched
// to the runways on file, then its latitude and longitude lines snapped to their half minutes. One that can't be placed
// isn't drawn. Drawn light on the black scope, the white paper left out, inside the chart's frame.
struct Diagram { let img: CGImage; let tl, tr, bl, mid: LL }

extension Store {
    private func diagWanted() -> [Airport] {
        var out: [Airport] = []
        for s in shown where s.has("diagram") && s.view.half < 4 {
            let vn = s.viewNm + 3, v = s.view
            var aps = Array(areaAps.values)
            if let i = homeInfo, i.id == home?.id { aps.insert(i, at: 0) }
            for a in aps where FAA_CC.contains(a.country) && !a.runways.isEmpty && !out.contains(where: { $0.id == a.id }) && gc(v.lat, v.lon, a.lat, a.lon) < vn { out.append(a) }
        }
        return out
    }
    func loadDiagrams() {
        if diagBusy { return }
        guard let a = diagWanted().first(where: { (diags[$0.id]?.isPending ?? true) && now() - (diagAsked[$0.id] ?? 0) > 8 }) else { return }
        diagBusy = true; diagAsked[a.id] = now()
        let px = small ? 1600.0 : 2400
        Task {
            let got = await Task.detached(priority: .utility) { () -> Loaded<Diagram>? in
                guard let (d, r) = try? await API.data(API.url("diagram", [("id", a.id)])) else { return nil }
                guard (r.value(forHTTPHeaderField: "Content-Type") ?? "").contains("pdf") else {
                    return str(obj(try? JSONSerialization.jsonObject(with: d))["state"]) == "pending" ? .pending : Loaded.none
                }
                guard let prov = CGDataProvider(data: d as CFData), let doc = CGPDFDocument(prov), let page = doc.page(at: 1) else { return Loaded.none }
                return renderDiagram(page, a, px).map { .ready($0) } ?? .noFit
            }.value
            diags[a.id] = got ?? .pending
            diagBusy = false
            mapDirty(); setGroundNote(); tick &+= 1
            loadDiagrams()
        }
    }
}

private func renderDiagram(_ page: CGPDFPage, _ a: Airport, _ px: Double) -> Diagram? {
    let paths = PDFPaths.read(page)
    guard let fit = apdFit(paths, a) else { return nil }
    let box = page.getBoxRect(.mediaBox)
    // the frame's inside, in page units
    let f = (fit.frame ?? box).insetBy(dx: 1.5, dy: 1.5), k = px / max(box.width, box.height)
    let w = Int(f.width * k), h = Int(f.height * k)
    guard w > 10, h > 10, w < 6000, h < 6000,
          let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.scaleBy(x: k, y: k); c.translateBy(x: -f.minX, y: -f.minY)
    c.drawPDFPage(page)
    guard let data = c.data else { return nil }
    let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
    // ink becomes light grey, as opaque as it was dark; paper goes
    let alpha = (0...255).map { v -> Double in let ink = 1 - Double(v) / 255; return ink > 0.02 ? 115 / 255 * pow(ink, 0.6) : 0 }
    for i in stride(from: 0, to: w * h * 4, by: 4) {
        let lum = (30 * Int(p[i]) + 59 * Int(p[i + 1]) + 11 * Int(p[i + 2])) / 100, al = alpha[min(255, lum)]
        let v = UInt8(205 * al)
        p[i] = v; p[i + 1] = v; p[i + 2] = v; p[i + 3] = UInt8(255 * al)
    }
    guard let img = c.makeImage() else { return nil }
    let x1 = f.minX + Double(w) / k, y0 = f.minY, y1 = f.minY + Double(h) / k
    return Diagram(img: img, tl: fit.toLL(f.minX, y1), tr: fit.toLL(x1, y1), bl: fit.toLL(f.minX, y0), mid: fit.toLL((f.minX + x1) / 2, (y0 + y1) / 2))
}

private func me(_ i: UnsafeMutableRawPointer?) -> PDFPaths { Unmanaged<PDFPaths>.fromOpaque(i!).takeUnretainedValue() }
private func nums(_ s: CGPDFScannerRef, _ n: Int) -> [Double] {
    var out = [Double](repeating: 0, count: n)
    for i in stride(from: n - 1, through: 0, by: -1) { var v: CGPDFReal = 0; if CGPDFScannerPopNumber(s, &v) { out[i] = v } }
    return out
}

/// The page's painted paths, in page units: what each is filled or stroked with.
final class PDFPaths {
    struct Painted { let pts: [CGPoint]; let stroke: Bool; let fill: Bool; let grey: Double }
    private(set) var out: [Painted] = []
    fileprivate var m = CGAffineTransform.identity, grey = 0.0, stack: [(CGAffineTransform, Double)] = []
    fileprivate var path: [CGPoint] = []
    fileprivate var streams: [CGPDFContentStreamRef] = []
    fileprivate var depth = 0

    static func read(_ page: CGPDFPage) -> [Painted] {
        let p = PDFPaths()
        let cs = CGPDFContentStreamCreateWithPage(page)
        p.scan(cs)
        CGPDFContentStreamRelease(cs)
        return p.out
    }
    fileprivate func scan(_ cs: CGPDFContentStreamRef) {
        guard depth < 8, let table = CGPDFOperatorTableCreate() else { return }
        depth += 1; streams.append(cs)
        PDFPaths.register(table)
        let sc = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(sc)
        CGPDFScannerRelease(sc); CGPDFOperatorTableRelease(table)
        streams.removeLast(); depth -= 1
    }
    fileprivate func add(_ x: Double, _ y: Double) { path.append(CGPoint(x: x, y: y).applying(m)) }
    fileprivate func paint(stroke: Bool, fill: Bool) {
        if !path.isEmpty { out.append(Painted(pts: path, stroke: stroke, fill: fill, grey: grey)) }
        path = []
    }
    private static func register(_ t: CGPDFOperatorTableRef) {
        func on(_ name: String, _ f: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(t, name, f) }
        on("q") { _, i in let p = me(i); p.stack.append((p.m, p.grey)) }
        on("Q") { _, i in let p = me(i); if let s = p.stack.popLast() { (p.m, p.grey) = s } }
        on("cm") { s, i in
            let p = me(i), v = nums(s, 6)
            p.m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(p.m)
        }
        on("g") { s, i in me(i).grey = nums(s, 1)[0] * 255 }
        on("rg") { s, i in me(i).grey = nums(s, 3).reduce(0, +) / 3 * 255 }
        on("k") { s, i in let v = nums(s, 4); me(i).grey = 255 * (1 - v[3]) * (1 - (v[0] + v[1] + v[2]) / 3) }
        for name in ["sc", "scn"] {
            on(name) { s, i in                             // the colour space isn't tracked: by how many numbers there are
                var v: [Double] = [], x: CGPDFReal = 0
                while v.count < 4, CGPDFScannerPopNumber(s, &x) { v.insert(x, at: 0) }
                let p = me(i)
                switch v.count {
                case 1: p.grey = v[0] * 255
                case 3: p.grey = v.reduce(0, +) / 3 * 255
                case 4: p.grey = 255 * (1 - v[3]) * (1 - (v[0] + v[1] + v[2]) / 3)
                default: break
                }
            }
        }
        on("m") { s, i in let v = nums(s, 2); me(i).add(v[0], v[1]) }
        on("l") { s, i in let v = nums(s, 2); me(i).add(v[0], v[1]) }
        on("c") { s, i in let v = nums(s, 6); me(i).add(v[4], v[5]) }
        on("v") { s, i in let v = nums(s, 4); me(i).add(v[2], v[3]) }
        on("y") { s, i in let v = nums(s, 4); me(i).add(v[2], v[3]) }
        on("re") { s, i in
            let v = nums(s, 4), p = me(i)
            p.add(v[0], v[1]); p.add(v[0] + v[2], v[1]); p.add(v[0] + v[2], v[1] + v[3]); p.add(v[0], v[1] + v[3])
        }
        for name in ["S", "s"] { on(name) { _, i in me(i).paint(stroke: true, fill: false) } }
        for name in ["f", "F", "f*", "B", "B*", "b", "b*"] { on(name) { _, i in me(i).paint(stroke: false, fill: true) } }
        on("n") { _, i in me(i).path = [] }
        on("Do") { s, i in
            let p = me(i)
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(s, &name), let name, let cs = p.streams.last, let ob = CGPDFContentStreamGetResource(cs, "XObject", name) else { return }
            var st: CGPDFStreamRef?
            guard CGPDFObjectGetValue(ob, .stream, &st), let st, let dict = CGPDFStreamGetDictionary(st) else { return }
            var sub: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &sub), let sub, String(cString: sub) == "Form" else { return }
            var res: CGPDFDictionaryRef?, arr: CGPDFArrayRef?
            CGPDFDictionaryGetDictionary(dict, "Resources", &res)
            let was = (p.m, p.grey)
            if CGPDFDictionaryGetArray(dict, "Matrix", &arr), let arr {
                var v = [CGPDFReal](repeating: 0, count: 6)
                for k in 0..<6 { CGPDFArrayGetNumber(arr, k, &v[k]) }
                p.m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(p.m)
            }
            if let res {
                let inner = CGPDFContentStreamCreateWithStream(st, res, cs)
                p.scan(inner)
                CGPDFContentStreamRelease(inner)
            }
            (p.m, p.grey) = was
        }
    }
}

// complex numbers, for the similarity transform page = A * metres + B
private typealias V = SIMD2<Double>
private func cm(_ a: V, _ b: V) -> V { V(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x) }
private func cd(_ a: V, _ b: V) -> V { let q = b.x * b.x + b.y * b.y; return V((a.x * b.x + a.y * b.y) / q, (a.y * b.x - a.x * b.y) / q) }
private func len(_ a: V) -> Double { hypot(a.x, a.y) }

struct DiagFit { let frame: CGRect?; let toLL: (Double, Double) -> LL; let mPerPt: Double; let used: (h: Int, v: Int, r: Int) }

func apdFit(_ painted: [PDFPaths.Painted], _ a: Airport) -> DiagFit? {
    struct Bar { var len, wid: Double; var e: (V, V); var joined = false }
    var bars: [Bar] = [], gh: [(Double, Double)] = [], gv: [(Double, Double)] = [], frame: (Double, Double, Double, Double)?
    for p in painted {
        let path = p.pts.map { V($0.x, $0.y) }
        if p.stroke {
            for k in path.indices.dropFirst() {
                let q = path[k - 1], r = path[k], dx = abs(r.x - q.x), dy = abs(r.y - q.y)
                if dx > 15 && dy < 0.004 * dx { gh.append(((q.y + r.y) / 2, dx)) } else if dy > 15 && dx < 0.004 * dy { gv.append(((q.x + r.x) / 2, dy)) }
            }
            if path.count == 4 || path.count == 5 {
                let x0 = path.map(\.x).min()!, x1 = path.map(\.x).max()!, y0 = path.map(\.y).min()!, y1 = path.map(\.y).max()!
                let square = path.allSatisfy { (abs($0.x - x0) < 0.5 || abs($0.x - x1) < 0.5) && (abs($0.y - y0) < 0.5 || abs($0.y - y1) < 0.5) }
                if square, frame == nil || (x1 - x0) * (y1 - y0) > (frame!.2 - frame!.0) * (frame!.3 - frame!.1) { frame = (x0, y0, x1, y1) }
            }
        } else if p.fill && p.grey < 90 && path.count >= 4 {
            let mid = path.reduce(V(0, 0), +) / Double(path.count)
            var sxx = 0.0, syy = 0.0, sxy = 0.0
            for q in path { let d = q - mid; sxx += d.x * d.x; syy += d.y * d.y; sxy += d.x * d.y }
            let th = 0.5 * atan2(2 * sxy, sxx - syy), ux = cos(th), uy = sin(th)
            let us = path.map { ($0.x - mid.x) * ux + ($0.y - mid.y) * uy }, vs = path.map { -($0.x - mid.x) * uy + ($0.y - mid.y) * ux }
            let u0 = us.min()!, u1 = us.max()!, v0 = vs.min()!, v1 = vs.max()!, l = u1 - u0, w = v1 - v0, vc = (v0 + v1) / 2
            if l > 12 && l > 8 * w {
                bars.append(Bar(len: l, wid: w, e: (V(mid.x + ux * u0 - uy * vc, mid.y + uy * u0 + ux * vc), V(mid.x + ux * u1 - uy * vc, mid.y + uy * u1 + ux * vc))))
            }
        }
    }
    // a runway crossed by another is often drawn in pieces: join pieces along one line with only short gaps between them
    for b in bars {
        let d = (b.e.1 - b.e.0) / b.len, o = b.e.0
        func along(_ q: V) -> Double { (q.x - o.x) * d.x + (q.y - o.y) * d.y }
        func off(_ q: V) -> Double { abs(-(q.x - o.x) * d.y + (q.y - o.y) * d.x) }
        let on = bars.filter { off($0.e.0) < 1 && off($0.e.1) < 1 }.map { c -> (Double, Double) in let s = along(c.e.0), t = along(c.e.1); return (min(s, t), max(s, t)) }.sorted { $0.0 < $1.0 }
        if on.count < 2 { continue }
        let t0 = on[0].0
        var t1 = on[0].1
        for (s, z) in on.dropFirst() { if s - t1 > 12 { break }; t1 = max(t1, z) }
        if t1 - t0 > b.len + 1 && !bars.contains(where: { abs($0.len - (t1 - t0)) < 0.5 && $0.joined }) {
            bars.append(Bar(len: t1 - t0, wid: b.wid, e: (o + d * t0, o + d * t1), joined: true))
        }
    }
    // the runways in metres east and north of the airport
    let kx = cos(a.lat * D2R) * 111320, ky = 110574.0
    struct Rw { let w: Double; let e: (V, V); let len: Double }
    let R = a.runways.map { r -> Rw in
        let p = V((r.a.lon - a.lon) * kx, (r.a.lat - a.lat) * ky), q = V((r.b.lon - a.lon) * kx, (r.b.lat - a.lat) * ky)
        return Rw(w: r.width * 0.3048, e: (p, q), len: len(q - p))
    }.filter { $0.len > 150 }
    if R.isEmpty || bars.isEmpty { return nil }

    // how much of each runway the bars cover once moved onto the page
    func score(_ A: V, _ B: V) -> (Double, [(V, V)]) {
        let m = 1 / len(A)
        var pairs: [(V, V)] = [], sc = 0.0
        for r in R {
            let p0 = cm(A, r.e.0) + B, p1 = cm(A, r.e.1) + B, l = len(p1 - p0), d = (p1 - p0) / l, tol = max(1.5, 0.03 * l)
            var iv: [(Double, Double, V, V)] = []
            for b in bars {
                if r.w > 5 && (b.wid * m < 0.5 * r.w || b.wid * m > 3 * r.w) { continue }   // as wide as the runway, give or take
                let q0 = b.e.0 - p0, q1 = b.e.1 - p0
                if abs(-q0.x * d.y + q0.y * d.x) > tol || abs(-q1.x * d.y + q1.y * d.x) > tol { continue }
                let t0 = q0.x * d.x + q0.y * d.y, t1 = q1.x * d.x + q1.y * d.y
                if min(t0, t1) < -tol || max(t0, t1) > l + tol { continue }
                iv.append(t0 < t1 ? (t0, t1, b.e.0, b.e.1) : (t1, t0, b.e.1, b.e.0))
            }
            if iv.isEmpty { continue }
            iv.sort { $0.0 < $1.0 }
            var cov = 0.0, end = -1e9
            for i in iv where i.1 > end { cov += i.1 - max(i.0, end); end = i.1 }
            if cov < 0.6 * l { continue }
            sc += r.len * cov / l
            let lo = iv[0], hi = iv.max { $0.1 < $1.1 }!
            if abs(lo.0) < tol { pairs.append((r.e.0, lo.2)) }
            if abs(hi.1 - l) < tol { pairs.append((r.e.1, hi.3)) }
        }
        return (sc, pairs)
    }
    // the latitude and longitude lines, every half or whole minute, across most of the frame (often broken where labelled)
    let fr = frame ?? (0, 0, 612, 792)
    func long(_ segs: [(Double, Double)], _ span: Double, _ lo: Double, _ hi: Double) -> [Double] {
        var t: [Double: Double] = [:]
        for (v, l) in segs { t[(v * 2).rounded() / 2, default: 0] += l }
        return t.filter { $0.value > 0.4 * span && $0.key > lo + 2 && $0.key < hi - 2 }.map(\.key)
    }
    let H = long(gh, fr.2 - fr.0, fr.1, fr.3), Vs = long(gv, fr.3 - fr.1, fr.0, fr.2), kl = 926.0
    let grid = H.map { ($0, true) } + Vs.map { ($0, false) }
    func gridScore(_ A: V, _ B: V) -> Int {
        let Ai = cd(V(1, 0), A), m = 1 / len(A), q90 = abs(atan2(A.y, A.x)) > 0.78
        return grid.filter { v, horiz in
            let p = cm(Ai, (horiz ? V(0, v) : V(v, 0)) - B), isLat = horiz != q90
            let w = isLat ? (p.y / ky + a.lat) * 120 : (p.x / kx + a.lon) * 120
            return abs(w - w.rounded()) * (isLat ? kl : kl * kx / ky) < min(60, max(12, 1.2 * m))
        }.count
    }
    let tot = R.reduce(0) { $0 + $1.len }
    var best: (A: V, B: V, sc: Double, pairs: [(V, V)], v: Double)?
    for r in R {
        for b in bars {
            for sw in [false, true] {
                let e0 = sw ? b.e.1 : b.e.0, e1 = sw ? b.e.0 : b.e.1
                let A = cd(e1 - e0, r.e.1 - r.e.0), rot = atan2(A.y, A.x) / D2R
                if abs(rot) > 4 && abs(rot - 90) > 4 { continue }      // drawn north up, or (landscape) with north to the page's left
                if len(A) < 1.0 / 35 { continue }                      // none is drawn smaller than about 35 m to the point
                let B = e0 - cm(A, r.e.0), (sc, pairs) = score(A, B)
                let v = sc / tot + (sc > 0 && !grid.isEmpty ? 2 * Double(gridScore(A, B)) / Double(grid.count) : 0)
                if best == nil || v > best!.v { best = (A, B, sc, pairs, v) }
            }
        }
    }
    guard let best, best.sc >= 0.5 * R.map(\.len).max()! else { return nil }
    // refine, north up or turned exactly a quarter, by least squares over the runway ends and the grid lines (each taken to
    // be on the nearest half minute)
    let q = abs(atan2(best.A.y, best.A.x)) > 0.78
    var S = len(best.A), bx = best.B.x, by = best.B.y, used = (h: 0, v: 0, r: 0)
    func toM(_ x: Double, _ y: Double) -> V { q ? V((y - by) / S, -(x - bx) / S) : V((x - bx) / S, (y - by) / S) }
    for it in 0..<4 {
        var rows: [(Double, Double, Double, Double, Double)] = []
        let gt = it > 0 ? 25.0 : 200, rt = it > 0 ? 40.0 : 300
        used = (0, 0, 0)
        for (v, horiz) in grid {
            let p = toM(horiz ? 0 : v, horiz ? v : 0), isLat = horiz != q
            let w = isLat ? (p.y / ky + a.lat) * 120 : (p.x / kx + a.lon) * 120, c = w.rounded() / 120
            let at = isLat ? (c - a.lat) * ky : (c - a.lon) * kx
            if abs(w / 120 - c) * (isLat ? ky : kx) > gt { continue }
            rows.append(horiz ? (at, 0, 1, v, 4) : (q ? -at : at, 1, 0, v, 4))
            if horiz { used.h += 1 } else { used.v += 1 }
        }
        for (m, pg) in best.pairs {
            if len(toM(pg.x, pg.y) - m) > rt { continue }
            rows.append((q ? -m.y : m.x, 1, 0, pg.x, 1)); rows.append((q ? m.x : m.y, 0, 1, pg.y, 1)); used.r += 1
        }
        var N = [[Double]](repeating: [0, 0, 0], count: 3), r = [0.0, 0, 0]
        for (a0, a1, a2, v, wt) in rows {
            let c = [a0, a1, a2]
            for i in 0..<3 { r[i] += wt * c[i] * v; for j in 0..<3 { N[i][j] += wt * c[i] * c[j] } }
        }
        func det(_ M: [[Double]]) -> Double {
            let x = M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1]), y = M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0])
            return x - y + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0])
        }
        let D = det(N)
        if abs(D) < 1e-12 { return nil }
        let sol = (0..<3).map { k -> Double in var M = N; for i in 0..<3 { M[i][k] = r[i] }; return det(M) / D }
        if !(sol[0] > 0) { return nil }
        S = sol[0]; bx = sol[1]; by = sol[2]
    }
    if !((used.h > 0 && used.v > 0 && used.h + used.v >= 3) || used.r >= 4) { return nil }   // pinned by the grid both ways, or by two runways
    let (fS, fx, fy, lat0, lon0) = (S, bx, by, a.lat, a.lon)
    return DiagFit(frame: frame.map { CGRect(x: $0.0, y: $0.1, width: $0.2 - $0.0, height: $0.3 - $0.1) }, toLL: { x, y in
        let m = q ? V((y - fy) / fS, -(x - fx) / fS) : V((x - fx) / fS, (y - fy) / fS)
        return LL(lat0 + m.y / ky, lon0 + m.x / kx)
    }, mPerPt: 1 / S, used: used)
}
