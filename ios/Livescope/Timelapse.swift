import SwiftUI

/// Recordings kept on the server: start one, or play one back.
struct TimelapsePanel: View {
    let most: CGFloat
    @Environment(Store.self) private var store
    @State private var name = ""
    @State private var edited = false
    @AppStorage("livescope-tlh") private var hours = 1.0
    @AppStorage("livescope-tlpast") private var past = 6
    private static let lengths: [(Double, String)] = [(0.25, "15 min"), (0.5, "30 min"), (1, "1 h"), (2, "2 h"), (3, "3 h"), (6, "6 h"), (12, "12 h"), (24, "24 h")]

    var body: some View {
        let _ = store.tick
        FitScroll(most: most - 16) { list }
            .padding(.vertical, 8).floating()
            .task {
                store.tlErr = ""
                while !Task.isCancelled { await store.tlList(); try? await Task.sleep(for: .seconds(10)) }
            }
    }
    private var list: some View {
        let here = store.tlHere(), tl = store.tl, we = dbl(tl["world_every"]), keep = dbl(tl["keep_h"]), maxH = num(tl["max_h"]) ?? 24
        let roll = store.recs.first { $0.rolling }, recs = store.recs.filter { !$0.rolling }
        let full = int(tl["max_active"]) > 0 && recs.filter(\.rec).count >= int(tl["max_active"])
        let what = here.world ? "worldwide traffic (OpenSky, one snapshot every \(we >= 600 ? "\(Int((we / 60).rounded())) min" : "\(Int(we)) s"))"
            : "the \(here.nm) nm around the middle of this view"
        return VStack(alignment: .leading, spacing: 0) {
            if let r = roll { pastRow(r); line }
            Text("Record \(what), on the server. It keeps recording with the app closed\(keep > 0 ? ", and is deleted \(g(keep)) h after it ends" : ""). Zoom \(here.world ? "in for an area" : "out to the globe for the whole world").")
                .foregroundStyle(UI.dim).padding(.horizontal, 12).padding(.top, roll == nil ? 2 : 8).padding(.bottom, 6)
            HStack(spacing: 6) {
                TextField("", text: Binding(get: { edited ? name : here.name }, set: { name = String($0.prefix(40)); edited = true }), prompt: Text("name"))
                    .autocorrectionDisabled().foregroundStyle(UI.fg).padding(.vertical, 4).padding(.horizontal, 6)
                    .background(UI.alt, in: RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).stroke(UI.line))
                choice(Self.lengths.first { $0.0 == hours }?.1 ?? "1 h", Self.lengths.filter { $0.0 <= maxH }.map { ($0.1, $0.0) }) { hours = $0 }
                Button("● Record") { let n = edited ? name.trimmingCharacters(in: .whitespaces) : here.name; Task { await store.tlRecord(name: n, hours: hours); edited = false } }
                    .buttonStyle(Bare(col: UI.orange, lit: UI.fg)).disabled(full).opacity(full ? 0.4 : 1)
            }.padding(.horizontal, 12).padding(.bottom, 8)
            line
            if here.world && we >= 600 {
                note("The worldwide picture only updates every \(Int((we / 60).rounded())) min, so a world timelapse can play once it has two, and an hour holds about \(Int((3600 / we).rounded()) + 1) pictures.")
            }
            if !store.tlErr.isEmpty { Text(store.tlErr).foregroundStyle(UI.bad).padding(.horizontal, 12).padding(.top, 6) }
            if recs.isEmpty { note("No timelapses yet.") }
            ForEach(recs) { r in
                recRow(r)
                if r.id != recs.last?.id { Rectangle().fill(Color(hex: 0x2a2a2c)).frame(height: 1) }
            }
        }
        .font(T.body).foregroundStyle(UI.fg2).lineSpacing(2)
    }
    private var line: some View { Rectangle().fill(UI.line).frame(height: 1) }
    private func note(_ s: String) -> some View { Text(s).font(T.caption).foregroundStyle(UI.dim).padding(.horizontal, 12).padding(.top, 6) }

    private func choice<V>(_ now: String, _ all: [(String, V)], _ pick: @escaping (V) -> Void) -> some View {
        SwiftUI.Menu {
            ForEach(Array(all.enumerated()), id: \.offset) { _, x in Button(x.0) { pick(x.1) } }
        } label: {
            Text(now + " ▾").font(T.body).foregroundStyle(UI.fg).fixedSize().padding(.vertical, 4).padding(.horizontal, 6)
                .background(UI.alt, in: RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).stroke(UI.line))
        }
    }
    private func pastRow(_ r: Rec) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("The past").bold().foregroundStyle(UI.fg)
                Spacer()
                if r.ready {
                    choice("last \(past) h", [1, 3, 6, 12, 24, 48].filter { Double($0) <= r.keepH }.map { ("last \($0) h", $0) }) { past = $0 }
                    Button("Play") { store.tlShown = false; store.tlOpen(r.id, fly: false, pastH: past) }.buttonStyle(Bare())
                }
            }
            Text("The whole world, always recording (the last \(g(r.keepH)) h are kept). Plays the globe, or the area in view in less detail than live. "
                 + (r.ready ? "Has the last \(tlDur(now() - r.first)) so far." : "Just started; \(r.next)."))
                .font(T.caption).foregroundStyle(UI.dim)
        }.padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 8)
    }
    private func recRow(_ r: Rec) -> some View {
        let span = r.first > 0 ? tlDur((r.last > 0 ? r.last : r.first) - r.first) : ""
        let snaps = r.ready && r.n > 0 ? " · \(commas(Double(r.n))) snapshot\(r.n == 1 ? "" : "s")" : ""
        let when = UTC(r.start).md + " " + UTC(r.start).hm + " · "
        let rest = snaps + " · " + (r.kind == "world" ? "worldwide" : g(r.nm) + " nm") + (r.peak > 0 ? " · up to \(r.peak) aircraft" : "")
        let state: Text = r.rec
            ? tx("● Recording", Color(hex: 0xff453a)) + tx(" \(r.ready ? span : r.first > 0 ? "first snapshot in, " + r.next : "waiting for the first snapshot") of \(tlDur(r.until - r.start))")
            : tx(r.ready ? span : r.first > 0 ? "only one snapshot, nothing to play" : "empty")
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(r.name).bold().foregroundStyle(UI.fg)
                (tx(when) + state + tx(rest)).font(T.caption).foregroundStyle(UI.dim)
            }
            Spacer(minLength: 0)
            if r.ready { Button(store.rp?.rec.id == r.id ? "Playing" : "Play") { store.tlShown = false; store.tlOpen(r.id, fly: true) }.buttonStyle(Bare()) }
            if r.rec { Button("Stop") { Task { await store.tlStop(r.id) } }.buttonStyle(Bare()) }
        }.padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// The playback controls, under the header.
struct ReplayBar: View {
    let rp: Replay
    let narrow: Bool
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { store.tlPlay(!rp.playing) } label: { Image(systemName: rp.playing ? "pause.fill" : "play.fill").font(.system(size: 11)).frame(width: 18, height: 14) }
                    .buttonStyle(Bare(on: true)).accessibilityLabel(rp.playing ? "Pause" : "Play").accessibilityIdentifier("replayPlay")
                Scrub(rp: rp)
                (tx(store.small ? "" : UTC(rp.shown).md + " ") + tx(UTC(rp.shown).hms + "Z")).foregroundStyle(UI.fg).fixedSize()
                if !store.small { Text(note).foregroundStyle(UI.dim).lineLimit(1) }
                HStack(spacing: 0) {
                    ForEach(store.small ? [rp.speeds[2], rp.speeds[5]] : rp.speeds, id: \.self) { v in
                        Button("\(v)×") { store.tlSpeed(v) }.buttonStyle(Bare(on: rp.speed == v, size: 12, v: 4, h: 4, lit: UI.orange))
                    }
                }
                if !(narrow && rp.fh != nil) { buttons }
            }
            if narrow && rp.fh != nil { HStack(spacing: 4) { Spacer(minLength: 0); buttons } }
        }
        .font(T.caption).foregroundStyle(UI.fg2)
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(Color(hex: 0x141416, 0.92), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(UI.line, lineWidth: 1))
        .uiBox("bar")
    }
    @ViewBuilder private var buttons: some View {
        let b: (Bool) -> Bare = { Bare(on: $0, size: 12, h: 5) }
        if rp.fh != nil {
            let _ = store.prefGen
            Button("Follow") { rp.follow.toggle(); rp.ing = 0 }.buttonStyle(b(rp.follow))
            Button("Traffic" + (rp.aroundLoading && store.pref("traffic") ? "…" : "")) { store.setPref("traffic", !store.pref("traffic")); store.fhFrames(rp) }
                .buttonStyle(b(store.pref("traffic")))
            Button("Profile") { store.setPref("prof", !store.pref("prof")) }.buttonStyle(b(store.pref("prof")))
        }
        let on = store.main.has("tags")
        Button("Tags") { for s in store.scopes { store.setLayer(s, "tags", !on) } }.buttonStyle(b(on))
        Button("Live ✕") { store.tlClose(quiet: false) }.buttonStyle(Bare(size: 12, h: 5, col: UI.fg2)).accessibilityLabel("Back to live traffic")
    }
    private var note: String {
        if rp.fh != nil { return "\(rp.rec.name) · \(tlDur(rp.t1 - rp.t0))" }
        let atEnd = rp.rec.rec && !rp.loading && rp.shown >= rp.t1 - 0.5
        return (rp.pastH > 0 ? "The past \(rp.pastH) h" : rp.rec.name) + " · " + (rp.loading ? "loading \(tlDur(rp.t1 - rp.t0))…" : tlDur(rp.t1 - rp.t0))
            + (rp.rec.rec ? " · ● REC" + (atEnd ? ", " + rp.rec.next : "") : "")
    }
}

/// The time slider.
private struct Scrub: View {
    let rp: Replay
    @Environment(Store.self) private var store
    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width - 14), t0 = rp.t0, span = max(1, rp.t1 - t0), f = clamp((rp.shown - t0) / span, 0, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(UI.soft).frame(height: 4)
                Capsule().fill(UI.orange).frame(width: 7 + w * f, height: 4)
                Circle().fill(UI.orange).frame(width: 14, height: 14).offset(x: w * f)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle().inset(by: -6))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { rp.drag = true; store.tlSeek(t0 + span * clamp(($0.location.x - 7) / w, 0, 1)) }
                .onEnded { _ in rp.drag = false })
        }
        .frame(minWidth: 60, maxWidth: .infinity).frame(height: 24)
        .accessibilityRepresentation { Slider(value: Binding(get: { rp.shown }, set: { store.tlSeek($0) }), in: rp.t0...max(rp.t1, rp.t0 + 1)) { Text("Time") } }
    }
}
