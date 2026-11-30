import SafariServices
import SwiftUI

struct RootView: View {
    @State private var store = Store.shared
    @State private var headH: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            let ins = geo.safeAreaInsets
            let full = CGSize(width: geo.size.width + ins.leading + ins.trailing, height: geo.size.height + ins.top + ins.bottom)
            screen(full, ins).frame(width: full.width, height: full.height).ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .background(.black)
        .environment(store)
        .fullScreenCover(item: Bindable(store).link) { l in Safari(url: l.url).ignoresSafeArea() }
        .statusBarHidden(false)
    }

    @ViewBuilder private func screen(_ full: CGSize, _ ins: EdgeInsets) -> some View {
        let small = full.width <= 820 || full.height <= 500, tall = full.width <= full.height
        let side = !small && store.sideOpen
        let w = full.width - (side ? 331 : 0)
        let mapIns = EdgeInsets(top: ins.top, leading: ins.leading, bottom: ins.bottom, trailing: side ? 0 : ins.trailing)
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                wrap(CGSize(width: w, height: full.height), mapIns, tall: tall, small: small)
                if side {
                    Rectangle().fill(UI.line).frame(width: 1)
                    SidePanel(most: full.height - ins.top - ins.bottom).closesPopup().padding(.top, ins.top).padding(.bottom, ins.bottom).frame(width: 330).frame(maxHeight: .infinity, alignment: .top).background(UI.bg)
                }
            }
            if small && store.sideOpen {
                if tall {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        SidePanel(most: min(full.height * 0.55, 520) - ins.bottom).closesPopup().padding(.bottom, ins.bottom)
                            .frame(maxWidth: .infinity).background(UI.card)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
                            .shadow(color: .black.opacity(0.5), radius: 12, y: -8)
                    }.transition(.move(edge: .bottom))
                } else {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle().fill(UI.line).frame(width: 1)
                        SidePanel(most: full.height - headH + 8).closesPopup().padding(.trailing, ins.trailing)
                            .frame(width: min(330 + ins.trailing, full.width / 2)).frame(maxHeight: .infinity, alignment: .top).background(UI.bg.opacity(0.97))
                    }.padding(.top, headH - 8).transition(.move(edge: .trailing))
                }
            }
            Header(width: w, insets: mapIns).frame(width: w).closesPopup()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headH = $0 }
            if let p = store.popup { PopupView(p: p, size: full, insets: ins).id(p.id) }
            if let m = store.menu { BottomMenu(first: m, size: full, insets: ins) }
        }
        .animation(.easeOut(duration: 0.18), value: small && store.sideOpen)
        .onChange(of: small, initial: true) { _, v in store.small = v }
    }

    private func wrap(_ size: CGSize, _ ins: EdgeInsets, tall: Bool, small: Bool) -> some View {
        let top = headH - 4, narrow = size.width <= 480, split = store.layout != .one
        let a = split ? (store.layout == .big ? 2.0 / 3 : 0.5) : 1
        let first = !split ? size : tall ? CGSize(width: size.width, height: ((size.height - 2) * a).rounded()) : CGSize(width: ((size.width - 2) * a).rounded(), height: size.height)
        let second = tall ? CGSize(width: size.width, height: size.height - 2 - first.height) : CGSize(width: size.width - 2 - first.width, height: size.height)
        let stack = tall ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        func tiles(_ menus: Bool) -> some View {
            stack {
                Tile(scope: store.scopes[0], insets: EdgeInsets(top: 0, leading: ins.leading, bottom: split && tall ? 0 : ins.bottom, trailing: 0),
                     top: top, size: first, narrow: size.width < 560, menus: menus)
                if split {
                    Tile(scope: store.scopes[1], insets: EdgeInsets(top: 0, leading: tall ? ins.leading : 0, bottom: ins.bottom, trailing: 0),
                         top: tall ? 8 : top, size: second, narrow: size.width < 560, menus: menus)
                }
            }
        }
        return ZStack(alignment: .topLeading) {
            tiles(false).background(Color(hex: 0x1c1c1c))
            FilterBar()
                .padding(.trailing, max(8, ins.trailing))
                .padding(.bottom, split ? 0 : max(small ? 6 : 8, ins.bottom) + (size.width < 560 ? small ? 36 : 28 : 0))   // over the scope's buttons where both don't fit
                .padding(.top, split ? top + (store.rp != nil ? 36 : 0) : 0)
                .frame(width: size.width, height: size.height, alignment: split ? .topTrailing : .bottomTrailing)
            tiles(true)
            if !store.groundNote.isEmpty {
                Text(store.groundNote).font(T.caption).foregroundStyle(Color(hex: 0x666666)).lineLimit(1)
                    .padding(.horizontal, 8).uiBox("note").allowsHitTesting(false)
                    .frame(width: size.width).padding(.top, top + 2 + (store.rp != nil ? 36 : 0) + (split && narrow ? 34 : 0))
            }
            if let rp = store.rp {
                ReplayBar(rp: rp, narrow: narrow).frame(maxWidth: min(900, size.width - 16 - ins.leading - ins.trailing))
                    .frame(width: size.width).padding(.top, top)
            }
            if store.tlShown {
                TimelapsePanel(most: size.height - top - 8 - ins.bottom).frame(width: min(340, size.width - 16))
                    .padding(.trailing, max(8, ins.trailing)).padding(.top, top)
                    .frame(width: size.width, alignment: .trailing)
            }
        }
    }
}

struct Safari: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let v = SFSafariViewController(url: url)
        v.preferredBarTintColor = UIColor(UI.bg); v.preferredControlTintColor = .white
        return v
    }
    func updateUIViewController(_ v: SFSafariViewController, context: Context) {}
}
