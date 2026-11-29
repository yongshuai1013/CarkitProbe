import CoreLocation
import Foundation
import MapKit

/// 清單 3 搜尋：國內走 MapKit 本地搜尋；境外走「全球」模式——經中轉 Worker
/// 呼叫 OpenStreetMap Nominatim（移植自 wloc GlobalPlaceSearch）。
///
/// 大陸 iPhone 的 MapKit 資料源是高德，搜不到境外 POI，全球模式補這一格：
/// App → Worker → Nominatim。Worker 端負責快取與限速，避免直連撞限流。
/// 端點可配置（UserDefaults key `globalSearchEndpoint`），留空用預設。
/// 全球結果是 WGS-84；套用到 App 內（GCJ-02）前須經 PlaceTargetConversion 換算。
enum GlobalPlaceSearch {
    static let storageKey = "globalSearchEndpoint"

    /// 內置的預設搜尋介面（與 wloc 同一 Worker）。使用者沒填自訂地址時用它。
    static let defaultEndpoint = "https://wloc-pages.pages.dev/api/search"

    static var endpoint: String {
        let custom = UserDefaults.standard.string(forKey: storageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultEndpoint : custom
    }

    /// 一個境外搜尋結果。座標是 Nominatim 回的 WGS-84，未做任何偏移。
    struct Place: Sendable {
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
    }

    struct ServiceNotConfigured: Error {}

    static func search(_ query: String) async throws -> [Place] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        guard endpoint.hasPrefix("http") else {
            throw ServiceNotConfigured()
        }

        guard var components = URLComponents(string: endpoint) else { return [] }
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }

        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        return decoded.results.compactMap { item in
            guard let lat = item.lat, let lon = item.lon else { return nil }
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Place(
                name: name.isEmpty ? trimmed : name,
                detail: item.detail,
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)
            )
        }
    }

    /// 反查介面：與搜尋用同一個 Worker，只把末段 `/search` 換成 `/reverse`。
    static var reverseEndpoint: String {
        var base = endpoint
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/search") {
            base.removeLast("/search".count)
        }
        return base + "/reverse"
    }

    /// 境外座標反查地名。`latitude` / `longitude` 須為 WGS-84。查不到回 nil。
    static func reversePlace(latitude: Double, longitude: Double) async throws -> (name: String, detail: String)? {
        guard reverseEndpoint.hasPrefix("http") else {
            throw ServiceNotConfigured()
        }
        guard var components = URLComponents(string: reverseEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lon", value: String(longitude)),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }

        let decoded = try JSONDecoder().decode(ReverseBody.self, from: data)
        let detail = (decoded.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let firstPart = detail.split(separator: ",").first.map {
            $0.trimmingCharacters(in: .whitespaces)
        } ?? ""
        let name = (decoded.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = name.isEmpty ? firstPart : name
        guard !resolved.isEmpty else { return nil }
        return (resolved, detail)
    }

    private struct ReverseBody: Decodable {
        let name: String?
        let detail: String?
    }

    private struct ResponseBody: Decodable {
        let results: [Item]
    }

    private struct Item: Decodable {
        let name: String
        let detail: String
        let lat: Double?
        let lon: Double?
    }
}

/// 國內搜尋：MKLocalSearch（完成式 API，iOS 15 形）。
/// MapKit 在國內回的座標即 GCJ-02，與 App 內座標系一致，不需換算。
enum LocalPlaceSearch {
    struct Place {
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
    }

    static func search(
        _ query: String,
        near center: CLLocationCoordinate2D,
        completion: @escaping (Result<[Place], Error>) -> Void
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1 else {
            completion(.success([]))
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: 60_000,
            longitudinalMeters: 60_000
        )
        MKLocalSearch(request: request).start { response, error in
            if let error {
                completion(.failure(error))
                return
            }
            let places = (response?.mapItems ?? []).map { item in
                Place(
                    name: item.name ?? trimmed,
                    detail: [
                        item.placemark.locality,
                        item.placemark.thoroughfare,
                    ].compactMap { $0 }.joined(separator: " "),
                    coordinate: item.placemark.coordinate
                )
            }
            completion(.success(places))
        }
    }
}

/// 座標系接線（清單 3「GCJ-02↔WGS-84 全面接線」）：App 內部一律 GCJ-02
/// （地圖、收藏、歷史、開發者路下發前由 dispatcher 換算）；外部來的
/// WGS-84 座標（全球搜尋、datum=wgs84 的連結與 URL 參數）在進 App 前
/// 先換成 GCJ-02。轉換本體用第一批已搬入的 CoordinateTransform。
enum PlaceTargetConversion {
    /// WGS-84 → App 內 GCJ-02 目標。
    static func targetFromWGS84(name: String, subtitle: String, latitude: Double, longitude: Double) -> LocationTarget {
        let gcj = CoordinateTransform.wgs84ToGCJ02(lat: latitude, lon: longitude)
        return LocationTarget(
            name: name,
            subtitle: subtitle,
            latitude: gcj.latitude,
            longitude: gcj.longitude
        )
    }

    /// 依 datum 把外部座標收進 App 內座標系。
    static func target(name: String, subtitle: String, latitude: Double, longitude: Double, datum: CoordinateDatum) -> LocationTarget {
        switch datum {
        case .gcj02:
            return LocationTarget(name: name, subtitle: subtitle, latitude: latitude, longitude: longitude)
        case .wgs84:
            return targetFromWGS84(name: name, subtitle: subtitle, latitude: latitude, longitude: longitude)
        }
    }
}
