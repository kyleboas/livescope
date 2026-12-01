import CoreGraphics
import Foundation

// Geometry, as in the web client: an orthographic globe centred on the view. Distances are nautical miles.
let R_NM = 3440.065
let D2R = Double.pi / 180

struct LL: Equatable, Hashable {
    var lat: Double, lon: Double
    init(_ lat: Double, _ lon: Double) { self.lat = lat; self.lon = lon }
}

/// x folded into 0..<m, also when it is negative.
@inline(__always) func fmodPos(_ x: Double, _ m: Double) -> Double {
    let r = x.truncatingRemainder(dividingBy: m)
    return r < 0 ? r + m : r
}
@inline(__always) func wrap180(_ x: Double) -> Double { fmodPos(x + 180, 360) - 180 }
@inline(__always) func clamp<T: Comparable>(_ v: T, _ a: T, _ b: T) -> T { min(max(v, a), b) }

func dest(_ lat: Double, _ lon: Double, _ brg: Double, _ nm: Double) -> LL {
    let d = nm / R_NM, b = brg * D2R, p1 = lat * D2R, l1 = lon * D2R
    let p2 = asin(clamp(sin(p1) * cos(d) + cos(p1) * sin(d) * cos(b), -1, 1))
    let l2 = l1 + atan2(sin(b) * sin(d) * cos(p1), cos(d) - sin(p1) * sin(p2))
    return LL(p2 / D2R, wrap180(l2 / D2R))
}

func gc(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let p1 = lat1 * D2R, p2 = lat2 * D2R, dl = (lon2 - lon1) * D2R
    let a = sin((p2 - p1) / 2), b = sin(dl / 2)
    return 2 * R_NM * asin(min(1, sqrt(a * a + cos(p1) * cos(p2) * b * b)))
}
func gc(_ a: LL, _ b: LL) -> Double { gc(a.lat, a.lon, b.lat, b.lon) }

func brg(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let p1 = lat1 * D2R, p2 = lat2 * D2R, dl = (lon2 - lon1) * D2R
    return fmodPos(atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)) / D2R, 360)
}

struct ViewPos: Equatable { var lat: Double, lon: Double, half: Double }

/// One frame's projection. z is the cosine of the angle from the view's centre: below 0 is behind the globe.
struct Projection {
    let sl, cl, lon0, k, w, h: Double
    let view: ViewPos

    init(_ v: ViewPos, _ size: CGSize) {
        view = v
        sl = sin(v.lat * D2R); cl = cos(v.lat * D2R); lon0 = v.lon * D2R
        w = size.width; h = size.height
        k = max(1, min(w, h)) / (2 * v.half) * R_NM
    }

    struct Pt { var x, y, z: Double; var p: CGPoint { CGPoint(x: x, y: y) } }

    // the sine and cosine of the latitude are passed in so the map lines can precompute them
    @inline(__always) func sc(_ sp: Double, _ cp: Double, _ lam: Double) -> Pt {
        let dl = lam - lon0, cd = cos(dl)
        return Pt(x: w / 2 + cp * sin(dl) * k, y: h / 2 - (cl * sp - sl * cp * cd) * k, z: sl * sp + cl * cp * cd)
    }
    @inline(__always) func callAsFunction(_ lat: Double, _ lon: Double) -> Pt {
        let p = lat * D2R
        return sc(sin(p), cos(p), lon * D2R)
    }
    func callAsFunction(_ q: LL) -> Pt { self(q.lat, q.lon) }

    func unproj(_ sx: Double, _ sy: Double) -> LL? {
        let x = (sx - w / 2) / k, y = -(sy - h / 2) / k, rho = hypot(x, y)
        if rho > 1 { return nil }
        if rho < 1e-12 { return LL(view.lat, view.lon) }
        let c = asin(rho), s = sin(c), cc = cos(c)
        let lat = asin(clamp(cc * sl + y * s * cl / rho, -1, 1))
        let lon = lon0 + atan2(x * s, rho * cl * cc - y * sl * s)
        return LL(lat / D2R, wrap180(lon / D2R))
    }

    var half: Double { view.half }
    var viewNm: Double { view.half * hypot(w, h) / max(1, min(w, h)) }      // centre to corner
    var pxPerNm: Double { min(w, h) / (2 * view.half) }
    func on(_ q: Pt, _ m: Double = 0) -> Bool { q.z >= 0 && q.x >= -m && q.y >= -m && q.x <= w + m && q.y <= h + m }
}

/// A map line with its trigonometry done once: (sin lat, cos lat, lon in radians) for each point.
struct PrepLine {
    var t: [Double] = []
    var a = 90.0, b = -90.0, c = 180.0, d = -180.0        // its box: south, north, west, east

    init(_ flat: [Double]) {                              // flat [lon, lat, ...]
        t.reserveCapacity(flat.count / 2 * 3)
        var i = 0
        while i + 1 < flat.count {
            let lo = flat[i], la = flat[i + 1]
            t.append(sin(la * D2R)); t.append(cos(la * D2R)); t.append(lo * D2R)
            a = min(a, la); b = max(b, la); c = min(c, lo); d = max(d, lo)
            i += 2
        }
    }
}

/// Is (la, lo) inside the polygon?
func inPoly(_ p: [LL], _ la: Double, _ lo: Double) -> Bool {
    guard p.count > 2 else { return false }
    var ins = false, j = p.count - 1
    for i in 0..<p.count {
        let a = p[i], b = p[j]
        if (a.lat > la) != (b.lat > la), lo < (b.lon - a.lon) * (la - a.lat) / (b.lat - a.lat) + a.lon { ins.toggle() }
        j = i
    }
    return ins
}

/// A polygon with its box, so most spots are ruled out without walking its edges.
struct Poly {
    let p: [LL]
    let s, n, w, e: Double
    init(_ pts: [LL]) {
        p = pts
        s = pts.map(\.lat).min() ?? 0; n = pts.map(\.lat).max() ?? 0
        w = pts.map(\.lon).min() ?? 0; e = pts.map(\.lon).max() ?? 0
    }
    func has(_ la: Double, _ lo: Double) -> Bool { la >= s && la <= n && lo >= w && lo <= e && inPoly(p, la, lo) }
}
