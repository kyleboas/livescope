import UIKit

// Street map, satellite and radar tiles: Web Mercator tiles warped onto the globe. Each tile is cut into a grid of cells
// and each cell drawn as two triangles. A tile still loading is stood in for by a loaded ancestor's matching corner.
final class TileSource {
    let id, credit: String
    let urls: [(Int, Int, Int) -> URL?]
    let max: Int
    let dim, alpha: Double
    let filter: Bool
    let prev: TileSource?
    init(_ id: String, _ urls: [(Int, Int, Int) -> URL?], max: Int, credit: String, dim: Double = 0, alpha: Double = 1, filter: Bool = false, prev: TileSource? = nil) {
        self.id = id; self.urls = urls; self.max = max; self.credit = credit; self.dim = dim; self.alpha = alpha; self.filter = filter
        self.prev = prev.map { TileSource($0.id, $0.urls, max: $0.max, credit: "", alpha: $0.alpha, filter: $0.filter) }
    }
}
private func esri(_ s: String) -> (Int, Int, Int) -> URL? {
    { z, x, y in URL(string: "https://server.arcgisonline.com/ArcGIS/rest/services/\(s)/MapServer/tile/\(z)/\(y)/\(x)") }
}
@MainActor let BASEMAPS: [String: TileSource] = [
    "map": TileSource("map", [esri("Canvas/World_Dark_Gray_Base"), esri("Canvas/World_Dark_Gray_Reference")], max: 16, credit: "Esri, HERE, Garmin, © OpenStreetMap contributors"),
    "sat": TileSource("sat", [esri("World_Imagery")], max: 19, credit: "Imagery © Esri, Maxar, Earthstar Geographics", dim: 0.35),
]

@MainActor final class TileStore {
    final class Tile { var img: CGImage?; var bad = false; var used = 0 }
    private var cache: [String: Tile] = [:]
    private var waiting = 0, clock = 0
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 200 << 20)
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()
    init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trim(to: 60) }
        }
    }
    private func trim(to n: Int) {
        var left = cache.count
        for (k, v) in cache.sorted(by: { $0.value.used < $1.value.used }) {
            if left <= n { break }
            if v.img != nil || v.bad { cache[k] = nil; left -= 1 }
        }
    }
    func image(_ B: TileSource, _ li: Int, _ z: Int, _ x: Int, _ y: Int, load: Bool) -> CGImage? {
        let k = "\(B.id)\(li)/\(z)/\(x)/\(y)"
        clock += 1
        if let t = cache[k] { t.used = clock; return t.img }
        guard load, waiting <= 48, let url = B.urls[li](z, x, y) else { return nil }
        let t = Tile()
        t.used = clock; cache[k] = t; waiting += 1
        let filter = B.filter, session = session
        Task {
            let img = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
                      let src = UIImage(data: d)?.cgImage else { return nil }
                return bitmap(src, filter)
            }.value
            waiting -= 1
            if let img { t.img = img } else {
                t.bad = true
                Task { try? await Task.sleep(for: .seconds(30)); if cache[k] === t { cache[k] = nil } }
            }
            Store.shared.mapDirty()
        }
        if cache.count > 420 { trim(to: 340) }
        return nil
    }
}
/// The image decoded (so drawing it doesn't), with a NEXRAD scan's weak returns dropped.
private func bitmap(_ src: CGImage, _ filter: Bool) -> CGImage? {
    let w = src.width, h = src.height
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    c.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
    if filter, let data = c.data {
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var seen: [UInt32: Bool] = [:]
        for i in stride(from: 0, to: w * h * 4, by: 4) where p[i + 3] != 0 {
            let key = UInt32(p[i]) << 16 | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2])
            let keep: Bool
            if let k = seen[key] { keep = k } else {
                var bd = Int.max, v = 0.0
                for j in 1..<nxRamp.count {
                    let q = nxRamp[j], r = Int(q >> 16) - Int(p[i]), g = Int(q >> 8 & 255) - Int(p[i + 1]), b = Int(q & 255) - Int(p[i + 2])
                    let e = r * r + g * g + b * b
                    if e < bd { bd = e; v = Double(j) / 2 - 32 }
                }
                keep = v >= NX_DBZ; seen[key] = keep
            }
            if !keep { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; p[i + 3] = 0 }
        }
    }
    return c.makeImage()
}

// ---------------------------------------------------------------- weather radar
// Zoomed out, or far from a NEXRAD: RainViewer's composite of the world's radars. Within 200 nm of a NEXRAD, zoomed in to
// 150 nm or closer: that radar's own latest scan, through Iowa State's IEM. Asked for every 5 min.
@MainActor final class Radar {
    private struct Nex { let id, icao: String; let at: LL; var v = ""; var src: TileSource? }
    private var world: TileSource?
    private var sites: [Nex] = []
    private var t = 0.0
    private let iem = "https://mesonet.agron.iastate.edu"

    func source(_ v: ViewPos) -> TileSource? {
        if v.half <= 150 {
            var best: TileSource?, bd = 200.0
            for x in sites { if let s = x.src { let d = gc(v.lat, v.lon, x.at.lat, x.at.lon); if d < bd { bd = d; best = s } } }
            if let best { return best }
        }
        return world
    }
    func load(_ done: @escaping () -> Void) {
        if now() - t < RADAR_S { return }
        t = now()
        Task { try? await loadNexrad(); done() }
        Task {
            guard let o = try? await API.get(URL(string: "https://api.rainviewer.com/public/weather-maps.json")!, { obj($0) }),
                  let f = arr(obj(o["radar"])["past"]).last.map({ obj($0) }), !str(o["host"]).isEmpty, !str(f["path"]).isEmpty else { t = now() - RADAR_S + 30; return }
            let path = str(f["path"]), u = str(o["host"]) + path
            if world?.id == path { return }
            world = TileSource(path, [{ z, x, y in URL(string: "\(u)/256/\(z)/\(x)/\(y)/2/1_1.png") }], max: 7,
                               credit: "radar \(UTC(dbl(f["time"])).hhmmZ) RainViewer", alpha: 0.7, prev: world)
            done()
        }
    }
    private func loadNexrad() async throws {
        if sites.isEmpty {
            sites = try await API.get(URL(string: iem + "/geojson/network/NEXRAD.geojson")!) { v in
                arr(obj(v)["features"]).compactMap { f in
                    let f = obj(f), p = obj(f["properties"]), xy = arr(obj(f["geometry"])["coordinates"]), id = str(f["id"])
                    if xy.count < 2 || (p["online"] != nil && !flag(p["online"])) { return nil }
                    let st = str(p["state"]), co = str(p["country"])
                    let pre = co == "KR" || co == "JP" ? "R" : ["AK", "HI", "GU"].contains(st) ? "P" : st == "PR" ? "T" : "K"
                    return Nex(id: id, icao: pre + id, at: LL(dbl(xy[1]), dbl(xy[0])))
                }
            }
        }
        let by = try await API.get(URL(string: iem + "/json/ridge_current.py?product=N0B")!) { v in
            Dictionary(arr(obj(v)["meta"]).map { (str(obj($0)["site"]), str(obj($0)["valid"])) }, uniquingKeysWith: { a, _ in a })
        }
        for (i, x) in sites.enumerated() {
            guard let v = by[x.id], v.count >= 16, v != x.v else { continue }
            // the scan's own tiles (by its time): the "latest" ones are cached apart, so neighbours can be from different scans
            let ts = v.prefix(16).filter(\.isNumber), iem = iem, id = x.id
            sites[i].v = v
            sites[i].src = TileSource("nx" + id + v, [{ z, tx, ty in URL(string: "\(iem)/cache/tile.py/1.0.0/ridge::\(id)-N0B-\(ts)/\(z)/\(tx)/\(ty).png") }],
                                      max: 8, credit: "radar \(x.icao) \(ts.suffix(4))Z (NWS, IEM)", alpha: 0.75, filter: true, prev: x.src)
        }
    }
}

// IEM's colour ramp, 0.5 dBZ a step from -32; a scan's pixels under NX_DBZ (clear air, the ground) are dropped
private let NX_DBZ = 15.0
private let nxRamp: [UInt32] = {
    let s = Array("00000084708e84708e85728c86748a86748a877688887886887886897a848a7c838a7c838b7e818c807f8c807f8d827d8e847b8e847b8f867a908878908878918a76928c749590529793569a965a9c995f9f9c63a29f67a4a26ca7a570a9a875acab79afae7db1b182b6b78bb9ba8fbcbd93bec098c1c39cc3c7a1c7caa5cacda9ccd0aed2d4b3cfd2b3c9ccb3c5c9b3c2c7b3bfc3b3bcc0b3b8bdb3b5bab3b2b8b3afb5b3acb2b3a9afb3a3aab39fa7b39ca4b399a1b3969fb3939cb39099b3939ab48f97b38b94b28791b17f8baf7b88ae7785ad7382ab6f7faa6b7ca96678a86275a75e72a65a6fa5566ca34e66a14a63a046609f425d9e405a9d4260a14467a5476ea94975ad4c7cb14e83b5508aba5598c2589ec75aa5cb5daccf5fb3d461bad864c1dc66c9e069d0e46ed6e867d6d758d6b251d6a14ad68f42d67d3bd66c34d65a11d51711d11610cd1610c81510c3150fbb140fb6130eb2130eae130eaa130da5120da1120d9d110c98110c94100c90100b870f0b830e0a7f0e0a7b0d0a760d09720c096e0c096a0b08650b08610a095d09317208457c085a87076e9107839c0697a706acb105c0bc05d6c704ead204ffe200ffd800ffd300ffce00ffc900ffc300ffbf00ffba00ffb500ffb000ffab00ffa600ffa100ff9800ff9300ff8e00ff8900ff8400ff7f00ff0000f80000f10000ea0000e30000d50000cd0000c50000be0000b70000b00000a90000a200009a00009300008c00007e0000770000700000fffffffff5ffffeaffffdfffffd4ffffc9ffffbdffffb2ffff9cffff91ffff74fffc6afdf95ffaf655f7f34af4f03ff1ed35efea2aece71fe9e10be3b100ffab00fca300f79a00f49200ef8700ea8200e87800e27100dd6800db05ecf005ecf005ecf005dde005dde005dde005cdd005cdd004bcbf04bcbf04bcbf04adaf04adaf049d9f049d9f049d9f038d8f038d8f038d8f037d7f037d7f036e6f036e6f036e6f025e5f025e5f024e4f024e4f024e4f023e3f023e3f023e3f012f2f012f2f011f1f011f1f011f1f3966b43966b43966b43966b4ffffff")
    return stride(from: 0, to: s.count, by: 6).map { UInt32(String(s[$0..<$0 + 6]), radix: 16)! }
}()

// ---------------------------------------------------------------- drawing
private func t2lon(_ x: Double, _ n: Double) -> Double { x / n * 360 - 180 }
private func t2lat(_ y: Double, _ n: Double) -> Double { atan(sinh(Double.pi - 2 * Double.pi * y / n)) / D2R }

extension Gfx {
    /// One triangle of an image (u, v in its pixels, v down) onto screen points, slightly enlarged so neighbours leave no hairlines.
    private func tri(_ im: CGImage, _ a: CGPoint, _ b: CGPoint, _ e: CGPoint, _ ua: CGPoint, _ ub: CGPoint, _ ue: CGPoint) {
        let cx = (a.x + b.x + e.x) / 3, cy = (a.y + b.y + e.y) / 3
        func grow(_ p: CGPoint) -> CGPoint { let dx = p.x - cx, dy = p.y - cy, l = Swift.max(hypot(dx, dy), 1e-6); return CGPoint(x: p.x + dx / l * 0.7, y: p.y + dy / l * 0.7) }
        let du1 = ub.x - ua.x, dv1 = ub.y - ua.y, du2 = ue.x - ua.x, dv2 = ue.y - ua.y, det = du1 * dv2 - du2 * dv1
        if det == 0 { return }
        let dx1 = b.x - a.x, dy1 = b.y - a.y, dx2 = e.x - a.x, dy2 = e.y - a.y
        let m11 = (dx1 * dv2 - dx2 * dv1) / det, m12 = (dy1 * dv2 - dy2 * dv1) / det, m21 = (dx2 * du1 - dx1 * du2) / det, m22 = (dy2 * du1 - dy1 * du2) / det
        c.saveGState()
        c.beginPath(); c.move(to: grow(a)); c.addLine(to: grow(b)); c.addLine(to: grow(e)); c.closePath(); c.clip()
        c.concatenate(CGAffineTransform(a: m11, b: m12, c: m21, d: m22, tx: a.x - m11 * ua.x - m21 * ua.y, ty: a.y - m12 * ua.x - m22 * ua.y))
        image(im)
        c.restoreGState()
    }
    /// An image at 0, 0, the right way up in y-down pixels.
    func image(_ im: CGImage) {
        let w = Double(im.width), h = Double(im.height)
        c.translateBy(x: 0, y: h); c.scaleBy(x: 1, y: -1)
        c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    func tiles(_ B: TileSource, _ store: TileStore) {
        let w = P.w, h = P.h, v = P.view
        // the zoom whose tile pixels are about a point, at the centre's latitude
        let mpp = 2 * v.half * 1852 / min(w, h)
        let z = clamp(Int(log2(40075016.7 * Swift.max(0.05, cos(v.lat * D2R)) / 256 / mpp).rounded()), 1, B.max), n = 1 << z, dn = Double(n)
        // the tiles in view: from points round the screen's edge (and the globe's, zoomed out), longitudes unwrapped about the centre
        var la1 = 90.0, la2 = -90.0, lo1 = 1e9, lo2 = -1e9
        func take(_ q: LL?) {
            guard let q else { return }
            let lo = v.lon + wrap180(q.lon - v.lon)
            la1 = min(la1, q.lat); la2 = Swift.max(la2, q.lat); lo1 = min(lo1, lo); lo2 = Swift.max(lo2, lo)
        }
        for i in 0...16 {
            let f = Double(i) / 16
            take(P.unproj(w * f, 0)); take(P.unproj(w * f, h)); take(P.unproj(0, h * f)); take(P.unproj(w, h * f))
        }
        take(LL(v.lat, v.lon))
        if P.k < hypot(w, h) / 2 { for b in stride(from: 0.0, to: 360, by: 10) { take(dest(v.lat, v.lon, b, R_NM * Double.pi / 2 * 0.999)) } }
        let np = P.on(P(90, 0)), sp = P.on(P(-90, 0))       // a pole in view: every longitude
        if np { la2 = 90 }
        if sp { la1 = -90 }
        if np || sp || lo2 - lo1 > 360 { lo1 = v.lon - 180; lo2 = v.lon + 180 }
        func ty(_ la: Double) -> Int { Int(((1 - log(tan(Double.pi / 4 + clamp(la, -85.05, 85.05) * D2R / 2)) / Double.pi) / 2 * dn).rounded(.down)) }
        let x1 = Int(((lo1 + 180) / 360 * dn).rounded(.down)), x2 = Int(((lo2 + 180) / 360 * dn).rounded(.down))
        let y1 = Swift.max(0, ty(la2)), y2 = min(n - 1, ty(la1))
        guard x2 >= x1, y2 >= y1, (x2 - x1 + 1) * (y2 - y1 + 1) <= 400 else { return }
        let cells = z >= 9 ? 1 : z >= 6 ? 2 : z >= 4 ? 4 : 8, dc = Double(cells)
        // nearest tiles first, so they load first
        let cx = (v.lon + 180) / 360 * dn, cy = Double(ty(v.lat)) + 0.5
        var list: [(Int, Int)] = []
        for y in y1...y2 { for x in x1...x2 { list.append((x, y)) } }
        list.sort { hypot(Double($0.0) + 0.5 - cx, Double($0.1) + 0.5 - cy) < hypot(Double($1.0) + 0.5 - cx, Double($1.1) + 0.5 - cy) }
        for li in B.urls.indices {
            for (tx, tyy) in list {
                let x = ((tx % n) + n) % n
                var im = store.image(B, li, z, x, tyy, load: true), zz = z, ax = x, ay = tyy
                func up(_ S: TileSource) {
                    while im == nil && zz > Swift.max(0, z - 6) { zz -= 1; ax >>= 1; ay >>= 1; im = store.image(S, li, zz, ax, ay, load: false) }
                }
                up(B)
                if im == nil, let prev = B.prev { zz = z; ax = x; ay = tyy; im = store.image(prev, li, z, x, tyy, load: false); up(prev) }
                guard let im else { continue }
                let f = 1 << (z - zz), S0 = Double(im.width) / Double(f), u0 = Double(x - ax * f) * S0, v0 = Double(tyy - ay * f) * S0
                var grid: [[Projection.Pt]] = []
                for j in 0...cells {
                    let la = t2lat(Double(tyy) + Double(j) / dc, dn)
                    grid.append((0...cells).map { P(la, t2lon(Double(tx) + Double($0) / dc, dn)) })
                }
                for j in 0..<cells {
                    for i in 0..<cells {
                        let p = grid[j][i], q = grid[j][i + 1], r = grid[j + 1][i + 1], s = grid[j + 1][i]
                        if p.z < 0 || q.z < 0 || r.z < 0 || s.z < 0 { continue }
                        if Swift.max(p.x, q.x, r.x, s.x) < 0 || min(p.x, q.x, r.x, s.x) > w || Swift.max(p.y, q.y, r.y, s.y) < 0 || min(p.y, q.y, r.y, s.y) > h { continue }
                        func uv(_ i: Int, _ j: Int) -> CGPoint { CGPoint(x: u0 + S0 * Double(i) / dc, y: v0 + S0 * Double(j) / dc) }
                        tri(im, p.p, q.p, r.p, uv(i, j), uv(i + 1, j), uv(i + 1, j + 1))
                        tri(im, p.p, r.p, s.p, uv(i, j), uv(i + 1, j + 1), uv(i, j + 1))
                    }
                }
            }
        }
        if B.dim > 0 { fill(0, B.dim); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
    }
}
