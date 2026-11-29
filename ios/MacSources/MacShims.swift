import AppKit
import SwiftUI

// iPhone 版の画面を Mac でもそのまま組み立てるための、名前の置き換え。
// iPhone にしかない部品(振動、画面上部の帯の出し方など)は、Mac では何もしないものに置き換える。
// 振る舞いを変えたいものは、ここではなく呼ぶ側で #if os(macOS) を使って書き分ける。

// MARK: - 振動(Mac には無いので何もしない)

final class UIImpactFeedbackGenerator {
    enum FeedbackStyle { case light, medium, heavy, soft, rigid }
    init(style: FeedbackStyle = .medium) {}
    func prepare() {}
    func impactOccurred() {}
    func impactOccurred(intensity: CGFloat) {}
}

final class UINotificationFeedbackGenerator {
    enum FeedbackType { case success, warning, error }
    init() {}
    func prepare() {}
    func notificationOccurred(_ type: FeedbackType) {}
}

final class UISelectionFeedbackGenerator {
    init() {}
    func prepare() {}
    func selectionChanged() {}
}

// MARK: - 色(UIColor の名前を NSColor で引けるように)

extension NSColor {
    static var systemBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemBackground: NSColor { .underPageBackgroundColor }
    static var tertiarySystemBackground: NSColor { .controlBackgroundColor }
    static var systemGroupedBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemGroupedBackground: NSColor { .controlBackgroundColor }
    static var tertiarySystemGroupedBackground: NSColor { .underPageBackgroundColor }
    static var separator: NSColor { .separatorColor }
    static var opaqueSeparator: NSColor { .gridColor }
    static var label: NSColor { .labelColor }
    static var secondaryLabel: NSColor { .secondaryLabelColor }
    static var tertiaryLabel: NSColor { .tertiaryLabelColor }
    static var systemFill: NSColor { .quaternaryLabelColor }
    static var secondarySystemFill: NSColor { .quaternaryLabelColor }
    static var tertiarySystemFill: NSColor { .quaternaryLabelColor }
    static var quaternarySystemFill: NSColor { .quaternaryLabelColor }
    static var systemGray2: NSColor { .systemGray }
    static var systemGray3: NSColor { .systemGray }
    static var systemGray4: NSColor { .systemGray }
    static var systemGray5: NSColor { .systemGray }
    static var systemGray6: NSColor { .systemGray }
}

// MARK: - 画面上部の帯(Mac の窓には無いので何もしない)

enum MacTitleDisplayMode { case inline, large, automatic }

extension View {
    func navigationBarTitleDisplayMode(_ mode: MacTitleDisplayMode) -> some View { self }
}
