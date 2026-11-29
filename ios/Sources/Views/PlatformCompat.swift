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

// MARK: - 文字の大きさ(設定の「文字の大きさ」と操作盤の AA)

/// 文字の大きさの設定を受け渡す。iPhone は端末の仕組み(Dynamic Type)でそのまま効くが、
/// Mac ではその仕組みが字の大きさを変えないので、ここで受け取って appFont が点数を引く。
private struct AppTextSizeKey: EnvironmentKey {
    static let defaultValue: DynamicTypeSize = .large
}

extension EnvironmentValues {
    var appTextSize: DynamicTypeSize {
        get { self[AppTextSizeKey.self] }
        set { self[AppTextSizeKey.self] = newValue }
    }
}

extension View {
    /// この中の appFont に、設定の文字の大きさを効かせる。
    @ViewBuilder
    func appTextSize(_ size: DynamicTypeSize) -> some View {
        #if os(macOS)
        self.environment(\.appTextSize, size)
        #else
        self.dynamicTypeSize(size)
        #endif
    }

    /// 設定の文字の大きさに合わせて変わる字。iPhone では .body などそのもの。
    func appFont(_ style: Font.TextStyle, design: Font.Design = .default, weight: Font.Weight? = nil) -> some View {
        modifier(AppFontModifier(style: style, design: design, weight: weight))
    }
}

private struct AppFontModifier: ViewModifier {
    let style: Font.TextStyle
    let design: Font.Design
    let weight: Font.Weight?
    @Environment(\.appTextSize) private var size

    func body(content: Content) -> some View {
        #if os(macOS)
        content.font(.system(size: AppTextMetrics.points(style, size),
                             weight: weight ?? AppTextMetrics.defaultWeight(style), design: design))
        #else
        if let weight {
            content.font(.system(style, design: design).weight(weight))
        } else {
            content.font(.system(style, design: design))
        }
        #endif
    }
}

/// iPhone の Dynamic Type の大きさの表(Apple のガイドライン)。Mac でも iPhone と同じ点数で出す。
enum AppTextMetrics {
    private static let order: [DynamicTypeSize] = [
        .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
        .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
    ]

    private static func table(_ style: Font.TextStyle) -> [CGFloat] {
        switch style {
        case .largeTitle: return [31, 32, 33, 34, 36, 38, 40, 44, 48, 52, 56, 60]
        case .title: return [25, 26, 27, 28, 30, 32, 34, 38, 43, 48, 53, 58]
        case .title2: return [19, 20, 21, 22, 24, 26, 28, 34, 39, 44, 50, 56]
        case .title3: return [17, 18, 19, 20, 22, 24, 26, 31, 37, 43, 49, 55]
        case .headline, .body: return [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
        case .callout: return [13, 14, 15, 16, 18, 20, 22, 26, 32, 38, 44, 51]
        case .subheadline: return [12, 13, 14, 15, 17, 19, 21, 25, 30, 36, 42, 49]
        case .footnote: return [12, 12, 12, 13, 15, 17, 19, 23, 27, 33, 38, 44]
        case .caption: return [11, 11, 11, 12, 14, 16, 18, 22, 26, 32, 37, 43]
        case .caption2: return [11, 11, 11, 11, 13, 15, 17, 20, 24, 29, 34, 40]
        default: return [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
        }
    }

    static func points(_ style: Font.TextStyle, _ size: DynamicTypeSize) -> CGFloat {
        let index = order.firstIndex(of: size) ?? 3
        return table(style)[index]
    }

    static func defaultWeight(_ style: Font.TextStyle) -> Font.Weight {
        style == .headline ? .semibold : .regular
    }
}
