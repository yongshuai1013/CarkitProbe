import Foundation
import MapKit

/// 模擬移動的方式。每種方式對應一組速度檔位，以及規劃路線時使用的
/// MapKit 交通類型。注意：MapKit 只提供步行與駕車兩種路線規劃，沒有
/// 騎行；因此騎行沿用步行路線（同走人行道與自行車道），僅速度不同。
enum MovementMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case walking
    case running
    case cycling
    case driving

    var id: Self { self }

    var title: String {
        switch self {
        case .walking: return "步行"
        case .running: return "跑步"
        case .cycling: return "騎行"
        case .driving: return "駕車"
        }
    }

    var routeTitle: String {
        switch self {
        case .walking: return "步行路線"
        case .running: return "跑步路線"
        case .cycling: return "騎行路線"
        case .driving: return "駕車路線"
        }
    }

    var symbolName: String {
        switch self {
        case .walking: return "figure.walk"
        case .running: return "figure.run"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        }
    }

    /// 規劃路線時使用的交通類型。騎行與跑步沿用步行路網。
    var transportType: MKDirectionsTransportType {
        switch self {
        case .walking, .running, .cycling: return .walking
        case .driving: return .automobile
        }
    }

    /// 路線規劃失敗時的提示文案。按所選方式表述——跑步與騎行雖然走的
    /// 是步行路網，但對著「騎行」的選擇報「找不到步行路線」只會讓人
    /// 以為選錯了。
    var routeUnavailableMessage: String {
        "未找到通往該目的地的" + routeTitle + "。"
    }

    var speeds: [MovementSpeed] {
        switch self {
        case .walking:
            return [
                MovementSpeed(title: "悠閒", metresPerSecond: 1.0),
                MovementSpeed(title: "正常", metresPerSecond: 1.4),
                MovementSpeed(title: "快走", metresPerSecond: 1.8)
            ]
        case .running:
            return [
                MovementSpeed(title: "慢跑", metresPerSecond: 2.5),
                MovementSpeed(title: "正常", metresPerSecond: 3.3),
                MovementSpeed(title: "快跑", metresPerSecond: 4.2)
            ]
        case .cycling:
            return [
                MovementSpeed(title: "休閒", metresPerSecond: 4.2),
                MovementSpeed(title: "正常", metresPerSecond: 5.6),
                MovementSpeed(title: "快騎", metresPerSecond: 8.3)
            ]
        case .driving:
            return [
                MovementSpeed(title: "市區", metresPerSecond: 8.3),
                MovementSpeed(title: "郊區", metresPerSecond: 16.7),
                MovementSpeed(title: "高速", metresPerSecond: 25.0)
            ]
        }
    }

    var defaultSpeed: MovementSpeed {
        speeds[min(1, speeds.count - 1)]
    }

    /// 自訂速度那一檔的固定標題，用來和預設檔區分。
    static let customSpeedTitle = "自訂"

    /// 由 km/h 造一個自訂檔位。
    static func customSpeed(kmh: Double) -> MovementSpeed {
        MovementSpeed(title: customSpeedTitle, metresPerSecond: kmh / 3.6)
    }

    /// 自訂速度的可選範圍（km/h）。按方式各給一段——步行拉到 200 沒
    /// 意義，駕車從 1 起步同理；上下限留得比預設檔寬，但不離譜。
    var customSpeedRange: ClosedRange<Double> {
        switch self {
        case .walking: return 0.5...12
        case .running: return 4...30
        case .cycling: return 5...60
        case .driving: return 10...200
        }
    }

    /// 滑桿步進。慢速的步子細些，駕車粗些。
    var customSpeedStep: Double {
        switch self {
        case .walking, .running: return 0.1
        case .cycling: return 0.5
        case .driving: return 1
        }
    }

    /// 換方式時把目前速度遷移到新方式：自訂就夾進新範圍保留，否則取
    /// 新方式預設檔。例如從駕車 120 km/h 切到步行，不夾就成了
    /// 「步行 120 km/h」。
    func migratedSpeed(from current: MovementSpeed) -> MovementSpeed {
        guard current.isCustom else { return defaultSpeed }
        let kmh = min(
            customSpeedRange.upperBound,
            max(customSpeedRange.lowerBound, current.kilometresPerHour)
        )
        return MovementMode.customSpeed(kmh: kmh)
    }
}

/// 路線的往返計劃。MapKit 規劃出來的是單向路線 A→B，要重複只能原路
/// 折返——跑完直接把位置傳送回起點會產生座標跳變，既不自然，也容易
/// 被識破。所以這裡以「段」為單位計數：一段是走完整條路線一次，
/// 一次往返等於兩段（A→B、B→A）。
enum RouteLapPlan: Int, CaseIterable, Identifiable, Codable, Sendable {
    /// 走到終點就結束，保持原有行為。
    case oneWay = 1
    case once = 2
    case twice = 4
    case threeTimes = 6
    /// 持續往返，直到手動停止。用 0 表示沒有上限，不是「零段」。
    case unlimited = 0

    var id: Self { self }

    var title: String {
        switch self {
        case .oneWay: return "單程"
        case .once: return "往返 1 次"
        case .twice: return "往返 2 次"
        case .threeTimes: return "往返 3 次"
        case .unlimited: return "不限"
        }
    }

    /// 計劃內的總段數；`nil` 表示不限。
    var totalLegs: Int? {
        self == .unlimited ? nil : rawValue
    }

    /// 已走完 `completed` 段之後，是否還應繼續。
    func allowsAnotherLeg(after completed: Int) -> Bool {
        guard let totalLegs else { return true }
        return completed < totalLegs
    }
}

/// 一檔移動速度。
struct MovementSpeed: Identifiable, Hashable, Codable, Sendable {
    let title: String
    let metresPerSecond: Double

    var id: String { title }

    /// 是否是自訂檔（無級調速），與三個預設檔區分。
    var isCustom: Bool { title == MovementMode.customSpeedTitle }

    var kilometresPerHour: Double {
        metresPerSecond * 3.6
    }

    /// 用於界面展示的速度描述，例如「正常 · 5.0 km/h」。
    var detailText: String {
        let speed = (kilometresPerHour * 10).rounded() / 10
        return title + " · " + String(format: "%.1f", speed) + " km/h"
    }
}
