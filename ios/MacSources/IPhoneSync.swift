import Foundation

/// 「iPhone から更新」。iPhone の倍速プレイヤーにある音源・字幕・印(覚えた/できた)・続きの位置を、
/// そっくりこの Mac へ写す。
///
/// 正しいのはいつも iPhone 側(印を付けるのはほとんど iPhone のため)。Mac で付けた印は、
/// 次に更新すると iPhone の状態で上書きされる。
///
/// 取り込みには Xcode の devicectl を使う。iPhone が同じ Wi-Fi にいて、この Mac と組になっていれば、
/// iPhone のアプリを開いていなくても読める(アプリの書類フォルダを直接読む)。
/// 音源は大きさと日付が同じなら取り直さないので、2 回目からは数秒で終わる。
@MainActor
final class IPhoneSync: ObservableObject {

    @Published private(set) var isRunning = false
    /// 進み具合。動いている間だけ出す。
    @Published private(set) var progress: String?
    /// 最後の結果。画面に残しておく。
    @Published private(set) var lastMessage: String?
    @Published private(set) var lastSucceeded = true
    @Published private(set) var lastDate: Date?

    private static let appBundleID = "com.okadamasayuki.music3x"
    private static let remoteDir = "Documents/Media"
    private static let indexName = "library.json"
    private static let deviceKey = "iPhoneSyncDeviceID"

    struct SyncError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func run(into library: LibraryStore, player: PlayerEngine) async {
        guard !isRunning else { return }
        isRunning = true
        progress = "iPhone を探しています…"
        defer {
            isRunning = false
            progress = nil
        }
        do {
            let summary = try await mirror(into: library, player: player)
            lastSucceeded = true
            lastMessage = summary
        } catch {
            lastSucceeded = false
            lastMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        lastDate = Date()
    }

    // MARK: - 本体

    private func mirror(into library: LibraryStore, player: PlayerEngine) async throws -> String {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("music3x-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        // 1. iPhone を選び、音源フォルダの中身を読む
        let (device, remoteFiles) = try await findDeviceAndList(work: work)
        UserDefaults.standard.set(device, forKey: Self.deviceKey)

        // 2. 一覧(印と位置が入っている)を先に読む。壊れていたら何も変えない
        progress = "印を読み込んでいます…"
        let indexTemp = work.appendingPathComponent(Self.indexName)
        try await copyFromDevice(device, remote: "\(Self.remoteDir)/\(Self.indexName)", to: indexTemp, timeout: 60)
        let indexData = try Data(contentsOf: indexTemp)
        guard let remoteTracks = try? JSONDecoder().decode([Track].self, from: indexData) else {
            throw SyncError(message: "iPhone の一覧(library.json)を読めませんでした。iPhone のアプリを一度開いてから、もう一度試してください。")
        }

        // 3. 音源と字幕。大きさと日付が同じものは取り直さない
        let media = library.mediaDirectory
        let fm = FileManager.default
        let wanted = remoteFiles.filter { $0.name != Self.indexName }
        var fetched: [String] = []
        let toFetch = wanted.filter { file in
            let local = media.appendingPathComponent(file.name)
            guard let attrs = try? fm.attributesOfItem(atPath: local.path),
                  let size = attrs[.size] as? Int64,
                  let date = attrs[.modificationDate] as? Date else { return true }
            return size != file.size || abs(date.timeIntervalSince(file.modified)) > 1
        }
        for (n, file) in toFetch.enumerated() {
            let sizeText = ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
            progress = "取り込み中 \(n + 1)/\(toFetch.count): \(file.name)(\(sizeText))"
            let temp = work.appendingPathComponent(UUID().uuidString)
            // 大きい動画もあるので、1 MB あたり 1 秒 + 60 秒まで待つ
            let timeout = 60 + Double(file.size) / 1_000_000
            try await copyFromDevice(device, remote: "\(Self.remoteDir)/\(file.name)", to: temp, timeout: timeout)
            let local = media.appendingPathComponent(file.name)
            if fm.fileExists(atPath: local.path) {
                _ = try fm.replaceItemAt(local, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: local)
            }
            try? fm.setAttributes([.modificationDate: file.modified], ofItemAtPath: local.path)
            fetched.append(file.name)
        }

        // 4. iPhone で消した音源は、こちらでもゴミ箱へ移す(残すと一覧に拾い直されてしまうため)
        let remoteNames = Set(wanted.map(\.name))
        var trashed = 0
        for name in (try? fm.contentsOfDirectory(atPath: media.path)) ?? []
        where name != Self.indexName && !name.hasPrefix(".") && !remoteNames.contains(name) {
            if (try? fm.trashItem(at: media.appendingPathComponent(name), resultingItemURL: nil)) != nil {
                trashed += 1
            }
        }

        // 5. 一覧を iPhone のものに置き換えて読み直す
        let wasPlaying = player.isPlaying
        let currentID = player.currentTrackID
        try indexData.write(to: media.appendingPathComponent(Self.indexName), options: .atomic)
        library.refresh()
        applyToPlayer(library: library, player: player, currentID: currentID,
                      wasPlaying: wasPlaying, changedFiles: Set(fetched))

        // 6. 結果の一言
        let learned = remoteTracks.reduce(0) { $0 + $1.learnedGroups.count }
        var parts = ["覚えた印 \(learned) 件"]
        if !fetched.isEmpty {
            let mediaCount = fetched.filter { !$0.hasSuffix(".srt") && !$0.hasSuffix(".vtt") }.count
            let subCount = fetched.count - mediaCount
            if mediaCount > 0 { parts.append("音源 \(mediaCount) 件") }
            if subCount > 0 { parts.append("字幕 \(subCount) 件") }
        }
        if trashed > 0 { parts.append("iPhone に無い \(trashed) 件をゴミ箱へ") }
        return "iPhone から更新しました(" + parts.joined(separator: "、") + ")"
    }

    /// 読み直した一覧を、いまプレイヤーに載っている音源へも当てる。
    private func applyToPlayer(library: LibraryStore, player: PlayerEngine, currentID: UUID?,
                               wasPlaying: Bool, changedFiles: Set<String>) {
        guard let currentID else { return }
        guard let track = library.tracks.first(where: { $0.id == currentID }) else {
            // iPhone で消された音源だった
            player.pause()
            return
        }
        let filesChanged = changedFiles.contains(track.audioFileName)
            || track.subtitleFileName.map(changedFiles.contains) == true
        if filesChanged || !wasPlaying {
            // 止まっているなら、続きの位置も iPhone に合わせる。鳴っているなら今の位置のまま続ける
            let position = wasPlaying ? player.currentTime : track.lastPosition
            player.load(
                audioURL: library.audioURL(for: track),
                subtitleURL: library.subtitleURL(for: track),
                title: track.displayName,
                trackID: track.id,
                startAt: position
            )
            if wasPlaying { player.play() }
        }
        player.applyLearned(library.learnedGroups(for: track.id, cueCount: player.cues.count))
    }

    // MARK: - iPhone を選ぶ

    private struct RemoteFile {
        let name: String
        let size: Int64
        let modified: Date
    }

    private func findDeviceAndList(work: URL) async throws -> (String, [RemoteFile]) {
        let devicesJSON = work.appendingPathComponent("devices.json")
        _ = try await devicectl(["list", "devices", "--json-output", devicesJSON.path], timeout: 30)
        let candidates = try parseDevices(devicesJSON)
        guard !candidates.isEmpty else {
            throw SyncError(message: "組になっている iPhone が見つかりませんでした。一度ケーブルでつないで Xcode に認識させてください。")
        }
        // 前回つながった iPhone を先に試す
        let last = UserDefaults.standard.string(forKey: Self.deviceKey)
        let ordered = candidates.sorted { a, _ in a == last }
        var lastError: Error?
        for device in ordered {
            progress = "iPhone につないでいます…"
            let filesJSON = work.appendingPathComponent("files-\(device).json")
            do {
                _ = try await devicectl([
                    "device", "info", "files", "--device", device,
                    "--domain-type", "appDataContainer", "--domain-identifier", Self.appBundleID,
                    "--subdirectory", Self.remoteDir, "--json-output", filesJSON.path,
                ], timeout: 45)
                return (device, try parseFiles(filesJSON))
            } catch {
                lastError = error
            }
        }
        throw lastError ?? SyncError(message: "iPhone につながりませんでした。")
    }

    private func parseDevices(_ url: URL) throws -> [String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else {
            throw SyncError(message: "devicectl の返事を読めませんでした。")
        }
        return devices.compactMap { d in
            let hw = d["hardwareProperties"] as? [String: Any] ?? [:]
            let conn = d["connectionProperties"] as? [String: Any] ?? [:]
            // シミュレータは外し、組になった本物の iPhone だけ
            guard hw["deviceType"] as? String == "iPhone",
                  d["visibilityClass"] as? String != "simulators",
                  hw["reality"] as? String != "virtual",
                  conn["pairingState"] as? String == "paired" else { return nil }
            return d["identifier"] as? String
        }
    }

    private func parseFiles(_ url: URL) throws -> [RemoteFile] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let files = result["files"] as? [[String: Any]] else {
            throw SyncError(message: "iPhone の音源フォルダを読めませんでした。")
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        return files.compactMap { f in
            let res = f["resources"] as? [String: Any] ?? [:]
            let meta = f["metadata"] as? [String: Any] ?? [:]
            guard let name = f["relativePath"] as? String,
                  !name.contains("/"), !name.hasPrefix("."),
                  res["isDirectory"] as? Bool != true,
                  let size = (meta["size"] as? NSNumber)?.int64Value else { return nil }
            let dateText = meta["lastModDate"] as? String ?? ""
            let date = iso.date(from: dateText) ?? isoPlain.date(from: dateText) ?? .distantPast
            return RemoteFile(name: name, size: size, modified: date)
        }
    }

    // MARK: - devicectl

    private func copyFromDevice(_ device: String, remote: String, to local: URL, timeout: TimeInterval) async throws {
        _ = try await devicectl([
            "device", "copy", "from", "--device", device,
            "--domain-type", "appDataContainer", "--domain-identifier", Self.appBundleID,
            "--source", remote, "--destination", local.path,
        ], timeout: timeout)
        guard FileManager.default.fileExists(atPath: local.path) else {
            throw SyncError(message: "iPhone から \((remote as NSString).lastPathComponent) を受け取れませんでした。")
        }
    }

    /// xcrun devicectl を走らせる。止まったままにならないよう、時間で打ち切る。
    private func devicectl(_ arguments: [String], timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                process.arguments = ["devicectl"] + arguments + ["--quiet"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                var output = Data()
                let reader = DispatchQueue(label: "music3x.devicectl.read")
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    reader.sync { output.append(chunk) }
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: SyncError(
                        message: "Xcode の devicectl を起動できませんでした。Xcode が入っているか確かめてください。"))
                    return
                }
                let deadline = DispatchTime.now() + timeout
                let finished = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in finished.signal() }
                if finished.wait(timeout: deadline) == .timedOut {
                    process.terminate()
                    _ = finished.wait(timeout: .now() + 3)
                    pipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: SyncError(
                        message: "iPhone からの返事が来ませんでした。iPhone のロックを外して、同じ Wi-Fi にいるか確かめてください。"))
                    return
                }
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                let text: String = reader.sync {
                    output.append(rest)
                    return String(decoding: output, as: UTF8.self)
                }
                if process.terminationStatus == 0 {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(throwing: SyncError(message: Self.explain(text)))
                }
            }
        }
    }

    /// devicectl のエラーを、どうすればよいかの一言にする。
    nonisolated private static func explain(_ output: String) -> String {
        let lower = output.lowercased()
        if lower.contains("locked") || lower.contains("passcode") {
            return "iPhone がロックされています。ロックを外してから、もう一度押してください。"
        }
        if lower.contains("not installed") || lower.contains("no such app") || lower.contains("container") && lower.contains("not found") {
            return "iPhone に倍速プレイヤーが見つかりませんでした。"
        }
        if lower.contains("unavailable") || lower.contains("not connected") || lower.contains("timed out")
            || lower.contains("timeout") || lower.contains("unable to connect") || lower.contains("connection") {
            return "iPhone につながりませんでした。同じ Wi-Fi にいて、画面が点いているか確かめてください。"
        }
        let firstLine = output.split(separator: "\n").first(where: { $0.lowercased().contains("error") }) ?? ""
        return "iPhone から読み込めませんでした。" + (firstLine.isEmpty ? "" : "(\(firstLine.prefix(160)))")
    }
}
