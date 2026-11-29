import CoreLocation
import Foundation

enum GPXError: LocalizedError {
    case unreadable
    case noPoints

    var errorDescription: String? {
        switch self {
        case .unreadable: return "無法解析該 GPX 檔案，請確認檔案格式正確。"
        case .noPoints: return "該 GPX 檔案中沒有可用的軌跡點。"
        }
    }
}

/// GPX 軌跡檔案的讀寫。座標系說明：GPX 標準使用 WGS-84，而本 App 內部
/// 統一使用 GCJ-02（與中國大陸的蘋果地圖顯示一致）。因此：
///
/// - 導入時把 WGS-84 轉為 GCJ-02，使軌跡能正確疊在地圖上；
/// - 導出時把 GCJ-02 轉回 WGS-84，保證生成的檔案符合 GPX 標準。
///
/// 境外座標不會被轉換，轉換函數內部已做區域判斷（轉換走第一批的
/// `CoordinateTransform`，不另起爐灶）。
enum GPXDocument {
    /// 從 GPX 數據中讀取座標序列，返回值已轉換為 App 內部使用的 GCJ-02。
    static func coordinates(from data: Data) throws -> (
        coordinates: [CLLocationCoordinate2D],
        name: String?
    ) {
        let parser = XMLParser(data: data)
        let collector = GPXPointCollector()
        parser.delegate = collector

        guard parser.parse() else { throw GPXError.unreadable }
        guard !collector.rawCoordinates.isEmpty else { throw GPXError.noPoints }

        let converted = collector.rawCoordinates.map { raw in
            CoordinateTransform.wgs84ToGCJ02(lat: raw.latitude, lon: raw.longitude)
        }

        return (converted, collector.trackName)
    }

    /// 把 App 內部的 GCJ-02 座標序列導出為符合標準的 GPX 數據。
    static func data(
        from coordinates: [CLLocationCoordinate2D],
        name: String
    ) -> Data {
        var lines: [String] = []
        lines.append("<?xml version=" + quoted("1.0") + " encoding=" + quoted("UTF-8") + "?>")
        lines.append("<gpx version=" + quoted("1.1") + " creator=" + quoted("CarkitProbe")
            + " xmlns=" + quoted("http://www.topografix.com/GPX/1/1") + ">")
        lines.append("  <trk>")
        lines.append("    <name>" + escaped(name) + "</name>")
        lines.append("    <trkseg>")

        for coordinate in coordinates {
            let wgs = CoordinateTransform.gcj02ToWGS84(lat: coordinate.latitude, lon: coordinate.longitude)
            let latitude = String(format: "%.7f", wgs.latitude)
            let longitude = String(format: "%.7f", wgs.longitude)
            lines.append("      <trkpt lat=" + quoted(latitude) + " lon=" + quoted(longitude) + " />")
        }

        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")

        let joined = lines.joined(separator: "\n") + "\n"
        return Data(joined.utf8)
    }

    // MARK: - 內部

    private static func quoted(_ value: String) -> String {
        let mark = String(UnicodeScalar(34))
        return mark + value + mark
    }

    private static func escaped(_ value: String) -> String {
        var result = value
        result = result.replacingOccurrences(of: "&", with: "&amp;")
        result = result.replacingOccurrences(of: "<", with: "&lt;")
        result = result.replacingOccurrences(of: ">", with: "&gt;")
        return result
    }
}

/// 收集 GPX 中的軌跡點。同時接受 `trkpt`、`rtept` 與 `wpt` 三種點位
/// 標籤，以兼容不同工具導出的檔案。
private final class GPXPointCollector: NSObject, XMLParserDelegate {
    private(set) var rawCoordinates: [CLLocationCoordinate2D] = []
    private(set) var trackName: String?

    private var isReadingName = false
    private var pendingName = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let element = elementName.lowercased()

        if element == "name", trackName == nil {
            isReadingName = true
            pendingName = ""
            return
        }

        guard element == "trkpt" || element == "rtept" || element == "wpt" else { return }
        guard
            let latitudeText = attributeDict["lat"] ?? attributeDict["latitude"],
            let longitudeText = attributeDict["lon"] ?? attributeDict["longitude"],
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText)
        else { return }

        guard latitude >= -90, latitude <= 90, longitude >= -180, longitude <= 180 else { return }

        rawCoordinates.append(
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isReadingName else { return }
        pendingName += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard elementName.lowercased() == "name", isReadingName else { return }
        isReadingName = false
        let trimmed = pendingName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            trackName = trimmed
        }
        pendingName = ""
    }
}
