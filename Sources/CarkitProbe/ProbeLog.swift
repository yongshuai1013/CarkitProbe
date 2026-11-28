import Foundation

/// 探測日誌：即時寫入 App 沙盒內的檔案（閃退也留得住），同時供畫面顯示與匯出。
final class ProbeLog: ObservableObject {
    @Published private(set) var text: String = ""
    private let queue = DispatchQueue(label: "carkitprobe.log")
    let logFileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logFileURL = docs.appendingPathComponent("carkit-probe-log.txt")
        if let existing = try? String(contentsOf: logFileURL, encoding: .utf8) {
            text = existing
        }
    }

    func append(_ line: String) {
        let stamp = ProbeLog.formatter.string(from: Date())
        let full = "[\(stamp)] \(line)\n"
        queue.async { [weak self] in
            guard let self else { return }
            if let handle = try? FileHandle(forWritingTo: self.logFileURL) {
                handle.seekToEndOfFile()
                if let data = full.data(using: .utf8) { handle.write(data) }
                try? handle.close()
            } else {
                try? full.write(to: self.logFileURL, atomically: true, encoding: .utf8)
            }
            DispatchQueue.main.async { self.text += full }
        }
    }

    func clear() {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.logFileURL)
            DispatchQueue.main.async { self.text = "" }
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
