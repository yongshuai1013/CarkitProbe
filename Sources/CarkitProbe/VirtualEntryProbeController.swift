import Foundation

/// CoreAccessories 虛擬外設入口探針的界面狀態：逐步結果行與最終
/// 判定。探針本體在 VirtualEntryProbe（ObjC），每行結果同時進
/// 畫面與 ProbeLog 日誌。
final class VirtualEntryProbeController: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var running = false
    @Published private(set) var verdict = ""
    private let log: (String) -> Void

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    func run() {
        guard !running else { return }
        running = true
        lines = []
        verdict = ""
        log("虛擬外設入口探針：開始（查 CoreAccessories／ACCTransportClient）")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            VirtualEntryProbe.run { line in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.lines.append(line)
                    self.log("虛擬外設入口探針：\(line)")
                    if line.hasPrefix("判定：") {
                        self.verdict = line
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.running = false
            }
        }
    }
}
