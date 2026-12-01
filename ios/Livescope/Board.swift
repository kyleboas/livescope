import SwiftUI

// The board: the busiest airports over the next 12 hours, and one airport's departures and arrivals with its traffic by the hour.
struct BoardApt {
    let id, src: String
    let next: (Double, Double)?
    let up: Double
    let peak: (t: Double, n: Double)?
    init(_ v: Any) {
        let o = obj(v), n = arr(o["next"]), p = arr(o["peak"])
        id = str(o["id"]); src = str(o["src"]); up = arr(o["up"]).reduce(0) { $0 + dbl($1) }
        next = n.count == 2 ? (dbl(n[0]), dbl(n[1])) : nil
        peak = p.count == 2 ? (dbl(p[0]), dbl(p[1])) : nil
    }
    func val(_ k: String) -> Double? {
        if src == "none" { return nil }
        switch k {
        case "dep": return next?.0
        case "arr": return next?.1
        case "tot": return up
        default: return peak?.n
        }
    }
}
struct BoardRow { let cs, hex: String; var apt: String; var t: Double; var st: String; var live: String? }
struct BoardHour { let h: Double; let arr, dep: Double? }
struct BoardData {
    let id, err: String
    let nowH, seenH: Double
    let filed: Bool
    let hours: [BoardHour]                                // from this hour on
    let dep, arr: [BoardRow]
    init(id: String, err: String) { self.id = id; self.err = err; nowH = 0; seenH = 0; filed = false; hours = []; dep = []; arr = [] }
    init(_ o: Obj, id: String) {
        self.id = id; err = ""
        let nowH = dbl(o["now_h"]), filed = flag(o["filed"]), typ = Livescope.arr(o["typical"])
        hours = Livescope.arr(o["hours"]).enumerated().compactMap { i, v in
            let x = obj(v), ty = obj(typ[safe: i]), h = dbl(x["h"])
            if h < nowH { return nil }
            // nothing filed (outside the US): the usual
            if !filed, let d = num(ty["dep"]), let a = num(ty["arr"]) { return BoardHour(h: h, arr: a, dep: d) }
            return BoardHour(h: h, arr: num(x["arr"]), dep: num(x["dep"]))
        }
        func rows(_ k: String) -> [BoardRow] {
            Livescope.arr(o[k]).map { let r = obj($0); return BoardRow(cs: str(r["cs"]), hex: str(r["hex"]), apt: str(r["apt"]), t: dbl(r["t"]), st: str(r["st"])) }
        }
        dep = rows("dep"); arr = rows("arr")
        self.nowH = nowH; self.filed = filed; seenH = dbl(o["seen_h"])
    }
    /// The busiest hour ahead.
    var peak: (h: Double, v: Double)? {
        var p: (h: Double, v: Double)?
        for x in hours { if let a = x.arr { let v = a + (x.dep ?? 0); if v > 0 && v > (p?.v ?? 0) { p = (x.h, v) } } }
        return p
    }
}

@MainActor @Observable final class Board {
    var inside = false                                    // in one airport's board, else the list
    var tab = "dep"
    var data: BoardData?
    var top: [String] = []
    var by: [String: BoardApt] = [:]
    var gen = 0                                           // the rows are worked out again every 5 s
    var failed = false
    var sortKey = UserDefaults.standard.stringArray(forKey: "livescope-bdsort")?.first ?? "tot"
    var down = UserDefaults.standard.stringArray(forKey: "livescope-bdsort")?.last != "1"

    func sort(_ k: String) {
        if k == sortKey { down.toggle() } else { sortKey = k; down = true }
        UserDefaults.standard.set([sortKey, down ? "-1" : "1"], forKey: "livescope-bdsort")
    }
    func homeChanged() { Task { await refresh() } }
    func refresh() async {
        guard let h = Store.shared.home, inside else { return await loadList() }
        if data?.id != h.id { data = nil }
        do {
            let o = try await API.object("board", [("id", h.id)])
            guard Store.shared.home?.id == h.id else { return }
            data = flag(o["ok"]) ? BoardData(o, id: h.id) : BoardData(id: h.id, err: str(o["error"]).isEmpty ? "no board" : str(o["error"]))
        } catch { if data == nil && Store.shared.home?.id == h.id { data = BoardData(id: h.id, err: "server unreachable") } }
    }
    private func loadList() async {
        func get(_ q: [(String, String)]) async -> [BoardApt]? {
            try? await API.get("board", q) { v in arr(obj(v)["apts"]).map { BoardApt($0) } }
        }
        async let all = get([("a", "top")])
        if let id = Store.shared.home?.id, let mine = await get([("a", "list"), ("ids", id)]) { for r in mine { by[r.id] = r } }
        if let t = await all { for r in t { by[r.id] = r }; top = t.map(\.id); failed = false } else if !Task.isCancelled { failed = top.isEmpty }   // (not the board closed while it loaded)
    }
}

extension Store {
    /// The header's button. On phones the panel may be closed with the board in it: then it opens again.
    func toggleBoard() {
        if boardShown && sideOpen { closeBoard() } else { board.inside = false; showBoard() }
    }
    func showBoard() { boardShown = true; if small { listOpen = true } }
    func closeBoard() {
        boardShown = false
        if small && !hasCard { listOpen = false }
    }
    /// Pick the airport and open its board (fly: the scope goes there too).
    func openBoard(_ a: Airport, fly: Bool) {
        board.inside = true
        showBoard()
        if home?.id != a.id { setHome(a, fly: fly); return }
        if fly { main.view = ViewPos(lat: a.lat, lon: a.lon, half: 40); viewChanged(true) }
        board.homeChanged()
    }
    /// One side's rows, with the aircraft on the scope merged in.
    func boardRows(_ d: BoardData, arrivals: Bool) -> [BoardRow] {
        guard let home else { return [] }
        let t = now()
        func key(_ r: BoardRow) -> String { r.cs.trimmingCharacters(in: .whitespaces).uppercased() }
        var rows = arrivals ? d.arr : d.dep
        let by = Dictionary(rows.enumerated().map { (key($1), $0) }, uniquingKeysWith: { $1 }), arrCs = Set(d.arr.map(key))
        for a in (rp == nil ? S?.aircraft : nil) ?? [] where !a.key.isEmpty {
            let dist = gc(a.lat, a.lon, home.lat, home.lon), i = by[a.key], cs = a.cs.trimmingCharacters(in: .whitespaces)
            if arrivals && !a.ground && flow(a) == .arr {
                let eta = t + dist / max(a.gs, 140) * 3600 + 120, st = dist < 40 ? "approach" : "inbound"
                if let i {
                    if rows[i].st != "landed" { rows[i].t = eta; rows[i].st = st; rows[i].live = a.id }
                } else {
                    let r = route(a)
                    rows.append(BoardRow(cs: cs, hex: a.hex, apt: r?.to == home.id ? r!.from : "", t: eta, st: st, live: a.id))
                }
            } else if a.ground && dist < 4 {
                let moving = a.gs > 4
                if arrivals {
                    if let i, ["en route", "approach", "inbound", "landed"].contains(rows[i].st) {
                        rows[i].st = moving ? "taxiing in" : "landed"; rows[i].live = a.id; rows[i].t = min(rows[i].t, t)
                    }
                } else if let i {
                    if rows[i].st == "scheduled" { rows[i].st = moving ? "taxiing" : "at the gate"; rows[i].live = a.id }
                } else if moving, let r = route(a), r.from == home.id, !arrCs.contains(a.key) {
                    rows.append(BoardRow(cs: cs, hex: a.hex, apt: r.to, t: t, st: "taxiing", live: a.id))
                }
            } else if let i { rows[i].live = a.id }
        }
        return rows.sorted { $0.t < $1.t }
    }
}

private func hh(_ t: Double) -> String { pad(UTC(t).h, 2) }

struct BoardView: View {
    let most: CGFloat
    var under: CGFloat = 0
    @Environment(Store.self) private var store
    @State private var hour: Double?                      // the one tapped in the chart, else the busiest

    var body: some View {
        let b = store.board
        Group {
            if b.inside, let h = store.home { one(b, h) } else { list(b).padding(.top, 9) }
        }
        .contentMargins(.bottom, under + 6, for: .scrollContent)
        .frame(height: most + under, alignment: .top).frame(maxWidth: .infinity)
        .background(UI.card)
        .onChange(of: store.home?.id) { hour = nil }
        .onChange(of: b.inside) { hour = nil }
        .task(id: b.inside) {
            while !Task.isCancelled {
                if store.active { await b.refresh() }
                for _ in 0..<12 {
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled { return }
                    b.gen &+= 1
                }
            }
        }
    }
    private var close: some View {
        Button("✕") { store.closeBoard() }.buttonStyle(Bare(size: 13, v: 2, h: 10)).accessibilityLabel("Close")
    }

    // ---------------------------------------------------------------- the list
    private static let cols = [("dep", "Dep", 3.0), ("arr", "Arr", 3.0), ("tot", "12 h", 4.0), ("pk", "Peak", 7.0)]

    private func ranked(_ b: Board) -> [(i: Int, a: Airport)] {
        let names = Dictionary(store.major.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        var aps = b.top.filter { $0 != store.home?.id }.compactMap { names[$0] }
        if let h = store.home { aps.insert(h, at: 0) }
        let vals = aps.map { (v: b.by[$0.id]?.val(b.sortKey), tot: b.by[$0.id]?.val("tot") ?? 0) }
        let order = aps.indices.sorted { x, y in
            let u = vals[x], v = vals[y]
            guard let p = u.v else { return v.v == nil && x < y }
            guard let q = v.v else { return true }
            if p != q { return b.down ? p > q : p < q }
            return u.tot != v.tot ? u.tot > v.tot : x < y
        }
        let out = order.enumerated().map { (i: $0.offset + 1, a: aps[$0.element]) }
        return out.filter { $0.a.id == store.home?.id } + out.filter { $0.a.id != store.home?.id }
    }
    private func cells<L: View>(_ rank: Text, _ name: Text, @ViewBuilder _ rest: () -> L) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            rank.foregroundStyle(UI.dim).frame(width: T.digit * 2 + 1, alignment: .trailing)
            name.foregroundStyle(UI.dim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            rest()
        }
        .padding(.leading, 10).padding(.trailing, 16)
        .contentShape(Rectangle())
    }
    private func list(_ b: Board) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { tx("Busiest airports", UI.fg).font(T.title) + tx(" · next 12 h", UI.dim); Spacer(); close }
                .padding(.leading, 10).padding(.bottom, 4)
            cells(tx("#").font(T.small), tx("Airport").font(T.small)) {
                ForEach(Self.cols, id: \.0) { k, title, w in
                    let on = b.sortKey == k
                    Button(title) { b.sort(k) }.buttonStyle(Bare(on: on, size: 11, v: 4, h: 0))
                        .frame(width: T.digit * w, alignment: .trailing)
                        .overlay(alignment: .trailing) {
                            if on { Text(b.down ? "▾" : "▴").font(T.small).foregroundStyle(UI.fg).fixedSize().offset(x: 8) }
                        }
                        .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(ranked(b), id: \.a.id) { i, a in
                        Button { store.openBoard(a, fly: true) } label: { row(b, i, a) }.buttonStyle(Press())
                    }
                }
                if b.top.isEmpty { note(b.failed ? "server unreachable" : "Loading…") }
            }
        }
    }
    private func row(_ b: Board, _ i: Int, _ a: Airport) -> some View {
        let r = b.by[a.id], city = a.city.isEmpty ? a.name : a.city
        return cells(tx("\(i)"), tx(a.id, UI.fg).fontWeight(.semibold) + tx(" " + city)) {
            if let r {
                ForEach(Self.cols, id: \.0) { k, _, w in cell(r, k).lineLimit(1).fixedSize().frame(width: T.digit * w, alignment: .trailing) }
            } else { Text(b.failed ? "–" : "loading…").foregroundStyle(UI.dim).frame(width: T.digit * 17 + 21, alignment: .leading) }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Rectangle().fill(Color(hex: 0x2a2a2c)).frame(height: 1) }
        .overlay(alignment: .leading) { if a.id == store.home?.id { Rectangle().fill(UI.fg).frame(width: 2) } }
    }
    private func cell(_ r: BoardApt, _ k: String) -> Text {
        guard let v = r.val(k) else { return tx("–", UI.dim) }
        let n = tx(g(v.rounded()), UI.fg)
        return k == "pk" && r.peak != nil ? n + tx(" \(hh(r.peak!.t))Z", UI.dim).font(T.caption) : n
    }
    private func note(_ s: String, _ pad: CGFloat = 10) -> some View {
        Text(s).font(T.caption).foregroundStyle(UI.dim).flows().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, pad).padding(.top, 6)
    }

    // ---------------------------------------------------------------- one airport
    private func one(_ b: Board, _ h: Airport) -> some View {
        let d = b.data?.id == h.id ? b.data : nil, short = most < 400
        return VStack(alignment: .leading, spacing: 0) {
            PanelHead(title: h.id, sub: h.name, size: 17, back: { b.inside = false }) { store.closeBoard() }
            if let d, d.err.isEmpty {
                let rows = { let _ = b.gen; return store.boardRows(d, arrivals: b.tab == "arr") }()
                if short {                                // a phone on its side: all of it scrolls
                    ScrollView { VStack(alignment: .leading, spacing: 0) { hours(b, d); tabs(b); rowList(b, rows); foot(d) } }
                } else {
                    hours(b, d)
                    tabs(b)
                    ScrollViewReader { sc in
                        ScrollView { rowList(b, rows); foot(d) }
                            .onAppear { toNow(sc, rows) }
                            .onChange(of: b.tab) { toNow(sc, store.boardRows(d, arrivals: b.tab == "arr")) }
                    }.id(h.id)
                }
            } else { note(d?.err ?? "Loading…", 20) }
        }
    }
    private func nowAt(_ rows: [BoardRow]) -> Int { let t = now() - 300; return rows.firstIndex { $0.t >= t } ?? rows.count }
    private func toNow(_ sc: ScrollViewProxy, _ rows: [BoardRow]) {
        guard !rows.isEmpty else { return }
        let i = min(nowAt(rows), rows.count - 1)
        DispatchQueue.main.async { sc.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.2)) }
    }
    /// The busiest hour, or the one tapped, and the hours ahead.
    @ViewBuilder private func hours(_ b: Board, _ d: BoardData) -> some View {
        let x = d.hours.first { $0.h == hour && $0.arr != nil } ?? d.hours.first { $0.h == d.peak?.h }
        VStack(alignment: .leading, spacing: 1) {
            if let x, let a = x.arr {
                let dep = x.dep ?? 0
                (tx(x.h == d.peak?.h ? "Busiest " : "") + tx("\(hh(x.h))–\(hh(x.h + 3600))Z", UI.fg).fontWeight(.semibold) + tx(" · about \(g((a + dep).rounded())) flights")).font(T.value)
                Text("\(g(dep.rounded())) departing · \(g(a.rounded())) arriving").foregroundStyle(UI.dim)
            } else { Text("Not enough data yet to say when it’s busiest.").foregroundStyle(UI.dim) }
        }.flows().padding(.horizontal, 20).padding(.bottom, 8)
        HoursChart(d: d, gen: b.gen, on: x?.h) { hour = $0 }.frame(height: 104).padding(.horizontal, 20)
            .accessibilityElement()
            .accessibilityLabel("Flights each hour, the next \(d.hours.count) hours")
            .accessibilityValue(x.map { "\(hh($0.h))Z, about \(g((($0.arr ?? 0) + ($0.dep ?? 0)).rounded()))" } ?? "")
            .accessibilityAdjustableAction { way in
                let hs = d.hours.filter { $0.arr != nil }.map(\.h)
                if let i = hs.firstIndex(of: x?.h ?? -1), let h = hs[safe: i + (way == .increment ? 1 : -1)] { hour = h }
            }
    }
    private func tabs(_ b: Board) -> some View {
        VStack(spacing: 0) {
            Tabs(names: ["Departures", "Arrivals"], on: b.tab == "arr" ? "Arrivals" : "Departures") { b.tab = $0 == "Arrivals" ? "arr" : "dep" }
            line(tx("Time"), tx("Flight"), b.tab == "arr" ? "From" : "To", tx("Status"), 28).font(T.small).foregroundStyle(UI.dim)
        }
    }
    private func line(_ t: Text, _ cs: Text, _ apt: String, _ st: Text, _ high: CGFloat = 40) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            t.frame(width: 54, alignment: .leading)
            cs.frame(width: 80, alignment: .leading)
            Text(apt).frame(width: 52, alignment: .leading)
            st.frame(maxWidth: .infinity, alignment: .leading)
        }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 20).frame(height: high).contentShape(Rectangle())
    }
    private func rowList(_ b: Board, _ rows: [BoardRow]) -> some View {
        let at = nowAt(rows), t = now()
        return LazyVStack(spacing: 0) {
            if rows.isEmpty { note("No \(b.tab == "arr" ? "arrivals" : "departures") known.", 20) }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                VStack(spacing: 0) {
                    if i == at { divider }
                    if let id = r.live { Button { store.select(id) } label: { row(r, t) }.buttonStyle(Press()) } else { row(r, t) }
                    if at == rows.count && i == at - 1 { divider }
                }
            }
        }
    }
    private func row(_ r: BoardRow, _ t: Double) -> some View {
        let word = r.st == "at the gate" ? "at gate" : r.st
        let mins = r.t > t && (r.st == "approach" || r.st == "inbound") ? " \(max(1, Int(((r.t - t) / 60).rounded())))m" : ""
        let col: Color? = r.st == "cancelled" ? UI.bad : ["approach", "taxiing", "taxiing in"].contains(r.st) ? UI.fg : nil
        return line(tx(UTC(r.t).hhmmZ, UI.dim), tx(r.cs.isEmpty ? r.hex.uppercased() : r.cs, UI.fg), r.apt, tx(word + mins, col)).font(T.font(14)).opacity(r.t < t - 300 ? 0.5 : 1)
    }
    private var divider: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Rectangle().fill(Color(hex: 0x636366)).frame(height: 1)
            Text("now").font(T.small).foregroundStyle(UI.dim)
        }.padding(.horizontal, 20).padding(.vertical, 2)
    }
    private func foot(_ d: BoardData) -> some View {
        note(d.filed ? "FAA filed flight plans" : "Usual traffic: the same hours over the last 2 days, as seen by OpenSky" + (d.seenH < 24 ? " (\(g(d.seenH)) h counted so far)" : ""), 20)
    }
}
private struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? UI.alt : .clear).contentShape(Rectangle())
    }
}

/// The least round number at or above v: 1, 2, 2.5, 5 or 10 times a power of ten.
func roundUp(_ v: Double) -> Double {
    let e = pow(10, floor(log10(max(v, 1)))), m = v / e
    return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 2.5 ? 2.5 : m <= 5 ? 5 : 10) * e
}
extension GraphicsContext {
    func label(_ s: String, _ c: Color, at p: CGPoint, _ a: UnitPoint) { draw(Text(verbatim: s).font(T.tick).foregroundColor(c), at: p, anchor: a) }
    func rule(_ a: CGPoint, _ b: CGPoint, _ c: Color) { stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(c), lineWidth: 1) }
}

/// Departures and arrivals together, each hour from now on: the busiest hour lit, or the one tapped.
private struct HoursChart: View {
    static let col = Color(hex: 0x3a8fd8)
    private static let R0 = 28.0                          // the scale's room, on the right
    let d: BoardData
    let gen: Int                                          // moves the now line
    let on: Double?
    let pick: (Double) -> Void
    @State private var wide: CGFloat = 1
    var body: some View {
        Canvas { c, size in
            let hs = d.hours, W = size.width - Self.R0, H = size.height
            if hs.isEmpty { return }
            let T0 = 14.0, B0 = 18.0, cw = W / Double(hs.count), bw = max(3, min(12, cw - 4))
            let top = roundUp(max(4, hs.map { ($0.arr ?? 0) + ($0.dep ?? 0) }.max() ?? 0))
            func y(_ v: Double) -> Double { H - B0 - v / top * (H - B0 - T0) }
            for v in [0, top / 2, top] {
                let yy = y(v).rounded() + 0.5
                c.rule(CGPoint(x: 0, y: yy), CGPoint(x: W, y: yy), .white.opacity(0.1))
                c.label(g(v.rounded()), UI.dim, at: CGPoint(x: size.width, y: yy), .trailing)
            }
            for (i, x) in hs.enumerated() {
                let mid = (Double(i) + 0.5) * cw, lit = x.h == on
                if let a = x.arr, a + (x.dep ?? 0) > 0 {
                    let yt = y(a + (x.dep ?? 0)), r = min(4, bw / 2, y(0) - yt)
                    c.fill(Path(roundedRect: CGRect(x: mid - bw / 2, y: yt, width: bw, height: y(0) - yt), cornerRadii: RectangleCornerRadii(topLeading: r, topTrailing: r)),
                           with: .color(Self.col.opacity(lit ? 1 : 0.45)))
                }
                if UTC(x.h).h % 3 == 0 { c.label(hh(x.h) + "Z", lit ? UI.fg : UI.dim, at: CGPoint(x: min(max(mid, 10), W - 10), y: H - 2), .bottom) }
            }
            let xn = (now() - d.nowH) / 3600 * cw, xr = xn.rounded() + 0.5
            c.stroke(Path { $0.move(to: CGPoint(x: xr, y: T0 - 6)); $0.addLine(to: CGPoint(x: xr, y: H - B0)) }, with: .color(.white.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            c.label("now", UI.dim, at: CGPoint(x: xn + 4, y: 4), .leading)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { wide = $0 }
        .onTapGesture { p in
            let hs = d.hours, i = Int(p.x / max(1, wide - Self.R0) * Double(hs.count))
            if let x = hs[safe: i], x.arr != nil { pick(x.h) }
        }
    }
}
