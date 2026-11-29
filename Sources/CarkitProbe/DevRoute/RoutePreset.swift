import CoreLocation
import Foundation

/// 已儲存的路線預設（增補批，對齊 Reloc 1.6.x 的預設路線快捷欄）：
/// 一份預設＝目的地（駐地目標）＋移動方式＋配速／速度＋往返（循環）
/// 配置，一鍵整組切換。存 UserDefaults（JSON），與收藏地點分開——
/// 收藏存的是地點，預設存的是整條路線的跑法。
struct RoutePreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var destinationName: String
    var latitude: Double
    var longitude: Double
    var mode: MovementMode
    /// 速度（m/s）；套用時以自訂檔寫入，精確還原儲存時的配速。
    var speedMetresPerSecond: Double
    var lapPlan: RouteLapPlan

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 快捷欄標籤下的摘要：方式 · 速度或配速 · 往返。
    var summaryText: String {
        let speed = MovementSpeed(
            title: MovementMode.customSpeedTitle,
            metresPerSecond: speedMetresPerSecond
        )
        let paceText = (mode == .walking || mode == .running)
            ? PaceFormat.text(secondsPerKilometre: PaceFormat.secondsPerKilometre(forMetresPerSecond: speedMetresPerSecond))
            : String(format: "%.1f km/h", speed.kilometresPerHour)
        return "\(mode.title) · \(paceText) · \(lapPlan.title)"
    }
}

enum RoutePresetStore {
    private static let key = "routePresets"

    static func load() -> [RoutePreset] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RoutePreset].self, from: data)
        else { return [] }
        return decoded
    }

    static func save(_ presets: [RoutePreset]) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// 配速格式工具：速度（m/s）與配速（秒／公里）互換與格式化。
/// 步行／跑步用配速溝通（Reloc 自由配速面板的形狀），引擎內部仍是 m/s。
enum PaceFormat {
    static func secondsPerKilometre(forMetresPerSecond mps: Double) -> Double {
        guard mps > 0.05 else { return 3_600 }
        return 1_000 / mps
    }

    static func metresPerSecond(forSecondsPerKilometre seconds: Double) -> Double {
        guard seconds > 1 else { return 0 }
        return 1_000 / seconds
    }

    /// 「5:30 /km」形。
    static func text(secondsPerKilometre seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d /km", total / 60, total % 60)
    }

    /// 常用配速（秒／公里），供面板一鍵切換。
    static func commonPaces(for mode: MovementMode) -> [Double] {
        switch mode {
        case .walking: return [480, 540, 600, 660, 720, 780]        // 8:00–13:00
        case .running: return [240, 270, 300, 330, 360, 390, 420]   // 4:00–7:00
        case .cycling, .driving: return []
        }
    }

    /// 配速滑桿範圍（秒／公里）：下限是快、上限是慢。
    static func paceRange(for mode: MovementMode) -> ClosedRange<Double> {
        switch mode {
        case .walking: return 300...1_800    // 5:00–30:00 /km
        case .running: return 150...900     // 2:30–15:00 /km
        case .cycling, .driving: return 60...3_600
        }
    }
}
