import AVFoundation
import Foundation

/// 清單 4：後台維持（照 wloc 1.0.2 形——靜音音訊保活）。
///
/// 模擬位置靠一條到裝置的活連線維持，App 一旦被系統掛起，連線就斷、
/// 位置回退。開啟靜音音訊播放（音量 0、與其他音訊混音）可讓 App 在
/// 背景持續運行。引用計數：外設會話、開發者路固定／移動／搖桿同時
/// 運行時只開一份播放。
///
/// 使用者可在設定中關閉（UserDefaults key `backgroundKeepAliveEnabled`，
/// 預設開）。關閉後切到其他 App，模擬會在數十秒內停止。
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    static let enabledKey = "backgroundKeepAliveEnabled"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            refresh()
        }
    }

    private var activityCount = 0
    private var player: AVAudioPlayer?
    private var isRunning = false

    private init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
    }

    func acquire() {
        runOnMain { [weak self] in
            guard let self else { return }
            self.activityCount += 1
            self.refresh()
        }
    }

    func release() {
        runOnMain { [weak self] in
            guard let self else { return }
            self.activityCount = max(self.activityCount - 1, 0)
            self.refresh()
        }
    }

    private func refresh() {
        let shouldRun = isEnabled && activityCount > 0
        guard shouldRun != isRunning else { return }
        if shouldRun {
            startPlayback()
        } else {
            stopPlayback()
        }
    }

    private func startPlayback() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if player == nil {
                let created = try AVAudioPlayer(data: Self.silentWAVData)
                created.numberOfLoops = -1
                created.volume = 0
                player = created
            }
            player?.play()
            isRunning = true
        } catch {
            // 保活開不起來不擋模擬本體：如實記錄在案即可（呼叫端日誌另有脈絡）。
            isRunning = false
        }
    }

    private func stopPlayback() {
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        isRunning = false
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    /// 2 秒靜音 WAV（8 kHz、16-bit、單聲道），程式內生成、不帶資源檔。
    private static let silentWAVData: Data = {
        let sampleRate = 8000
        let seconds = 2
        let sampleCount = sampleRate * seconds
        let dataBytes = sampleCount * 2
        var data = Data()
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        appendUInt32(UInt32(36 + dataBytes))
        data.append(contentsOf: [UInt8]("WAVE".utf8))
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        data.append(contentsOf: [UInt8]("data".utf8))
        appendUInt32(UInt32(dataBytes))
        data.append(Data(count: dataBytes))
        return data
    }()
}
