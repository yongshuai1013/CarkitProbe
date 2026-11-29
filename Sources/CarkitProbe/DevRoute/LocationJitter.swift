import CoreLocation
import Foundation

/// 位置擾動。
///
/// 真實 GPS 即便在靜止狀態下也存在數米的隨機漂移；完全固定不動的座標
/// 與真實裝置的表現並不一致，因此可以在下發座標前疊加一個半徑受限的
/// 隨機偏移，讓軌跡更接近真機。此功能預設關閉：需要精確落點的場景
/// （打卡、導航起點）不適合開啟。
enum LocationJitter {
    /// 可選的擾動半徑檔位，單位為米。
    static let availableRadii: [Double] = [0, 3, 5, 10]

    /// 在給定半徑內對座標施加一次隨機偏移。
    /// - Parameters:
    ///   - coordinate: 原始座標
    ///   - radiusMetres: 擾動半徑，小於等於 0 時原樣返回
    static func apply(
        to coordinate: CLLocationCoordinate2D,
        radiusMetres: Double
    ) -> CLLocationCoordinate2D {
        guard radiusMetres > 0 else { return coordinate }

        // 在圓內均勻取點：角度均勻，半徑按平方根分布，避免過度集中於圓心。
        let angle = Double.random(in: 0..<(2 * Double.pi))
        let distance = radiusMetres * sqrt(Double.random(in: 0...1))

        let shifted = GeoMath.coordinate(
            from: coordinate,
            bearingRadians: angle,
            distance: distance
        )
        return GeoMath.isValid(shifted) ? shifted : coordinate
    }

    /// 半徑的展示文案。
    static func title(forRadius radius: Double) -> String {
        guard radius > 0 else { return "關閉" }
        return String(Int(radius)) + " 米"
    }
}
