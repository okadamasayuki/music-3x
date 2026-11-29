import SwiftUI

/// Mac mini で使うデスクトップ版の入り口。
///
/// 画面は iPhone 版の RootView をそのまま使う(同じアプリとして使えるように)。
/// Mac にしかないものは二つ:
/// - iPhone の印・続きの位置・音源をこちらへ写す「iPhone から更新」(IPhoneSync)
/// - ほかのアプリ(Chrome の YouTube など)が鳴り出したら止め、止んだら再開する(OtherAudioWatcher)
@main
struct Music3xMacApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = PlayerEngine()
    @StateObject private var settings = AppSettings()
    @StateObject private var voice = VoiceCommands()
    @StateObject private var sync = IPhoneSync()
    @StateObject private var otherAudio = OtherAudioWatcher()

    var body: some Scene {
        Window("倍速プレイヤー", id: "main") {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(settings)
                .environmentObject(voice)
                .environmentObject(sync)
                .environmentObject(otherAudio)
                .frame(minWidth: 380, idealWidth: 460, minHeight: 600, idealHeight: 880)
                .onAppear {
                    KeyShortcuts.install(player: player)
                    otherAudio.attach(player: player)
                    otherAudio.isEnabled = settings.pauseForOtherAudio
                    #if DEBUG
                    MacTestSignals.install { name in
                        switch name {
                        case "music3x.mac.snapshot": MacTestSignals.snapshot()
                        case "music3x.mac.sync": Task { await sync.run(into: library, player: player) }
                        case "music3x.mac.state":
                            MacTestSignals.writeState([
                                "tracks=\(library.tracks.count)",
                                "sync=\(sync.lastMessage ?? "-")",
                                "playing=\(player.isPlaying) time=\(String(format: "%.2f", player.currentTime)) muted=\(player.auditHardMuted)",
                                "other=\(otherAudio.audibleAppName ?? "-") pausedByOthers=\(otherAudio.pausedByOthers) access=\(otherAudio.levelAccess) enabled=\(otherAudio.isEnabled)",
                                otherAudio.debugMeterInfo,
                                "learned=\(player.learnedGroups.count) track=\(player.title)",
                            ])
                        default: break
                        }
                    }
                    #endif
                }
                .onChange(of: settings.pauseForOtherAudio) { otherAudio.isEnabled = $0 }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    library.refresh()
                }
        }
        .defaultSize(width: 460, height: 880)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // スペース・左右の矢印は KeyShortcuts で受ける(メニューに付けると文字入力の空白まで奪うため)
            CommandMenu("再生") {
                Button(player.isPlaying ? "一時停止(スペース)" : "再生(スペース)") { player.togglePlayPause() }
                    .disabled(player.currentTrackID == nil)
                Button("前の項目(←)") { player.goToPreviousGroup() }
                    .disabled(player.currentTrackID == nil)
                Button("次の項目(→)") { player.goToNextGroup() }
                    .disabled(player.currentTrackID == nil)
            }
            CommandGroup(after: .newItem) {
                Button("iPhone から更新") {
                    Task { await sync.run(into: library, player: player) }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(sync.isRunning)
            }
        }
    }
}

/// スペースで再生と一時停止、左右の矢印で前後の項目。
/// 文字を打っている最中(名前の変更など)は横取りしない。
enum KeyShortcuts {
    private static var monitor: Any?

    static func install(player: PlayerEngine) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak player] event in
            guard let player, player.currentTrackID != nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  !(NSApp.keyWindow?.firstResponder is NSText) else { return event }
            switch event.keyCode {
            case 49: player.togglePlayPause()       // スペース
            case 123: player.goToPreviousGroup()    // ←
            case 124: player.goToNextGroup()        // →
            default: return event
            }
            return nil
        }
    }
}
