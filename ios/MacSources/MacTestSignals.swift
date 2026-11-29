#if DEBUG
import AppKit
import Foundation

/// Mac 版の試験用の合図(Debug ビルドだけ)。`notifyutil -p music3x.mac.<名前>` で届く。
/// 画面が鍵をかけられていても確かめられるよう、窓の中身を自分で絵にして書き出す。
enum MacTestSignals {
    private static var handler: ((String) -> Void)?

    static func install(_ handler: @escaping (String) -> Void) {
        Self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let callback: CFNotificationCallback = { _, _, name, _, _ in
            guard let raw = name?.rawValue else { return }
            let value = raw as String
            DispatchQueue.main.async { MacTestSignals.handler?(value) }
        }
        for name in ["music3x.mac.snapshot", "music3x.mac.sync", "music3x.mac.state"] {
            CFNotificationCenterAddObserver(center, nil, callback, name as CFString, nil, .deliverImmediately)
        }
    }

    /// 状態を文字で書く(NSLog は統合ログに残らないことがあるため)。書き出し先は snapshotPath の .txt。
    static func writeState(_ lines: [String]) {
        let path = (UserDefaults.standard.string(forKey: "snapshotPath") ?? "/tmp/music3x-snapshot.png")
            .replacingOccurrences(of: ".png", with: ".txt")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = ([stamp] + lines).joined(separator: "\n") + "\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// 窓の中身を PNG に書く。書き出し先は `defaults write com.okadamasayuki.music3x.mac snapshotPath <パス>`。
    static func snapshot() {
        let path = UserDefaults.standard.string(forKey: "snapshotPath") ?? "/tmp/music3x-snapshot.png"
        for (n, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
            view.cacheDisplay(in: bounds, to: rep)
            let target = n == 0 ? path : path.replacingOccurrences(of: ".png", with: "-\(n).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: target))
            NSLog("[TEST] snapshot %@ %@", target, NSStringFromRect(window.frame))
        }
    }
}
#endif
