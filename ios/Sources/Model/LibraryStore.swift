import Foundation

/// 取り込み済みの音源・字幕をアプリ内に保管して一覧を管理する。
final class LibraryStore: ObservableObject {

    @Published private(set) var tracks: [Track] = []

    /// 覚えた印・できた印が変わるたびに増やす。合わせた教材と元の教材は印を共有するので、
    /// 片方で付けた印を、いまプレイヤーに載っているもう片方へ映すきっかけに使う。
    @Published private(set) var marksRevision = 0

    private let indexFileName = "library.json"

    /// 音源と字幕の実体を置くフォルダ。
    /// iPhone では「ファイル」アプリからも見えるよう Documents 直下に作る。
    /// Mac ではサンドボックスに入れていないので、書類フォルダを散らかさないよう
    /// ~/Library/Application Support/Music3x/Media に置く(中身は「iPhone から更新」で iPhone と同じになる)。
    private(set) lazy var mediaDirectory: URL = {
        #if os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Music3x", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        let media = base.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        return media
    }()

    private var indexURL: URL {
        mediaDirectory.appendingPathComponent(indexFileName)
    }

    init() {
        load()
    }

    /// 前面に戻ったときなど、アプリの外でファイルが増えている可能性がある場面で呼ぶ。
    func refresh() {
        load()
    }

    // MARK: - 参照

    func audioURL(for track: Track) -> URL {
        mediaDirectory.appendingPathComponent(track.audioFileName)
    }

    func subtitleURL(for track: Track) -> URL? {
        track.subtitleFileName.map { mediaDirectory.appendingPathComponent($0) }
    }

    // MARK: - 取り込み

    /// ファイルアプリ等から選ばれた音源を端末内にコピーして一覧へ追加する。
    /// 同名ファイルがすでにある場合は連番を付けて別物として扱う。
    @discardableResult
    func importAudio(from source: URL) throws -> Track {
        let fileName = try copyIntoLibrary(source)
        let base = (fileName as NSString).deletingPathExtension

        // 同じ名前の字幕をすでに持っていれば自動で紐付ける
        let matchingSubtitle = existingSubtitleFileName(matching: base)

        let track = Track(
            audioFileName: fileName,
            subtitleFileName: matchingSubtitle,
            displayName: (source.lastPathComponent as NSString).deletingPathExtension
        )
        tracks.insert(track, at: 0)
        save()
        rebuildLinks()
        return track
    }

    /// 字幕を取り込んで指定トラックに紐付ける。
    func importSubtitle(from source: URL, for trackID: UUID) throws {
        let fileName = try copyIntoLibrary(source)
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        tracks[index].subtitleFileName = fileName
        save()
        rebuildLinks()
    }

    func remove(_ track: Track) {
        // つながっている相手の印は、消す前に相手自身へ写しておく(つながりが切れても印が残るように)
        keepMarksBeforeUnlinking(track.id)
        try? FileManager.default.removeItem(at: audioURL(for: track))
        if let subtitle = subtitleURL(for: track) {
            try? FileManager.default.removeItem(at: subtitle)
        }
        try? FileManager.default.removeItem(at: partsManifestURL(for: track))
        tracks.removeAll { $0.id == track.id }
        save()
        rebuildLinks()
        marksRevision += 1
    }

    /// 一覧の並び順を入れ替える(長押しで上下に動かしたとき)
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        tracks.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func rename(_ track: Track, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        tracks[index].displayName = trimmed
        save()
    }

    // MARK: - 覚えた項目

    func setLearned(_ learned: Bool, group: Int, cueCount: Int, for trackID: UUID) {
        if let (part, local) = links[trackID]?.locate(group, cueCount: cueCount) {
            setLearned(learned, group: local, cueCount: part.cueCount, for: part.trackID)
            return
        }
        defer { marksRevision += 1 }
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        // 字幕を差し替えて項目の区切りが変わっていたら、古い印は当てにならないので捨てる
        if tracks[index].learnedCueCount != cueCount {
            tracks[index].learnedGroups = []
            tracks[index].learnedCueCount = cueCount
        }
        if learned {
            tracks[index].learnedGroups.insert(group)
        } else {
            tracks[index].learnedGroups.remove(group)
        }
        save()
    }

    // MARK: - 英作の「できた」印(覚えた印とは別勘定)

    func setRecallDone(_ done: Bool, group: Int, cueCount: Int, for trackID: UUID) {
        if let (part, local) = links[trackID]?.locate(group, cueCount: cueCount) {
            setRecallDone(done, group: local, cueCount: part.cueCount, for: part.trackID)
            return
        }
        defer { marksRevision += 1 }
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        // 字幕を差し替えて区切りが変わっていたら、古い印は当てにならないので捨てる
        if tracks[index].recallCueCount != cueCount {
            tracks[index].recallDoneGroups = []
            tracks[index].recallCueCount = cueCount
        }
        if done {
            tracks[index].recallDoneGroups.insert(group)
        } else {
            tracks[index].recallDoneGroups.remove(group)
        }
        save()
    }

    /// 保存されている「できた」印が今の字幕に対応しているときだけ返す。
    func recallDoneGroups(for trackID: UUID, cueCount: Int) -> Set<Int> {
        if let link = links[trackID], link.cueCount == cueCount {
            return link.merged { recallDoneGroups(for: $0.trackID, cueCount: $0.cueCount) }
        }
        guard let track = tracks.first(where: { $0.id == trackID }),
              track.recallCueCount == cueCount else { return [] }
        return track.recallDoneGroups
    }

    func clearLearned(for trackID: UUID) {
        if let link = links[trackID] {
            link.parts.forEach { clearLearned(for: $0.trackID) }
            return
        }
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        tracks[index].learnedGroups = []
        save()
        marksRevision += 1
    }

    /// 保存されている印が今の字幕に対応しているときだけ返す。
    func learnedGroups(for trackID: UUID, cueCount: Int) -> Set<Int> {
        if let link = links[trackID], link.cueCount == cueCount {
            return link.merged { learnedGroups(for: $0.trackID, cueCount: $0.cueCount) }
        }
        guard let track = tracks.first(where: { $0.id == trackID }),
              track.learnedCueCount == cueCount else { return [] }
        return track.learnedGroups
    }

    /// 一覧に出す覚えた数。合わせた教材なら元の教材の分を足し合わせる。
    func learnedCount(for track: Track) -> Int {
        if let link = links[track.id] {
            return link.parts.reduce(0) { $0 + learnedGroups(for: $1.trackID, cueCount: $1.cueCount).count }
        }
        return track.learnedGroups.count
    }

    func updatePosition(_ position: Double, for trackID: UUID) {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        // 1 秒未満の差では書き込まない(再生中に毎秒保存すると無駄が大きい)
        guard abs(tracks[index].lastPosition - position) >= 1 else { return }
        tracks[index].lastPosition = position
        save()
    }

    // MARK: - 内部処理

    /// セキュリティスコープ付き URL から Documents/Media へ実体をコピーし、保存先のファイル名を返す。
    private func copyIntoLibrary(_ source: URL) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let destination = uniqueDestination(for: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination.lastPathComponent
    }

    private func uniqueDestination(for fileName: String) -> URL {
        let candidate = mediaDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var counter = 2
        while true {
            let name = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            let url = mediaDirectory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            counter += 1
        }
    }

    private func existingSubtitleFileName(matching base: String) -> String? {
        let candidates = ["\(base).srt", "\(base).vtt"]
        return candidates.first { name in
            FileManager.default.fileExists(atPath: mediaDirectory.appendingPathComponent(name).path)
        }
    }

    // MARK: - 合わせた教材

    /// いくつかの教材を順につないで作った教材(例: 単語のみ 1〜5 = 1,2 + 3,4,5)と、元の教材とのつながり。
    ///
    /// 合わせた教材の覚えた印・できた印は自分では持たず、いつも元の教材の印をそのまま使う。
    /// 印の置き場所がひとつなので、どちらで付けても外しても、もう片方にそのまま出る。
    /// 項目の番号は、元の教材の番号に「前にある教材の項目数」を足したもの。
    struct DeckLink {
        struct Part {
            let trackID: UUID
            let cueCount: Int
            let groupOffset: Int
            let groupCount: Int
        }
        /// 合わせた教材の字幕の件数。プレイヤーなどが読んだ字幕と件数が違えば、つながりは使わない。
        let cueCount: Int
        let parts: [Part]

        /// 合わせた教材の項目が、どの元の教材の何番か。
        func locate(_ group: Int, cueCount: Int) -> (Part, Int)? {
            guard cueCount == self.cueCount,
                  let part = parts.first(where: { group >= $0.groupOffset && group < $0.groupOffset + $0.groupCount })
            else { return nil }
            return (part, group - part.groupOffset)
        }

        /// 元の教材の印を、合わせた教材の番号に直して束ねる。
        func merged(_ marks: (Part) -> Set<Int>) -> Set<Int> {
            var result = Set<Int>()
            for part in parts {
                for group in marks(part) where group >= 0 && group < part.groupCount {
                    result.insert(group + part.groupOffset)
                }
            }
            return result
        }
    }

    /// 合わせた教材の ID → つながり
    private(set) var links: [UUID: DeckLink] = [:]

    /// つながりの控え。合わせた教材の音声と同じ名前で、元の教材の音声ファイル名を順に並べたもの。
    /// 例: 「シス単　単語のみ　1〜5.parts.json」= {"parts": ["シス単　単語のみ　1,2.mp4", "シス単　単語のみ　3,4,5.mp4"]}
    /// 音源と一緒に Media フォルダに置くので、iPhone から Mac へもそのまま写る。
    private struct PartsManifest: Decodable {
        let parts: [String]
    }

    private func partsManifestURL(for track: Track) -> URL {
        let base = (track.audioFileName as NSString).deletingPathExtension
        return mediaDirectory.appendingPathComponent(base + ".parts.json")
    }

    /// 控えのある教材について、元の教材とのつながりを作る。
    ///
    /// 合わせた教材の項目が、元の教材の項目をそのまま順に並べたものになっているときだけつなぐ
    /// (字幕を片方だけ直して件数や区切りが変わっていたら、番号の対応が当てにならないため)。
    private func rebuildLinks() {
        var result: [UUID: DeckLink] = [:]
        for track in tracks {
            guard let data = try? Data(contentsOf: partsManifestURL(for: track)),
                  let manifest = try? JSONDecoder().decode(PartsManifest.self, from: data),
                  !manifest.parts.isEmpty,
                  let whole = layout(of: track) else { continue }
            var parts: [DeckLink.Part] = []
            var cueOffset = 0
            var groupOffset = 0
            var matches = true
            for name in manifest.parts {
                guard let part = tracks.first(where: { $0.audioFileName == name && $0.id != track.id }),
                      let layout = layout(of: part) else { matches = false; break }
                for (j, range) in layout.groupRanges.enumerated() {
                    let k = groupOffset + j
                    guard whole.groupRanges.indices.contains(k),
                          whole.groupRanges[k] == (range.lowerBound + cueOffset)..<(range.upperBound + cueOffset)
                    else { matches = false; break }
                }
                guard matches else { break }
                parts.append(DeckLink.Part(trackID: part.id, cueCount: layout.cueCount,
                                           groupOffset: groupOffset, groupCount: layout.groupRanges.count))
                cueOffset += layout.cueCount
                groupOffset += layout.groupRanges.count
            }
            guard matches, cueOffset == whole.cueCount, groupOffset == whole.groupRanges.count else { continue }
            result[track.id] = DeckLink(cueCount: whole.cueCount, parts: parts)
        }
        links = result
    }

    /// 字幕の件数と項目の区切り。つながりを確かめるためだけに使う。
    private struct Layout {
        let cueCount: Int
        let groupRanges: [Range<Int>]
    }

    /// 字幕ファイルごとの Layout。ファイルの大きさと日付が同じなら読み直さない
    /// (前面に戻るたびに数千行を読み直さないため)。
    private var layoutCache: [String: (size: Int, date: Date, layout: Layout)] = [:]

    private func layout(of track: Track) -> Layout? {
        guard let url = subtitleURL(for: track),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              let date = attrs[.modificationDate] as? Date else { return nil }
        if let cached = layoutCache[url.lastPathComponent], cached.size == size, cached.date == date {
            return cached.layout
        }
        guard let content = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .shiftJIS)) else { return nil }
        let cues = SubtitleParser.parse(content)
        let layout = Layout(cueCount: cues.count, groupRanges: cues.grouped().map(\.range))
        layoutCache[url.lastPathComponent] = (size, date, layout)
        return layout
    }

    /// 教材を消す前に、つながっている合わせた教材へ今の印を写しておく。
    /// 元の教材を消すとつながりが切れ、合わせた教材は自分の印を使うようになるため。
    private func keepMarksBeforeUnlinking(_ removedID: UUID) {
        for (combinedID, link) in links where link.parts.contains(where: { $0.trackID == removedID }) {
            guard let index = tracks.firstIndex(where: { $0.id == combinedID }) else { continue }
            tracks[index].learnedGroups = link.merged { learnedGroups(for: $0.trackID, cueCount: $0.cueCount) }
            tracks[index].learnedCueCount = link.cueCount
            tracks[index].recallDoneGroups = link.merged { recallDoneGroups(for: $0.trackID, cueCount: $0.cueCount) }
            tracks[index].recallCueCount = link.cueCount
        }
    }

    // MARK: - 永続化

    private func load() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([Track].self, from: data) {
            // 実体が消えているエントリ(ファイルアプリで直接削除された等)は落とす
            tracks = decoded.filter {
                FileManager.default.fileExists(atPath: mediaDirectory.appendingPathComponent($0.audioFileName).path)
            }
        }
        discoverUnindexedFiles()
        linkMatchingSubtitles()
        rebuildLinks()
        marksRevision += 1
    }

    /// 音源と同じ名前の字幕が後から置かれた場合に紐付ける。
    /// 取り込み時にしか探していないと、字幕だけ後から入れたときに気づけない。
    private func linkMatchingSubtitles() {
        var changed = false
        for (index, track) in tracks.enumerated() where track.subtitleFileName == nil {
            let base = (track.audioFileName as NSString).deletingPathExtension
            if let found = existingSubtitleFileName(matching: base) {
                tracks[index].subtitleFileName = found
                changed = true
            }
        }
        if changed { save() }
    }

    /// Finder や「ファイル」アプリから Media へ直接置かれた音源を拾って一覧に加える。
    /// アプリの取り込み画面を通さずにファイルを入れても使えるようにするため。
    private func discoverUnindexedFiles() {
        let known = Set(tracks.map(\.audioFileName))
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path) else { return }

        let discovered = names
            .filter { Self.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .filter { !known.contains($0) }
            .sorted()

        guard !discovered.isEmpty else { return }

        for name in discovered {
            let base = (name as NSString).deletingPathExtension
            tracks.insert(
                Track(
                    audioFileName: name,
                    subtitleFileName: existingSubtitleFileName(matching: base),
                    displayName: base
                ),
                at: 0
            )
        }
        save()
    }

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf", "flac", "mp4", "mov",
    ]

    private func save() {
        guard let data = try? JSONEncoder().encode(tracks) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
