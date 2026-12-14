#if DEBUG
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// このアプリ自身が出している音を、そのまま録る(試験用ビルドだけ)。
///
/// Core Audio のタップで自分のプロセスの音を受け、16 bit・1 チャンネルの生データでファイルへ書く。
/// タップは「消音」で作るので、録っている間スピーカーからは鳴らない。
/// 録った音の何サンプル目がいつ(mach_absolute_time)かを、約 1 秒ごとに書き残す
/// (AudioAudit の出来事の時刻と照らし合わせるため)。
final class SelfAudioRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "music3x.selfrec.io", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "music3x.selfrec.write")
    private let file: FileHandle
    private let anchorPath: String
    private var lock = os_unfair_lock()
    private var samplesWritten: Int64 = 0
    private var anchors: [[Int64]] = []   // [サンプル番号, mach 時刻, サンプル数]
    private var lastAnchorSample: Int64 = -1_000_000
    private(set) var sampleRate: Double = 0
    private var channels = 2
    private var interleaved = true
    private(set) var callbacks = 0

    init?(rawPath: String, anchorPath: String) {
        self.anchorPath = anchorPath
        FileManager.default.createFile(atPath: rawPath, contents: nil)
        guard let file = FileHandle(forWritingAtPath: rawPath) else { return nil }
        self.file = file

        // 自分のプロセスを Core Audio のプロセスとして引く
        var pid = getpid()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var me = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pid, &size, &me) == noErr,
              me != kAudioObjectUnknown else { return nil }

        let description = CATapDescription(stereoMixdownOfProcesses: [me])
        description.uuid = UUID()
        description.name = "倍速プレイヤー 検証の録音"
        // 録っている間はスピーカーから鳴らさない
        description.muteBehavior = .muted
        description.isPrivate = true
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return nil }

        // タップの音の形式
        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            destroy(); return nil
        }
        sampleRate = format.mSampleRate
        channels = Int(format.mChannelsPerFrame)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0

        guard let outputUID = CoreAudioProcesses.defaultOutputDeviceUID() else { destroy(); return nil }
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "倍速プレイヤー 検証の録音",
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
            destroy(); return nil
        }
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { [weak self] _, input, inputTime, _, _ in
            self?.receive(input, at: inputTime.pointee)
        }
        guard status == noErr, let procID, AudioDeviceStart(aggregateID, procID) == noErr else {
            destroy(); return nil
        }
    }

    deinit { destroy() }

    private func receive(_ input: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let firstData = first.mData else { return }
        let frames: Int
        var mono: [Int16]
        if interleaved {
            let ch = max(1, Int(first.mNumberChannels))
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / ch
            let p = firstData.bindMemory(to: Float.self, capacity: frames * ch)
            mono = [Int16](repeating: 0, count: frames)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<ch { s += p[i * ch + c] }
                mono[i] = Int16(max(-32768, min(32767, (s / Float(ch)) * 32767)))
            }
        } else {
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            mono = [Int16](repeating: 0, count: frames)
            var sum = [Float](repeating: 0, count: frames)
            var count: Float = 0
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let p = data.bindMemory(to: Float.self, capacity: frames)
                for i in 0..<frames { sum[i] += p[i] }
                count += 1
            }
            for i in 0..<frames { mono[i] = Int16(max(-32768, min(32767, (sum[i] / max(count, 1)) * 32767))) }
        }
        os_unfair_lock_lock(&lock)
        let index = samplesWritten
        samplesWritten += Int64(frames)
        // 音を出していない間はタップから何も届かず、録った音はそこで詰まる。
        // つながりが切れても時刻へ直せるよう、届いたかたまりごとに書き残す
        if time.mFlags.contains(.hostTimeValid) {
            anchors.append([index, Int64(bitPattern: time.mHostTime), Int64(frames)])
            lastAnchorSample = index
        }
        callbacks += 1
        os_unfair_lock_unlock(&lock)
        let data = mono.withUnsafeBufferPointer { Data(buffer: $0) }
        writeQueue.async { [file] in file.write(data) }
    }

    /// 止めて、何サンプル目がいつかの表を書く。
    func finish() {
        destroy()
        writeQueue.sync { try? file.close() }
        os_unfair_lock_lock(&lock)
        let payload: [String: Any] = [
            "sampleRate": sampleRate,
            "samples": samplesWritten,
            "anchors": anchors,
            "timebase": Self.timebase,
        ]
        os_unfair_lock_unlock(&lock)
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: URL(fileURLWithPath: anchorPath))
        }
    }

    /// 録った音の中に入れる目印と基準音。教材の再生(AVPlayer)とは別の道(AVAudioEngine)で鳴らす。
    ///
    /// - 基準音: 19.5kHz の細い音を鳴らし続ける。録った音で教材の声だけが消えたのか、
    ///   基準音も一緒に消えたのか(=録る側か、プロセス全体の出口の問題)を見分ける。
    /// - 目印: 出来事(光る項目の切り替わり・テストの鳴らし始め)の時刻ちょうどに、短い高い音を入れる。
    ///   鳴らす時刻は、出来事の時刻 + offset(出力の時刻で数える)。教材の声と同じ出口・同じ録り方を
    ///   通るので、録った音の中で目印と声の前後を直接比べられる。
    /// タップが消音なので、どちらもスピーカーからは鳴らない。
    final class Pilot {
        static let offset: Double = 0.05
        private let engine = AVAudioEngine()
        private var lock = os_unfair_lock()
        private var pending: [(host: UInt64, freq: Double)] = []

        init?(pilotFrequency: Double = 19_500, pilotAmplitude: Float = 0.01) {
            let format = engine.outputNode.inputFormat(forBus: 0)
            let sr = format.sampleRate
            guard sr > 0 else { return nil }
            var info = mach_timebase_info_data_t()
            mach_timebase_info(&info)
            let ticksPerSecond = 1e9 * Double(info.denom) / Double(info.numer)
            var pilotPhase = 0.0
            let pilotStep = 2 * Double.pi * pilotFrequency / sr
            // 鳴っている目印(残りのサンプル数・位相・周波数)
            var markLeft = 0
            var markPhase = 0.0
            var markStep = 0.0
            let markLength = Int(0.02 * sr)
            let source = AVAudioSourceNode { [weak self] _, timestamp, frameCount, audioBufferList -> OSStatus in
                let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
                let frames = Int(frameCount)
                // この塊の頭のサンプルが鳴る時刻。目印をその中のどこに置くかを決める
                var starts: [(Int, Double)] = []
                if let self, timestamp.pointee.mFlags.contains(.hostTimeValid) {
                    let t0 = timestamp.pointee.mHostTime
                    let span = UInt64(Double(frames) / sr * ticksPerSecond)
                    if os_unfair_lock_trylock(&self.lock) {
                        var keep: [(host: UInt64, freq: Double)] = []
                        for mark in self.pending {
                            if mark.host < t0 + span {
                                let offset = mark.host > t0 ? Int(Double(mark.host - t0) / ticksPerSecond * sr) : 0
                                starts.append((min(frames - 1, offset), mark.freq))
                            } else {
                                keep.append(mark)
                            }
                        }
                        self.pending = keep
                        os_unfair_lock_unlock(&self.lock)
                    }
                }
                starts.sort { $0.0 < $1.0 }
                var next = 0
                for frame in 0..<frames {
                    while next < starts.count, starts[next].0 == frame {
                        markLeft = markLength
                        markPhase = 0
                        markStep = 2 * Double.pi * starts[next].1 / sr
                        next += 1
                    }
                    var v = pilotAmplitude * Float(sin(pilotPhase))
                    pilotPhase += pilotStep
                    if pilotPhase > 2 * Double.pi { pilotPhase -= 2 * Double.pi }
                    if markLeft > 0 {
                        v += 0.1 * Float(sin(markPhase))
                        markPhase += markStep
                        markLeft -= 1
                    }
                    for buffer in list {
                        buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = v
                    }
                }
                return noErr
            }
            let mono = AVAudioFormat(standardFormatWithSampleRate: sr, channels: format.channelCount)
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: mono)
            do { try engine.start() } catch { return nil }
            AudioAudit.onMark = { [weak self] line, stamp in
                let freq: Double
                if line.hasPrefix("hl ") { freq = 17_500 }
                else if line.hasPrefix("seg.start") { freq = 18_500 }
                else if line.hasPrefix("seg.finish") || line.hasPrefix("snap") { freq = 16_500 }
                else { return }
                self?.mark(at: stamp + UInt64(Pilot.offset * ticksPerSecond), frequency: freq)
            }
        }

        private func mark(at host: UInt64, frequency: Double) {
            os_unfair_lock_lock(&lock)
            pending.append((host, frequency))
            os_unfair_lock_unlock(&lock)
        }

        func stop() {
            AudioAudit.onMark = nil
            engine.stop()
        }
    }

    /// mach_absolute_time の 1 目盛りが何ナノ秒か(分子・分母)
    private static var timebase: [UInt32] {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return [info.numer, info.denom]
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
#endif
