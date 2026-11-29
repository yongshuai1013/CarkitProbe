import CoreLocation
import Foundation
import MapKit

/// 一條規劃好的跑步環線。
struct LoopRouteCandidate: Identifiable {
    let id = UUID()
    /// 模擬器要走的路徑。長度也取它的，與地圖上看到、實際走的是同一把尺子。
    let path: SimulatedPath
    /// 有多大比例的路程在重複走已經走過的路，0 到 1。
    let retraceRatio: Double
    /// 第幾個方位試出來的，「換一條」從它的下一個開始。
    let variant: Int
    let arrows: [LoopRouteArrow]
    /// 快取一份座標：地圖每次重繪都要用，不必每次從點位重新換算。
    let coordinates: [CLLocationCoordinate2D]

    var distance: CLLocationDistance {
        path.totalDistance
    }

    var points: [MKMapPoint] {
        path.points
    }
}

/// 路線上的一個方向箭頭。
struct LoopRouteArrow: Identifiable {
    let id: Int
    let coordinate: CLLocationCoordinate2D
    /// 方位角，度，正北為 0，順時針為正。
    let bearing: Double
}

/// 環線規劃失敗的原因，文案直接給用戶看。
enum LoopRouteFailure: Error {
    case locationUnavailable
    /// 起點附近走不通：附近沒有可走的路，或途經點落在了走不到的地方。
    case noRoute
    /// 試遍了方位，最接近的一條也差得太遠（米）。
    case tooFar(closest: Double)
    case throttled
    case offline
    case other(String)

    var message: String {
        switch self {
        case .locationUnavailable:
            return "拿不到你現在的位置（定位沒開，或者還沒定到）。等幾秒再試，或者先在地圖上點一個起點。"
        case .noRoute:
            return "起點附近走不通，規劃不出環線。換個起點再試。"
        case .tooFar(let closest):
            return "沒能規劃出接近這個距離的環線，最接近的一條是 "
                + String(format: "%.1f", closest / 1_000)
                + " 公里。附近的路可能不夠多，換個起點或距離試試。"
        case .throttled:
            return "路線請求太頻繁，被系統暫時限制了，請等一分鐘再試。"
        case .offline:
            return "連不上路線服務，請檢查網路後重試。"
        case .other(let reason):
            return reason.isEmpty ? "環線規劃失敗，換個起點或距離再試。" : "環線規劃失敗：" + reason
        }
    }

    /// 把系統錯誤歸到上面幾類。
    static func classify(_ error: Error) -> LoopRouteFailure {
        if let failure = error as? LoopRouteFailure { return failure }

        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if error is URLError || underlying?.domain == NSURLErrorDomain {
            return .offline
        }
        if let error = error as? MKError {
            switch error.code {
            case .directionsNotFound, .placemarkNotFound:
                return .noRoute
            case .loadingThrottled:
                return .throttled
            default:
                break
            }
        }
        return .other(nsError.localizedFailureReason ?? "")
    }

    static func message(for error: Error) -> String {
        classify(error).message
    }
}

/// 向 MapKit 要步行路線。規劃一圈要連著發好幾段請求，MapKit 又不接受
/// 途經點，所以每兩個相鄰的點各問一次。
@MainActor
enum LoopRouteRouter {
    /// 依次經過 `coordinates` 的每一段，所有請求同時發出。返回的每一項
    /// 是對應那一段的折線點位；任何一段走不通就整體拋出錯誤。
    static func segments(through coordinates: [CLLocationCoordinate2D]) async throws -> [[MKMapPoint]] {
        let count = coordinates.count - 1
        guard count >= 1 else { return [] }

        return try await withThrowingTaskGroup(of: (Int, [MKMapPoint]).self, returning: [[MKMapPoint]].self) { group in
            for index in 0..<count {
                let from = coordinates[index]
                let to = coordinates[index + 1]
                group.addTask { @MainActor in
                    let points = try await LoopRouteRouter.segment(from: from, to: to)
                    return (index, points)
                }
            }

            var results = [[MKMapPoint]](repeating: [], count: count)
            for try await (index, points) in group {
                results[index] = points
            }
            return results
        }
    }

    private static func segment(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) async throws -> [MKMapPoint] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .walking
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        return try await withTaskCancellationHandler {
            let response = try await directions.calculate()
            guard let route = response.routes.first else { throw LoopRouteFailure.noRoute }
            return RouteGeometry.points(of: route.polyline)
        } onCancel: {
            // 被新的規劃頂掉時把還在路上的請求也撤掉，省下系統限流的額度。
            Task { @MainActor in directions.cancel() }
        }
    }
}

/// 在起點周圍規劃一條接近目標長度的環線。做法：圓過起點，圓上均勻擺
/// 幾個途經點，依次步行連起來；量一下實際走多長，再按偏差縮放圓的
/// 半徑重來，幾輪就能逼近。某個方位走不通（比如圓壓在河上）就換下一個方位。
@MainActor
enum LoopRouteBuilder {
    /// 一次規劃最多發出的路線請求數。每輪 4 段，留出換方位重來的餘地，
    /// 又碰不到系統每分鐘約 50 次的限制。
    static let requestBudget = 24

    /// 一次規劃最多換幾個方位。
    static let variantsPerPlan = 3

    /// - Parameters:
    ///   - start: 起點（地圖座標）。
    ///   - target: 目標長度，米。
    ///   - firstVariant: 先試第幾個方位；「換一條」傳上一條的下一個。
    static func build(
        start: CLLocationCoordinate2D,
        target: CLLocationDistance,
        firstVariant: Int
    ) async throws -> LoopRouteCandidate {
        let segmentCount = LoopRouteGeometry.waypointCount + 1
        var spent = 0
        var closest: LoopRouteCandidate?

        for attempt in 0..<variantsPerPlan {
            let variant = firstVariant + attempt
            var radii: [Double] = []
            var lengths: [Double] = []
            var found: [LoopRouteCandidate] = []
            var radius = LoopRouteGeometry.initialRadius(target: target)

            while spent + segmentCount <= requestBudget {
                try Task.checkCancellation()
                spent += segmentCount

                let trial: LoopRouteCandidate
                do {
                    trial = try await loop(start: start, radius: radius, variant: variant)
                } catch {
                    if error is CancellationError { throw error }
                    let failure = LoopRouteFailure.classify(error)
                    // 這個方位走不通：換下一個方位；其餘（沒網、被限流……）換方位也沒用
                    if case .noRoute = failure { break }
                    throw failure
                }

                radii.append(radius)
                lengths.append(trial.distance)
                found.append(trial)

                guard let next = LoopRouteGeometry.nextRadius(target: target, radii: radii, lengths: lengths) else {
                    break
                }
                radius = next
            }

            guard let best = LoopRouteGeometry.bestIndex(target: target, lengths: lengths) else { continue }
            let winner = found[best]
            if LoopRouteGeometry.isAcceptable(length: winner.distance, of: target) {
                return winner
            }
            if let current = closest {
                if abs(winner.distance - target) < abs(current.distance - target) { closest = winner }
            } else {
                closest = winner
            }
        }

        guard let closest else { throw LoopRouteFailure.noRoute }
        if LoopRouteGeometry.isUsable(length: closest.distance, of: target) { return closest }
        throw LoopRouteFailure.tooFar(closest: closest.distance)
    }

    /// 按給定半徑與方位擺好途經點、請求各段、拼成一條環線。
    private static func loop(
        start: CLLocationCoordinate2D,
        radius: Double,
        variant: Int
    ) async throws -> LoopRouteCandidate {
        let offsets = LoopRouteGeometry.waypointOffsets(
            radius: radius,
            bearingDegrees: LoopRouteGeometry.circleBearingDegrees(variant: variant),
            clockwise: LoopRouteGeometry.isClockwise(variant: variant)
        )

        var chain = [start]
        for offset in offsets {
            chain.append(GeoMath.coordinate(from: start, bearingRadians: offset.bearing, distance: offset.distance))
        }
        chain.append(start)

        let segments = try await LoopRouteRouter.segments(through: chain)
        guard let built = assemble(segments, variant: variant) else { throw LoopRouteFailure.noRoute }
        return built
    }

    /// 把各段折線首尾相接成一條，並量出重複度、畫好箭頭。點位湊不成路線時返回 nil。
    static func assemble(_ segments: [[MKMapPoint]], variant: Int) -> LoopRouteCandidate? {
        var joined: [MKMapPoint] = []
        for segment in segments {
            for point in segment {
                // 相鄰兩段在途經點處各自吸附到路上，首尾常是同一個點，只留一個
                if let last = joined.last, last.distance(to: point) < 0.5 { continue }
                joined.append(point)
            }
        }
        guard joined.count >= 2 else { return nil }

        let path = SimulatedPath(points: joined, source: .loopRun, displayName: SimulatedPath.Source.loopRun.title)
        guard path.isUsable else { return nil }

        // 重複度要的是米制的平面座標：以起點為原點，地圖點按起點所在緯度換算成米
        let origin = joined[0]
        let metresPerPoint = MKMetersPerMapPointAtLatitude(origin.coordinate.latitude)
        let xs = joined.map { ($0.x - origin.x) * metresPerPoint }
        let ys = joined.map { ($0.y - origin.y) * metresPerPoint }

        return LoopRouteCandidate(
            path: path,
            retraceRatio: LoopRouteGeometry.retraceRatio(xs: xs, ys: ys),
            variant: variant,
            arrows: arrows(along: path),
            coordinates: path.coordinates
        )
    }

    /// 沿路徑等距放方向箭頭，朝向取箭頭前後各 12 米兩點連線的方向。
    private static func arrows(along path: SimulatedPath) -> [LoopRouteArrow] {
        var result: [LoopRouteArrow] = []
        for (index, along) in LoopRouteGeometry.arrowDistances(total: path.totalDistance).enumerated() {
            guard
                let tail = path.coordinate(at: along - 12),
                let head = path.coordinate(at: along + 12),
                let here = path.coordinate(at: along)
            else { continue }

            let from = MKMapPoint(tail)
            let to = MKMapPoint(head)
            result.append(LoopRouteArrow(
                id: index,
                coordinate: here,
                bearing: LoopRouteGeometry.headingDegrees(dx: to.x - from.x, dy: to.y - from.y)
            ))
        }
        return result
    }
}
