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

    /// 鳴り出してから止めるまで。通知音のような一瞬の音では止めない。
    private let pauseAfter: TimeInterval = 0.6
    /// 止んでから再開するまで。動画の話の切れ目くらいでは再開しない。
    private let resumeAfter: TimeInterval = 2.5
    /// 許可が無く、流れの有無だけで見ているときの再開待ち。Chrome は止めても 10 秒ほど流れを回すので、
    /// 流れが切れたらすぐ再開してよい。
    private let resumeAfterStreamOnly: TimeInterval = 1.0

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
    private var audibleSince: Date?
    private var quietSince: Date?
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
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        stopMeter()
        audibleSince = nil
        quietSince = nil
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

    // MARK: - 判定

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

    /// 試験用の様子(タップが動いているか、直近の大きさ)
    private(set) var debugMeterInfo = "-"

    private func tick() {
        let running = CoreAudioProcesses.outputting()
            .filter { $0.pid != ownPID && !Self.ignoredBundleIDs.contains($0.bundleID) }
        let now = Date()
        if !running.isEmpty, player?.isPlaying == true { askForAccessIfNeeded() }

        let audible: Bool
        if running.isEmpty {
            stopMeter()
            debugMeterInfo = "meter=off"
            audible = false
        } else if levelAccess == .granted {
            let ids = running.map(\.objectID).sorted()
            if ids != meterProcesses {
                startMeter(for: ids)
            }
            if let meter {
                // 直近 0.25 秒のいちばん大きい音。-60 dBFS を超えたら鳴っているとみなす。
                // いったん鳴ったと見たら、-70 dBFS を下回るまでは鳴っている扱いにする(行ったり来たりしない)。
                let peak = meter.takePeak()
                debugMeterInfo = "meter=on callbacks=\(meter.callbacks) peak=\(String(format: "%.5f", peak))"
                let threshold: Float = audibleSince != nil ? 0.000316 : 0.001
                audible = peak > threshold
            } else if let requested = meterRequestedAt, now.timeIntervalSince(requested) < 1.5 {
                // 作っている最中。ふつうは一瞬で済むので、その間は鳴っていない扱いで待つ
                debugMeterInfo = "meter=starting"
                audible = false
            } else {
                // タップが作れなかったら、流れの有無で見る
                debugMeterInfo = "meter=failed"
                audible = true
            }
        } else {
            stopMeter()
            audible = true
        }

        audibleAppName = audible ? running.first.map(\.displayName) : nil
        if audible {
            quietSince = nil
            if audibleSince == nil { audibleSince = now }
        } else {
            audibleSince = nil
            if quietSince == nil { quietSince = now }
        }
        decide(now: now, streamOnly: levelAccess != .granted || meter == nil)
    }

    private func decide(now: Date, streamOnly: Bool) {
        guard let player else { return }
        if let since = audibleSince {
            guard !userOverrode, !pausedByOthers, player.isPlaying,
                  now.timeIntervalSince(since) >= pauseAfter else { return }
            pausedByOthers = true
            player.pause()
        } else if let since = quietSince {
            userOverrode = false
            let wait = streamOnly ? resumeAfterStreamOnly : resumeAfter
            guard pausedByOthers, now.timeIntervalSince(since) >= wait else { return }
            pausedByOthers = false
            guard !player.isPlaying, player.currentTrackID != nil else { return }
            resumingByUs = true
            player.play()
            resumingByUs = false
        }
    }

    private func playerStateChanged(_ playing: Bool) {
        guard playing, !resumingByUs else { return }
        // 人が再生を押した。止めたままにしていた印は外し、ほかの音が鳴っている最中なら
        // その音が止むまでは止めない(わざと重ねて聞きたいとき用)。
        pausedByOthers = false
        if audibleSince != nil { userOverrode = true }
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
    static func outputting() -> [OutputtingProcess] {
        processObjects().compactMap { id in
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
