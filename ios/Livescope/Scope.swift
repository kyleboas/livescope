import SwiftUI

/// One scope tile: its view, its layers, and what was drawn on it last.
@MainActor @Observable final class Scope: Identifiable {
    let n: Int
    nonisolated var id: Int { n }
    var layers: Set<String>
    var basemap: String                                  // "", "map" or "sat"
    var apt: Airport?                                    // a split scope's own airport, else nil (it follows the one picked)
    var layersOpen = false
    var aptOpen = false

    @ObservationIgnored var view: ViewPos
    @ObservationIgnored var size = CGSize.zero
    @ObservationIgnored var areaKey = ""
    @ObservationIgnored weak var canvas: ScopeCanvas?
    @ObservationIgnored var drawn: [Drawn] = []
    @ObservationIgnored var tags = TagState()
    @ObservationIgnored var worldPts: [WorldPt] = []
    @ObservationIgnored var worldPtsT = 0.0
    @ObservationIgnored var worldPtsAll = true
    @ObservationIgnored var uiBoxes: [String: CGRect] = [:]   // the controls over the scope, which tags keep clear of

    init(_ n: Int, _ v: ViewPos) {
        self.n = n; view = v
        let d = UserDefaults.standard
        var on = LAYERS_ON
        for (k, v) in d.dictionary(forKey: Scope.lkey(n)) as? [String: Bool] ?? [:] { if v { on.insert(k) } else { on.remove(k) } }
        layers = on
        basemap = d.string(forKey: Scope.lkey(n) + "-basemap") ?? ""
    }
    private static func lkey(_ n: Int) -> String { "livescope-layers" + (n > 0 ? "-\(n)" : "") }
    func has(_ k: String) -> Bool { layers.contains(k) }
    func save() {
        var m: [String: Bool] = [:]
        for l in LAYERS where l.key != "#" && l.key != "othop" { m[l.key] = layers.contains(l.key) }
        UserDefaults.standard.set(m, forKey: Scope.lkey(n))
        UserDefaults.standard.set(basemap, forKey: Scope.lkey(n) + "-basemap")
    }
    var proj: Projection { Projection(view, size) }
    var viewNm: Double { proj.viewNm }
}

struct Drawn { let a: Aircraft; let x, y: Double; let dim: Bool }

struct Follow { let id: String; let scope: Scope; var lost = 0.0, vc = 0.0; var cs: String }
struct Measure {
    struct End { var at: LL; var id: String? }
    let scope: Scope
    var a, b: End
}
