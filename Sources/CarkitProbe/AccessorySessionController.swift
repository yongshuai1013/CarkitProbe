import Foundation
import SwiftUI

/// 外設會話的傳輸選擇（虛擬端點批）：雙路並存、持久化、預設虛擬端點。
enum AccessoryTransport: String, CaseIterable, Identifiable {
    /// CoreAccessories 虛擬端點：不需 LocalDevVPN、不需配對檔。
    case virtual
    /// 經典 lockdown 回環：需 LocalDevVPN＋已匯入配對檔。
    case lockdown

    var id: String { rawValue }
}

/// 完整版第一批：外設固定位置下發的 UI 橋接層。
/// 包 AccessoryLocationSession（虛擬端點／經典 lockdown 雙路），把會話
/// 快照與協議事件接到 SwiftUI 狀態與既有 ProbeLog 日誌。
final class AccessorySessionController: ObservableObject {
    @Published private(set) var snapshot = SessionSnapshot()
    @Published private(set) var signerStatus = "尚未檢查"

    /// 傳輸選擇：持久化、下次開始時生效（進行中切換不影響當前會話）。
    @Published var transport: AccessoryTransport {
        didSet {
            UserDefaults.standard.set(transport.rawValue, forKey: Self.transportKey)
        }
    }
    private static let transportKey = "accessoryTransport"

    /// 清單 1 補：導航級定位開關（照 wloc 1.3 形）。僅外設路顯示、
    /// 預設關、持久化；開啟後在鑑權通過時開 BestForNavigation 訂閱，
    /// 系統更願意採用外設位置，但更耗電。下次開始時生效（start 時讀值）。
    @Published var navigationGradeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(navigationGradeEnabled, forKey: Self.navigationKey)
        }
    }
    private static let navigationKey = "navigationSubscriptionEnabled"

    private var session: AccessoryLocationSession?
    private let log: (String) -> Void

    private let navigationMonitor = LiveCoreLocationMonitor()
    private var navigationRequested = false
    private var navigationActive = false
    private var keepAliveHeld = false

    init(log: @escaping (String) -> Void) {
        self.log = log
        self.navigationGradeEnabled = UserDefaults.standard.bool(forKey: Self.navigationKey)
        self.transport = AccessoryTransport(
            rawValue: UserDefaults.standard.string(forKey: Self.transportKey) ?? ""
        ) ?? .virtual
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

    /// 啟動固定位置下發會話，傳輸依目前選擇：
    /// - 虛擬端點：不需配對檔（pairingData 忽略）、不需 LocalDevVPN。
    /// - lockdown 回環：pairingData 為匯入的配對記錄原始 plist Data，
    ///   缺檔或解析失敗即如實不啟動。
    func start(host: String, pairingData: Data?, latitude: Double, longitude: Double) {
        stop()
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
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.snapshot = snap
                    if snap.isRunning {
                        self.handleNavigationSubscription(snap)
                    } else {
                        self.handleSessionStoppedUnexpectedly()
                    }
                }
            }
        )
        // 導航級定位在開始這一刻讀值，下次開始才吃到新設定（wloc 形）。
        navigationRequested = navigationGradeEnabled
        navigationActive = false

        switch transport {
        case .virtual:
            self.session = session
            session.startVirtual(
                configuration: SessionConfiguration(),
                mfiSigner: signer
            )
            log("外設會話啟動（虛擬端點）：固定位置 \(latitude), \(longitude)")
        case .lockdown:
            guard let pairingData else {
                log("外設會話未啟動：lockdown 回環需要已匯入的配對檔")
                return
            }
            let record: RLPairingRecord
            do {
                record = try RLPairingRecord(plistData: pairingData)
            } catch {
                log("外設會話未啟動：配對記錄解析失敗：\(error.localizedDescription)")
                return
            }
            self.session = session
            session.start(
                configuration: SessionConfiguration(host: host),
                pairing: SavedPairing.lockdown(record: record),
                mfiSigner: signer
            )
            log("外設會話啟動（lockdown 回環）：固定位置 \(latitude), \(longitude)（host \(host)）")
        }

        if !keepAliveHeld {
            BackgroundKeepAlive.shared.acquire()
            keepAliveHeld = true
        }
        SessionRecoveryStore.save(.fixed(
            kind: .accessoryFixed,
            at: LocationTarget(
                name: "外設固定位置",
                subtitle: "外設路固定下發",
                latitude: latitude,
                longitude: longitude
            )
        ))
    }

    /// 鑑權通過且開關開啟時，開導航級訂閱讓 locationd 主動向外設請求 GPS。
    private func handleNavigationSubscription(_ snap: SessionSnapshot) {
        guard snap.isRunning, snap.authenticated,
              navigationRequested, !navigationActive else { return }
        navigationActive = true
        navigationMonitor.requestAndStart()
        log("導航級定位：已開啟 BestForNavigation 訂閱（locationd 將主動向外設請求 GPS，較耗電）")
    }

    /// 會話自行中斷（非使用者按停止）：收掉訂閱與保活，但保留恢復紀錄，
    /// 供下次啟動時提供續跑（清單 4 中斷恢復）。
    private func handleSessionStoppedUnexpectedly() {
        if navigationActive {
            navigationMonitor.stop()
            navigationActive = false
        }
        if keepAliveHeld {
            BackgroundKeepAlive.shared.release()
            keepAliveHeld = false
        }
    }

    func stop() {
        session?.stop()
        session = nil
        if navigationActive {
            navigationMonitor.stop()
            navigationActive = false
        }
        navigationRequested = false
        if keepAliveHeld {
            BackgroundKeepAlive.shared.release()
            keepAliveHeld = false
        }
        SessionRecoveryStore.clear()
    }
}
