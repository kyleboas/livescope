import SwiftUI

/// A scope and the controls over it.
struct Tile: View {
    let scope: Scope
    let insets: EdgeInsets                                // how much of the screen's edges it has to keep clear of
    let top: CGFloat                                      // where the header ends over it
    let size: CGSize
    let narrow: Bool
    @Environment(Store.self) private var store

    var menus = false                                     // only what opens over it, which goes over the filter buttons too

    @State private var keys: CGFloat = .infinity         // where the keyboard starts, and where the scope ends, down the screen
    @State private var bottom: CGFloat = 0

    private var low: CGFloat { store.small ? max(6, insets.bottom) : max(8, insets.bottom) }
    private var left: CGFloat { max(8, insets.leading) }

    var body: some View {
        if menus { opened } else { scopeAndBar }
    }
    private var opened: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.allowsHitTesting(false)
            if scope.layersOpen {
                LayersPanel(scope: scope, most: size.height - top - low - 52)
                    .padding(.leading, left).padding(.bottom, low + (store.small ? 40 : 30))
            }
            if scope.aptOpen {
                AptPicker(scope: scope).frame(width: min(300, size.width - 16))
                    .padding(.leading, left).padding(.bottom, max(low + (store.small ? 40 : 30), bottom - keys + 8))
            }
        }
        .frame(width: size.width, height: size.height)
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxY }) { bottom = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            if let f = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect { withAnimation(.easeOut(duration: 0.25)) { keys = f.minY } }
        }
    }
    private var scopeAndBar: some View {
        ZStack(alignment: .bottomLeading) {
            ScopeView(scope: scope)
            ViewThatFits(in: .horizontal) { bar; ScrollView(.horizontal, showsIndicators: false) { bar } }
                .frame(maxWidth: size.width - left - 8, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .closesPopup(picker: false).padding(.leading, left).padding(.bottom, low)
            if let f = store.follow, f.scope === scope {
                Button { store.setFollow(nil) } label: {
                    (tx("Following ", UI.orange) + tx(f.cs, UI.fg) + tx(" ✕", UI.orange)).font(T.caption)
                        .padding(.vertical, 5).padding(.horizontal, 10)
                        .background(Color(hex: 0x1c1c1e, 0.92), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(UI.orange, lineWidth: 1))
                }
                .buttonStyle(.plain).uiBox("follow").accessibilityLabel("Stop following \(f.cs)")
                .frame(maxWidth: .infinity).padding(.bottom, low + (narrow && store.layout == .one ? 76 : 40))
            }
        }
        .frame(width: size.width, height: size.height).clipped()
    }

    private var style: Bare { Bare(size: store.small ? 13 : 12, v: store.small ? 8 : 4, h: store.small ? 9 : 6, col: UI.off, lit: UI.lit) }
    private func lit(_ on: Bool) -> Bare { var s = style; s.on = on; return s }
    private func box(_ k: String) -> String { "views\(scope.n)-\(k)" }
    private var bar: some View {
        HStack(spacing: 0) {
            if scope.n == 0 {
                Button { store.layout = Layout.allCases[(Layout.allCases.firstIndex(of: store.layout)! + 1) % 3] } label: {
                    Icon(name: store.layout == .one ? .one : store.layout == .big ? .big : .even)
                }.buttonStyle(style).uiBox(box("layout")).accessibilityLabel("Scope layout").accessibilityIdentifier("layout")
            }
            Button { scope.layersOpen.toggle(); scope.aptOpen = false } label: { Icon(name: .layers) }
                .buttonStyle(lit(scope.layersOpen)).uiBox(box("layers")).accessibilityLabel("Layers").accessibilityIdentifier("layers\(scope.n)")
            if scope.n > 0 {
                Button { scope.aptOpen.toggle(); scope.layersOpen = false } label: { Text(((scope.apt ?? store.home)?.id ?? "APT") + " ▾") }
                    .buttonStyle(Bare(on: scope.apt != nil, size: store.small ? 13 : 12, v: store.small ? 5 : 3, h: 7, col: UI.lit))
                    .padding(.horizontal, 4).uiBox(box("apt")).accessibilityLabel("This scope's airport")
            }
            Button(scope.basemap == "sat" ? "Sat" : "Map") { store.nextBasemap(scope) }
                .buttonStyle(lit(!scope.basemap.isEmpty)).uiBox(box("map")).accessibilityIdentifier("map\(scope.n)")
            ForEach([("GND", 0.8), ("FLD", 3), ("APP", 40), ("CTR", 250)], id: \.0) { t, v in
                Button(t) { store.setView(scope, half: v) }.buttonStyle(style).uiBox(box(t))
            }
            Button("Globe") { store.setView(scope, half: R_NM * 1.05, globe: true) }.buttonStyle(style).uiBox(box("globe"))
        }
    }
}

/// ALL, arrivals, departures, and what the aircraft they leave out look like.
struct FilterBar: View {
    @Environment(Store.self) private var store
    var body: some View {
        HStack(spacing: 0) {
            ForEach([("All", Flt.all), ("Arr", .arr), ("Dep", .dep), ("Arr+Dep", .both)], id: \.0) { t, f in
                Button(t) { store.setFlt(f) }.buttonStyle(style(store.flt == f, store.home != nil)).disabled(store.home == nil).uiBox("flt-" + t)
            }
            Button(store.oth.others) { store.nextOth() }.buttonStyle(style(false, store.fltOn)).disabled(!store.fltOn)
                .padding(.leading, 6).uiBox("flt-oth")
        }
    }
    private func style(_ on: Bool, _ live: Bool) -> Bare {
        Bare(on: on && live, size: store.small ? 13 : 12, v: store.small ? 8 : 4, h: store.small ? 7 : 6, col: live ? UI.off : Color(hex: 0x2e2e2e), lit: UI.lit)
    }
}

struct Check: View {
    let on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 2.5).fill(on ? Color(hex: 0x8e8e93) : Color(hex: 0x3b3b3b)).frame(width: 13, height: 13)
            .overlay {
                if on { Path { p in p.addLines([CGPoint(x: 3, y: 6.8), CGPoint(x: 5.5, y: 9.3), CGPoint(x: 10, y: 3.8)]) }.stroke(.black, lineWidth: 1.8) }
                else { RoundedRectangle(cornerRadius: 2.5).stroke(Color(hex: 0x858585), lineWidth: 1) }
            }
    }
}

struct LayersPanel: View {
    let scope: Scope
    let most: CGFloat
    @Environment(Store.self) private var store
    private var big: Bool { store.small }
    private var px: CGFloat { big ? 15 : 13 }
    var body: some View {
        FitScroll(most: max(80, most - 12)) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(LAYERS.enumerated()), id: \.offset) { i, l in row(l, first: i == 0) }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.vertical, 6).floating()
    }
    @ViewBuilder private func row(_ l: LayerItem, first: Bool) -> some View {
        let side: CGFloat = big ? 16 : 14
        if l.key == "#" {
            Text(l.title).font(T.small).foregroundStyle(UI.dim)
                .padding(.top, first ? 3 : big ? 11 : 9).padding(.bottom, 3).padding(.horizontal, side)
        } else if l.key == "othop" {
            HStack(spacing: 0) {
                Text(l.title).foregroundStyle(UI.fg2)
                Spacer(minLength: 10)
                stepper("\(store.othPct)%", "Opacity", { store.setOthPct(store.othPct + $0 * 10) }, { store.setOthPct(50) })
            }.font(T.font(px)).padding(.leading, side).padding(.trailing, 8).padding(.vertical, 3)
        } else {
            let sub = !l.up.isEmpty, live = !sub || l.up.split(separator: " ").contains { scope.has(String($0)) }, on = scope.has(l.key)
            HStack(spacing: 0) {
                Button { store.setLayer(scope, l.key, !on) } label: {
                    HStack(spacing: 9) { Check(on: on); Text(l.title).foregroundStyle(sub ? UI.dim : UI.fg2); Spacer(minLength: 0) }
                        .font(T.font(px)).padding(.vertical, big ? 8 : 5).padding(.leading, sub ? (big ? 40 : 36) : side).padding(.trailing, side)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                if l.key == "tags" {
                    stepper(g(store.tagSize), "Tag text size", { store.setTagPx(Int(store.tagSize) + $0) }, { store.setTagPx(nil) }).padding(.trailing, 8)
                }
            }.opacity(live ? 1 : 0.45)
        }
    }
    private func stepper(_ v: String, _ name: String, _ step: @escaping (Int) -> Void, _ reset: @escaping () -> Void) -> some View {
        let b = Bare(size: px, v: big ? 6 : 3, h: big ? 10 : 7)
        return HStack(spacing: 0) {
            Button("−") { step(-1) }.buttonStyle(b).accessibilityLabel("\(name): less")
            Button { reset() } label: { Text(v).font(T.font(px)).foregroundStyle(UI.fg).frame(minWidth: px * 1.3) }
                .buttonStyle(.plain).accessibilityLabel("\(name) \(v): back to the default")
            Button("+") { step(1) }.buttonStyle(b).accessibilityLabel("\(name): more")
        }
    }
}

/// A split scope's airport: it follows the airport picked until it's given one of its own here.
private struct AptPicker: View {
    let scope: Scope
    @Environment(Store.self) private var store
    @State private var q = ""
    @State private var list: [Airport] = []
    @State private var searched = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            TextField("", text: $q, prompt: Text("Airport for this scope...").foregroundColor(Color(hex: 0x757575)))
                .font(T.body).foregroundStyle(UI.fg).textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go)
                .focused($focus).onSubmit { if let a = list.first { choose(a) } else if scope.apt != nil && q.isEmpty { choose(nil) } }
                .padding(.vertical, 8).padding(.horizontal, 10)
            Rectangle().fill(UI.line).frame(height: 1)
            FitScroll(most: 200) {
                VStack(spacing: 0) {
                    ForEach(list) { a in Button { choose(a) } label: { airportRow(a) }.buttonStyle(Row(v: 7)) }
                    if scope.apt != nil {
                        Button { choose(nil) } label: { tx("Follow", UI.fg).bold() + tx(" the airport picked" + (store.home.map { " (\($0.id))" } ?? "")) }.buttonStyle(Row(v: 7))
                    } else if searched && list.isEmpty {
                        Text("Nothing found").font(T.body).foregroundStyle(UI.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).padding(.horizontal, 10)
                    }
                }
            }
        }
        .floating(8, UI.panel)
        .onAppear { focus = true }
        .task(id: q) {
            let v = q.trimmingCharacters(in: .whitespaces)
            if v.isEmpty { list = []; searched = false; return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let got = try? await store.searchAirports(v), !Task.isCancelled else { return }
            let n = norm(v)
            list = got.filter { norm($0.id) == n || norm($0.iata) == n } + got.filter { norm($0.id) != n && norm($0.iata) != n }
            searched = true
        }
    }
    private func choose(_ a: Airport?) { scope.aptOpen = false; store.setApt(scope, a) }
}
