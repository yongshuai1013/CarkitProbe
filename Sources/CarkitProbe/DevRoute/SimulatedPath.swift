import CoreLocation
import Foundation
import MapKit

/// 一條可供模擬移動使用的路徑。位置模擬的核心只需要「一串有序座標」
/// 加「一個速度」，因此所有路徑來源（MapKit 路線、GPX 檔案、手繪
/// 路徑）都統一收斂到這個類型，移動控制器無需關心路徑是怎麼來的。
struct SimulatedPath {
    /// 路徑的來源，用於界面展示與區分。
    enum Source: Equatable, Codable {
        case route(MovementMode)
        case gpxFile(name: String)
        case drawnPath
        /// 按公里數自動規劃的跑步環線。
        case loopRun

        var title: String {
            switch self {
            case .route(let mode): return mode.routeTitle
            case .gpxFile: return "GPX 軌跡"
            case .drawnPath: return "手繪路徑"
            case .loopRun: return "跑步環線"
            }
        }

        var symbolName: String {
            switch self {
            case .route: return "map"
            case .gpxFile: return "point.topleft.down.to.point.bottomright.curvepath"
            case .drawnPath: return "scribble.variable"
            case .loopRun: return "figure.run"
            }
        }
    }

    /// 路徑上的有序點位。
    let points: [MKMapPoint]
    /// 每個點位對應的累積距離，長度與 `points` 一致。
    let cumulativeDistances: [CLLocationDistance]
    let source: Source
    /// 展示用名稱，例如目的地名或 GPX 檔案名。
    let displayName: String

    /// 路徑總長度，單位為米。
    var totalDistance: CLLocationDistance {
        cumulativeDistances.last ?? 0
    }

    /// 至少需要兩個點位才能構成可移動的路徑。
    var isUsable: Bool {
        points.count >= 2 && totalDistance > 0
    }

    var startCoordinate: CLLocationCoordinate2D? {
        points.first?.coordinate
    }

    var endCoordinate: CLLocationCoordinate2D? {
        points.last?.coordinate
    }

    var coordinates: [CLLocationCoordinate2D] {
        points.map { $0.coordinate }
    }

    // MARK: - 構造

    init(points: [MKMapPoint], source: Source, displayName: String) {
        self.points = points
        self.cumulativeDistances = Self.cumulativeDistanceValues(for: points)
        self.source = source
        self.displayName = displayName
    }

    init(coordinates: [CLLocationCoordinate2D], source: Source, displayName: String) {
        self.init(
            points: coordinates.map(MKMapPoint.init),
            source: source,
            displayName: displayName
        )
    }

    /// 從 MapKit 路線構造，會展開折線上的全部點位。
    init(route: MKRoute, mode: MovementMode, displayName: String) {
        let polyline = route.polyline
        let buffer = polyline.points()
        let extracted = (0..<polyline.pointCount).map { buffer[$0] }
        self.init(points: extracted, source: .route(mode), displayName: displayName)
    }

    // MARK: - 取點

    /// 取路徑上距起點 `distance` 米處的座標，落在兩點之間時做線性插值。
    func coordinate(at distance: CLLocationDistance) -> CLLocationCoordinate2D? {
        guard let first = points.first else { return nil }
        guard points.count > 1, totalDistance > 0 else { return first.coordinate }
        if distance <= 0 { return first.coordinate }
        if distance >= totalDistance { return points.last?.coordinate }

        guard let upperIndex = cumulativeDistances.firstIndex(where: { $0 >= distance }) else {
            return points.last?.coordinate
        }
        let lowerIndex = max(upperIndex - 1, 0)
        let lowerDistance = cumulativeDistances[lowerIndex]
        let upperDistance = cumulativeDistances[upperIndex]
        let segmentLength = upperDistance - lowerDistance
        guard segmentLength > 0 else { return points[upperIndex].coordinate }

        let fraction = (distance - lowerDistance) / segmentLength
        let start = points[lowerIndex]
        let end = points[upperIndex]
        return MKMapPoint(
            x: start.x + ((end.x - start.x) * fraction),
            y: start.y + ((end.y - start.y) * fraction)
        ).coordinate
    }

    /// 反向路徑，用於原路返回。
    func reversed() -> SimulatedPath {
        SimulatedPath(
            points: points.reversed(),
            source: source,
            displayName: displayName
        )
    }

    // MARK: - 內部

    private static func cumulativeDistanceValues(
        for points: [MKMapPoint]
    ) -> [CLLocationDistance] {
        guard !points.isEmpty else { return [] }

        var values: [CLLocationDistance] = [0]
        values.reserveCapacity(points.count)
        for index in 1..<points.count {
            values.append(
                values[index - 1] + points[index - 1].distance(to: points[index])
            )
        }
        return values
    }
}
