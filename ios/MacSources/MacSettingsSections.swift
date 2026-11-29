import AppKit
import SwiftUI

/// 設定タブのうち、Mac 版にだけあるもの。
struct MacSettingsSections: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var sync: IPhoneSync
    @EnvironmentObject private var otherAudio: OtherAudioWatcher

    var body: some View {
        Section {
            HStack {
                IPhoneSyncButton()
                Spacer()
                if sync.isRunning { ProgressView().controlSize(.small) }
            }
            if let progress = sync.progress {
                Text(progress)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let message = sync.lastMessage {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message)
                        .foregroundStyle(sync.lastSucceeded ? Color.primary : Color.red)
                    if let date = sync.lastDate {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
            }
        } header: {
            Text("iPhone から更新")
        } footer: {
            Text("iPhone が同じ Wi-Fi にあるときに押すと、iPhone の音源・字幕・覚えた印・続きの位置をこの Mac へ写します。Mac で付けた印は iPhone の状態で上書きされます。")
        }

        Section {
            Toggle(isOn: $settings.pauseForOtherAudio) {
                Text("ほかのアプリが鳴ったら一時停止")
            }
            if settings.pauseForOtherAudio {
                if let name = otherAudio.audibleAppName {
                    Label("いま鳴っている: \(name)", systemImage: "speaker.wave.2")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if otherAudio.levelAccess != .granted {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("音の大きさで確かめるには「システムオーディオ録音」の許可が要ります。許可が無い間は、Chrome の動画を止めてから再開するまで 10 秒ほどかかります。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("許可する") { otherAudio.requestAccess() }
                            Button("システム設定を開く") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }
                }
            }
        } header: {
            Text("ほかのアプリの音")
        } footer: {
            Text("Chrome で YouTube などを見始めると止まり、動画を止めるか見終わると続きから再生します。自分で止めていたときは再開しません。音は大きさを確かめるだけで、録音も保存もしません。")
        }

        Section {
            Button("音源のフォルダを Finder で開く") {
                NSWorkspace.shared.open(library.mediaDirectory)
            }
        }
    }
}

/// 「iPhone から更新」のボタン。設定タブと窓の帯の両方に置く。
struct IPhoneSyncButton: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var sync: IPhoneSync

    var body: some View {
        Button {
            Task { await sync.run(into: library, player: player) }
        } label: {
            Label("iPhone から更新", systemImage: "iphone.and.arrow.forward")
        }
        .disabled(sync.isRunning)
        .help("iPhone の音源・字幕・覚えた印・続きの位置をこの Mac へ写します(⌘R)")
    }
}
