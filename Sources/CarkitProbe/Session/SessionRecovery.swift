import CoreLocation
import Foundation

/// 清單 4：會話中斷恢復的紀錄（照 wloc SessionRecoveryRecord 形並擴及
/// 我方兩條路）。模擬開始時寫入、移動中隨下發更新 lastReportedLocation、
/// 乾淨停止時清除；App 被殺／閃退後重啟，紀錄還在，主畫面據此提供續跑入口。
///
/// movementMode 必須隨紀錄走：App 重啟後界面上的方式已被重置，拿它當
/// 續跑速度會用錯檔位（wloc 1.0.4 修過的正是這一格）。缺少方式的舊
/// 紀錄按步行處理。
struct SessionRecoveryRecord: Codable, Equatable {
    enum Kind: String, Codable {
        /// 外設路固定位置下發。
        case accessoryFixed
        /// 開發者路固定位置下發。
        case devFixed
        /// 開發者路路線移動（含環線／GPX／手繪，皆為路徑模擬）。
        case devRoute
    }

    var kind: Kind
    var lastReportedLocation: LocationTarget
    var destination: LocationTarget?
    var paceMetresPerSecond: Double?
    var movementMode: MovementMode?
    let startedAt: Date
    var updatedAt: Date

    /// 缺少方式的舊紀錄按步行處理——那時步行是唯一選項。
    var resolvedMode: MovementMode {
        movementMode ?? .walking
    }

    var summaryText: String {
        let dest = destination.map { " → \($0.name)" } ?? ""
        switch kind {
        case .accessoryFixed:
            return "外設路固定位置：\(lastReportedLocation.name)\(dest)"
        case .devFixed:
            return "開發者路固定位置：\(lastReportedLocation.name)\(dest)"
        case .devRoute:
            return "開發者路路線（\(resolvedMode.title)）：\(lastReportedLocation.name)\(dest)"
        }
    }

    static func fixed(kind: Kind, at target: LocationTarget) -> SessionRecoveryRecord {
        SessionRecoveryRecord(
            kind: kind,
            lastReportedLocation: target,
            destination: nil,
            paceMetresPerSecond: nil,
            movementMode: nil,
            startedAt: Date(),
            updatedAt: Date()
        )
    }

    static func route(
        from start: LocationTarget,
        to destination: LocationTarget,
        paceMetresPerSecond: Double,
        mode: MovementMode
    ) -> SessionRecoveryRecord {
        SessionRecoveryRecord(
            kind: .devRoute,
            lastReportedLocation: start,
            destination: destination,
            paceMetresPerSecond: paceMetresPerSecond,
            movementMode: mode,
            startedAt: Date(),
            updatedAt: Date()
        )
    }
}

/// 紀錄的存取（UserDefaults JSON，key `sessionRecoveryRecord`）。
enum SessionRecoveryStore {
    private static let key = "sessionRecoveryRecord"

    static var record: SessionRecoveryRecord? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SessionRecoveryRecord.self, from: data)
    }

    static func save(_ record: SessionRecoveryRecord) {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// 移動中更新最後回報位置（保留 startedAt 與其餘欄位）。
    static func updateLastReported(_ coordinate: CLLocationCoordinate2D) {
        guard var current = record else { return }
        current.lastReportedLocation = LocationTarget(
            name: current.lastReportedLocation.name,
            subtitle: current.lastReportedLocation.subtitle,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        current.updatedAt = Date()
        save(current)
    }
}
