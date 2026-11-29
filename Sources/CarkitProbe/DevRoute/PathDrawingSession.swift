import CoreLocation
import Foundation

/// 手繪路徑的編輯會話。用戶在地圖上依次點選若干點位，連成一條折線，
/// 完成後轉換為統一的 `SimulatedPath` 交給移動控制器執行。
final class PathDrawingSession: ObservableObject {
    @Published private(set) var points: [CLLocationCoordinate2D] = []
    @Published private(set) var isDrawing = false

    /// 至少兩個點才能構成可移動的路徑。
    var canFinish: Bool {
        points.count >= 2
    }

    var pointCount: Int {
        points.count
    }

    /// 目前已繪製路徑的累計長度，單位為米。
    var totalDistance: CLLocationDistance {
        guard points.count >= 2 else { return 0 }

        var sum: CLLocationDistance = 0
        for index in 1..<points.count {
            sum += GeoMath.distance(from: points[index - 1], to: points[index])
        }
        return sum
    }

    var distanceText: String {
        let distance = totalDistance
        if distance >= 1000 {
            let kilometres = (distance / 100).rounded() / 10
            return String(format: "%.1f", kilometres) + " 公里"
        }
        return String(Int(distance.rounded())) + " 米"
    }

    // MARK: - 編輯

    func begin() {
        points = []
        isDrawing = true
    }

    func append(_ coordinate: CLLocationCoordinate2D) {
        guard isDrawing, GeoMath.isValid(coordinate) else { return }

        // 與上一個點過近時忽略，避免誤觸產生大量無效點。
        if let last = points.last, GeoMath.distance(from: last, to: coordinate) < 1 {
            return
        }
        points.append(coordinate)
    }

    func removeLast() {
        guard isDrawing, !points.isEmpty else { return }
        points.removeLast()
    }

    func cancel() {
        points = []
        isDrawing = false
    }

    /// 結束繪製並生成路徑，點位不足時返回 nil。
    func finish(name: String = "手繪路徑") -> SimulatedPath? {
        guard canFinish else { return nil }

        let path = SimulatedPath(
            coordinates: points,
            source: .drawnPath,
            displayName: name
        )
        isDrawing = false
        return path.isUsable ? path : nil
    }

    /// 生成終點位置，用於會話展示。
    func destinationTarget(name: String = "手繪路徑終點") -> LocationTarget? {
        guard let last = points.last else { return nil }
        return LocationTarget(
            name: name,
            subtitle: "共 " + String(points.count) + " 個點 · " + distanceText,
            latitude: last.latitude,
            longitude: last.longitude
        )
    }
}
