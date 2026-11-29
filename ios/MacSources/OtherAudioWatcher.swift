import AppKit
import AudioToolbox
import Combine
import CoreAudio
import Foundation

/// ほかのアプリ(Chrome の YouTube など)が鳴り出したら一時停止し、止んだら再開する。
///
/// 見張り方は二段:
/// 1. Core Audio のプロセス一覧で「音を出す流れを回しているアプリ」を拾う(許可は要らない)。
///    ただし Chrome は止めたあとも 10 秒ほど流れを回し続け、読み込んだだけの段階でも回すことがある
///    (2026-11-29 に Chrome で確かめた)。これだけで決めると、止めても 10 秒再開しない。
/// 2. そこで、流れを回しているアプリの音だけを Core Audio のタップで受けて、実際に音が出ているかを
///    大きさで確かめる。こちらは「システムオーディオ録音」の許可が要る。音は大きさを測るだけで、
///    保存も送信もしない。許可が無いときは 1 だけで動かす(再開が 10 秒ほど遅れる)。
///
/// 重なりと隙間をできるだけ無くす(ユーザーの求め)ため、0.03 秒ごとに見る:
/// - 止める: 2 回続けて(約 0.06 秒)はっきりした音が出たら止める。
/// - 再開: Chrome は動画を止めると音を完全なゼロにする(2026-11-29 に確かめた)。動画の中の静かな所は
///   ふつうゼロにならないので、ゼロが 0.25 秒続いたら再開する。ゼロではない小さな音のままなら 2 秒待つ。
///   流れが閉じたらすぐ再開する。
/// 実測(Chrome で鳴らす・止めるを 3 回): 止まるまで約 0.11 秒、再開まで約 0.37 秒(Chrome の play()/pause() から)。
/// どちらも Chrome 自身の出だし・止まりの遅れ(0.05〜0.1 秒)を含む。0.05 秒間隔・0.3 秒待ちでは 0.12 秒と 0.43 秒だった。
/// タップを回すのは、こちらが鳴っているか、ほかの音で止めている間だけ(録音中の表示を無駄に出さないため)。
final class OtherAudioWatcher: ObservableObject {

    /// 設定の「ほかのアプリの音で一時停止」。切ると見張りも止める。
    @Published var isEnabled = false {
        didSet { if isEnabled != oldValue { isEnabled ? start() : stop() } }
    }
    /// いま鳴っている(と判定した)ほかのアプリの名前。設定画面の表示に使う。
    @Published private(set) var audibleAppName: String?
    /// このアプリが止めたか。再開してよいのは自分で止めたときだけ。
    @Published private(set) var pausedByOthers = false
    /// 大きさで判定できているか(許可があるか)。
    @Published private(set) var levelAccess: LevelAccess = .unknown

    enum LevelAccess { case unknown, granted, denied }

    // MARK: 速さの決めごと

    private let tickInterval: TimeInterval = 0.03
    /// はっきりした音(-66 dBFS 超え)が何回続いたら止めるか。1 回 = 0.03 秒
    private let pauseAfterLoudTicks = 2
    private var loudLevel: Float {
        #if DEBUG
        // 試験用: 小さい音の試験音でも判定を確かめられるように
        let v = UserDefaults.standard.float(forKey: "debugLoudLevel")
        if v > 0 { return v }
        #endif
        return 0.0005
    }
    /// これ以下は完全な無音(ゼロ)とみなす
    private let zeroLevel: Float = 0.000001
    private let resumeAfterZero: TimeInterval = 0.25
    private let resumeAfterQuiet: TimeInterval = 2.0
    private let resumeAfterNoStream: TimeInterval = 0.15
    /// 許可が無く、流れの有無だけで見ているときの止めるまで
    private let pauseAfterStreamOnly: TimeInterval = 0.2

    /// 鳴っていても数えないもの。通知音・操作音、音の部品、iPhone シミュレータなど。
    private static let ignoredBundleIDs: Set<String> = [
        "systemsoundserverd",
        "com.apple.audio.Core-Audio-Driver-Service.helper",
        "com.apple.cmio.ContinuityCaptureAgent",
        "com.apple.CoreSpeech",
        "com.apple.accessibility.heard",
        "com.apple.CoreSimulator.SimAudioProcessorServices.SimAudioProcessorService",
    ]

    private weak var player: PlayerEngine?
    private var timer: Timer?
    private var meter: ProcessTapMeter?
    private var meterProcesses: [AudioObjectID] = []
    /// タップを作っている最中か。作り始めた時刻。
    private var meterRequestedAt: Date?
    /// タップの作成と片付けはこの列で行う。主の列で作ると、許可の確認待ちなどで
    /// 画面ごと固まることがある(2026-11-29、鍵のかかった画面で確認待ちのまま固まった)。
    private let meterQueue = DispatchQueue(label: "music3x.tapmeter.lifecycle", qos: .userInitiated)

    /// 音を出す流れを回しているほかのアプリ。変わったと知らせが来たときと、約 0.5 秒ごとに読み直す。
    private var running: [OutputtingProcess] = []
    private var processListDirty = true
    private var ticksSinceRefresh = 0
    private var listenedProcesses: [AudioObjectID] = []
    private lazy var markDirty: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.processListDirty = true
    }

    private var loudTicks = 0
    private var zeroSince: Date?
    private var quietSince: Date?
    private var noStreamSince: Date?
    private var streamSince: Date?
    /// 自分で再開した直後の isPlaying の変化を、人が押したものと取り違えないため
    private var resumingByUs = false
    /// 人がほかのアプリの音の最中に自分で再生を始めたら、その音が止むまでは止めない
    private var userOverrode = false
    private var playingObserver: AnyCancellable?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    func attach(player: PlayerEngine) {
        self.player = player
        playingObserver = player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in self?.playerStateChanged(playing) }
    }

    // MARK: - 見張りの入り切り

    private func start() {
        levelAccess = AudioCapturePermission.status()
        listenForProcessListChanges(true)
        processListDirty = true
        timer?.invalidate()
        let t = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        listenForProcessListChanges(false)
        stopMeter()
        resetLevels()
        streamSince = nil
        noStreamSince = nil
        audibleAppName = nil
        pausedByOthers = false
        userOverrode = false
    }

    /// 設定画面の「許可する」から。一度断っていると出ないので、そのときはシステム設定を開いてもらう。
    func requestAccess() {
        AudioCapturePermission.request { [weak self] granted in
            DispatchQueue.main.async {
                self?.levelAccess = granted ? .granted : .denied
                self?.stopMeter()   // 許可が変わったらタップを作り直す
            }
        }
    }

    /// 許可をまだ聞いていなければ、初めて要る場面(鳴らしている最中にほかのアプリが鳴り出した)で聞く。
    /// 開いた途端に確認を出すと、何のための許可か分かりにくいため。
    private var askedThisLaunch = false
    private func askForAccessIfNeeded() {
        guard levelAccess == .unknown, !askedThisLaunch else { return }
        askedThisLaunch = true
        AudioCapturePermission.request { [weak self] granted in
            DispatchQueue.main.async {
                self?.levelAccess = granted ? .granted : .denied
                self?.stopMeter()
            }
        }
    }

    // MARK: - プロセス一覧の変化の知らせ

    /// 一覧そのものと、各プロセスの「音を出しているか」が変わったら知らせてもらう。
    /// 0.5 秒ごとの読み直しを待たずに、鳴り出しにすぐ気づくため。
    private func listenForProcessListChanges(_ on: Bool) {
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        if on {
            AudioObjectAddPropertyListenerBlock(system, &listAddress, .main, markDirty)
        } else {
            AudioObjectRemovePropertyListenerBlock(system, &listAddress, .main, markDirty)
            updateProcessListeners([])
        }
    }

    private func updateProcessListeners(_ ids: [AudioObjectID]) {
        guard ids != listenedProcesses else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        for id in listenedProcesses where !ids.contains(id) {
            AudioObjectRemovePropertyListenerBlock(id, &address, .main, markDirty)
        }
        for id in ids where !listenedProcesses.contains(id) {
            AudioObjectAddPropertyListenerBlock(id, &address, .main, markDirty)
        }
        listenedProcesses = ids
    }

    // MARK: - 判定

    /// 試験用の様子(タップが動いているか、直近の大きさ)
    private(set) var debugMeterInfo = "-"

    private func tick() {
        guard let player else { return }
        let now = Date()

        ticksSinceRefresh += 1
        if processListDirty || ticksSinceRefresh >= 16 {
            processListDirty = false
            ticksSinceRefresh = 0
            let all = CoreAudioProcesses.processObjects()
            updateProcessListeners(all)
            running = CoreAudioProcesses.outputting(among: all)
                .filter { $0.pid != ownPID && !Self.ignoredBundleIDs.contains($0.bundleID) }
        }

        if running.isEmpty {
            streamSince = nil
            if noStreamSince == nil { noStreamSince = now }
        } else {
            noStreamSince = nil
            if streamSince == nil { streamSince = now }
            if player.isPlaying { askForAccessIfNeeded() }
        }

        // こちらが鳴っていない(ほかの音で止めたのでもない)間は何も聞かない
        let watching = player.isPlaying || pausedByOthers
        guard watching, !running.isEmpty else {
            stopMeter()
            resetLevels()
            debugMeterInfo = running.isEmpty ? "meter=off" : "meter=idle"
            audibleAppName = nil
            if !running.isEmpty || !pausedByOthers { userOverrode = false }
            decide(now: now, mode: .noStream)
            return
        }

        if levelAccess == .granted {
            let ids = running.map(\.objectID).sorted()
            if ids != meterProcesses { startMeter(for: ids) }
            if let meter {
                let peak = meter.takePeak()
                debugMeterInfo = "meter=on callbacks=\(meter.callbacks) peak=\(String(format: "%.6f", peak))"
                if peak > loudLevel {
                    loudTicks += 1
                    zeroSince = nil
                    quietSince = nil
                } else {
                    loudTicks = 0
                    if quietSince == nil { quietSince = now }
                    if peak <= zeroLevel {
                        if zeroSince == nil { zeroSince = now }
                    } else {
                        zeroSince = nil
                    }
                }
                audibleAppName = loudTicks > 0 || (pausedByOthers && quietSince == nil)
                    ? running.first.map(\.displayName) : nil
                decide(now: now, mode: .level)
                return
            }
            if let requested = meterRequestedAt, now.timeIntervalSince(requested) < 1.0 {
                // 作っている最中。ふつうは一瞬で済む
                debugMeterInfo = "meter=starting"
                return
            }
            debugMeterInfo = "meter=failed"
        }
        // 許可が無い・タップが作れない: 流れの有無だけで見る
        audibleAppName = running.first.map(\.displayName)
        decide(now: now, mode: .streamOnly)
    }

    private enum Mode { case level, streamOnly, noStream }

    private func decide(now: Date, mode: Mode) {
        guard let player else { return }
        let shouldPause: Bool
        let shouldResume: Bool
        switch mode {
        case .level:
            shouldPause = loudTicks >= pauseAfterLoudTicks
            shouldResume = zeroSince.map { now.timeIntervalSince($0) >= resumeAfterZero } == true
                || quietSince.map { now.timeIntervalSince($0) >= resumeAfterQuiet } == true
        case .streamOnly:
            shouldPause = streamSince.map { now.timeIntervalSince($0) >= pauseAfterStreamOnly } == true
            shouldResume = false
        case .noStream:
            shouldPause = false
            shouldResume = noStreamSince.map { now.timeIntervalSince($0) >= resumeAfterNoStream } == true
        }

        if shouldResume { userOverrode = false }

        if shouldPause, !userOverrode, !pausedByOthers, player.isPlaying {
            pausedByOthers = true
            player.pause()
            debugEvent("pause")
        } else if shouldResume, pausedByOthers {
            pausedByOthers = false
            guard !player.isPlaying, player.currentTrackID != nil else { return }
            resumingByUs = true
            player.play()
            resumingByUs = false
            debugEvent("resume")
        }
    }

    /// 試験用: 止めた・再開した時刻を書き残す(snapshotPath の -events.txt)
    private func debugEvent(_ what: String) {
        #if DEBUG
        guard let base = UserDefaults.standard.string(forKey: "snapshotPath") else { return }
        let path = base.replacingOccurrences(of: ".png", with: "-events.txt")
        let line = String(format: "%.3f %@\n", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000), what)
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8)!)
            try? h.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
        #endif
    }

    private func resetLevels() {
        loudTicks = 0
        zeroSince = nil
        quietSince = nil
    }

    private func playerStateChanged(_ playing: Bool) {
        guard playing, !resumingByUs else { return }
        // 人が再生を押した。止めたままにしていた印は外し、ほかの音が鳴っている最中なら
        // その音が止むまでは止めない(わざと重ねて聞きたいとき用)。
        let othersSounding = loudTicks > 0 || (levelAccess != .granted && !running.isEmpty)
        pausedByOthers = false
        if othersSounding { userOverrode = true }
    }

    /// 指定のプロセスを聞くタップを、主の列の外で作る。出来たら差し替える。
    private func startMeter(for ids: [AudioObjectID]) {
        stopMeter()
        meterProcesses = ids
        meterRequestedAt = Date()
        meterQueue.async { [weak self] in
            let made = ProcessTapMeter(processes: ids)
            DispatchQueue.main.async {
                guard let self, self.meterProcesses == ids, self.meter == nil else {
                    // 作っている間に相手が変わった。片付けも列の上で
                    self?.meterQueue.async { withExtendedLifetime(made) {} }
                    return
                }
                self.meter = made
                self.meterRequestedAt = made == nil ? self.meterRequestedAt : nil
                _ = made?.takePeak()   // 作り始めの間の値は捨てる
            }
        }
    }

    private func stopMeter() {
        if let old = meter {
            meterQueue.async { withExtendedLifetime(old) {} }
        }
        meter = nil
        meterProcesses = []
        meterRequestedAt = nil
    }
}

// MARK: - Core Audio のプロセス一覧

struct OutputtingProcess {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String

    /// 設定画面に出す名前。Chrome の部品は「Google Chrome」とまとめる。
    var displayName: String {
        if let app = NSRunningApplicationName.name(for: pid) { return app }
        if bundleID.hasPrefix("com.google.Chrome") { return "Google Chrome" }
        return bundleID.isEmpty ? "ほかのアプリ" : bundleID
    }
}

enum CoreAudioProcesses {

    /// 音を出す流れを回しているプロセス。
    static func outputting(among ids: [AudioObjectID]? = nil) -> [OutputtingProcess] {
        (ids ?? processObjects()).compactMap { id in
            guard uint32(id, kAudioProcessPropertyIsRunningOutput) != 0 else { return nil }
            let pid = pid_t(bitPattern: uint32(id, kAudioProcessPropertyPID))
            return OutputtingProcess(objectID: id, pid: pid, bundleID: string(id, kAudioProcessPropertyBundleID))
        }
    }

    static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let s = value?.takeRetainedValue() else { return "" }
        return s as String
    }

    static func defaultOutputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }
        let uid = string(device, kAudioDevicePropertyDeviceUID)
        return uid.isEmpty ? nil : uid
    }
}

/// プロセス番号からアプリの名前を引く。Chrome のように部品のプロセスが鳴らしているときは、
/// 親をたどって本体の名前にする。
enum NSRunningApplicationName {
    static func name(for pid: pid_t) -> String? {
        var current = pid
        for _ in 0..<4 {
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular, let name = app.localizedName { return name }
            let parent = parentPID(of: current)
            guard parent > 1, parent != current else { break }
            current = parent
        }
        return nil
    }

    private static func parentPID(of pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }
}

// MARK: - 音の大きさを測るタップ

/// 指定したプロセスの音をまとめて受け、いちばん大きい振れ幅を覚えておく。
/// 受けた音は大きさを測るだけで、どこにも残さない。音はそのまま鳴り続ける(消さない)。
final class ProcessTapMeter {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "music3x.tapmeter", qos: .userInitiated)
    private var lock = os_unfair_lock()
    private var peak: Float = 0
    /// 音が何回届いたか(試験用。タップが動いているかを見る)
    private(set) var callbacks = 0

    init?(processes: [AudioObjectID]) {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "倍速プレイヤー 音量の確認"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return nil }

        guard let outputUID = CoreAudioProcesses.defaultOutputDeviceUID() else {
            destroy()
            return nil
        }
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "倍速プレイヤー 音量の確認",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregateID) == noErr else {
            destroy()
            return nil
        }
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.measure(input)
        }
        guard status == noErr, let procID, AudioDeviceStart(aggregateID, procID) == noErr else {
            destroy()
            return nil
        }
    }

    deinit { destroy() }

    /// 前回から今までのいちばん大きい振れ幅(0〜1)を返し、数え直す。
    func takePeak() -> Float {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let p = peak
        peak = 0
        return p
    }

    private func measure(_ input: UnsafePointer<AudioBufferList>) {
        var top: Float = 0
        for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.bindMemory(to: Float.self, capacity: count)
            for i in 0..<count {
                let v = abs(samples[i])
                if v > top { top = v }
            }
        }
        os_unfair_lock_lock(&lock)
        if top > peak { peak = top }
        callbacks += 1
        os_unfair_lock_unlock(&lock)
    }

    private func destroy() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        procID = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}

// MARK: - 「システムオーディオ録音」の許可

/// 許可の状態を確かめる公開の手段が無いので、TCC の関数を名前で引いて使う
/// (Core Audio タップを使う公開サンプル AudioCap と同じやり方)。引けなければ「分からない」として、
/// 実際にタップを作ったときに出る確認に任せる。
enum AudioCapturePermission {
    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static func status() -> OtherAudioWatcher.LevelAccess {
        guard let handle, let sym = dlsym(handle, "TCCAccessPreflight") else { return .unknown }
        let preflight = unsafeBitCast(sym, to: Preflight.self)
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ completion: @escaping (Bool) -> Void) {
        guard let handle, let sym = dlsym(handle, "TCCAccessRequest") else {
            completion(false)
            return
        }
        let request = unsafeBitCast(sym, to: Request.self)
        request(service, nil, completion)
    }
}
