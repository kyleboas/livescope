import Foundation

// Runways and procedures in use, read from the airport's ATIS, as the web client does: the landing and departing runways
// (checked against the airport's runways), the approach types named for each, and SIDs or STARs named outright.
final class ProcUse {
    var arr: [(String, Set<String>)] = []                 // in the order the ATIS says them
    var dep: [String] = []
    var use = Set<String>()
    var arrSet: Set<String> { Set(arr.map(\.0)) }
    func row(_ r: ProcRow) -> Bool {
        if !use.contains((r.kind == "transition" ? "approach" : r.kind) + "|" + r.name) { return false }
        let side: Set<String> = r.kind == "sid" ? Set(dep) : r.kind == "star" ? arrSet : []
        return side.isEmpty || rwOk(r.trans, side)
    }
}

private var regexes: [String: NSRegularExpression] = [:]
private func rx(_ p: String) -> NSRegularExpression {
    if let r = regexes[p] { return r }
    let r = try! NSRegularExpression(pattern: p)
    regexes[p] = r
    return r
}
private func m(_ s: String, _ p: String) -> [String]? {
    guard let r = rx(p).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<r.numberOfRanges).map { Range(r.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}
private func all(_ s: String, _ p: String) -> [String] {
    rx(p).matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
}
private func sub(_ s: String, _ p: String, _ t: String) -> String {
    rx(p).stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
}

func rwKey(_ s: String) -> String? { m(s, "^0*(\\d{1,2})([LRCB]?)$").map { $0[1] + $0[2] } }
/// Does a SID's or STAR's runway transition (RW28L, RW28B for all the 28s, RW28) serve one of these runways?
func rwOk(_ tr: String, _ set: Set<String>) -> Bool {
    guard let t = m(tr, "^RW0*(\\d{1,2})([LRCB]?)$") else { return true }
    return set.contains { k in
        guard let q = m(k, "^(\\d+)([LRC]?)$") else { return false }
        return t[1] == q[1] && (t[2].isEmpty || t[2] == "B" || q[2].isEmpty || t[2] == q[2])
    }
}

private let SKIP = "\\b(CLSD|CLOSED|OTS|FREQ|CAUTION|CTN|CRANES?|INCURSIONS?|READ ?BACK|READBACKS|EXITING|BIRDS?|PAPI|LGTS|RVR|WIND ?SHEAR|BRAKING)\\b"
private let ARR = "^(ARR|ARRS|ARRIVALS?|LDG|LNDG|LANDING|LAND|APCH|APCHS|APPROACH|APPROACHES|ILS|LOC|VIS|VISUAL|RNAV|RNP|GPS|VOR|INST|LDA|NDB)$"
private let DEP = "^(DEP|DEPS|DEPG|DEPTG|DPTG|DEPARTING|DEPARTURES?|DEPART|TKOF|TAKEOFF|TAKEOFFS)$"
private let TYPE = ["ILS": "ILS", "LOC": "LOC", "LDA": "LOC", "VIS": "visual", "VISUAL": "visual", "RNAV": "RNAV", "RNP": "RNP", "GPS": "GPS",
                    "VOR": "VOR", "NDB": "NDB", "INST": "instrument"]
private let APP = ["ILS": "^(ILS|IGS)", "LOC": "^(LOC|LDA)", "RNAV": "^RNAV", "RNP": "RNP", "GPS": "^(RNAV \\(GPS\\)|GPS)", "VOR": "^VOR", "NDB": "^NDB", "instrument": ""]
private func isApp(_ type: String, _ name: String) -> Bool {
    guard let p = APP[type] else { return false }
    return p.isEmpty || m(name, p) != nil
}

private func readAtis(_ list: [AtisItem], _ ends: Set<String>) -> (u: ProcUse, named: Set<String>) {
    let u = ProcUse()
    var named = Set<String>()
    func expand(_ k: String) -> [String] {
        if let l = k.last, "LRC".contains(l) { return ends.contains(k) ? [k] : [] }
        return ends.filter { String($0.prefix { $0.isNumber }) == k }.sorted()
    }
    for x in list {
        var t = " " + x.text.uppercased() + " "
        named.formUnion(all(t, "\\b[A-Z]{3,5}\\d?\\b"))
        if let cut = rx("\\bNOTAMS?\\b|\\bNOTICES? TO AIR ?MEN\\b|\\.\\.\\.ADVS\\b").firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let r = Range(cut.range, in: t) { t = String(t[..<r.lowerBound]) }
        // the weather ends at the altimeter's sentence
        if let alt = t.range(of: "\\bA\\d{4}\\b", options: .regularExpression) {
            if let dot = t.range(of: ". ", range: alt.lowerBound..<t.endIndex) { t = String(t[t.index(after: dot.lowerBound)...]) } else { t = "" }
        } else if let dot = t.range(of: ". ") { t = String(t[t.index(after: dot.lowerBound)...]) }
        t = sub(t, "\\b(RWYS?|RYS?|RUNWAYS?)(\\d)", "$1 $2")
        t = sub(t, "\\b(\\d) (\\d)(?= ?(LEFT|RIGHT|CENTER)\\b)", "$1$2")
        for (w, l) in [("LEFT", "L"), ("RIGHT", "R"), ("CENTER", "C")] { t = sub(t, "\\b(\\d{1,2}) ?\(w)\\b", "$1\(l)") }
        for sen in sub(t, "\\.(\\s|$)", "\u{1}").components(separatedBy: "\u{1}") {
            if m(sen, SKIP) != nil { continue }
            var mode = x.type == "arr" ? "arr" : x.type == "dep" ? "dep" : "", types = Set<String>(), prev = "", lastRw = false
            for w in all(sen, "[A-Z0-9/]+|,") {
                if [",", "AND", "OR", "&", "TO"].contains(w) { continue }
                if let q = m(w, "^(\\d{1,2})([LRC])?$") {
                    if (!q[2].isEmpty || !prev.isEmpty) && !mode.isEmpty {
                        for k in expand(rwKey(w) ?? "") {
                            if mode == "dep" { if !u.dep.contains(k) { u.dep.append(k) } }
                            else if let i = u.arr.firstIndex(where: { $0.0 == k }) { u.arr[i].1.formUnion(types) }
                            else { u.arr.append((k, types)) }
                        }
                    }
                    prev = "rw"; lastRw = true
                    continue
                }
                prev = ""
                if m(w, DEP) != nil { mode = "dep"; prev = "kw" } else if m(w, ARR) != nil { mode = "arr"; prev = "kw" }
                if let ty = TYPE[w] { if lastRw { types = [] }; types.insert(ty); lastRw = false }
                if ["RWY", "RWYS", "RY", "RYS", "RUNWAY", "RUNWAYS"].contains(w) { prev = "kw" }
            }
        }
    }
    return (u, named)
}

extension Store {
    func procUse(_ id: String?) -> ProcUse? {
        guard let id, let d = atis[id], !d.items.isEmpty, let ap = procs[id], let info = homeInfo, info.id == id else { return nil }
        let key = d.items.map(\.text).joined(separator: "|")
        if let c = useCache[id], c.key == key { return c.u }
        let ends = Set(info.runways.flatMap { [rwKey($0.e1), rwKey($0.e2)] }.compactMap { $0 })
        let (u, named) = readAtis(d.items, ends)
        var out: ProcUse?
        if !u.arr.isEmpty || !u.dep.isEmpty {
            var byName: [String: [ProcRow]] = [:]
            for r in ap.rows { byName[(r.kind == "transition" ? "approach" : r.kind) + "|" + r.name, default: []].append(r) }
            let deps = Set(u.dep), arrs = u.arrSet
            for (k, rows) in byName {
                let kind = String(k.prefix { $0 != "|" }), name = String(k.dropFirst(kind.count + 1)), side = kind == "sid" ? deps : arrs
                if kind == "approach" { if arrs.isEmpty { u.use.insert(k) }; continue }
                let base = sub(name, "\\d+$", "")
                if side.isEmpty || (base.count >= 4 && named.contains(base)) || named.contains(name) { u.use.insert(k); continue }
                let rws = rows.filter { m($0.trans, "^RW\\d") != nil }
                if rws.isEmpty || rws.contains(where: { rwOk($0.trans, side) }) { u.use.insert(k) }
            }
            let apps = byName.keys.filter { $0.hasPrefix("approach|") }.map { String($0.dropFirst(9)) }
            for (rw, types) in u.arr {
                let cand = apps.filter { n in m(n, " RWY (\\d\\d[LRC]?)$").flatMap { rwKey($0[1]) } == rw }
                var pick = cand.filter { n in types.contains { isApp($0, n) } }
                if pick.isEmpty { pick = cand.filter { isApp("ILS", $0) } }
                if pick.isEmpty { pick = cand }
                for n in pick { u.use.insert("approach|" + n) }
            }
            out = u
        }
        useCache[id] = (key, out)
        return out
    }
}
