#if targetEnvironment(simulator) || (os(macOS) && DEBUG)
import Foundation

/// シミュレータの自動検証から画面を操作するための合図の受け口。
///
/// Mac 側から `xcrun simctl spawn <端末> notifyutil -p <名前>` で届く。
/// URL スキームは開くたびに確認ダイアログが出て自動化に使えないため、
/// こちらの仕組みを使う。実機向けのビルドには一行も含まれない。
/// Mac 版では試験用(Debug)のビルドにだけ入り、`notifyutil -p <名前>` で届く。
enum TestSignals {

    private static var handler: ((String) -> Void)?

    static func install(_ handler: @escaping (String) -> Void) {
        Self.handler = handler
        let names = ["music3x.recall.open", "music3x.recall.back",
                     "music3x.player.open", "music3x.player.open2", "music3x.player.openaudit", "music3x.player.jumpaudit", "music3x.player.learnaudit", "music3x.library.learnaudit", "music3x.player.back",
                     "music3x.player.play", "music3x.player.pause",
                     "music3x.player.prev", "music3x.player.next", "music3x.player.state",
                     "music3x.player.unfollow",
                     "music3x.player.dock.open", "music3x.player.dock.close",
                     "music3x.player.hidelearned",
                     "music3x.tab.library", "music3x.tab.recall", "music3x.tab.settings"]
            + (0..<10).map { "music3x.recall.reveal.\($0)" }
            + (0..<20).map { "music3x.player.jump.\($0)" }
            + (0..<20).map { "music3x.player.learn.\($0)" }
            + ["open", "reveal", "playjp", "know", "notyet", "undo", "shuffle", "close", "state", "auditall", "replay"].map { "music3x.test.\($0)" }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let callback: CFNotificationCallback = { _, _, name, _, _ in
            guard let raw = name?.rawValue else { return }
            let value = raw as String
            DispatchQueue.main.async { TestSignals.handler?(value) }
        }
        for name in names {
            CFNotificationCenterAddObserver(center, nil, callback, name as CFString, nil, .deliverImmediately)
        }
    }
}
#endif
