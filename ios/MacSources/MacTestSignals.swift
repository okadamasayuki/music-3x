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
        for name in ["music3x.mac.snapshot", "music3x.mac.sync", "music3x.mac.state",
                     "music3x.mac.rec.start", "music3x.mac.rec.stop", "music3x.mac.auditsnap"] {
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

    /// 検証の録音で使う録音機(録っている間だけ持つ)
    static var recorder: SelfAudioRecorder?
    /// 見比べ用の基準音(defaults の auditPilot が真のときだけ鳴らす)
    static var pilot: SelfAudioRecorder.Pilot?
    private static var snapCount = 0

    /// 検証の途中で窓の中身を撮る。撮った時刻を AudioAudit に書き、録った音と照らし合わせる。
    static func auditSnapshot() {
        let dir = UserDefaults.standard.string(forKey: "auditDir") ?? NSTemporaryDirectory()
        snapCount += 1
        AudioAudit.log("snap \(snapCount)")
        snapshot(to: "\(dir)/snap-\(snapCount).png")
    }

    /// 窓の中身を PNG に書く。書き出し先は `defaults write com.okadamasayuki.music3x.mac snapshotPath <パス>`。
    static func snapshot(to explicitPath: String? = nil) {
        let path = explicitPath ?? UserDefaults.standard.string(forKey: "snapshotPath") ?? "/tmp/music3x-snapshot.png"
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
