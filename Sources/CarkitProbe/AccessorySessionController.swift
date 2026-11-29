import Foundation
import SwiftUI

/// 完整版第一批：外設固定位置下發的 UI 橋接層。
/// 包 AccessoryLocationSession（經典 lockdown 路），把會話快照與
/// 協議事件接到 SwiftUI 狀態與既有 ProbeLog 日誌。
final class AccessorySessionController: ObservableObject {
    @Published private(set) var snapshot = SessionSnapshot()
    @Published private(set) var signerStatus = "尚未檢查"

    private var session: AccessoryLocationSession?
    private let log: (String) -> Void

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    var isRunning: Bool { snapshot.isRunning }

    /// 檢查 MFi 憑據槽：載入成功回 signer；槽空／不可用回 nil
    /// （會話仍可連線與識別，但將如實停在鑑權步）。
    private func loadSigner() -> RLMFiSigner? {
        do {
            let creds = try MFiCredentialLoader.load()
            let signer = try RLMFiSigner(certificateData: creds.certData, privateKeyData: creds.keyData)
            signerStatus = "已載入（憑證 \(signer.certificateCount) 張；leaf：\(signer.leafSubjectSummary)）"
            return signer
        } catch {
            signerStatus = "槽位為空／不可用：\(error.localizedDescription)"
            return nil
        }
    }

    func refreshSignerStatus() {
        _ = loadSigner()
    }

    /// 以匯入的配對記錄（原始 plist Data）啟動固定位置下發會話。
    func start(host: String, pairingData: Data, latitude: Double, longitude: Double) {
        stop()
        let record: RLPairingRecord
        do {
            record = try RLPairingRecord(plistData: pairingData)
        } catch {
            log("外設會話未啟動：配對記錄解析失敗：\(error.localizedDescription)")
            return
        }
        let signer = loadSigner()
        if signer == nil {
            log("注意：MFi 憑據槽是空的——會話可連線／識別，但將如實停在鑑權步（0xAA00）")
        }
        let target = TargetLocation(latitude: latitude, longitude: longitude)
        let logRef = log
        let session = AccessoryLocationSession(
            initialLocation: target,
            onEvent: { event in
                logRef("外設事件 \(event.name)：\(event.detail)")
            },
            onSnapshot: { [weak self] snap in
                DispatchQueue.main.async { self?.snapshot = snap }
            }
        )
        self.session = session
        session.start(
            configuration: SessionConfiguration(host: host),
            pairing: SavedPairing.lockdown(record: record),
            mfiSigner: signer
        )
        log("外設會話啟動：固定位置 \(latitude), \(longitude)（host \(host)）")
    }

    func stop() {
        session?.stop()
        session = nil
    }
}
