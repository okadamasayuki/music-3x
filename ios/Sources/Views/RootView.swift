import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var voice: VoiceCommands

    private enum Tab: Hashable { case library, recall, improve, settings }

    /// 帯より手前に重ねる画面。どちらもタブの帯まで覆う。
    ///
    /// 英作をタブの中の画面遷移で出すと、戻るときにタブの帯の再表示が
    /// 一拍遅れる。タブ全体を外側のスタックで包む手も試したが、入れ子の
    /// スタックへ積んだ瞬間に SwiftUI の内部検査で落ちる(検証で確認)。
    /// プレイヤーと同じ重ね方がいちばん素直で、帯は覆われるだけになる。
    private enum Opened: Equatable {
        case player(UUID)
        case recall(UUID)

        var trackID: UUID {
            switch self {
            case .player(let id), .recall(let id): return id
            }
        }
    }

    @State private var selectedTab: Tab = .library
    @State private var opened: Opened?
    /// 手前の画面を右へずらしている量。0 なら開いた状態。
    @State private var dragX: CGFloat = 0
    /// 画面の横幅。開くときの初期位置(画面の外)を決めるために覚えておく。
    @State private var screenWidth: CGFloat = 0
    /// 声で直前に切り替えた項目。言い直しで戻せるように覚えておく。
    @State private var lastVoiceToggle: (group: Int, becameLearned: Bool)?

    /// プレイヤーを前に出しているか。画面全体の明暗の切り替えに使う。
    private var isPlayerOpen: Bool {
        if case .player = opened { return true }
        return false
    }

    private var openedTrack: Track? {
        opened.flatMap { o in library.tracks.first(where: { $0.id == o.trackID }) }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let progress = min(max(dragX / width, 0), 1)   // 0=開いている 1=閉じきった
            let isOpen = openedTrack != nil

            ZStack(alignment: .leading) {
                tabs
                    // 奥の画面はわずかに左へ寄せておき、戻すにつれて定位置へ返す
                    .offset(x: isOpen ? -width * 0.22 * (1 - progress) : 0)
                    .overlay(
                        Color.black
                            .opacity(isOpen ? 0.18 * (1 - progress) : 0)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    )

                // タブより手前に重ねる。帯まで覆うことで、字幕に使える範囲が広がる。
                if let opened, let track = openedTrack {
                    Group {
                        switch opened {
                        case .player:
                            PlayerView(
                                track: track,
                                nowPlayingLines: currentLines,
                                onOpenNowPlaying: {
                                    if let id = player.currentTrackID { open(.player(id)) }
                                },
                                onBackDragChanged: { dragX = max(0, $0) },
                                onBackDragEnded: { translation, predicted in
                                    finish(translation: translation, predicted: predicted, width: width)
                                },
                                onClose: { close(width: width) }
                            )
                        case .recall:
                            RecallPracticeView(
                                track: track,
                                // 左上の戻る。なぞりの「戻しきった」と同じ道をたどる
                                onClose: { close(width: width) },
                                onBackDragChanged: { dragX = max(0, $0) },
                                onBackDragEnded: { translation, predicted in
                                    finish(translation: translation, predicted: predicted, width: width)
                                }
                            )
                        }
                    }
                    .background(Color(.systemBackground).ignoresSafeArea())
                    .offset(x: dragX)
                    .shadow(color: .black.opacity(0.3), radius: 12, x: -6)
                    // 入場効果(transition)は使わない。位置移動と薄れが混ざり、
                    // 中身だけが全幅に薄く描かれて残像のように見えるため。
                    // 位置は dragX だけで動かす。
                    .zIndex(1)
                }
            }
            .onAppear { screenWidth = width }
            .onChange(of: width) { screenWidth = $0 }
        }
        // 英→日(音源の一覧)とプレイヤーは暗い紺の画面なので、時計や電池の表示も
        // 白にそろえる。ほかのタブは端末が夜間モードでも白地で使う。
        .preferredColorScheme(isPlayerOpen || selectedTab == .library ? .dark : .light)
        #if os(macOS)
        // Mac では窓の帯にタブの切り替えと「iPhone から更新」を置く。プレイヤーを開いている間は、
        // iPhone で帯まで覆うのと同じく帯をしまう(戻るはプレイヤーの中にある)。
        // 日→英の練習は戻るボタンが帯に載るので、帯を残す。
        .toolbar {
            if opened == nil {
                ToolbarItem(placement: .primaryAction) { IPhoneSyncButton() }
            }
        }
        .toolbar(isPlayerOpen ? .hidden : .visible, for: .windowToolbar)
        #endif
        .onAppear {
            // 再生位置の保存はライブラリ側の責務なので、ここで橋渡しする
            player.onPositionChange = { [weak library] trackID, position in
                library?.updatePosition(position, for: trackID)
            }
            applySettings()
            // 既定の音源をミニプレイヤーへ載せておく。いつも同じ教材を聞く
            // 使い方で、「選んで、開いて、押す」の三手をひと押しに縮める。
            // 載せるだけで鳴らしはしない。断りなく音を出さないため。
            if player.currentTrackID == nil,
               let id = UUID(uuidString: settings.defaultTrackID),
               let track = library.tracks.first(where: { $0.id == id }) {
                player.load(
                    audioURL: library.audioURL(for: track),
                    subtitleURL: library.subtitleURL(for: track),
                    title: track.displayName,
                    trackID: track.id,
                    startAt: track.lastPosition
                )
                player.applyLearned(library.learnedGroups(for: track.id, cueCount: player.cues.count))
            }
            // 無音検証。ふだんの起動では何もしない(SkipAudit 参照)
            SkipAudit.startIfRequested(player: player, library: library)
            #if targetEnvironment(simulator) || (os(macOS) && DEBUG)
            // 検証用の合図の受け口。シミュレータ版と Mac の試験用ビルドにだけ入る(TestSignals 参照)
            TestSignals.install { name in
                // 合図で動かしている間は音を出さない。検証のたびに Mac から
                // 教材の声が流れて邪魔になるため。合図が届いた時点で必ず閉める。
                player.auditHardMuted = true
                SegmentPlayer.hardMuted = true
                switch name {
                case "music3x.recall.open":
                    selectedTab = .recall
                    if let first = library.tracks.first { open(.recall(first.id)) }
                case "music3x.tab.library": selectedTab = .library
                case "music3x.tab.recall": selectedTab = .recall
                case "music3x.tab.settings": selectedTab = .settings
                case "music3x.recall.back", "music3x.player.back":
                    close(width: max(screenWidth, 1))
                case "music3x.player.open":
                    selectedTab = .library
                    if let first = library.tracks.first { open(.player(first.id)) }
                case "music3x.player.unfollow":
                    NotificationCenter.default.post(name: .music3xUnfollow, object: nil)
                case "music3x.player.dock.open", "music3x.player.dock.close", "music3x.player.hidelearned":
                    NotificationCenter.default.post(
                        name: .music3xDock, object: nil,
                        userInfo: ["action": String(name.split(separator: ".").last ?? "")])
                case "music3x.player.play": player.play()
                case "music3x.player.pause": player.pause()
                case "music3x.player.prev": player.goToPreviousGroup()
                case "music3x.player.next": player.goToNextGroup()
                case "music3x.player.state":
                    NSLog("[TEST] active=%@ playing=%@ muted=%@ learned=%@ hasPrev=%@ hasNext=%@ time=%.2f",
                          player.activeGroupIndex.map(String.init) ?? "nil",
                          String(player.isPlaying),
                          String(player.auditHardMuted),
                          player.learnedGroups.sorted().map(String.init).joined(separator: ","),
                          String(player.hasPreviousGroup), String(player.hasNextGroup),
                          player.currentTime)
                default:
                    if name.hasPrefix("music3x.test.") {
                        NotificationCenter.default.post(
                            name: .music3xListeningTest, object: nil,
                            userInfo: ["action": String(name.split(separator: ".").last ?? "")])
                        return
                    }
                    if name.hasPrefix("music3x.player.jump."),
                       let n = Int(name.split(separator: ".").last ?? "") {
                        player.jumpToGroup(n)
                        return
                    }
                    if name.hasPrefix("music3x.player.learn."),
                       let n = Int(name.split(separator: ".").last ?? "") {
                        toggleLearned(n)
                        return
                    }
                    if name.hasPrefix("music3x.recall.reveal."),
                       let n = Int(name.split(separator: ".").last ?? "") {
                        NotificationCenter.default.post(
                            name: .music3xRevealRow, object: nil, userInfo: ["index": n])
                    }
                }
            }
            #endif
            voice.onMatch = { group in toggleLearned(group) }
            voice.onUndo = { undoLastToggle() }
            voice.focusGroup = { player.activeGroupIndex ?? player.highlightedGroupIndex }
            updateVoice()
        }
        .onChange(of: settings.skipInterval) { _ in applySettings() }
        .onChange(of: settings.skipLearned) { _ in applySettings() }
        .onChange(of: settings.defaultSpeed) { _ in applySettings() }
        .onChange(of: settings.showTranslation) { _ in applySettings() }
        .onChange(of: settings.repeatTrack) { _ in applySettings() }
        .onChange(of: settings.voiceControl) { _ in updateVoice() }
        // 再生の入り切りに合わせてマイクも入り切りする(電池のため)
        .onChange(of: player.isPlaying) { _ in updateVoice() }
        .onChange(of: player.currentTrackID) { _ in updateVocabulary() }
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                LibraryView(onOpen: { open(.player($0)) })
                    .safeAreaInset(edge: .bottom) { miniPlayer }
            }
            .environment(\.colorScheme, .dark)
            .tabItem { Label("英→日", systemImage: "character.bubble") }
            .tag(Tab.library)

            NavigationStack {
                RecallListView(onOpen: { open(.recall($0)) })
                    .safeAreaInset(edge: .bottom) { miniPlayer }
            }
            .environment(\.colorScheme, .light)
            .tabItem { Label("日→英", systemImage: "character.bubble.ja") }
            .tag(Tab.recall)

            // 改善メモは iPhone から家の Mac へ送るためのものなので、Mac 版には置かない
            #if os(iOS)
            NavigationStack {
                ImprovementListView()
                    .safeAreaInset(edge: .bottom) { miniPlayer }
            }
            .environment(\.colorScheme, .light)
            .tabItem { Label("改善", systemImage: "lightbulb") }
            .tag(Tab.improve)
            #endif

            NavigationStack {
                SettingsView()
                    .safeAreaInset(edge: .bottom) { miniPlayer }
            }
            .environment(\.colorScheme, .light)
            .tabItem { Label("設定", systemImage: "gearshape") }
            .tag(Tab.settings)
        }
    }

    /// 今かかっている音源。プレイヤー画面を閉じても操作を残すために使う。
    private var playingTrack: Track? {
        player.currentTrackID.flatMap { id in library.tracks.first { $0.id == id } }
    }

    /// 今かかっている項目の字幕。読み直しはまとめてあるので数行しか出ない。
    /// 訳を伏せる設定なら英文だけにして、プレイヤー画面と食い違わないようにする。
    private var currentLines: [String] {
        guard let index = player.highlightedGroupIndex,
              player.groups.indices.contains(index) else { return [] }
        let lines = player.groups[index].lines(in: player.cues).map(\.text)
        guard !settings.showTranslation else { return lines }
        let english = lines.filter { !$0.looksLikeTranslation }
        return english.isEmpty ? lines : english
    }

    /// タブの帯のすぐ上に出す小さい操作板。
    /// 画面を離れても鳴り続けるので、止める・戻るための手がかりを残しておく。
    @ViewBuilder
    private var miniPlayer: some View {
        if opened == nil, let track = playingTrack {
            MiniPlayerBar(
                title: track.displayName,
                lines: currentLines,
                isPlaying: player.isPlaying,
                progress: player.effectiveDuration > 0
                    ? player.effectiveTime(for: player.currentTime) / player.effectiveDuration
                    : 0,
                onOpen: { open(.player(track.id)) },
                onToggle: { player.togglePlayPause() }
            )
        }
    }

    /// 画面の外(右)へ置いてから、その場へ滑らせる。
    private func open(_ target: Opened) {
        let width = max(screenWidth, 1)
        opened = target
        dragX = width
        // 置いた直後に動かす。同じ描画のうちに動かすと、初期位置が無視される。
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.28)) { dragX = 0 }
        }
    }

    /// ボタンからの戻り。なぞりの「戻しきった」と同じ道をたどる。
    private func close(width: CGFloat) {
        finish(translation: width, predicted: width, width: width)
    }

    /// 指を離したとき、戻しきるか元へ返すかを決める。
    private func finish(translation: CGFloat, predicted: CGFloat, width: CGFloat) {
        let enough = translation > width * 0.3 || predicted > width * 0.6
        if enough {
            withAnimation(.easeOut(duration: 0.22)) { dragX = width }
            // ずれきってから実体を外す。先に外すと画面が一瞬飛んで見える。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                opened = nil
                dragX = 0
            }
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { dragX = 0 }
        }
    }

    private func updateVoice() {
        // 聞くのは鳴っている間だけ。止めたまま・画面を消したままでも
        // マイクと認識を回し続けると、聞く相手がいないのに電池を食い、
        // 端末が熱くなる。印を付けたい場面は再生中しかない。
        if settings.voiceControl, player.isPlaying {
            updateVocabulary()
            voice.start()
        } else {
            voice.stop()
            if !settings.voiceControl { voice.vocabulary = [:] }
            // 録音のために変えた音の設定を、再生だけの形へ戻す
            player.configureAudioSession()
        }
    }

    /// 声で指せる語の表を組み直す。使うときだけ作る。
    private func updateVocabulary() {
        guard settings.voiceControl, !player.groups.isEmpty else {
            voice.vocabulary = [:]
            return
        }
        voice.vocabulary = player.groups.spokenVocabulary(in: player.cues)
    }

    /// 聞き取った単語の項目の、覚えた印を入れ替える。
    /// すでに付いていれば外す。付けたのと同じ言い方で戻せるようにするため。
    /// 返すのは、その結果として印が付いたかどうか。
    @discardableResult
    private func toggleLearned(_ group: Int) -> Bool {
        guard let trackID = player.currentTrackID else { return false }
        let learned = !player.learnedGroups.contains(group)
        player.setLearned(learned, group: group)
        library.setLearned(learned, group: group, cueCount: player.cues.count, for: trackID)
        // 画面を見ずに使うので、振動で返す。付けたときと外したときで手触りを変える。
        UIImpactFeedbackGenerator(style: learned ? .medium : .soft).impactOccurred()
        lastVoiceToggle = (group, learned)
        return learned
    }

    /// 声で直前に切り替えた項目を元へ戻す。返すのは戻した単語。
    private func undoLastToggle() -> String? {
        guard let last = lastVoiceToggle,
              let trackID = player.currentTrackID,
              player.groups.indices.contains(last.group) else { return nil }
        let back = !last.becameLearned
        player.setLearned(back, group: last.group)
        library.setLearned(back, group: last.group, cueCount: player.cues.count, for: trackID)
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        lastVoiceToggle = nil
        let lines = player.groups[last.group].lines(in: player.cues)
            .map(\.text).filter { !$0.looksLikeTranslation }
        return lines.first ?? "直前の項目"
    }

    private func applySettings() {
        player.skipInterval = settings.skipInterval
        player.skipLearned = settings.skipLearned
        // 速度の操作はプレイヤー画面から外したので、設定を変えたら再生中でもすぐ反映する
        player.speed = settings.defaultSpeed
        player.showsTranslation = settings.showTranslation
        player.repeatTrack = settings.repeatTrack
    }
}

/// タブの帯の上に浮かせて出す、小さい再生操作板。
/// 押すとプレイヤー画面へ戻り、右端のボタンで止め直せる。
///
/// 帯に貼り付けると一覧の続きに見えて、操作板だと気づきにくい。
/// 周りに余白を取って浮かせ、角を丸めた縁と影を付けて一枚の札に見せる。
/// 塗りは単色にする(すりガラスは横から入る途中で後ろが透けるため。OpaqueBar 参照)。
struct MiniPlayerBar: View {
    let title: String
    /// 今かかっている項目の字幕。空なら音源の名前を出す。
    let lines: [String]
    let isPlaying: Bool
    /// 0〜1。細い線で今どのあたりかを示す。
    let progress: Double
    var onOpen: () -> Void
    var onToggle: () -> Void

    /// 暗い紺の画面(一覧・プレイヤー)の上では、同じ紺の札にする
    @Environment(\.colorScheme) private var colorScheme
    private var isNight: Bool { colorScheme == .dark }

    var body: some View {
        HStack(spacing: 12) {
            // 小さなジャケット風の印。帯ではなく「再生中のもの」だと一目で分かるように
            Image(systemName: isNight ? "waveform" : "music.note")
                .font(.body.weight(.semibold))
                .foregroundStyle(isNight ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
                .frame(width: 40, height: 40)
                .background {
                    if isNight {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Night.glow)
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    }
                }

            VStack(alignment: .leading, spacing: 6) {
                // 帯が厚くなりすぎないよう 2 行までにする。
                // ここは読むための場所ではなく、今どこかを知るための表示。
                if lines.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.prefix(2).enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(index == 0 ? .subheadline.weight(.medium) : .caption)
                                .foregroundStyle(index == 0 ? Color.primary : Color.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                // 目盛りは細い線だけにする。数字まで出すと帯が厚くなる。
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2))
                        Capsule()
                            .fill(isNight ? AnyShapeStyle(LinearGradient(colors: [Night.cyan, Night.blue],
                                                                         startPoint: .leading, endPoint: .trailing))
                                          : AnyShapeStyle(Color.accentColor))
                            .frame(width: proxy.size.width * min(max(progress, 0), 1))
                    }
                }
                .frame(height: 2)
            }

            Button(action: onToggle) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .foregroundStyle(isNight ? AnyShapeStyle(Night.cyan) : AnyShapeStyle(.tint))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("miniPlayerToggle")
            .accessibilityLabel(isPlaying ? "一時停止" : "再生")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isNight ? Night.card : Color(.systemBackground))
                .shadow(color: .black.opacity(isNight ? 0.35 : 0.14), radius: 10, x: 0, y: 3)
        )
        .overlay {
            if isNight {
                GlassEdge(cornerRadius: 16)
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(.separator), lineWidth: 0.75)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        // タブの帯から少し離して浮かせる。左右は浮いた帯の端とそろえる。
        // Mac は下にタブの帯が無く窓の下端になるので、少し多めに空ける
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, Platform.pick(iOS: 10, mac: 18))
        .onTapGesture(perform: onOpen)
        // 中の再生ボタンを外から押せるよう、ひとまとめにはしない
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
        .accessibilityLabel("再生中: \(title)")
    }
}
