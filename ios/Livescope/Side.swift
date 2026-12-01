import SwiftUI

/// The side panel (a sheet or drawer on phones): the aircraft's or airport's card, or the board in its place, and a
/// replayed flight's profile.
struct SidePanel: View {
    let most: CGFloat                                     // as tall as it may be
    var under: CGFloat = 0                                // and the home indicator's room below, which it scrolls behind
    @Environment(Store.self) private var store

    var body: some View {
        let fh = store.prefGen >= 0 && store.pref("prof") ? store.rp.flatMap { r in r.fh.map { (r, $0) } } : nil
        let room = max(80, most - (fh == nil ? 0 : 237))
        let under = fh == nil ? under : 0
        VStack(spacing: 0) {
            if store.boardShown {
                BoardView(most: room, under: under)
            } else {
                ScrollViewReader { sc in
                    FitScroll(most: room + under) { Card(sc: sc).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, under) }
                }.background(UI.card)
                if under == 0 { Rectangle().fill(UI.line).frame(height: 1) }
            }
            if let (rp, f) = fh { Profile(rp: rp, fh: f).frame(height: 236); Rectangle().fill(UI.line).frame(height: 1) }
        }
        .padding(.bottom, self.under - under)
        .font(T.body).foregroundStyle(UI.fg2).tint(UI.link)
        .environment(\.openURL, OpenURLAction { u in
            if u.host()?.hasSuffix("liveatc.net") == true { return .systemAction }      // in Safari, so it plays on back in the app
            if u.scheme == "https" || u.scheme == "http" { store.link = WebLink(url: u) }
            return .handled
        })
    }
}

/// A link within text.
func lk(_ s: String, _ url: String) -> Text {
    guard let u = URL(string: url) else { return Text(verbatim: s) }
    var a = AttributedString(s.replacingOccurrences(of: " ↗", with: "\u{a0}↗"))
    a.link = u; a.foregroundColor = UI.link
    return Text(a)
}
func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? "" }

/// Puts its views one after another, wrapping as text does.
struct Wrap: SwiftUI.Layout {
    var h: CGFloat = 3, v: CGFloat = 4
    private func rows(_ w: CGFloat, _ subs: LayoutSubviews) -> (at: [CGPoint], sizes: [CGSize], size: CGSize) {
        var at: [CGPoint] = [], sizes: [CGSize] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, wide: CGFloat = 0
        for s in subs {
            var sz = s.sizeThatFits(.unspecified)
            if sz.width > w { sz = s.sizeThatFits(ProposedViewSize(width: w, height: nil)) }
            if x > 0 && x + sz.width > w { x = 0; y += row + v; row = 0 }
            at.append(CGPoint(x: x, y: y)); sizes.append(sz)
            x += sz.width + h; row = max(row, sz.height); wide = max(wide, x - h)
        }
        return (at, sizes, CGSize(width: wide, height: y + row))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let r = rows(b.width, subviews)
        for (i, s) in subviews.enumerated() {
            s.place(at: CGPoint(x: b.minX + r.at[i].x, y: b.minY + r.at[i].y), proposal: ProposedViewSize(r.sizes[i]))
        }
    }
}

/// The top of the side panel: what it's about, and × to close it.
struct PanelHead: View {
    let title: String, sub: String
    var size: CGFloat = 22
    var note = ""                                         // beside the title
    var back: (() -> Void)? = nil
    var board: (() -> Void)? = nil
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let back { button(.left, 20, UI.fg, "All airports", back) }
            VStack(alignment: .leading, spacing: 1) {
                (tx(title, UI.fg).font(T.font(size, .semibold)) + tx(note.isEmpty ? "" : "  " + note, UI.dim).font(T.body))
                    .lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                if !sub.isEmpty { Text(sub).font(T.body).foregroundStyle(UI.dim).flows() }
            }.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            if let board {
                Button(action: board) {
                    HStack(spacing: 4) { Text("Board").font(T.font(15, .semibold)); Icon(name: .right, size: 14) }
                        .foregroundStyle(UI.link).padding(.horizontal, 8).frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Departures and arrivals board")
            }
            button(.x, 18, UI.dim, "Close", close)
        }
        .padding(.leading, back == nil ? 20 : 4).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 8)
    }
    private func button(_ icon: Icon.Name, _ size: CGFloat, _ col: Color, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Icon(name: icon, size: size).foregroundStyle(col).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(name)
    }
}
/// Tabs, the open one underlined.
struct Tabs: View {
    let names: [String]
    let on: String
    let pick: (String) -> Void
    var body: some View {
        HStack(spacing: 20) {
            ForEach(names, id: \.self) { n in
                Button { pick(n) } label: {
                    Text(n).font(T.font(14, .semibold)).foregroundStyle(n == on ? UI.fg : UI.dim).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minHeight: 38)
                        .overlay(alignment: .bottom) { if n == on { Rectangle().fill(UI.fg).frame(height: 2) } }
                        .contentShape(Rectangle().inset(by: -8))
                }.buttonStyle(.plain).accessibilityAddTraits(n == on ? .isSelected : [])
            }
        }
        .padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1) }
        .background(UI.card)
    }
}
/// A card's tabs and the open one's contents. The tabs stay at the top as the rest scrolls.
private struct Tabbed<C: View>: View {
    let names: [String]
    let on: String
    let sc: ScrollViewProxy
    let pick: (String) -> Void
    @ViewBuilder let content: C
    @State private var stuck = false
    var body: some View {
        Color.clear.frame(height: 0).id("tabs").onGeometryChange(for: Bool.self, of: { $0.frame(in: .scrollView).minY < -1 }) { stuck = $0 }
        Tabs(names: names, on: on) { n in
            pick(n)
            if stuck { DispatchQueue.main.async { sc.scrollTo("tabs", anchor: .top) } }      // each starts at its top
        }
        .visualEffect { c, g in c.offset(y: max(0, -g.frame(in: .scrollView).minY)) }
        .zIndex(1)
        VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
    }
}
/// A heading within a tab.
private struct Head: View {
    let s: String
    init(_ s: String) { self.s = s }
    var body: some View {
        Text(s).font(T.small).foregroundStyle(UI.dim).padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
    }
}
/// A row: a title, perhaps a line under it, and its value or where it goes on the right.
private struct Line<V: View>: View {
    let title: String
    var sub = ""
    var col = UI.fg
    @ViewBuilder let value: V
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(T.row).foregroundStyle(col)
                if !sub.isEmpty { Text(sub).font(T.body).foregroundStyle(UI.dim) }
            }.flows().frame(maxWidth: .infinity, alignment: .leading)
            value.font(T.value).foregroundStyle(UI.fg2)
        }
        .padding(.horizontal, 20).padding(.vertical, 5).frame(minHeight: 44).contentShape(Rectangle())
    }
}
private struct LineStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.background(.white.opacity(c.isPressed ? 0.08 : 0)) }
}
private struct Go: View {                                 // a row that opens a web page
    let title: String, url: String
    @Environment(\.openURL) private var open
    var body: some View {
        Button { if let u = URL(string: url) { open(u) } } label: { Line(title: title, col: UI.link) { Text("↗").foregroundStyle(UI.dim) } }
            .buttonStyle(LineStyle()).accessibilityLabel(title)
    }
}
extension View {
    /// Text of any length, over as many lines as it needs.
    func flows() -> some View { fixedSize(horizontal: false, vertical: true) }
}

private struct Card: View {
    let sc: ScrollViewProxy
    @Environment(Store.self) private var store
    var body: some View {
        let _ = store.tick
        VStack(alignment: .leading, spacing: 0) {
            if let a = store.selected { AircraftCard(a: a, sc: sc).id(a.id) }
            else if let h = store.home, !store.homeCardShut { AirportCard(h: h, sc: sc).id(h.id) }
        }.lineSpacing(3)
    }
}

// ---------------------------------------------------------------- an aircraft
private struct AircraftCard: View {
    let a: Aircraft
    let sc: ScrollViewProxy
    @Environment(Store.self) private var store
    @AppStorage("acTab") private var tab = "Flight"

    var body: some View {
        let _ = store.tick
        let names = tabs, on = names.contains(tab) ? tab : names[0]
        PanelHead(title: a.cs, sub: [a.type, a.reg].filter { !$0.isEmpty }.joined(separator: " · ")) { store.closeCard() }
        HStack(alignment: .top, spacing: 10) {
            stat(a.ground ? "Ground" : fhAlt(a.alt), "Altitude")
            stat(a.ground ? "–" : (a.vs > 0 ? "+" : "") + g(a.vs) + " fpm", "Vertical")
            stat(g(a.gs) + " kt", "Speed")
            stat(pad(Int(a.hdg.rounded()), 3) + "°", "True track")
        }.padding(.horizontal, 20).padding(.bottom, 4)
        notes
        if names.count > 1 {
            Tabbed(names: names, on: on, sc: sc, pick: { tab = $0 }) {
                switch on {
                case "History": Flights(a: a)
                case "Details":
                    links
                    if store.rp == nil {
                        Details(a: a)
                        if !a.hex.hasPrefix("~") { Acars(a: a) }
                    }
                default: flight
                }
            }
        } else { VStack(alignment: .leading, spacing: 0) { flight }.padding(.bottom, 16) }
    }
    private var tabs: [String] {
        if a.hex.isEmpty { return ["Flight"] }
        let past = a.hex.count == 6 && a.hex.allSatisfy(\.isHexDigit) && (store.rp == nil || (store.rp!.fh != nil && store.history?.id == a.id))
        return past ? ["Flight", "History", "Details"] : ["Flight", "Details"]
    }
    private func stat(_ v: String, _ name: String) -> some View {
        let p = v.split(separator: " ", maxSplits: 1).map(String.init)
        return VStack(alignment: .leading, spacing: 1) {
            (tx(p[0], UI.fg).font(T.font(20, .semibold)) + tx(p.count > 1 ? " " + p[1] : "", UI.fg2).font(T.caption))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(name).font(T.caption).foregroundStyle(UI.dim).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    @ViewBuilder private var notes: some View {
        let f = store.home == nil ? nil : store.flow(a), coast = store.coasting(a)
        if !a.emer.isEmpty || coast || f == .arr || f == .dep {
            VStack(alignment: .leading, spacing: 3) {
                if !a.emer.isEmpty { Text(a.emer).font(T.label).foregroundStyle(UI.bad) }
                if coast { Text("Coasting: no position for \(Int((now() - a.ts).rounded())) s, carried on at its last track and speed") }
                if let h = store.home, f == .arr || f == .dep { Text((f == .arr ? "An arrival to " : "A departure from ") + h.id) }
            }.foregroundStyle(UI.dim).flows().padding(.horizontal, 20).padding(.bottom, 8)
        }
    }
    @ViewBuilder private var flight: some View {
        let p = store.pos(a).at
        if let p = store.plan, p.id == a.id, !p.dep.isEmpty {
            route(p.dep, p.arr.isEmpty ? "????" : p.arr, "Filed flight plan")
            if !p.route.isEmpty { Text(p.route).textSelection(.enabled).flows().padding(.horizontal, 20).padding(.top, 8) }
        } else if let r = store.route(a) {
            route(r.from, r.to, (r.filed ? "Filed flight plan" : "Scheduled route") + (store.routeFits(a, r) ? "" : ", but it doesn't fit where it is"))
        }
        if store.rp == nil, let d = store.detail, d.id == a.id { Photo(p: obj(d.j["photo"])) }
        VStack(spacing: 0) {
            Line(title: "Squawk") { Text(a.sq.isEmpty ? "----" : a.sq) }
            Line(title: "Position") { Text("\(fix(p.lat, 3)), \(fix(p.lon, 3))") }
        }.padding(.top, 8)
    }
    private func route(_ from: String, _ to: String, _ how: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(from)
                Rectangle().fill(.white.opacity(0.2)).frame(height: 1)
                Text(to)
            }.font(T.font(20, .semibold)).foregroundStyle(UI.fg).lineLimit(1)
                .accessibilityElement(children: .ignore).accessibilityLabel("\(from) to \(to)")
            Text(how).foregroundStyle(UI.dim).flows()
        }.padding(.horizontal, 20).padding(.top, 16)
    }
    @ViewBuilder private var links: some View {
        let h = esc(a.hex)
        Go(title: "adsb.lol", url: "https://adsb.lol/?icao=" + h).padding(.top, 4)
        Go(title: "ADS-B Exchange", url: "https://globe.adsbexchange.com/?icao=" + h)
        if !a.reg.isEmpty { Go(title: "FlightAware", url: "https://www.flightaware.com/resources/registration/" + esc(a.reg)) }
    }
}

/// Its photo, from planespotters.net: whole, with the photographer's name, and a link to its page there.
private struct Photo: View {
    let p: Obj
    @Environment(\.openURL) private var open
    var body: some View {
        if let src = URL(string: str(p["src"])), src.scheme == "https" {
            Button { if let u = URL(string: str(p["link"])), u.scheme == "https" { open(u) } } label: {
                VStack(alignment: .leading, spacing: 6) {
                    AsyncImage(url: src) { im in im.resizable().scaledToFit() } placeholder: { UI.alt.aspectRatio(1.5, contentMode: .fit) }
                        .frame(maxWidth: 420, alignment: .leading).clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("© \(str(p["by"]).isEmpty ? "unknown" : str(p["by"])) · planespotters.net ↗").font(T.small).foregroundStyle(UI.dim)
                }
            }.buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 14)
        }
    }
}

private struct Flights: View {
    let a: Aircraft
    @Environment(Store.self) private var store
    var body: some View {
        let d = store.history.flatMap { $0.id == a.id ? $0 : nil }
        Head("Flights" + (d?.ok == true ? " · last \(str(d!.j["keep_h"])) h" : ""))
        if let d {
            if !d.ok { note(str(d.j["error"]).isEmpty ? "unavailable" : str(d.j["error"])) } else { list(d.j, d.flights, d.hex) }
        } else { note("loading…") }
    }
    private func note(_ s: String) -> some View { Text(s).foregroundStyle(UI.dim).flows().padding(.horizontal, 20).padding(.vertical, 4) }
    @ViewBuilder private func list(_ j: Obj, _ fs: [Flight], _ hex: String) -> some View {
        let every = num(j["every_s"]) ?? 90
        if fs.isEmpty {
            note("None recorded" + (num(j["first"]).map { " since \(fhDay($0)) \(UTC($0).hm)Z" } ?? "") + ".")
        }
        ForEach(fs.reversed()) { f in
            let on = store.rp?.fh?.f === f
            Button { store.fhPlay(f, hex: hex, a: store.S?.by(a.id), every: every) } label: {
                HStack(spacing: 0) {
                    Text("▶").font(T.caption).foregroundStyle(UI.orange).frame(width: 24, alignment: .leading).padding(.leading, 20)
                    Line(title: store.fhName(f, a), sub: "\(fhDay(f.t0)) \(UTC(f.t0).hm)–\(f.live ? "now" : UTC(f.t1).hm + "Z") · \(f.gnd ? "on the ground" : fhAlt(f.top))",
                         col: on ? UI.orange : UI.fg) { Text(tlDur(f.t1 - f.t0)) }.padding(.leading, -20)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(LineStyle()).accessibilityLabel("Replay " + store.fhName(f, a))
        }
        Text("From OpenSky's worldwide picture, one position every \(fhEvery(every))" + (dbl(j["indexing_h"]) > 0 ? " · still reading the last \(str(j["indexing_h"])) h" : ""))
            .font(T.small).foregroundStyle(UI.dim).flows().padding(.horizontal, 20).padding(.top, 10)
    }
}

private struct Acars: View {
    let a: Aircraft
    @Environment(Store.self) private var store
    var body: some View {
        let d = store.acars.flatMap { $0.id == a.id ? $0.j : nil }, ok = d.map { flag($0["ok"]) } ?? false, h = str(d?["since_h"])
        Head("ACARS" + (ok ? " · last \(h) h" : ""))
        VStack(alignment: .leading, spacing: 10) {
            if let d {
                if ok {
                    let ms = arr(d["msgs"]).map { obj($0) }
                    if ms.isEmpty { Text("Nothing heard from it in the last \(h) h.") }
                    ForEach(Array(ms.enumerated()), id: \.offset) { _, m in message(m) }
                    (tx("Data provided by ") + lk("Airframes.io", "https://app.airframes.io/") + tx(" and its community of feeders" + (flag(d["stale"]) ? " · not updated just now" : "")))
                        .font(T.small)
                } else { Text(str(d["error"]).isEmpty ? "unavailable" : str(d["error"])) }
            } else { Text("loading…") }
        }.foregroundStyle(UI.dim).flows().padding(.horizontal, 20).padding(.top, 4)
    }
    private func message(_ m: Obj) -> some View {
        let what = [str(m["label"]), str(m["what"])].filter { !$0.isEmpty }.joined(separator: " "), near = str(m["near"])
        return VStack(alignment: .leading, spacing: 1) {
            Text("\(UTC(dbl(m["t"])).hm)Z \(flag(m["up"]) ? "↓ to aircraft" : "↑ from aircraft") · \(what) · \(str(m["link"]))\(near.isEmpty ? "" : " near " + near)").font(T.small)
            Text(str(m["text"])).foregroundStyle(UI.fg).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading).flows()
    }
}

private let CATS = ["A1": "light, under 15,500 lb", "A2": "small, 15,500–75,000 lb", "A3": "large, 75,000–300,000 lb", "A4": "high vortex large (757)",
    "A5": "heavy, over 300,000 lb", "A6": "high performance", "A7": "rotorcraft", "B1": "glider", "B2": "lighter than air", "B3": "parachutist",
    "B4": "ultralight", "B6": "drone", "B7": "space vehicle", "C1": "emergency vehicle", "C2": "service vehicle", "C3": "obstacle",
    "C4": "obstacle cluster", "C5": "line obstacle"]
private let SRCS = ["adsb_icao": "ADS-B", "adsb_icao_nt": "ADS-B (non-transponder)", "adsr_icao": "ADS-R", "tisb_icao": "TIS-B", "adsc": "ADS-C",
    "mlat": "MLAT", "mode_s": "Mode S", "adsb_other": "ADS-B (anonymous address)", "adsr_other": "ADS-R (anonymous address)", "tisb_other": "TIS-B",
    "tisb_trackfile": "TIS-B track", "mode_ac": "Mode A/C", "other": "other"]
private let NACP = ["unknown", "< 10 nm", "< 4 nm", "< 2 nm", "< 1 nm", "< 0.5 nm", "< 0.3 nm", "< 0.1 nm", "< 0.05 nm", "< 30 m", "< 10 m", "< 3 m"]
private let NACV = ["unknown", "< 10 m/s", "< 3 m/s", "< 1 m/s", "< 0.3 m/s"]

/// Everything the feed and the aircraft database say about it.
private struct Details: View {
    let a: Aircraft
    @Environment(Store.self) private var store
    typealias Sec = (title: String, rows: [(String, String)])

    var body: some View {
        let got = store.detail.flatMap { $0.id == a.id ? $0.j : nil }
        if got == nil || flag(got!["ok"]) {
            ForEach(sections(got), id: \.title) { s in
                Head(s.title)
                ForEach(s.rows, id: \.0) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(r.0).foregroundStyle(UI.dim).frame(width: 124, alignment: .leading)
                        Text(r.1).foregroundStyle(UI.fg).textSelection(.enabled).flows().frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 20).padding(.vertical, 4).accessibilityElement(children: .combine)
                }
            }
        }
    }
    private func sections(_ d: Obj?) -> [Sec] {
        let x = obj(d?["ac"]), db = obj(d?["db"]), ti = obj(d?["typeinfo"])
        func on(_ k: String, _ f: (Double) -> String) -> String { num(x[k]).map(f) ?? "" }
        func ft(_ k: String) -> String { x[k] as? String == "ground" ? "ground" : on(k) { commas($0.rounded()) + " ft" } }
        func fpm(_ k: String) -> String { on(k) { ($0 > 0 ? "+" : "") + commas($0.rounded()) + " fpm" } }
        func deg(_ k: String) -> String { on(k) { fix($0, 1) + "°" } }
        func kt(_ k: String) -> String { on(k) { "\(Int($0.rounded())) kt" } }
        func ago(_ v: Double) -> String { v < 60 ? fix(v, 1) + " s ago" : "\(Int((v / 60).rounded())) min ago" }
        func list(_ k: String) -> String { arr(x[k]).map { str($0) }.joined(separator: ", ") }
        func code(_ k: String, _ names: [String]) -> String { on(k) { "\(Int($0)) (\(names[safe: Int($0)] ?? "?"))" } }
        let bits = int(x["dbFlags"])
        let flags = [(1, "military"), (2, "interesting"), (4, "PIA (privacy address)"), (8, "LADD (limited display)")].filter { bits & $0.0 != 0 }.map(\.1).joined(separator: ", ")
        let late = d == nil ? nil : num(d!["t"]).map { max(0, now() - $0) }
        let desc = str(db["desc"]).isEmpty ? str(ti["desc"]) : str(db["desc"])
        let cat = str(x["category"]), src = str(x["type"]), feed = str(d?["src"]), sil = str(x["sil_type"])
        var out: [Sec] = []
        func sec(_ t: String, _ rows: [(String, String)]) {
            let r = rows.filter { !$0.1.isEmpty }
            if !r.isEmpty { out.append((t, r)) }
        }
        sec("Aircraft", [("Hex", a.hex.uppercased()), ("Registration", a.reg), ("Country", str(arr(d?["country"])[safe: 0])),
            ("Type", [a.type, desc].filter { !$0.isEmpty }.joined(separator: " · ")), ("Engines", str(ti["engines"])), ("Wake", str(ti["wake"])),
            ("Category", cat.isEmpty ? "" : cat + (CATS[cat].map { " · " + $0 } ?? "")), ("Owner/operator", str(db["ownOp"])),
            ("Year built", str(db["year"])), ("Flags", flags)])
        sec("Altitude", [("Barometric", ft("alt_baro")), ("Geometric (GPS)", ft("alt_geom")), ("Baro rate", fpm("baro_rate")), ("Geom rate", fpm("geom_rate"))])
        sec("Speed", [("Ground speed", kt("gs")), ("Indicated", kt("ias")), ("True", kt("tas")), ("Mach", on("mach") { fix($0, 3) })])
        sec("Direction", [("Track", deg("track")), ("True heading", deg("true_heading")), ("Magnetic heading", deg("mag_heading")),
            ("Track rate", on("track_rate") { fix($0, 2) + "°/s" }), ("Roll", on("roll") { fix($0, 1) + "°" + ($0 > 0.5 ? " right" : $0 < -0.5 ? " left" : "") })])
        sec("Weather", [("Wind", on("ws") { "\(pad(int(x["wd"]), 3))° at \(Int($0.rounded())) kt" }), ("Outside air", on("oat") { g($0) + " °C" }), ("Total air", on("tat") { g($0) + " °C" })])
        sec("Autopilot", [("Selected altitude", ft("nav_altitude_mcp")), ("FMS altitude", ft("nav_altitude_fms")), ("Selected heading", deg("nav_heading")),
            ("Modes", list("nav_modes")), ("QNH", on("nav_qnh") { fix($0, 1) + " hPa" })])
        sec("Signal", [("Source", src.isEmpty ? "" : (SRCS[src] ?? src) + (feed.isEmpty ? "" : " · " + feed)), ("Last message", late.map(ago) ?? ""),
            ("Last position", late == nil ? "" : on("seen_pos") { ago(max(0, late! - dbl(x["seen"]) + $0)) }),
            ("Messages", on("messages") { commas($0) }), ("RSSI", on("rssi") { fix($0, 1) + " dBFS" }), ("MLAT fields", list("mlat")), ("TIS-B fields", list("tisb"))])
        sec("Accuracy", [("ADS-B version", on("version") { "v" + g($0) }), ("NACp", code("nac_p", NACP)), ("NACv", code("nac_v", NACV)),
            ("NIC", on("nic", g)), ("NIC baro", on("nic_baro", g)), ("Rc", on("rc") { commas($0) + " m" }),
            ("SIL", on("sil") { g($0) + (sil.isEmpty ? "" : " " + sil.replacingOccurrences(of: "per", with: "per ")) }),
            ("GVA", on("gva", g)), ("SDA", on("sda", g)), ("Alert", flag(x["alert"]) ? "yes" : ""), ("SPI (ident)", flag(x["spi"]) ? "yes" : "")])
        return out
    }
}

// ---------------------------------------------------------------- an airport
private let CH_GROUPS: [(String, [String])] = [("Airport", ["APD", "HOT", "LAH", "DAU"]), ("Departures", ["DP"]), ("Arrivals", ["STR"]),
    ("Approaches", ["IAP"]), ("Minimums and obstacle departures", ["MIN", "ODP"])]

private let KINDS = ["APP": "Approach", "DEP": "Departure", "CLD": "Clearance", "GND": "Ground", "TWR": "Tower", "UNIC": "Unicom", "MISC": "Misc",
    "CTR": "Center", "RDO": "Radio", "OPS": "Operations", "A/D": "Approach and departure"]

private struct AirportCard: View {
    let h: Airport
    let sc: ScrollViewProxy
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var open
    @AppStorage("aptTab") private var tab = "Weather"

    var body: some View {
        let _ = store.tick
        let names = ["Weather", "Radio"] + (h.country == "US" ? ["Procedures"] : []) + (FAA_CC.contains(h.country) ? ["Charts"] : [])
        let on = names.contains(tab) ? tab : names[0]
        PanelHead(title: h.id, sub: h.name.hasSuffix(" Airport") ? String(h.name.dropLast(8)) : h.name,
                  note: (h.iata.isEmpty ? "" : h.iata + " · ") + "\(commas(h.elev)) ft", board: { store.openBoard(h, fly: false) }) { store.closeCard() }
        inUse
        Tabbed(names: names, on: on, sc: sc, pick: { tab = $0 }) {
            switch on {
            case "Radio": radio
            case "Procedures": procs
            case "Charts": charts
            default: weather
            }
        }
        .task(id: h.id) { store.loadAtis(); if FAA_CC.contains(h.country) { store.loadCharts(h.id) } }
    }

    /// The runways in use, read from the ATIS, with the kind of approach once if it's the same for all of them.
    @ViewBuilder private var inUse: some View {
        if let u = store.procUse(h.id) {
            let kinds = u.arr.map { $0.1.sorted().joined(separator: ", ") }, same = Set(kinds).count == 1 ? kinds[0] : ""
            let land = zip(u.arr, kinds).map { $0.0 + (same.isEmpty && !$1.isEmpty ? " (\($1))" : "") }.joined(separator: "  ")
            let dep = u.dep.joined(separator: "  ")
            Wrap(h: 20, v: 10) {
                if !land.isEmpty { stat(land, "Landing" + (same.isEmpty ? "" : " (\(same))") + ", per ATIS") }
                if !dep.isEmpty { stat(dep, "Departing, per ATIS") }
            }.padding(.horizontal, 20).padding(.bottom, 4)
        }
    }
    private func stat(_ v: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(T.font(20, .semibold)).foregroundStyle(UI.fg)
            Text(name).font(T.caption).foregroundStyle(UI.dim)
        }.accessibilityElement(children: .combine)
    }

    private func note(_ s: String) -> some View { Text(s).foregroundStyle(UI.dim).flows().padding(.horizontal, 20).padding(.top, 12) }
    private func para(_ s: String) -> some View { Text(s).textSelection(.enabled).flows().padding(.horizontal, 20) }

    @ViewBuilder private var weather: some View {
        if let d = store.atis[h.id] {
            if !d.metar.isEmpty { Head("METAR" + (d.cat.isEmpty ? "" : " · " + d.cat)); para(d.metar) }
            ForEach(Array(d.items.enumerated()), id: \.offset) { _, x in
                Head((["arr": "Arrival ", "dep": "Departure "][x.type] ?? "") + "ATIS" + (x.code.isEmpty ? "" : " " + x.code) + (x.time.isEmpty ? "" : " · \(x.time)Z"))
                para(x.text)
            }
            if d.items.isEmpty { note(h.country == "US" ? "No D-ATIS published for this airport." : "ATIS text is only available for US airports (FAA D-ATIS).") }
        } else { note("loading…") }
        note(([[h.city, h.country].filter { !$0.isEmpty }.joined(separator: ", ")].filter { !$0.isEmpty } + ["rings every 10 nm"]).joined(separator: " · "))
    }

    @ViewBuilder private var radio: some View {
        let info = store.homeInfo.flatMap { $0.id == h.id ? $0 : nil }
        let ils = (info?.runways ?? []).flatMap { r in [(r.e1, r.loc1), (r.e2, r.loc2)] }
            .compactMap { e, l in l.map { (end: e, l: $0) } }.sorted { $0.end.compare($1.end, options: .numeric) == .orderedAscending }
        Go(title: "Listen on LiveATC.net", url: "https://www.liveatc.net/search/?icao=" + esc(h.id)).padding(.top, 4)
        ForEach(Array((info?.freqs ?? []).enumerated()), id: \.offset) { _, f in
            let kind = KINDS[f.kind] ?? f.kind
            Button { if let u = URL(string: "https://www.liveatc.net/search/f.php?freq=" + fix(f.mhz, 3)) { open(u) } } label: {
                Line(title: kind, sub: [f.kind, kind].contains { $0.caseInsensitiveCompare(f.name) == .orderedSame } ? "" : f.name) { Text(fix(f.mhz, 3)) }
                    .multilineTextAlignment(.leading)
            }.buttonStyle(LineStyle()).accessibilityHint("Opens LiveATC.net")
        }
        if !ils.isEmpty {
            Head("ILS")
            ForEach(Array(ils.enumerated()), id: \.offset) { _, x in
                Line(title: x.l.type + " " + x.end,
                     sub: "\(x.l.ident) · \(Int(x.l.course.rounded()))° true" + (x.l.gs.map { $0 > 0 ? " · glideslope \(g($0))°" : "" } ?? "")) { Text(fix(x.l.freq, 2)) }
            }
        }
    }

    @ViewBuilder private var procs: some View {
        if let ap = store.procs[h.id] {
            let u = store.procUse(h.id), only = u != nil && !store.main.has("allproc")
            let all = [("sid", "SIDs"), ("star", "STARs"), ("approach", "Approaches")].map { ($0.0, $0.1, names(ap, $0.0, u, only)) }.filter { !$0.2.isEmpty }
            if all.isEmpty { note("None in use per the ATIS.") }
            ForEach(all, id: \.0) { kind, label, names in
                Head(label + (u.map { u in " · \(names.filter { u.use.contains(kind + "|" + $0) }.count) in use per the ATIS" } ?? ""))
                chips {
                    ForEach(names, id: \.self) { n in
                        let pick = ProcPick(apt: h.id, kind: kind, name: n), on = store.procSel == pick, use = u?.use.contains(kind + "|" + n) == true
                        Button(n) { store.procSel = on ? nil : pick }
                            .buttonStyle(Chip(on: on, use: use)).opacity(only && !on && !use ? 0.45 : 1)
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        } else { note("No FAA procedures loaded for this airport.") }
    }
    private func chips(@ViewBuilder _ c: () -> some View) -> some View { Wrap(h: 8, v: 8) { c() }.padding(.horizontal, 20).padding(.top, 4) }
    private func names(_ ap: ProcSet, _ kind: String, _ u: ProcUse?, _ only: Bool) -> [String] {
        func on(_ n: String) -> Bool { u?.use.contains(kind + "|" + n) == true }
        let all = Set(ap.rows.lazy.filter { $0.kind == kind }.map(\.name))
            .filter { !only || on($0) || store.procSel == ProcPick(apt: h.id, kind: kind, name: $0) }.sorted()
        return all.filter(on) + all.filter { !on($0) }
    }

    @ViewBuilder private var charts: some View {
        if let c = store.charts[h.id] {
            if let c = c.value {
                if c.list.isEmpty { note("No FAA charts for this airport.") } else {
                    if c.list.contains(where: { $0.code == "APD" }) { diagram }
                    ForEach(CH_GROUPS, id: \.0) { label, codes in
                        let xs = c.list.filter { codes.contains($0.code) }
                        if !xs.isEmpty {
                            Head(label)
                            chips {
                                ForEach(xs, id: \.self) { x in
                                    Button(x.name) { if let url = URL(string: c.base + c.cycle + "/" + x.pdf) { open(url) } }.buttonStyle(Chip())
                                }
                            }
                        }
                    }
                    Text("FAA charts · cycle " + c.cycle).font(T.small).foregroundStyle(UI.dim).padding(.horizontal, 20).padding(.top, 16)
                }
            } else { note("FAA charts: " + (c.isPending ? "loading…" : "couldn’t reach the FAA")) }
        } else { note("FAA charts: loading…") }
    }
    private var diagram: some View {
        let on = store.main.has("diagram")
        return Toggle(isOn: Binding(get: { on }, set: { store.setDiagram($0) })) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Diagram on map").font(T.row).foregroundStyle(UI.fg)
                if on && !why.isEmpty { Text(why).foregroundStyle(UI.dim) }
            }
        }.tint(UI.link).padding(.horizontal, 20).padding(.top, 8).frame(minHeight: 48)
    }
    private var why: String {
        switch store.diags[h.id] {
        case .some(.none): return "couldn’t load it"
        case .some(.noFit): return "couldn’t place it on the map"
        case let d:
            if store.main.view.half >= 4 { return "zoom in to see it" }
            return d?.value == nil ? "loading…" : ""
        }
    }
}

private struct Chip: ButtonStyle {
    var on = false, use = false
    func makeBody(configuration: Configuration) -> some View {
        let lit = on || configuration.isPressed
        configuration.label.font(T.font(13, .medium)).lineSpacing(1).multilineTextAlignment(.leading)
            .foregroundStyle(lit ? UI.bg : use ? UI.fg : UI.fg2)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(lit ? UI.fg : UI.soft, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle().inset(by: -4))
    }
}
