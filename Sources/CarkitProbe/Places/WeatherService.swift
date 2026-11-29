import CoreLocation
import Foundation

/// 清單 3 天氣：Open-Meteo 公開預報介面（移植自 wloc OpenMeteoClient 形）。
///
/// 不要金鑰；免費版限非商用，資料按 CC BY 4.0 提供，天氣卡底部須署名。
/// 不走中轉 Worker：每台手機各用各的 IP，不會撞到限額。
/// 座標取整到小數點後兩位（約 1 公里）再發出，少漏一點真實位置。

struct WeatherSnapshot {
    let temperature: Double
    let condition: WeatherCondition
    let isDay: Bool
    let todayHigh: Double?
    let todayLow: Double?
    let sunrise: Date?
    let sunset: Date?
    let hourly: [HourSlot]
    let fetchedAt: Date

    struct HourSlot {
        let time: Date
        let temperature: Double?
        let precipitationProbability: Double?
        let condition: WeatherCondition
        let isDay: Bool
    }
}

/// WMO 天氣代碼 → 描述與 SF Symbol（精簡對照，照 Open-Meteo 代碼表）。
struct WeatherCondition {
    let code: Int
    let label: String
    let symbol: String

    static func from(code: Int, isDay: Bool) -> WeatherCondition {
        switch code {
        case 0:
            return .init(code: code, label: "晴", symbol: isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1:
            return .init(code: code, label: "大致晴", symbol: isDay ? "sun.max.fill" : "moon.fill")
        case 2:
            return .init(code: code, label: "多雲", symbol: isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:
            return .init(code: code, label: "陰", symbol: "cloud.fill")
        case 45, 48:
            return .init(code: code, label: "霧", symbol: "cloud.fog.fill")
        case 51, 53, 55:
            return .init(code: code, label: "毛毛雨", symbol: "cloud.drizzle.fill")
        case 56, 57:
            return .init(code: code, label: "凍毛毛雨", symbol: "cloud.drizzle.fill")
        case 61:
            return .init(code: code, label: "小雨", symbol: "cloud.rain.fill")
        case 63:
            return .init(code: code, label: "中雨", symbol: "cloud.rain.fill")
        case 65:
            return .init(code: code, label: "大雨", symbol: "cloud.heavyrain.fill")
        case 66, 67:
            return .init(code: code, label: "凍雨", symbol: "cloud.rain.fill")
        case 71, 73, 75, 77:
            return .init(code: code, label: "雪", symbol: "cloud.snow.fill")
        case 80, 81, 82:
            return .init(code: code, label: "陣雨", symbol: "cloud.rain.fill")
        case 85, 86:
            return .init(code: code, label: "陣雪", symbol: "cloud.snow.fill")
        case 95:
            return .init(code: code, label: "雷雨", symbol: "cloud.bolt.rain.fill")
        case 96, 99:
            return .init(code: code, label: "雷雨夾冰雹", symbol: "cloud.hail.fill")
        default:
            return .init(code: code, label: "未知", symbol: "cloud.fill")
        }
    }
}

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let time: String
        let temperature: Double
        let weatherCode: Double
        let isDay: Double

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case weatherCode = "weather_code"
            case isDay = "is_day"
        }
    }

    struct Hourly: Decodable {
        let time: [String]
        let temperature: [Double?]
        let weatherCode: [Double?]
        let precipitationProbability: [Double?]
        let isDay: [Double?]

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case weatherCode = "weather_code"
            case precipitationProbability = "precipitation_probability"
            case isDay = "is_day"
        }
    }

    struct Daily: Decodable {
        let temperatureMax: [Double?]
        let temperatureMin: [Double?]
        let sunrise: [String?]
        let sunset: [String?]

        enum CodingKeys: String, CodingKey {
            case temperatureMax = "temperature_2m_max"
            case temperatureMin = "temperature_2m_min"
            case sunrise
            case sunset
        }
    }

    let utcOffsetSeconds: Int
    let current: Current
    let hourly: Hourly
    let daily: Daily

    enum CodingKeys: String, CodingKey {
        case utcOffsetSeconds = "utc_offset_seconds"
        case current
        case hourly
        case daily
    }
}

enum OpenMeteoClient {
    enum Failure: Error {
        case badResponse
    }

    /// 天氣卡一行最多顯示幾格（現在 + 後面幾格）。
    static let slotCount = 5

    static func roundedForRequest(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    /// `latitude` / `longitude` 須為 WGS-84。
    static func fetch(latitude: Double, longitude: Double) async throws -> WeatherSnapshot {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(roundedForRequest(latitude))),
            URLQueryItem(name: "longitude", value: String(roundedForRequest(longitude))),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "timezone", value: "auto"),
        ]
        guard let url = components?.url else { throw Failure.badResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure.badResponse
        }
        let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
        return makeSnapshot(from: decoded)
    }

    private static func makeSnapshot(from response: OpenMeteoResponse) -> WeatherSnapshot {
        let offset = TimeInterval(response.utcOffsetSeconds)
        func parseLocal(_ string: String?) -> Date? {
            guard let string else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
            formatter.timeZone = TimeZone(secondsFromGMT: Int(offset))
            return formatter.date(from: string)
        }

        let isDay = response.current.isDay >= 0.5
        let hourlySlots: [WeatherSnapshot.HourSlot] = response.hourly.time.enumerated().compactMap { index, timeString in
            guard let date = parseLocal(timeString) else { return nil }
            let code = response.hourly.weatherCode.indices.contains(index)
                ? Int(response.hourly.weatherCode[index] ?? -1) : -1
            let slotIsDay = response.hourly.isDay.indices.contains(index)
                ? (response.hourly.isDay[index] ?? 1) >= 0.5 : true
            return WeatherSnapshot.HourSlot(
                time: date,
                temperature: response.hourly.temperature.indices.contains(index)
                    ? response.hourly.temperature[index] : nil,
                precipitationProbability: response.hourly.precipitationProbability.indices.contains(index)
                    ? response.hourly.precipitationProbability[index] : nil,
                condition: .from(code: code, isDay: slotIsDay),
                isDay: slotIsDay
            )
        }
        // 只留「現在這一小時」起的連續幾格。
        let now = Date()
        let upcoming = hourlySlots.filter { $0.time.addingTimeInterval(3600) > now }
        return WeatherSnapshot(
            temperature: response.current.temperature,
            condition: .from(code: Int(response.current.weatherCode), isDay: isDay),
            isDay: isDay,
            todayHigh: response.daily.temperatureMax.first ?? nil,
            todayLow: response.daily.temperatureMin.first ?? nil,
            sunrise: parseLocal(response.daily.sunrise.first ?? nil),
            sunset: parseLocal(response.daily.sunset.first ?? nil),
            hourly: Array(upcoming.prefix(slotCount)),
            fetchedAt: Date()
        )
    }
}

/// 天氣角標與天氣卡的資料（照 wloc WeatherViewModel 形，iOS 15 以
/// ObservableObject＋CLGeocoder 實現）。錨點跟著目前定位走：模擬時是
/// 模擬位置，否則是 App 內目前選定的位置。資料 15 分鐘內算新；
/// 位置挪動超過 5 公里才重查。
final class WeatherViewModel: ObservableObject {
    @Published private(set) var snapshot: WeatherSnapshot?
    @Published private(set) var placeName: String?
    @Published private(set) var isLoading = false
    @Published private(set) var lastRefreshFailed = false

    private var anchor: CLLocationCoordinate2D?
    private var snapshotAnchor: CLLocationCoordinate2D?
    private var nameAnchor: CLLocationCoordinate2D?
    private let geocoder = CLGeocoder()

    private static let freshness: TimeInterval = 15 * 60
    private static let moveThreshold: CLLocationDistance = 5_000

    /// 有了新的定位（App 內座標，國內是 GCJ-02）。
    func updateAnchor(_ coordinate: CLLocationCoordinate2D) {
        anchor = coordinate
        Task { await refreshIfNeeded() }
    }

    func refreshIfNeeded() async {
        guard let anchor, !isLoading else { return }
        if let snapshot, let snapshotAnchor,
           Date().timeIntervalSince(snapshot.fetchedAt) < Self.freshness,
           Self.distance(anchor, snapshotAnchor) < Self.moveThreshold {
            if placeName == nil { resolveNameIfNeeded(for: snapshotAnchor) }
            return
        }

        isLoading = true
        defer { isLoading = false }

        // 介面要 WGS-84；App 內座標在國內是 GCJ-02，境外兩者相同。
        let wgs = CoordinateTransform.gcj02ToWGS84(lat: anchor.latitude, lon: anchor.longitude)
        do {
            let fetched = try await OpenMeteoClient.fetch(latitude: wgs.latitude, longitude: wgs.longitude)
            snapshot = fetched
        } catch {
            if !Task.isCancelled { lastRefreshFailed = true }
            return
        }
        snapshotAnchor = anchor
        lastRefreshFailed = false
        resolveNameIfNeeded(for: anchor)
    }

    /// 反查城市名（iOS 15 形：CLGeocoder；wloc 原版用 iOS 18 的
    /// MKReverseGeocodingRequest，此處以系統地理編碼器等價替代）。
    private func resolveNameIfNeeded(for coordinate: CLLocationCoordinate2D) {
        if placeName != nil, let nameAnchor,
           Self.distance(coordinate, nameAnchor) < Self.moveThreshold {
            return
        }
        placeName = nil
        nameAnchor = nil
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            guard let self else { return }
            let city = placemarks?.first?.locality
                ?? placemarks?.first?.administrativeArea
            guard let city, !city.isEmpty else { return }
            DispatchQueue.main.async {
                self.placeName = city
                self.nameAnchor = coordinate
            }
        }
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
