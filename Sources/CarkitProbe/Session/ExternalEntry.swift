import CoreLocation
import Foundation

/// 清單 4：外部入口（URL Scheme＋快捷指令），照 wloc 形。
///
/// URL Scheme（自家 scheme `carkitprobe`，路徑與參數與 wloc 的
/// roamcontrol 同形，自簽改寫 Bundle ID 不影響它，快捷指令可直接分發）：
/// - `carkitprobe://simulate?favourite=公司`
/// - `carkitprobe://simulate?q=39.9042,116.4074&name=公司`
/// - `carkitprobe://simulate?lat=39.9042&lon=116.4074&datum=wgs84`
/// - `carkitprobe://simulate?url=<地圖分享連結或含連結的整段文字>`
/// - `carkitprobe://restore`
/// - `carkitprobe://favourites`
/// - `carkitprobe://status`
///
/// 快捷指令：iOS 15 沒有 AppIntents（iOS 16+），以 NSUserActivity
/// 捐贈實現——捐贈後會出現在「快捷指令」App 的本 App 動作裡；
/// 實際觸發也可經上面的 URL Scheme（快捷指令「打開 URL」）。
enum ExternalEntry {
    static let scheme = "carkitprobe"

    // MARK: - NSUserActivity 快捷指令捐贈

    enum Activity {
        static let simulate = "com.yongshuai.carkitprobe.shortcut.simulate"
        static let restore = "com.yongshuai.carkitprobe.shortcut.restore"
        static let status = "com.yongshuai.carkitprobe.shortcut.status"
    }

    /// 捐贈「開始模擬」捷徑（帶最近一次的目標，快捷指令裡可直接選用）。
    static func donateSimulateShortcut(for target: LocationTarget) {
        let activity = NSUserActivity(activityType: Activity.simulate)
        activity.title = "開始模擬位置"
        activity.userInfo = [
            "name": target.name,
            "latitude": target.latitude,
            "longitude": target.longitude,
        ]
        activity.isEligibleForSearch = true
        activity.isEligibleForPrediction = true
        activity.persistentIdentifier = Activity.simulate
        activity.suggestedInvocationPhrase = "開始模擬位置"
        // NSUserActivity 捷徑的捐贈即 becomeCurrent 本身。
        activity.becomeCurrent()
    }

    static func donateRestoreShortcut() {
        let activity = NSUserActivity(activityType: Activity.restore)
        activity.title = "恢復真實位置"
        activity.isEligibleForSearch = true
        activity.isEligibleForPrediction = true
        activity.persistentIdentifier = Activity.restore
        activity.suggestedInvocationPhrase = "恢復真實位置"
        activity.becomeCurrent()
    }

    static func donateStatusShortcut() {
        let activity = NSUserActivity(activityType: Activity.status)
        activity.title = "查詢模擬狀態"
        activity.isEligibleForSearch = true
        activity.isEligibleForPrediction = true
        activity.persistentIdentifier = Activity.status
        activity.suggestedInvocationPhrase = "查詢模擬狀態"
        activity.becomeCurrent()
    }

    // MARK: - URL 解析輔助（照 wloc AppModel.handleSimulateURL 語意）

    static func queryValue(_ names: [String], in items: [URLQueryItem]) -> String? {
        for name in names {
            if let value = items.first(where: { $0.name.lowercased() == name })?.value,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// 兜底：收藏名多為中文，快捷指令那側的編碼鏈一旦出問題，queryItems
    /// 就取不到值，但名字往往還留在原始地址裡。
    static func favouriteName(inRawURL url: URL) -> String? {
        let raw = url.absoluteString
        let decoded = raw.removingPercentEncoding ?? raw
        let keys = ["favourite=", "favorite=", "fav="]
        guard
            let range = keys.lazy
                .compactMap({ decoded.range(of: $0, options: .caseInsensitive) })
                .first
        else { return nil }

        let name = decoded[range.upperBound...]
            .prefix(while: { $0 != "&" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// 由 lat/lon（＋datum）或 q=緯度,經度 組目標；座標是 App 外部輸入，
    /// 依 datum 收進 App 內 GCJ-02 座標系。
    static func locationTarget(from items: [URLQueryItem]) -> LocationTarget? {
        let name = queryValue(["name", "title"], in: items)
        let datum = CoordinateDatum(parameter: queryValue(["datum"], in: items)) ?? .gcj02

        if let latText = queryValue(["lat", "latitude"], in: items),
           let lonText = queryValue(["lon", "lng", "longitude"], in: items),
           let latitude = Double(latText),
           let longitude = Double(lonText),
           (-90.0...90.0).contains(latitude),
           (-180.0...180.0).contains(longitude) {
            return PlaceTargetConversion.target(
                name: name ?? "指定位置",
                subtitle: "URL 呼叫",
                latitude: latitude,
                longitude: longitude,
                datum: datum
            )
        }

        if let q = queryValue(["q"], in: items),
           let hit = MapLinkParser.extractCoordinate(from: q) {
            return PlaceTargetConversion.target(
                name: name ?? hit.name ?? "指定位置",
                subtitle: "URL 呼叫",
                latitude: hit.latitude,
                longitude: hit.longitude,
                datum: datum
            )
        }
        return nil
    }
}
