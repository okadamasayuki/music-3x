import SwiftUI

// iPhone 版と Mac 版で同じ画面を組むための、書き分けの小道具。
// iPhone での見た目と動きは、ここを通しても今までと変わらない。

extension View {
    /// 角の丸い区切りの一覧。Mac には同じ形が無いので、近い .inset にする。
    @ViewBuilder
    func insetGroupedListStyle() -> some View {
        #if os(iOS)
        self.listStyle(.insetGrouped)
        #else
        self.listStyle(.inset)
        #endif
    }

    /// 全面に重ねる画面。Mac では窓いっぱいのシートにする。
    @ViewBuilder
    func fullScreenCoverCompat<Content: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
        self.fullScreenCover(isPresented: isPresented, content: content)
        #else
        self.sheet(isPresented: isPresented) {
            content().frame(minWidth: 420, idealWidth: 460, minHeight: 680, idealHeight: 860)
        }
        #endif
    }

    /// 下端のなぞりをホームバーより先に受ける(iPhone だけ)。
    @ViewBuilder
    func defersBottomSystemGestures(_ on: Bool) -> some View {
        #if os(iOS)
        self.defersSystemGestures(on: on ? .bottom : [])
        #else
        self
        #endif
    }

    /// 画面上部の帯を隠す(iPhone だけ。Mac の窓の帯は残す)。
    @ViewBuilder
    func hiddenNavigationBar() -> some View {
        #if os(iOS)
        self.toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }
}

extension ToolbarItemPlacement {
    /// 帯の左端。Mac では取り消しの位置。
    static var leadingBar: ToolbarItemPlacement {
        #if os(iOS)
        .navigationBarLeading
        #else
        .cancellationAction
        #endif
    }

    /// 帯の右端。Mac では主な操作の位置。
    static var trailingBar: ToolbarItemPlacement {
        #if os(iOS)
        .navigationBarTrailing
        #else
        .primaryAction
        #endif
    }
}

/// iPhone と Mac で値を変える。iPhone の画面の下にはホームバーの安全域があって、そこへ少し
/// 食い込ませて部品を置いているが、Mac の窓には安全域が無く、同じ値だと下端すれすれになる。
enum Platform {
    static func pick<T>(iOS: T, mac: T) -> T {
        #if os(macOS)
        return mac
        #else
        return iOS
        #endif
    }
}
