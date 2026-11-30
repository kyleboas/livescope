import SwiftUI

/// Over the top of the map: the clock, search, the altitude filter, the picked airport, and the panels' buttons.
struct Header: View {
    let width: CGFloat
    let insets: EdgeInsets
    @Environment(Store.self) private var store
    @FocusState private var searching: Bool
    private var narrow: Bool { width <= 480 }
    private var compact: Bool { store.small || width <= 560 }   // the panels' buttons and the altitude filter go in the menu, to leave room

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row.zIndex(1)
            if compact && store.altSet {                  // a limit that's set can't be missed
                Button { store.menu = .altitude } label: { Text("Altitude " + store.altSummary) }
                    .buttonStyle(Bare(on: !store.altOff, v: 2, h: 0)).uiBox("hd-alt").accessibilityLabel("Altitude filter: \(store.altSummary)")
            }
        }
        .font(T.body).textShadow()
        .padding(.top, insets.top + (store.small ? 3 : 4)).padding(.bottom, store.small ? 10 : 12)
        .padding(.leading, max(compact ? 12 : 10, insets.leading)).padding(.trailing, max(compact ? 12 : 10, insets.trailing))
        .background {
            LinearGradient(stops: [.init(color: .black.opacity(0.87), location: 0), .init(color: .black.opacity(0.53), location: 0.6), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
        }
    }
    private var row: some View {
        HStack(spacing: compact ? 12 : 6) {
            TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { tl in
                Text(store.rp.map { UTC($0.shown).hms + "Z" } ?? UTC(tl.date.timeIntervalSince1970).hms + "Z")
                    .font(T.font(narrow ? 13 : 15, .semibold)).foregroundStyle(UI.fg).fixedSize()
            }
            .padding(.trailing, compact ? 0 : 4).uiBox("hd-clock")
            SearchBox(width: width, height: compact ? 36 : 30, focus: $searching)
                .frame(minWidth: compact ? nil : 200, maxWidth: width <= 560 ? .infinity : compact ? 320 : 200).zIndex(1)
            if !compact { AltFilter() }
            if !compact || store.home != nil || store.sel != nil {
                Button(store.home?.id ?? "Info") { store.info() }
                    .buttonStyle(Bare(on: store.infoOn, h: 7))
                    .disabled(store.home == nil && store.sel == nil)
                    .opacity(store.home == nil && store.sel == nil ? 0 : 1)
                    .uiBox("hd-apt").accessibilityLabel(store.home.map { "\($0.id) information" } ?? "Information")
            }
            if !compact {                  // (an iPad upright beside the side panel has no room for them)
                if let (t, cat) = metar {
                    Text(t).font(T.caption).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(cat == "IFR" ? Color(hex: 0xff6b6b) : cat == "LIFR" ? Color(hex: 0xe07ae0) : UI.fg2)
                        .layoutPriority(1).uiBox("hd-metar")
                }
                Text(store.status).foregroundStyle(store.status.hasPrefix("feed down") ? UI.bad : UI.dim).lineLimit(1)
                    .layoutPriority(store.status.hasPrefix("feed down") ? 2 : 0).uiBox("hd-status")
            }
            if width > 560 { Spacer(minLength: 0) }
            if compact { menu } else { buttons }
        }
    }
    @ViewBuilder private var buttons: some View {
        Button("Board") { store.toggleBoard() }.buttonStyle(Bare(on: store.boardShown)).uiBox("hd-board")
        Button { store.tlShown.toggle() } label: { Icon(name: .clock) }
            .buttonStyle(Bare(on: store.rp != nil, lit: UI.orange)).uiBox("hd-tl").accessibilityLabel("Timelapses")
        Button { play() } label: { Icon(name: .play) }
            .buttonStyle(Bare()).disabled(!store.canPlay).opacity(store.canPlay ? 1 : 0.35)
            .uiBox("hd-play").accessibilityLabel("Play this traffic in playscope")
    }
    private var menu: some View {
        Button { store.menu = .main } label: {
            Icon(name: .menu, size: 20).foregroundStyle(store.rp != nil ? UI.orange : UI.fg)
                .frame(width: 28, height: 36, alignment: .trailing).contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain).uiBox("hd-menu").accessibilityLabel("Menu")
    }
    private func play() { Task { if let u = await store.playURL() { store.link = WebLink(url: u) } } }
    private var metar: (String, String)? {
        guard let h = store.home, let d = store.atis[h.id], !d.metar.isEmpty else { return nil }
        var w = d.metar.split(separator: " ")
        if w.first == "METAR" || w.first == "SPECI" { w.removeFirst() }
        if w.first.map(String.init) == h.id { w.removeFirst() }
        return (w.joined(separator: " "), d.cat)
    }
}

/// The altitude filter: hundreds of feet, feet or a flight level. ALT turns it off and on, keeping the boxes.
private struct AltFilter: View {
    @Environment(Store.self) private var store
    @FocusState private var focus: Int?
    var body: some View {
        @Bindable var store = store
        let set = store.altSet, on = set && !store.altOff, off = set && store.altOff
        HStack(spacing: 1) {
            Button("Alt") {
                if !set { focus = 0; return }
                store.altOff.toggle(); store.setAltFilter()
            }.buttonStyle(Bare(on: on, size: 12, h: 2)).accessibilityLabel("Altitude filter")
            box($store.altLoText, "min", 0, on, off)
            Text("-").font(T.caption).foregroundStyle(on ? UI.fg : UI.dim)
            box($store.altHiText, "max", 1, on, off)
            if set {
                Button { store.nextAltOth() } label: { Text(store.altOth.altText).strikethrough(off) }
                    .buttonStyle(Bare(on: on, size: 12, h: 3)).accessibilityLabel("Aircraft outside the altitudes: \(store.altOth.altText)")
            }
        }
        .fixedSize().uiBox("hd-alt")
    }
    private func box(_ t: Binding<String>, _ hint: String, _ n: Int, _ on: Bool, _ off: Bool) -> some View {
        TextField("", text: t, prompt: Text(hint).foregroundColor(UI.dim))
            .font(T.body).strikethrough(off).foregroundStyle(on ? UI.fg : UI.dim).multilineTextAlignment(.center)
            .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.characters).autocorrectionDisabled()
            .focused($focus, equals: n).submitLabel(.done).onSubmit { focus = nil }
            .frame(width: T.digit * 4.5).padding(.vertical, 5)
            .background(focus == n ? UI.alt : .clear, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel(hint == "min" ? "Lowest altitude" : "Highest altitude")
    }
}

/// Airports by code or name, and aircraft by callsign, tail number or hex code.
private struct SearchBox: View {
    let width: CGFloat, height: CGFloat
    @Environment(Store.self) private var store
    @State private var q = ""
    @State private var hits: [Store.Hit]?
    @State private var x: CGFloat = 0
    var focus: FocusState<Bool>.Binding
    var body: some View {
        HStack(spacing: 5) {
            Icon(name: .search, size: 13).foregroundStyle(focus.wrappedValue ? UI.fg : UI.fg2)
            TextField("", text: $q, prompt: Text("Search").foregroundColor(UI.fg2))
                .font(height > 30 ? T.value : T.body).foregroundStyle(UI.fg)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go)
                .focused(focus).onSubmit { if let h = hits?.first { pick(h) } }
                .accessibilityIdentifier("search").accessibilityLabel("Search airports and aircraft")
        }
            .frame(height: height).padding(.horizontal, height > 30 ? 10 : 7)
            .contentShape(Rectangle()).onTapGesture { focus.wrappedValue = true }
            .uiBox("hd-q")
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { x = $0.minX }
            .task(id: q) {
                let v = q.trimmingCharacters(in: .whitespaces)
                if v.isEmpty { hits = nil; return }
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
                let got = await store.search(v)
                if !Task.isCancelled { hits = got }
            }
            .overlay(alignment: .topLeading) {
                if focus.wrappedValue, let hits {
                    let w = min(340, width * 0.9)
                    FitScroll(most: 300) {
                        VStack(spacing: 0) {
                            if hits.isEmpty { Text("Nothing found").font(T.body).foregroundStyle(UI.fg2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).padding(.horizontal, 10) }
                            ForEach(Array(hits.enumerated()), id: \.element.id) { i, h in
                                Button { pick(h) } label: { hitText(h) }.buttonStyle(Row()).background(i == 0 ? UI.soft : .clear)
                            }
                        }
                    }
                    .frame(width: w).background(UI.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
                    .offset(x: min(0, width - 8 - w - x), y: height + 4)
                }
            }
    }
    private func hitText(_ h: Store.Hit) -> Text {
        switch h {
        case .airport(let a): airportRow(a)
        case .aircraft(let a):
            tx(a.cs.isEmpty ? a.reg.isEmpty ? a.id.uppercased() : a.reg : a.cs, UI.fg).bold() +
            tx(" " + [a.reg == a.cs ? "" : a.reg, a.type, a.ground ? "ground" : "FL" + a3(a.alt)].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
    private func pick(_ h: Store.Hit) {
        q = ""; hits = nil; focus.wrappedValue = false
        switch h {
        case .airport(let a): store.setHome(a, fly: true, half: a.kind == "S" || a.kind == "W" ? 10 : 40)
        case .aircraft(let a): store.go(id: a.id, at: a.at)
        }
    }
}
func airportRow(_ a: Airport) -> Text {
    tx(a.id, UI.fg).bold() + tx(" " + (a.iata.isEmpty ? "" : a.iata + " · ") + a.name + (a.city.isEmpty ? "" : ", " + a.city) + " " + a.country)
}
