import SwiftUI

/// The menu or weather text opened by a tap on the map, beside where it was tapped.
struct PopupView: View {
    let p: Popup
    let size: CGSize
    let insets: EdgeInsets
    @Environment(Store.self) private var store
    @State private var mine = CGSize.zero
    @State private var one: Aircraft?                     // picked from a menu of several

    var body: some View {
        let d: CGFloat = isMenu ? 6 : 8
        content
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { mine = $0 }
            .offset(x: max(insets.leading + 4, min(p.at.x + d, size.width - insets.trailing - mine.width - 4)),
                    y: max(insets.top + 4, min(p.at.y + d, size.height - insets.bottom - mine.height - 4)))
            .opacity(mine == .zero ? 0 : 1)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
    private var isMenu: Bool { switch p.kind { case .pick, .menu: true; default: false } }

    @ViewBuilder private var content: some View {
        switch p.kind {
        case .pick(let aps, let acs):
            let A = Array(aps.prefix(6)), C = Array(acs.prefix(10 - A.count))
            menu {
                ForEach(A) { a in Button { store.closePopup(); store.pickAirport(a, on: p.scope) } label: { tx(a.id, UI.fg) + tx("  " + a.name) }.buttonStyle(Row()) }
                if !A.isEmpty && !C.isEmpty { Rectangle().fill(UI.line).frame(height: 1) }
                ForEach(C) { a in Button { store.closePopup(); store.select(a.id) } label: { row(a) }.buttonStyle(Row()) }
                more(acs.count - C.count)
            }
        case .menu(let acs):
            if let a = one ?? (acs.count == 1 ? acs[0] : nil) {
                let on = store.follow?.id == a.id
                menu {
                    row(a).font(T.body).foregroundStyle(UI.fg2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).padding(.horizontal, 10)
                    Rectangle().fill(UI.line).frame(height: 1)
                    Button(on ? "Stop following" : "Follow") { store.closePopup(); store.setFollow(on ? nil : a.id, p.scope) }.buttonStyle(Row())
                    if store.sel != a.id { Button("Show info") { store.closePopup(); store.select(a.id) }.buttonStyle(Row()) }
                }
            } else {
                let C = Array(acs.prefix(10))
                menu {
                    ForEach(C) { a in Button { one = a; store.hover = a.id } label: { row(a) }.buttonStyle(Row()) }
                    more(acs.count - C.count)
                }
            }
        case .center(let c, let n):
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) { Text(c.id).foregroundStyle(Color(hex: 0x5ac8fa)); Text((c.oceanic ? "Oceanic " : "") + "Center airspace") }
                Text("\(commas(Double(n))) aircraft in it").foregroundStyle(UI.fg)
            }.font(T.body).foregroundStyle(UI.fg2).padding(.vertical, 9).padding(.horizontal, 10).floating(6, UI.panel)
        case .wx(let items):
            FitScroll(most: size.height * 0.6) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                        if i > 0 { Rectangle().fill(UI.line).frame(height: 1) }
                        wx(it).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).padding(.horizontal, 10)
                    }
                }.padding(.vertical, 2)
            }
            .font(T.body).foregroundStyle(UI.fg2)
            .frame(width: min(460, size.width - insets.leading - insets.trailing - 8)).floating(6, UI.panel)
        }
    }
    private func menu<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { c() }
            .frame(minWidth: 180, maxWidth: 320).fixedSize(horizontal: true, vertical: true)
            .padding(.vertical, 3).floating(6, UI.panel)
    }
    private func row(_ a: Aircraft) -> Text {
        tx(a.cs.isEmpty ? a.id : a.cs, UI.green) + tx("  " + [a.type, a.ground ? "GND" : a3(a.alt)].filter { !$0.isEmpty }.joined(separator: " "))
    }
    @ViewBuilder private func more(_ n: Int) -> some View {
        if n > 0 { Text("+\(n) more: zoom in").font(T.body).foregroundStyle(UI.dim).padding(.vertical, 6).padding(.horizontal, 10) }
    }
    @ViewBuilder private func wx(_ it: WxItem) -> some View {
        switch it {
        case .pirep(let x):
            let ago = ((now() - x.ts) / 60).rounded()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(["AIREP", "PIREP", "Urgent PIREP"][clamp(x.kind, 0, 2)]).foregroundStyle(Color(hex: PIREP_COL[clamp(x.kind, 0, 2)]))
                    if x.fl >= 0 { Text("FL" + pad(x.fl, 3)) }
                    Spacer(minLength: 8)
                    Text((ago < 90 ? "\(Int(ago)) min" : fix(ago / 60, 1) + " h") + " ago").foregroundStyle(UI.dim)
                }
                if !x.turb.isEmpty { Text("Turbulence " + x.turb).foregroundStyle(UI.fg) }
                if !x.ice.isEmpty { Text("Icing " + x.ice).foregroundStyle(UI.fg) }
                raw(x.raw)
            }
        case .area(let a):
            let name = ["SIGMET ", "G-AIRMET ", "CWA "].first { a.name.hasPrefix($0) }.map { String(a.name.dropFirst($0.count)) } ?? a.name
            let until = wxTime(a.to)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(a.kindName).foregroundStyle(Color(hex: wxCol(a)))
                    Text(name)
                    Spacer(minLength: 8)
                    Text(a.from > now() ? "\(wxTime(a.from))–\(until.isEmpty ? "UFN" : until)" : until.isEmpty ? "" : "until " + until)
                        .foregroundStyle(UI.dim).lineLimit(1).fixedSize()
                }
                Text([a.hz, a.alt].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(UI.fg)
                if !a.text.isEmpty { raw(a.text) }
            }
        }
    }
    private func raw(_ s: String) -> some View {
        Text(s).font(T.caption).foregroundStyle(UI.dim).padding(.top, 2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// A tap here closes the popup on the map (and a split scope's airport picker), as well as doing what it does.
private struct ClosesPopup: ViewModifier {
    let picker: Bool
    @Environment(Store.self) private var store
    func body(content: Content) -> some View {
        content.simultaneousGesture(TapGesture().onEnded {
            store.closePopup()
            if picker { for s in store.scopes where s.aptOpen { s.aptOpen = false } }
        })
    }
}
extension View { func closesPopup(picker: Bool = true) -> some View { modifier(ClosesPopup(picker: picker)) } }
