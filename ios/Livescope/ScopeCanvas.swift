import SwiftUI

/// One of a scope's layers: drawn by a closure in points, y down.
private final class LayerView: UIView {
    var render: ((CGContext) -> Void)?
    init(opaque: Bool) {
        super.init(frame: .zero)
        isOpaque = opaque; backgroundColor = opaque ? .black : .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        layer.drawsAsynchronously = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) { if let c = UIGraphicsGetCurrentContext() { render?(c) } }
}

/// A scope on screen: the map (redrawn when the view or something on it changes), the worldwide dots, and the traffic
/// (every frame). Drag pans (turns the globe), pinch zooms, a tap selects, and a long press then a drag measures.
final class ScopeCanvas: UIView {
    let scope: Scope
    private let store = Store.shared
    private let map = LayerView(opaque: true), dots = LayerView(opaque: false), top = LayerView(opaque: false)
    private struct MapKey: Equatable {
        var v: ViewPos, size: CGSize, gen: Int, layers: Set<String>, base: String, home: String?, apt: String?, center: LL?, nm: Double, ui: Int
    }
    private var mapKey: MapKey?
    private var boxGen = -1, boxAt = CGPoint.zero, boxSize = CGSize.zero
    private var dotView: ViewPos?, dotSize = CGSize.zero

    init(_ s: Scope) {
        scope = s
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        backgroundColor = .black
        for v in [map, dots, top] { addSubview(v) }
        map.render = { [unowned self] c in store.drawMap(scope, Gfx(c, scope.proj)) }
        dots.render = { [unowned self] c in if !scope.worldPts.isEmpty { store.drawWorldDots(scope, Gfx(c, scope.proj)) } }
        top.render = { [unowned self] c in store.drawTop(scope, Gfx(c, scope.proj)) }
        s.canvas = self
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        addGestureRecognizer(wheel)
        isAccessibilityElement = true
        accessibilityLabel = "Scope"
        accessibilityIdentifier = "scope\(s.n)"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        for v in [map, dots, top] { v.frame = bounds }
        if scope.size != bounds.size { scope.size = bounds.size; store.viewChanged() }
    }
    func frame() {
        guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
        scope.canvas = self
        let at = convert(CGPoint.zero, to: nil)
        if boxGen != store.boxGen || at != boxAt || bounds.size != boxSize {
            boxGen = store.boxGen; boxAt = at; boxSize = bounds.size
            scope.uiBoxes = store.boxes.mapValues { convert($0, from: nil) }.filter { $0.value.intersects(bounds) }
        }
        let key = MapKey(v: scope.view, size: scope.size, gen: store.mapGen, layers: scope.layers, base: scope.basemap, home: store.home?.id,
                         apt: scope.apt?.id, center: store.S?.center, nm: store.S?.nm ?? 0, ui: scope.basemap.isEmpty && !scope.has("radar") ? 0 : Int(store.creditUp(scope)))
        if key != mapKey { mapKey = key; map.setNeedsDisplay() }
        let changed = store.updateWorld(scope)
        if changed || (!scope.worldPts.isEmpty && (dotView != scope.view || dotSize != scope.size)) {
            dotView = scope.view; dotSize = scope.size
            dots.setNeedsDisplay()
        }
        top.setNeedsDisplay()
    }

    // ---------------------------------------------------------------- pan and zoom
    private func panBy(_ dx: Double, _ dy: Double) {      // the map follows the finger
        if store.follow?.scope === scope { store.setFollow(nil) }
        if let rp = store.rp, rp.follow { rp.follow = false }
        shift(dx, dy)
    }
    private func shift(_ dx: Double, _ dy: Double) {
        let P = scope.proj
        if let q = P.unproj(P.w / 2 - dx, P.h / 2 - dy) { scope.view.lat = clamp(q.lat, -89, 89); scope.view.lon = q.lon }
        else {
            scope.view.lat = clamp(scope.view.lat + dy / P.k / D2R, -89, 89)
            scope.view.lon = wrap180(scope.view.lon - dx / P.k / D2R / max(0.1, P.cl))
        }
        store.viewChanged()
    }
    func zoom(at p: CGPoint, _ f: Double) {
        let before = scope.proj.unproj(p.x, p.y)
        scope.view.half = clamp(scope.view.half * f, HALF_MIN, HALF_GLOBE)
        let held = store.follow?.scope === scope || (store.rp?.follow == true && scope === store.main)
        if let before, scope.view.half < 2000, !held {
            let q = scope.proj(before)
            if q.z > 0 { shift(p.x - q.x, p.y - q.y) }
        }
        store.viewChanged()
    }
    @objc private func scrolled(_ r: UIPanGestureRecognizer) {
        store.touched = CACurrentMediaTime(); store.closeMenus()
        zoom(at: r.location(in: self), exp(clamp(-r.translation(in: self).y * 0.004, -0.25, 0.25)))
        r.setTranslation(.zero, in: self)
    }
    @objc private func hovered(_ r: UIHoverGestureRecognizer) {
        let p = r.location(in: self)
        store.hover = r.state == .began || r.state == .changed ? store.hitAircraft(scope, p.x, p.y, 16).first?.id : nil
    }

    // ---------------------------------------------------------------- touches
    private var fingers: [UITouch] = []
    private var start = CGPoint.zero, moved = false, hadRuler = false, single = false, measuring = false, hadPopup = false
    private var pinch: (d: Double, half: Double)?
    private var long: Timer?
    private var lastTap: (t: Double, p: CGPoint)?

    private func dist() -> Double {
        let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
        return max(1, hypot(a.x - b.x, a.y - b.y))
    }
    private func end(_ p: CGPoint) -> Measure.End? {
        if let a = store.hitAircraft(scope, p.x, p.y, 14).first { return .init(at: store.pos(a).at, id: a.id) }
        return scope.proj.unproj(p.x, p.y).map { .init(at: $0, id: nil) }
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        window?.endEditing(true)
        store.interacting = true; store.touched = CACurrentMediaTime()
        if fingers.isEmpty { hadPopup = store.popup != nil; store.closeMenus() }
        fingers += touches
        long?.invalidate()
        if fingers.count == 1 {
            start = fingers[0].location(in: self); moved = false; single = true; measuring = false; hadRuler = store.measure != nil
            long = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.single, !self.moved, self.fingers.count == 1, let e = self.end(self.start) else { return }
                    self.single = false; self.measuring = true
                    self.store.measure = Measure(scope: self.scope, a: e, b: .init(at: e.at, id: nil))
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
        } else if fingers.count == 2 {
            single = false; measuring = false
            pinch = (dist(), scope.view.half)
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        store.touched = CACurrentMediaTime()
        if fingers.count >= 2, let pinch {
            let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
            zoom(at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), pinch.half * pinch.d / dist() / scope.view.half)
            return
        }
        guard let f = fingers.first, touches.contains(f) else { return }
        let p = f.location(in: self), q = f.previousLocation(in: self)
        if measuring { if let e = end(p) { store.measure?.b = e }; return }
        guard single else { return }
        if !moved && hypot(p.x - start.x, p.y - start.y) > 6 { moved = true; long?.invalidate() }
        if moved { panBy(p.x - q.x, p.y - q.y) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: true) }
    private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
        let p = touches.first?.location(in: self) ?? start
        fingers.removeAll { touches.contains($0) }
        long?.invalidate()
        if fingers.count < 2 { pinch = nil }
        if !fingers.isEmpty { return }
        store.interacting = false
        if measuring {
            measuring = false
            if let m = store.measure, gc(m.a.at, m.b.at) < 1e-4 { store.measure = nil }
            return
        }
        let tapped = single && !moved && !cancelled
        single = false
        if !tapped { return }
        if hadRuler { store.measure = nil; return }        // a tap first clears the ruler
        tap(p)
    }
    private func tap(_ p: CGPoint) {
        let x = p.x, y = p.y, near = scope.view.half < 10, inWindow = convert(p, to: nil)
        let acs = store.hitAircraft(scope, x, y, 26)
        // a double tap on an aircraft opens its menu
        let t = CACurrentMediaTime(), double = lastTap.map { t - $0.t < 0.4 && hypot($0.p.x - x, $0.p.y - y) < 30 } ?? false
        lastTap = double ? nil : (t, p)
        if double && !acs.isEmpty { store.popup = Popup(at: inWindow, kind: .menu(acs), scope: scope); store.hover = acs.count == 1 ? acs[0].id : nil; return }
        let aps = near && !acs.isEmpty ? [] : store.hitAirports(scope, x, y, near ? 14 : 30)
        if aps.count + acs.count > 1 { store.popup = Popup(at: inWindow, kind: .pick(aps, acs), scope: scope); return }
        store.boatSel = nil
        if let a = aps.first { store.pickAirport(a, on: scope); return }
        if let a = acs.first { store.select(a.id); return }
        if let b = store.hitBoat(scope, x, y, 22) { store.boatSel = b.mmsi; return }
        if let w = store.hitWorld(scope, x, y, 10) { store.go(id: w.r.hex, at: w.p); return }
        if hadPopup { return }                             // a tap off a popup only closes it
        store.select(nil)
        if let c = store.hitCenter(scope, x, y) {
            store.centerHi = c
            store.popup = Popup(at: inWindow, kind: .center(c, store.centerCount(c)), scope: scope)
            return
        }
        store.centerHi = nil
        let wx = store.hitWx(scope, x, y, 20)
        if !wx.isEmpty { store.openWx(wx, inWindow, scope) }
    }
}

struct ScopeView: UIViewRepresentable {
    let scope: Scope
    func makeUIView(context: Context) -> ScopeCanvas { ScopeCanvas(scope) }
    func updateUIView(_ v: ScopeCanvas, context: Context) {}
}

/// One frame clock for every scope: 60 a second while the map is moving or a replay is playing, 30 otherwise.
@MainActor final class FrameClock: NSObject {
    static let shared = FrameClock()
    private var link: CADisplayLink?
    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func step(_ l: CADisplayLink) {
        let s = Store.shared
        let fast = s.interacting || l.timestamp - s.touched < 1 || s.rp?.playing == true
        let want: Float = fast ? 60 : 30
        if l.preferredFrameRateRange.preferred != want { l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: want, preferred: want) }
        s.frame()
    }
}
