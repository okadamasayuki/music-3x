import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LibraryStore

    /// 無料の開発者アカウントで入れたアプリは 7 日で起動できなくなる。
    /// いつ入れ直しが要るのか、開かなくても分かるようにしておく。
    #if os(iOS)
    @ViewBuilder
    private var expirySection: some View {
        Section {
            if let date = InstallExpiry.formattedDate, let days = InstallExpiry.daysRemaining {
                HStack {
                    Text("使える期限")
                    Spacer()
                    Text(date)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("残り")
                    Spacer()
                    Text(days == 0 ? "期限切れ" : "\(days) 日")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(days == 0 ? Color.red
                                         : days <= 2 ? Color.orange : Color.primary)
                }
            } else {
                HStack {
                    Text("使える期限")
                    Spacer()
                    Text("確認できません")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    #endif

    /// 文字の大きさ。決めた結果をその場で確かめられるよう、
    /// フレーズ一覧と同じ組み方の見本を下に添える。
    private var textSizeSection: some View {
        Section {
            Slider(
                value: Binding(
                    get: { Double(settings.textSizeStep) },
                    set: { settings.textSizeStep = Int($0.rounded()) }
                ),
                in: 0...Double(AppSettings.textSizes.count - 1),
                step: 1,
                label: { Text("文字の大きさ") },
                minimumValueLabel: { Text("A").font(.system(size: 13)) },
                maximumValueLabel: { Text("A").font(.system(size: 24)) }
            )
            .accessibilityIdentifier("textSizeSlider")

            VStack(alignment: .leading, spacing: 0) {
                Text("declare")
                    .appFont(.body)
                Text("を宣言する")
                    .appFont(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .appTextSize(settings.textSize)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("textSizeSample")
        }
    }

    var body: some View {
        Form {
            textSizeSection

            // 再生速度と「覚えた項目を字幕から隠す」はプレイヤーの操作盤で変える(そこで決めた値を覚えておく)。
            // 覚えた項目を飛ばすのと、最後まで行ったら先頭から繰り返すのは、いつも入れてある。

            Section {
                // いつも聞く教材を決めておくと、開いたときからミニプレイヤーに
                // 載っていて、ひと押しで鳴らせる
                Picker("既定の音源", selection: $settings.defaultTrackID) {
                    Text("なし").tag("")
                    ForEach(library.tracks) { track in
                        Text(track.displayName).tag(track.id.uuidString)
                    }
                }
                .accessibilityIdentifier("defaultTrack")
            } footer: {
                Text("既定の音源は、アプリを開いたときからミニプレイヤーに載っていて、ひと押しで再生できます。")
            }
            #if os(macOS)
            // Mac 版: iPhone から写す・ほかのアプリの音で止める(MacSources/MacSettingsSections.swift)。
            // 使える期限は iPhone だけのもの。
            MacSettingsSections()
            #else
            // 改善メモの送り先はここに出さない。見ても意味が取れない文字列で、
            // 変える場面も Mac の名前を変えたときだけ。そのときはアプリ側の
            // 既定値(AppSettings.defaultImproveHost)を直して入れ直せば足りる。
            expirySection
            #endif
        }
        #if os(macOS)
        // Mac の既定の Form は見出しと説明が詰まって読みにくいので、iPhone と同じ札の並びにする
        .formStyle(.grouped)
        #endif
        .tightTop()
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}
