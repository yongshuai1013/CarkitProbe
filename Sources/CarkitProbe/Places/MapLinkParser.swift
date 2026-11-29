import Foundation

/// 座標所屬的大地基準。決定下發前要不要做換算（照 wloc CoordinateDatum）。
enum CoordinateDatum: String {
    /// 火星座標。國內地圖（蘋果、高德）與 App 內地圖點選都是這個。
    case gcj02
    /// 真實座標。GPS 設備、境外地圖、手動輸入的 GPS 讀數是這個。
    case wgs84

    init?(parameter: String?) {
        guard let raw = parameter?.lowercased().replacingOccurrences(of: "-", with: "") else {
            return nil
        }
        switch raw {
        case "gcj02", "gcj", "amap", "apple", "mars":
            self = .gcj02
        case "wgs84", "wgs", "gps", "real":
            self = .wgs84
        default:
            return nil
        }
    }
}

/// 從地圖分享連結或含連結的整段文本裡提取座標（移植自 wloc MapLinkParser）。
///
/// 只處理座標系明確的來源：蘋果地圖與高德均為 GCJ-02。谷歌與百度的座標系
/// 取決於域名（國際版 WGS-84、中國版 GCJ-02、百度另有 BD-09），判錯會帶來
/// 數百米偏差，因此不在此處猜測。文本裡帶 `datum=wgs84` 時照其宣告處理
/// （wloc 1.0.4 形：連結加 datum 參數可跳過換算）。
enum MapLinkParser {
    struct Result {
        let latitude: Double
        let longitude: Double
        let name: String?
        let datum: CoordinateDatum
    }

    /// 短鏈跳轉的最大跟隨次數。
    private static let maximumRedirectHops = 4
    private static let requestTimeout: TimeInterval = 8

    private static let urlPattern = try! NSRegularExpression(
        pattern: "https?://[^\\s'\"<>]+",
        options: [.caseInsensitive]
    )
    /// 蘋果地圖：coordinate= / ll= / sll=緯度,經度
    private static let applePattern = try! NSRegularExpression(
        pattern: "(?:coordinate|ll|sll)=(-?\\d{1,3}\\.\\d+)(?:,|%2C)(-?\\d{1,3}\\.\\d+)",
        options: [.caseInsensitive]
    )
    private static let appleNamePattern = try! NSRegularExpression(
        pattern: "[?&]name=([^&]+)",
        options: [.caseInsensitive]
    )
    /// 高德：?p=POIID,緯度,經度,名稱,城市
    private static let amapPattern = try! NSRegularExpression(
        pattern: "[?&]p=[^,&%]*(?:,|%2C)(-?\\d{1,3}\\.\\d+)(?:,|%2C)(-?\\d{1,3}\\.\\d+)"
            + "(?:(?:,|%2C)((?:(?!,|%2C|&).)+))?",
        options: [.caseInsensitive]
    )
    /// 純文本的「緯度,經度」。要求至少四位小數，避免把版本號之類誤判成座標。
    private static let plainPattern = try! NSRegularExpression(
        pattern: "(-?\\d{1,3}\\.\\d{4,})\\s*(?:,|%2C)\\s*(-?\\d{1,3}\\.\\d{4,})",
        options: []
    )
    /// 文本裡的 datum= 宣告。
    private static let datumPattern = try! NSRegularExpression(
        pattern: "datum=([a-z0-9-]+)",
        options: [.caseInsensitive]
    )

    /// 先就地解析；含連結但解析不出時，跟隨跳轉後再試。
    ///
    /// 高德短鏈（surl.amap.com）必須跟隨一次跳轉，座標就在 Location 頭的 p= 參數裡。
    static func parse(_ text: String) async -> Result? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let extractedURL = firstMatch(of: urlPattern, in: trimmed).flatMap { range in
            String(trimmed[range])
        }
        let candidate = extractedURL ?? trimmed

        if let hit = extractCoordinate(from: candidate) {
            return hit
        }
        guard let start = extractedURL, var current = URL(string: start) else { return nil }

        for _ in 0..<maximumRedirectHops {
            guard let location = await redirectTarget(of: current) else {
                return nil
            }
            if let hit = extractCoordinate(from: location) {
                return hit
            }
            guard let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                return nil
            }
            if let hit = extractCoordinate(from: next.absoluteString) {
                return hit
            }
            current = next
        }
        return nil
    }

    /// 只解析文本，不發起網路請求。
    static func extractCoordinate(from text: String) -> Result? {
        let declaredDatum = captureGroups(of: datumPattern, in: text, count: 1)
            .flatMap { $0.first }
            .flatMap { CoordinateDatum(parameter: $0) }

        if let groups = captureGroups(of: applePattern, in: text, count: 2),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            let name = captureGroups(of: appleNamePattern, in: text, count: 1)?
                .first
                .flatMap { $0.removingPercentEncoding ?? $0 }
            return validated(latitude, longitude, name: name, datum: declaredDatum ?? .gcj02)
        }

        if let groups = captureGroups(of: amapPattern, in: text, count: 3),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            let raw = groups.count > 2 ? groups[2] : ""
            let name = raw.isEmpty ? nil : (raw.removingPercentEncoding ?? raw)
            return validated(latitude, longitude, name: name, datum: declaredDatum ?? .gcj02)
        }

        if let groups = captureGroups(of: plainPattern, in: text, count: 2),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            // 裸座標來源不明，按國內地圖的慣例當作 GCJ-02（有 datum 宣告時從其宣告）。
            return validated(latitude, longitude, name: nil, datum: declaredDatum ?? .gcj02)
        }
        return nil
    }

    // MARK: - 私有

    private static func validated(
        _ latitude: Double,
        _ longitude: Double,
        name: String?,
        datum: CoordinateDatum
    ) -> Result? {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return nil
        }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(
            latitude: latitude,
            longitude: longitude,
            name: (trimmedName?.isEmpty == false) ? trimmedName : nil,
            datum: datum
        )
    }

    /// 只取一跳的 Location 頭，不讓系統自動跟隨，這樣才能讀到中間地址裡的座標。
    private static func redirectTarget(of url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = requestTimeout
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("zh-TW,zh-Hant;q=0.9", forHTTPHeaderField: "Accept-Language")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        let session = URLSession(
            configuration: configuration,
            delegate: NoRedirectDelegate(),
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if let location = http.value(forHTTPHeaderField: "Location") {
                return location
            }
            // 沒有跳轉了，從最終地址與回應體裡再找一次。
            if let hit = extractCoordinate(from: http.url?.absoluteString ?? "") {
                return "\(hit.latitude),\(hit.longitude)"
            }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func firstMatch(
        of pattern: NSRegularExpression,
        in text: String
    ) -> Range<String.Index>? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        return Range(match.range, in: text)
    }

    private static func captureGroups(
        of pattern: NSRegularExpression,
        in text: String,
        count: Int
    ) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, options: [], range: range) else {
            return nil
        }

        var groups: [String] = []
        for index in 1...count {
            guard
                index < match.numberOfRanges,
                let groupRange = Range(match.range(at: index), in: text)
            else {
                groups.append("")
                continue
            }
            groups.append(String(text[groupRange]))
        }
        return groups
    }
}

/// 阻止 URLSession 自動跟隨跳轉，以便逐跳讀取 Location 頭。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
