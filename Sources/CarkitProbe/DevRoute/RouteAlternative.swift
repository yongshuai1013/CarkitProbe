import CoreLocation
import MapKit

/// 一條可供挑選的路線方案。MapKit 一次可能給出幾條走法不同的路線；
/// 界面要並排比較它們、在地圖上標出各自的耗時、還要能點按折線來
/// 切換——這些都比 `MKRoute` 多需要一點資訊，統一在拿到路線時算好，
/// 不讓視圖每次重繪都去遍歷折線。
struct RouteAlternative {
    let route: MKRoute

    /// 折線上的全部點位，供地圖點按時判斷落在哪條方案上。
    let points: [MKMapPoint]

    /// 沿折線逐段累加的長度，單位為米。不用 `route.distance`：模擬器
    /// 是按折線點位逐段推進的（見 `SimulatedPath`），兩者可能差出幾米
    /// 到幾十米。方案按鈕上的數字要和路線卡對得上，就只能用同一種算法。
    let distance: CLLocationDistance

    /// 「建議」或「最短」，其餘方案為 nil。只有一條方案時也是 nil。
    let badge: String?

    /// 地圖上耗時氣泡的落點。
    let labelCoordinate: CLLocationCoordinate2D

    /// 按所選速度走完這條路線的耗時，與路線卡的預計耗時同一口徑。
    func duration(at speed: MovementSpeed) -> TimeInterval {
        guard speed.metresPerSecond > 0 else { return 0 }
        return distance / speed.metresPerSecond
    }
}

extension RouteAlternative {
    /// 最多保留的方案數。蘋果地圖自己也只並排給三條，再多卡片上就擠不下了。
    static let maximumCount = 3

    /// 兩條路線全程相距都不超過這個距離，就當作同一條。MapKit 偶爾會
    /// 給出只在某個路口錯開幾步的「備選」，並排列出來只會讓人以為界面
    /// 出了問題。
    static let duplicateToleranceMetres: CLLocationDistance = 25

    /// 由 MapKit 返回的路線構造方案列表，順序與 MapKit 一致，首條即其
    /// 首選。首選路線無條件保留、不參與任何篩選——只拿到一條時的行為
    /// 因此與引入多方案之前完全相同，連點位不足這類退化情況也照舊交給
    /// 模擬器去報錯。
    static func alternatives(from routes: [MKRoute]) -> [RouteAlternative] {
        var kept: [(route: MKRoute, points: [MKMapPoint], outline: [MKMapPoint])] = []

        for route in routes {
            let points = RouteGeometry.points(of: route.polyline)
            let outline = RouteGeometry.resample(points, count: 256)

            if !kept.isEmpty {
                guard points.count >= 2 else { continue }

                let tolerance = RouteGeometry.mapPoints(
                    forMetres: duplicateToleranceMetres,
                    near: points[0]
                )
                let probes = RouteGeometry.resample(points, count: 48)
                let isDuplicate = kept.contains { other in
                    probes.allSatisfy { probe in
                        RouteGeometry.distance(from: probe, to: other.outline) <= tolerance
                    }
                }
                if isDuplicate { continue }
            }

            kept.append((route: route, points: points, outline: outline))
            if kept.count == maximumCount { break }
        }

        let distances = kept.map { RouteGeometry.length(of: $0.points) }
        let shortestIndex = distances.indices.min { distances[$0] < distances[$1] }

        return kept.indices.map { index in
            let others = kept.indices
                .filter { $0 != index }
                .map { kept[$0].outline }
            let anchor = RouteGeometry.labelAnchor(on: kept[index].points, awayFrom: others)

            let badge: String?
            if kept.count < 2 {
                badge = nil
            } else if index == 0 {
                badge = "建議"
            } else if index == shortestIndex {
                badge = "最短"
            } else {
                badge = nil
            }

            return RouteAlternative(
                route: kept[index].route,
                points: kept[index].points,
                distance: distances[index],
                badge: badge,
                labelCoordinate: anchor?.coordinate ?? kept[index].route.polyline.coordinate
            )
        }
    }
}

/// 路線方案用到的平面幾何。全部在 `MKMapPoint` 空間裡算：它是墨卡托
/// 投影下的平面座標，局部範圍內距離與螢幕上看到的成正比，比經緯度
/// 直接相減可靠，又省掉球面距離的開銷。這裡只用來比遠近、找落點；
/// 報給用戶看的長度一律走 `length(of:)`。
enum RouteGeometry {
    /// 展開折線的全部點位。
    static func points(of polyline: MKPolyline) -> [MKMapPoint] {
        let buffer = polyline.points()
        return (0..<polyline.pointCount).map { buffer[$0] }
    }

    /// 相鄰點位的實際距離逐段累加，單位為米。與 `SimulatedPath` 的算法一致。
    static func length(of points: [MKMapPoint]) -> CLLocationDistance {
        guard points.count >= 2 else { return 0 }

        var total: CLLocationDistance = 0
        for index in 1..<points.count {
            total += points[index - 1].distance(to: points[index])
        }
        return total
    }

    /// 沿折線按長度等距取 `count` 個點，首尾必定在內。按長度而不是按
    /// 下標取：MapKit 的折線在彎道上點很密，長直路上可能只有首尾兩個
    /// 點，按下標取樣會全擠在彎道裡，長直路中段一個樣本都落不到。
    static func resample(_ points: [MKMapPoint], count: Int) -> [MKMapPoint] {
        guard points.count >= 2, count >= 2 else { return points }

        var cumulative: [Double] = [0]
        cumulative.reserveCapacity(points.count)
        for index in 1..<points.count {
            cumulative.append(cumulative[index - 1] + planarDistance(points[index - 1], points[index]))
        }
        guard let total = cumulative.last, total > 0 else { return [points[0]] }

        var result: [MKMapPoint] = []
        result.reserveCapacity(count)
        var segment = 1
        for step in 0..<count {
            let target = total * Double(step) / Double(count - 1)
            while segment < points.count - 1, cumulative[segment] < target {
                segment += 1
            }

            let start = points[segment - 1]
            let end = points[segment]
            let span = cumulative[segment] - cumulative[segment - 1]
            let fraction = span > 0
                ? min(max((target - cumulative[segment - 1]) / span, 0), 1)
                : 0
            result.append(MKMapPoint(
                x: start.x + (end.x - start.x) * fraction,
                y: start.y + (end.y - start.y) * fraction
            ))
        }
        return result
    }

    /// 點到折線的最短平面距離，單位為地圖點。折線為空時返回無窮大。
    static func distance(from point: MKMapPoint, to line: [MKMapPoint]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count >= 2 else { return planarDistance(point, first) }

        var nearest = Double.infinity
        for index in 1..<line.count {
            nearest = min(nearest, distance(from: point, toSegment: line[index - 1], line[index]))
        }
        return nearest
    }

    /// `metres` 米在給定點所在緯度上對應多少地圖點。
    static func mapPoints(forMetres metres: CLLocationDistance, near point: MKMapPoint) -> Double {
        metres * MKMapPointsPerMeterAtLatitude(point.coordinate.latitude)
    }

    /// 在 `line` 上找離 `others` 最遠的點，作為耗時氣泡的落點；折線為
    /// 空時返回 nil。幾條方案起終點相同，開頭結尾往往還共用路段，氣泡
    /// 標在那裡就會疊成一團。取「到其他方案的最近距離」最大的那個點，
    /// 就是這條路線最有辨識度的位置。只有一條時取中點。
    static func labelAnchor(on line: [MKMapPoint], awayFrom others: [[MKMapPoint]]) -> MKMapPoint? {
        let candidates = resample(line, count: 64)
        guard !candidates.isEmpty else { return nil }

        let middle = candidates[candidates.count / 2]
        guard !others.isEmpty else { return middle }

        var best = middle
        var bestClearance = -Double.infinity
        for candidate in candidates {
            let clearance = others.map { distance(from: candidate, to: $0) }.min() ?? 0
            if clearance > bestClearance {
                bestClearance = clearance
                best = candidate
            }
        }
        return best
    }

    // MARK: - 內部

    private static func planarDistance(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }

    private static func distance(
        from point: MKMapPoint,
        toSegment start: MKMapPoint,
        _ end: MKMapPoint
    ) -> Double {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return planarDistance(point, start) }

        let projection = ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared
        let t = min(max(projection, 0), 1)
        return planarDistance(point, MKMapPoint(x: start.x + t * dx, y: start.y + t * dy))
    }
}
