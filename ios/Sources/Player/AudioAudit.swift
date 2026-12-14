#if DEBUG && os(macOS)
import Foundation

/// 実際に出した音と、画面・再生機の出来事を突き合わせる検証の記録係。
///
/// Mac の試験用ビルドだけに入る。録音(SelfAudioRecorder)と同じ時計(mach_absolute_time)で
/// 「いつ・何が起きたか」を 1 行ずつ書く。光る項目が変わった時刻、テストの問題を鳴らし始めた時刻、
/// 鳴り終えた時刻などを、録った音のどこに当たるかへ直して照らし合わせる。
enum AudioAudit {
    /// 録音中か。合図で動かしている間も音を消さないでおくために見る(消すのは録音の側)。
    static var isRecording = false

    private static var handle: FileHandle?
    private static let queue = DispatchQueue(label: "music3x.audioaudit")

    static func begin(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
    }

    /// 出来事が起きたことを、録っている音の中にも目印として入れる口(Mac の試験用ビルドが差し込む)。
    /// 録音の時刻と出来事の時刻の対応は時間とともにずれるので、同じ音の流れに目印を入れて直接比べる。
    static var onMark: ((String, UInt64) -> Void)?

    static func log(_ line: String) {
        guard handle != nil else { return }
        let stamp = mach_absolute_time()
        onMark?(line, stamp)
        queue.async {
            handle?.write("\(stamp) \(line)\n".data(using: .utf8)!)
        }
    }

    static func end() {
        queue.sync {
            try? handle?.close()
            handle = nil
        }
    }
}
#endif

#if DEBUG && os(macOS)
import AVFoundation
import MediaToolbox

/// 再生機が音源のどこを読み出して鳴らそうとしているかを、再生機の中から記録する(検証用)。
///
/// 録った音(出口の側)だけでは、ずれが再生機で起きているのか、録り方で起きているのかを
/// 見分けられない。再生機が音を作るときに音源の何秒目を受け取ったかを、その時刻と一緒に書く。
enum PlayerProbe {
    /// これまでに書いた標本の数(記録の各行がファイルのどこに当たるかを示す)
    static var written = 0
    private static var handle: FileHandle?
    private static let queue = DispatchQueue(label: "music3x.playerprobe")

    static func begin(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
        written = 0
    }

    static func write(_ data: Data) {
        queue.async { handle?.write(data) }
    }

    static func end() {
        queue.sync { try? handle?.close(); handle = nil }
    }

    static func make(label: String) -> MTAudioProcessingTap? {
        let info = Unmanaged.passRetained(label as NSString).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: info,
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<NSString>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: nil,
            unprepare: nil,
            process: { tap, numberFrames, _, bufferList, numberFramesOut, flagsOut in
                var range = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, flagsOut, &range, numberFramesOut)
                guard status == noErr else { return }
                let label = Unmanaged<NSString>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let frames = Int(numberFramesOut.pointee)
                AudioAudit.log("probe \(label) \(range.start.seconds) \(range.duration.seconds) n=\(frames) at=\(PlayerProbe.written)")
                // 再生機が出した音そのもの(左の通り道)も書いておく。録った音と中身を比べるため
                let abl = UnsafeMutableAudioBufferListPointer(bufferList)
                if let first = abl.first, let data = first.mData {
                    let count = min(frames, Int(first.mDataByteSize) / MemoryLayout<Float>.size)
                    PlayerProbe.write(Data(bytes: data, count: count * MemoryLayout<Float>.size))
                    PlayerProbe.written += count
                }
            }
        )
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return err == noErr ? tap : nil
    }
}
#endif
