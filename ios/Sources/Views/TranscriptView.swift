import SwiftUI

/// 字幕を 1 行 1 フレーズで並べ、再生位置に合わせて追従させる画面。
/// 項目ごとに「覚えた」印を付けられ、印の付いた項目は再生時に飛ばせる。
struct TranscriptView: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var settings: AppSettings

    /// 覚えた印の変更を保存するために呼び出し側へ渡す
    var onToggleLearned: (Int, Bool) -> Void

    /// 再生位置に追従しているか。手で動かすと外れる。戻すボタンは操作盤の上に
    /// 乗せてあり(盤と一緒に動かすため)、状態はプレイヤー側と分け合う。
    @Binding var isFollowing: Bool

    /// 一覧のいちばん上に見えている項目。覚えた項目を隠す・出すと並びの長さが大きく変わるので、
    /// 読んでいた場所へ戻すのに使う。スクロールのたびに変わるが、画面の描き直しは要らないので
    /// 見張られない入れ物に入れておく。
    @State private var topRow = TopRowBox()

    /// 画面に出す項目。設定によっては覚えた分を伏せる。
    private var visibleGroups: [SubtitleGroup] {
        settings.hideLearned
            ? player.groups.filter { !player.learnedGroups.contains($0.id) }
            : player.groups
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if visibleGroups.isEmpty {
                    emptyNotice
                } else {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleGroups) { group in
                            GroupBlock(
                                group: group,
                                lines: displayLines(of: group),
                                textSize: settings.textSize,
                                // 項目が再生中なら、英文も訳もまとめて強調する
                                isPlaying: isPlaying(group),
                                isLearned: player.learnedGroups.contains(group.id),
                                onPlay: {
                                    player.seek(to: group.start)
                                    player.play()
                                },
                                onToggleLearned: {
                                    onToggleLearned(group.id, !player.learnedGroups.contains(group.id))
                                }
                            )
                            .id(group.id)
                            .background(RowTopReporter(id: group.id))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
            .coordinateSpace(name: RowTopReporter.space)
            .onPreferenceChange(RowTopKey.self) { rows in
                // 上端より下に少しでも残っている項目のうち、いちばん上のもの。
                // 隠す・出すを切り替えると、寄せ直す前に新しい並びでも測られてしまうので、
                // どちらの並びで測ったかを分けて覚える。
                guard let top = rows.filter({ $0.maxY > 4 }).min(by: { $0.maxY < $1.maxY })?.id else { return }
                topRow.lastTop[settings.hideLearned] = top
            }
            .onChange(of: player.currentGroupIndex) { _ in
                if isFollowing { scroll(proxy, animated: true) }
            }
            // 「現在位置へ」で追従に戻したら、その場で今の項目へ寄せる
            .onChange(of: isFollowing) { following in
                if following { scroll(proxy, animated: true) }
            }
            .onAppear { scroll(proxy, animated: false) }
            // 覚えた項目を隠す・出すと並びの長さが大きく変わる。スクロールの位置は元の深さのまま
            // 残るので、放っておくと関係ない場所が映ったり、一覧の終わりより先で真っ白になったりする。
            // 追従中は今の項目へ、手で動かしていたら直前までいちばん上に見えていた項目へ寄せ直す。
            .onChange(of: settings.hideLearned) { hidden in
                if isFollowing {
                    reanchor(proxy, near: player.currentGroupIndex, anchor: .center)
                } else {
                    // 切り替える前の並びで最後にいちばん上に見えていた項目
                    reanchor(proxy, near: topRow.lastTop[!hidden] ?? player.currentGroupIndex, anchor: .top)
                }
            }
            .simultaneousGesture(
                // 手で動かしたら追従を止める。読み返している最中に引き戻されると邪魔なため。
                DragGesture().onChanged { _ in isFollowing = false }
            )
        }
    }

    private var emptyNotice: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 38))
                .foregroundStyle(.tint)
            Text("すべて覚えた印が付いています")
                .font(.subheadline.weight(.medium))
            Text("操作盤の「隠す」を切ると表示されます。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity)
    }

    /// 訳を伏せる設定なら、訳の行を落として英文だけを並べる。
    private func displayLines(of group: SubtitleGroup) -> [TranscriptLine] {
        let lines = group.lines(in: player.cues)
        guard !settings.showTranslation else { return lines }
        let english = lines.filter { !$0.text.looksLikeTranslation }
        // 訳しか無い項目まで消してしまわないよう、空になるなら元のまま出す
        return english.isEmpty ? lines : english
    }

    /// 字幕と字幕の間や、同じ英文の読み直しの合間でも強調を切らさない。
    /// 行ではなく項目を単位に見るので、項目の中にいる限り光ったままになる。
    private func isPlaying(_ group: SubtitleGroup) -> Bool {
        group.id == player.highlightedGroupIndex
    }

    /// target の項目か、それが伏せてあれば、そのすぐ後(無ければすぐ前)の見えている項目へ寄せる。
    /// 並びが組み変わってから動かさないと、古い並びの位置で寄せてしまうので一拍おく。
    private func reanchor(_ proxy: ScrollViewProxy, near target: Int?, anchor: UnitPoint) {
        let groups = visibleGroups
        guard let target, !groups.isEmpty else { return }
        let id = groups.first(where: { $0.id >= target })?.id ?? groups.last!.id
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: anchor) }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let index = player.currentGroupIndex else { return }
        // 伏せている項目へは飛べないので、表示中のものだけを対象にする
        guard visibleGroups.contains(where: { $0.id == index }) else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(index, anchor: .center) }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }
}

/// 別の音源が鳴っている間に開いたときの一覧。鳴らしている音源へ切り替えずに中身を並べる。
///
/// 見た目は TranscriptView とそろえる(項目の形・覚えた印・続きから聞く項目の光り方・隠す設定)。
/// 以前は簡素な一覧で、再生を押すと見た目ががらっと変わって落ち着かなかったため。
/// 丸印を押すと覚えた印、ほかを一度押すとその項目からこの音源を鳴らすのも同じ。
struct PreviewTranscriptView: View {
    @EnvironmentObject private var settings: AppSettings

    let cues: [SubtitleCue]
    let groups: [SubtitleGroup]
    let learned: Set<Int>
    /// 再生を押したときに続きから鳴る項目。鳴らす前から光らせておき、押しても光る場所が動かないようにする
    let resumeGroup: Int?
    var onPlay: (SubtitleGroup) -> Void
    var onToggleLearned: (Int, Bool) -> Void

    private var visibleGroups: [SubtitleGroup] {
        settings.hideLearned ? groups.filter { !learned.contains($0.id) } : groups
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleGroups) { group in
                        GroupBlock(
                            group: group,
                            lines: displayLines(of: group),
                            textSize: settings.textSize,
                            isPlaying: group.id == resumeGroup,
                            isLearned: learned.contains(group.id),
                            onPlay: { onPlay(group) },
                            onToggleLearned: { onToggleLearned(group.id, !learned.contains(group.id)) }
                        )
                        .id(group.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            // 字幕は画面が出てから読み込まれる。並んだ時点の中身で、組み上がるのを一拍待ってから寄せる
            // (onChange の中では読み込む前の空の並びが見えてしまい、寄せられなかった)
            .task(id: groups.count) {
                guard !groups.isEmpty else { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
                scrollToResume(proxy)
            }
        }
        .accessibilityIdentifier("previewList")
    }

    private func displayLines(of group: SubtitleGroup) -> [TranscriptLine] {
        let lines = group.lines(in: cues)
        guard !settings.showTranslation else { return lines }
        let english = lines.filter { !$0.text.looksLikeTranslation }
        return english.isEmpty ? lines : english
    }

    private func scrollToResume(_ proxy: ScrollViewProxy) {
        let groups = visibleGroups
        guard let target = resumeGroup, !groups.isEmpty else { return }
        let id = groups.first(where: { $0.id >= target })?.id ?? groups.last!.id
        proxy.scrollTo(id, anchor: .center)
    }
}

/// 教材の 1 項目分。数行の字幕と「覚えた」印をひとまとまりで扱う。
/// 左の丸印のところを押すと覚えた印が入れ替わり、ほかのどこかを一度押すとその項目の頭から鳴る。
/// (以前はどこを押しても印、二度押しで再生だったが、聞きたいだけのときに印が付いてしまうため分けた。
/// 二度押しを待たなくてよくなったので、押してすぐ鳴る)
private struct GroupBlock: View {
    let group: SubtitleGroup
    /// 同じ文の読み直しはまとめてあるので、1 項目でも数行しか出ない
    let lines: [TranscriptLine]
    /// 英文と訳だけに効かせる文字の大きさ
    let textSize: DynamicTypeSize
    let isPlaying: Bool
    let isLearned: Bool
    let onPlay: () -> Void
    let onToggleLearned: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // 押した扱いは項目の側で位置を見て分けるので、ここはただの絵にする
            LearnedMark(isLearned: isLearned)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines) { line in
                    CueRow(text: line.text, isCurrent: isPlaying)
                }
            }
            // 大きさを変えるのは英文と訳だけ。印や操作の類はそのまま。
            .appTextSize(textSize)
            .opacity(isLearned ? 0.38 : 1)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background {
            if isPlaying {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Night.cyan.opacity(0.09))
                    .shadow(color: Night.cyan.opacity(0.18), radius: 14)
            }
        }
        .overlay {
            if isPlaying {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [Night.cyan.opacity(0.55), Night.blue.opacity(0.15)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
            }
        }
        .animation(.easeOut(duration: 0.2), value: isPlaying)
        // 余白も含めて項目のどこを押しても受け、押した横の位置で分ける。丸印の列なら印、ほかは再生。
        // 丸印にだけ別の押し場所を重ねると、iOS は指の当たりを広めに取るので、英文の頭(左から
        // 46pt)を押しても 58pt あたりまで印の側に取られた。位置で分ければ境目がぶれない。
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            if location.x < Self.markColumnWidth { onToggleLearned() } else { onPlay() }
        }
        // 再生中の項目を外から特定できるようにしておく(表示と音声のずれを検査するため)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(isPlaying ? "currentGroup" : "group")
        .accessibilityLabel("\(group.id + 1) 番目の項目")
        .accessibilityHint("押すとこの項目から再生します")
        .accessibilityAction(.default, onPlay)
        .accessibilityAction(named: isLearned ? "覚えた印を外す" : "覚えた印を付ける", onToggleLearned)
    }

    /// 丸印として受ける列の幅(項目の左端から)。左の余白 12 + 印 22 のあと、英文(46 から)
    /// までの間 12 のちょうど半ばで分ける。高さは項目いっぱい。
    private static let markColumnWidth: CGFloat = 40
}

/// 覚えた印。付いたものは塗りつぶしのチェック、未だのものは細い輪。
private struct LearnedMark: View {
    let isLearned: Bool

    var body: some View {
        ZStack {
            if isLearned {
                Circle().fill(LinearGradient(colors: [Night.green, Night.greenDeep],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isLearned)
    }
}

/// 字幕 1 行。押した扱いは項目側でまとめて受ける。
/// 英文は本文の大きさ、訳はひと回り小さくして、目が英文から先に入るようにする。
private struct CueRow: View {
    let text: String
    let isCurrent: Bool

    private var isTranslation: Bool { text.looksLikeTranslation }

    var body: some View {
        Text(text)
            .appFont(isTranslation ? .subheadline : .body,
                     weight: isCurrent ? (isTranslation ? .medium : .semibold) : .regular)
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 1)
    }

    private var color: Color {
        switch (isCurrent, isTranslation) {
        case (true, false): return .white
        case (true, true): return Color.white.opacity(0.78)
        case (false, false): return Color.white.opacity(0.55)
        case (false, true): return Color.white.opacity(0.36)
        }
    }
}

/// いちばん上に見えている項目の入れ物。中身が変わっても画面は描き直さない。
private final class TopRowBox {
    /// 隠しているとき(true)・出しているとき(false)の並びで、それぞれ最後にいちばん上に見えていた項目
    var lastTop: [Bool: Int] = [:]
}

/// 項目の下端が一覧の枠のどこにあるかを知らせる。並びは遅延で作られるので、
/// 知らせが来るのは画面の近くにある数十項目だけ。
private struct RowTopReporter: View {
    static let space = "transcript"
    let id: Int

    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(key: RowTopKey.self,
                                   value: [RowTop(id: id, maxY: geo.frame(in: .named(Self.space)).maxY)])
        }
    }
}

private struct RowTop: Equatable {
    let id: Int
    let maxY: CGFloat
}

private struct RowTopKey: PreferenceKey {
    static var defaultValue: [RowTop] = []
    static func reduce(value: inout [RowTop], nextValue: () -> [RowTop]) {
        value.append(contentsOf: nextValue())
    }
}
