import SwiftUI

enum MenuPage { case main, altitude }

/// The phone's menu, as in Expected Weather: it slides up from the bottom, solid, over everything. Drag it down, or tap
/// above it, to close it.
struct BottomMenu: View {
    let size: CGSize
    let insets: EdgeInsets
    @Environment(Store.self) private var store
    @State private var page: MenuPage
    private let first: MenuPage
    @State private var open = false
    @State private var leaving = false
    @State private var drag: CGFloat = 0
    @State private var panelH: CGFloat = 600
    @State private var keys: CGFloat = .infinity          // where the keyboard starts, down the screen
    @FocusState private var focus: Int?

    init(first: MenuPage, size: CGSize, insets: EdgeInsets) {
        self.first = first; self.size = size; self.insets = insets
        _page = State(initialValue: first)
    }

    private var lift: CGFloat { max(0, size.height - keys) }
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(open ? 0.5 : 0).contentShape(Rectangle()).onTapGesture { close() }.accessibilityHidden(true)
            VStack(spacing: 0) {
                header
                FitScroll(most: max(80, min(size.height * 0.62, size.height - lift - insets.top - 64 - max(12, insets.bottom)))) {
                    VStack(alignment: .leading, spacing: 0) {
                        switch page { case .main: main; case .altitude: altitude }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.id(page)                                // each page starts at its top
            }
            .padding(.bottom, lift > 0 ? lift + 12 : max(12, insets.bottom))
            .frame(maxWidth: 520)
            .background(UI.bg, in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { panelH = $0 }
            .offset(y: open ? max(0, drag) : panelH + 40)
            .accessibilityAddTraits(.isModal).accessibilityAction(.escape) { close() }
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .onAppear {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            withAnimation(.snappy(duration: 0.28)) { open = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            if let f = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect { withAnimation(.easeOut(duration: 0.25)) { keys = f.minY } }
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            Capsule().fill(.white.opacity(0.25)).frame(width: 36, height: 4).padding(.top, 8)
            HStack(spacing: 0) {
                if page != first {
                    Button { go(first) } label: { Icon(name: .left, size: 20).foregroundStyle(UI.fg).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("Back")
                }
                Text(page == .main ? "Menu" : "Altitude filter").font(T.title).foregroundStyle(UI.fg).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { close() } label: { Icon(name: .x, size: 18).foregroundStyle(UI.dim).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Close menu")
            }
            .padding(.leading, page == first ? 20 : 4).padding(.trailing, 8)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(coordinateSpace: .global)
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                if v.translation.height > 80 || v.predictedEndTranslation.height > 220 { close() } else { withAnimation(.snappy(duration: 0.2)) { drag = 0 } }
            })
    }

    @ViewBuilder private var main: some View {
        row("Board", .board, on: store.boardShown && store.sideOpen) { store.tlShown = false; store.toggleBoard(); close() }
        row("Timelapses", .clock, on: store.tlShown, lit: store.rp != nil) { store.tlShown.toggle(); close() }
        row("Altitude filter", .altitude, value: store.altSummary) { go(.altitude) }
        line
        row("Play in playscope", .play) {
            close()
            Task { if let u = await store.playURL() { store.link = WebLink(url: u) } }
        }.disabled(!store.canPlay).opacity(store.canPlay ? 1 : 0.35)
    }

    @ViewBuilder private var altitude: some View {
        @Bindable var store = store
        card {
            box($store.altLoText, "Lowest", 0)
            rule
            box($store.altHiText, "Highest", 1)
        }.padding(.top, 4)
        Text("Feet, hundreds of feet or a flight level").font(T.small).foregroundStyle(UI.dim).padding(.horizontal, 32).padding(.top, 8)
        Text("Aircraft outside it").font(T.small).foregroundStyle(UI.dim).padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
        card {
            ForEach(Array(zip(Oth.allCases, ["Tags", "Short tags", "Dots", "Hidden"])), id: \.0) { o, name in
                let on = store.altOth == o
                if o != Oth.allCases.first { rule }
                Button { store.setAltOth(o) } label: {
                    HStack {
                        Text(name).foregroundStyle(UI.fg)
                        Spacer(minLength: 8)
                        if on { Icon(name: .check, size: 18).foregroundStyle(UI.link) }
                    }.cardRow()
                }.buttonStyle(CardRowStyle()).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        card {
            Toggle("Filter on", isOn: Binding(get: { store.altSet && !store.altOff }, set: { store.altOff = !$0; store.setAltFilter() }))
                .tint(UI.link).foregroundStyle(UI.fg).cardRow()
            rule
            Button { focus = nil; store.altLoText = ""; store.altHiText = "" } label: { Text("Clear").foregroundStyle(UI.fg).cardRow() }
                .buttonStyle(CardRowStyle())
        }.padding(.top, 16).disabled(!store.altSet).opacity(store.altSet ? 1 : 0.35)
    }
    private func card(@ViewBuilder _ c: () -> some View) -> some View {
        VStack(spacing: 0) { c() }.font(T.row).background(UI.card).clipShape(RoundedRectangle(cornerRadius: 14)).padding(.horizontal, 16)
    }
    private var rule: some View { Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.leading, 16) }
    private func box(_ t: Binding<String>, _ name: String, _ n: Int) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(UI.fg).accessibilityHidden(true)
            TextField("", text: t, prompt: Text("Any").foregroundColor(UI.dim))
                .foregroundStyle(UI.fg).multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.characters).autocorrectionDisabled()
                .focused($focus, equals: n).submitLabel(.done).onSubmit { focus = nil }
                .frame(maxWidth: .infinity, minHeight: 48)
                .accessibilityLabel("\(name) altitude")
        }.cardRow().onTapGesture { focus = n }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 20).padding(.vertical, 8) }
    private func row(_ title: String, _ icon: Icon.Name? = nil, on: Bool = false, lit: Bool = false, value: String? = nil, _ act: @escaping () -> Void) -> some View {
        Button { if !leaving { act() } } label: {
            HStack(spacing: 12) {
                if let icon { Icon(name: icon, size: 20).foregroundStyle(lit ? UI.orange : on ? UI.fg : UI.dim).frame(width: 24) }
                Text(title).font(T.font(16, on ? .semibold : .regular)).foregroundStyle(UI.fg)
                Spacer(minLength: 8)
                if let value {
                    Text(value).font(T.value).foregroundStyle(UI.dim).lineLimit(1)
                    Icon(name: .right, size: 16).foregroundStyle(UI.dim)
                }
                if on { Icon(name: .check, size: 18).foregroundStyle(UI.fg) }
            }
            .padding(.horizontal, 12).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle(on: on)).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func go(_ p: MenuPage) { focus = nil; withAnimation(.snappy(duration: 0.22)) { page = p } }
    private func close() {
        guard !leaving else { return }
        leaving = true; focus = nil
        withAnimation(.snappy(duration: 0.22)) { open = false } completion: { store.menu = nil }
    }
}

private struct MenuRowStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration c: Configuration) -> some View {
        c.label.background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(c.isPressed ? 0.16 : on ? 0.08 : 0))).padding(.horizontal, 8)
    }
}
private struct CardRowStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.background(.white.opacity(c.isPressed ? 0.08 : 0)) }
}
private extension View {
    func cardRow() -> some View { frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).padding(.horizontal, 16).contentShape(Rectangle()) }
}
