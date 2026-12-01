import SwiftUI

// The web client's colours and text.
extension Color {
    init(hex: UInt32, _ a: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: a)
    }
}
enum UI {
    static let bg = Color(hex: 0x1c1c1e), line = Color(hex: 0x38383a), fg = Color(hex: 0xf2f2f7), fg2 = Color(hex: 0xc7c7cc), dim = Color(hex: 0x98989f)
    static let alt = Color(hex: 0x232325), soft = Color(hex: 0x3a3a3c), card = Color(hex: 0x2c2c2e), bad = Color(hex: 0xff6961)
    static let orange = Color(hex: 0xff9f0a), link = Color(hex: 0x7aa2ff), green = Color(hex: 0x6ee36e), off = Color(hex: 0x555555), lit = Color(hex: 0xbbbbbb)
    static let panel = Color(hex: 0x1c1c1e, 0.98)
}
/// Expected Weather's type: the system font, with digits all one width. (The scope's own text is in Gfx.swift.)
enum T {
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight).monospacedDigit() }
    static let title = font(17, .semibold)
    static let row = font(16), value = font(15)           // a menu's rows, and what's chosen in them
    static let label = font(13, .semibold)                // controls
    static let body = font(13), caption = font(12)
    static let small = font(11, .medium), tick = font(10)
    /// How wide a digit of the body text is: the tables' columns are counted in them.
    static let digit: CGFloat = 8.2
}

/// A bare text button, as in the web client: dim, lit while on.
struct Bare: ButtonStyle {
    var on = false
    var size: CGFloat = 13
    var weight: Font.Weight? = nil                        // semibold, or medium where it's small
    var v: CGFloat = 5, h: CGFloat = 7
    var col = UI.dim, lit = UI.fg
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(T.font(size, weight ?? (size < 13 ? .medium : .semibold))).lineLimit(1).fixedSize()
            .foregroundStyle(on || configuration.isPressed ? lit : col)
            .padding(.vertical, v).padding(.horizontal, h)
            .contentShape(Rectangle().inset(by: -4))
    }
}
/// A menu row: lit while pressed.
struct Row: ButtonStyle {
    var v: CGFloat = 8, h: CGFloat = 10
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(T.value).foregroundStyle(UI.fg2).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, v).padding(.horizontal, h)
            .background(configuration.isPressed ? UI.soft : .clear)
            .contentShape(Rectangle())
    }
}

extension View {
    /// A floating panel's box.
    func floating(_ r: CGFloat = 10, _ fill: Color = UI.bg) -> some View {
        background(fill).clipShape(RoundedRectangle(cornerRadius: r))
            .overlay(RoundedRectangle(cornerRadius: r).stroke(UI.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
    }
    /// Data tags keep clear of this, while it's on screen.
    func uiBox(_ key: String) -> some View { modifier(UIBox(key: key)) }
    func textShadow() -> some View { shadow(color: .black, radius: 1.5).shadow(color: .black, radius: 3) }
}
private struct UIBox: ViewModifier {
    let key: String
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Store.shared.setBox(key, $0) }
            .onDisappear { Store.shared.setBox(key, nil) }
    }
}

/// Scrolls only once its content is taller than `most`.
struct FitScroll<C: View>: View {
    var most: CGFloat
    @ViewBuilder var content: C
    @State private var h: CGFloat = 1
    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { h = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: max(1, min(h, most)))
    }
}

/// Text built from coloured pieces.
func tx(_ s: String, _ c: Color? = nil) -> Text { c.map { Text(verbatim: s).foregroundColor($0) } ?? Text(verbatim: s) }

/// The web client's icons, on a 24 by 24 grid.
struct Icon: View {
    enum Name { case layers, one, big, even, play, clock, menu, search, board, altitude, left, right, x, check }
    let name: Name
    var size: CGFloat = 14
    var body: some View {
        Canvas { c, sz in
            c.scaleBy(x: sz.width / 24, y: sz.height / 24)
            c.stroke(Self.path(name), with: .foreground, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }.frame(width: size, height: size)
    }
    static func path(_ n: Name) -> Path {
        var p = Path()
        func line(_ pts: (Double, Double)..., close: Bool = false) {
            p.addLines(pts.map { CGPoint(x: $0.0, y: $0.1) })
            if close { p.closeSubpath() }
        }
        switch n {
        case .layers:
            line((12, 4), (4, 8), (12, 12), (20, 8), close: true)
            line((4, 12), (12, 16), (20, 12)); line((4, 16), (12, 20), (20, 16))
        case .one: p.addRoundedRect(in: CGRect(x: 3, y: 3, width: 18, height: 18), cornerSize: CGSize(width: 2, height: 2))
        case .big: p.addRoundedRect(in: CGRect(x: 4, y: 4, width: 16, height: 16), cornerSize: CGSize(width: 2, height: 2)); line((15, 4), (15, 20))
        case .even: p.addRoundedRect(in: CGRect(x: 3, y: 3, width: 18, height: 18), cornerSize: CGSize(width: 1, height: 1)); line((12, 3), (12, 21))
        case .play: line((7, 5), (7, 19), (19, 12), close: true)
        case .menu: line((4, 6), (20, 6)); line((4, 12), (20, 12)); line((4, 18), (20, 18))
        case .board: line((5, 20), (5, 12)); line((12, 20), (12, 4)); line((19, 20), (19, 9))
        case .altitude: line((3, 7), (7, 3), (11, 7)); line((7, 3), (7, 20)); line((13, 17), (17, 21), (21, 17)); line((17, 4), (17, 21))
        case .left: line((15, 6), (9, 12), (15, 18))
        case .right: line((9, 6), (15, 12), (9, 18))
        case .x: line((6, 6), (18, 18)); line((18, 6), (6, 18))
        case .check: line((5, 12), (10, 17), (20, 7))
        case .search: p.addEllipse(in: CGRect(x: 4, y: 4, width: 13, height: 13)); line((15.5, 15.5), (20.5, 20.5))
        case .clock:
            line((12, 8), (12, 12), (14, 14))
            p.move(to: CGPoint(x: 3.05, y: 11))
            p.addArc(center: CGPoint(x: 12, y: 12), radius: 9, startAngle: .degrees(186.4), endAngle: .degrees(160.5), clockwise: false)
            line((3.05, 20), (3.05, 15), (8.05, 15))
        }
        return p
    }
}
