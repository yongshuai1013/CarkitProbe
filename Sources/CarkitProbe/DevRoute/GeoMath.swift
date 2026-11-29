import CoreLocation
import Foundation

/// 地理座標的基礎運算：供搖桿推進、路徑插值等「從某點朝某方向走一段距離」的場景使用。
enum GeoMath {
    /// 地球平均半徑，單位為米。
    static let earthRadius = 6_371_000.0

    /// 從起點沿指定方位角前進一段距離後的座標。
    /// - Parameters:
    ///   - origin: 起點座標
    ///   - bearingRadians: 方位角，正北為 0，順時針遞增
    ///   - distance: 前進距離，單位為米
    static func coordinate(
        from origin: CLLocationCoordinate2D,
        bearingRadians: Double,
        distance: CLLocationDistance
    ) -> CLLocationCoordinate2D {
        guard distance != 0 else { return origin }

        let angularDistance = distance / earthRadius
        let latitude1 = origin.latitude * Double.pi / 180.0
        let longitude1 = origin.longitude * Double.pi / 180.0

        let sinLatitude2 = sin(latitude1) * cos(angularDistance)
            + cos(latitude1) * sin(angularDistance) * cos(bearingRadians)
        let latitude2 = asin(min(max(sinLatitude2, -1.0), 1.0))

        let numerator = sin(bearingRadians) * sin(angularDistance) * cos(latitude1)
        let denominator = cos(angularDistance) - sin(latitude1) * sin(latitude2)
        let longitude2 = longitude1 + atan2(numerator, denominator)

        var degreesLongitude = longitude2 * 180.0 / Double.pi
        while degreesLongitude > 180.0 { degreesLongitude -= 360.0 }
        while degreesLongitude < -180.0 { degreesLongitude += 360.0 }

        return CLLocationCoordinate2D(
            latitude: latitude2 * 180.0 / Double.pi,
            longitude: degreesLongitude
        )
    }

    /// 兩點間的大圓距離，單位為米。
    static func distance(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) -> CLLocationDistance {
        let latitude1 = start.latitude * Double.pi / 180.0
        let latitude2 = end.latitude * Double.pi / 180.0
        let deltaLatitude = latitude2 - latitude1
        let deltaLongitude = (end.longitude - start.longitude) * Double.pi / 180.0

        let haversine = pow(sin(deltaLatitude / 2.0), 2)
            + cos(latitude1) * cos(latitude2) * pow(sin(deltaLongitude / 2.0), 2)
        return 2.0 * earthRadius * asin(min(sqrt(haversine), 1.0))
    }

    /// 從起點指向終點的方位角，單位為度（正北 0、順時針遞增，0..<360）。
    static func bearingDegrees(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) -> Double {
        let latitude1 = start.latitude * Double.pi / 180.0
        let latitude2 = end.latitude * Double.pi / 180.0
        let deltaLongitude = (end.longitude - start.longitude) * Double.pi / 180.0
        let y = sin(deltaLongitude) * cos(latitude2)
        let x = cos(latitude1) * sin(latitude2)
            - sin(latitude1) * cos(latitude2) * cos(deltaLongitude)
        let degrees = atan2(y, x) * 180.0 / Double.pi
        return (degrees + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// 判斷座標是否位於有效範圍內。
    static func isValid(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude >= -90.0
            && coordinate.latitude <= 90.0
            && coordinate.longitude >= -180.0
            && coordinate.longitude <= 180.0
    }
}
