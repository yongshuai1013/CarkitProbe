import CoreLocation
import MapKit

/// 規劃從起點到目的地的路線。通過 `MovementMode` 決定使用哪種交通
/// 方式。MapKit 僅支持步行與駕車兩種路網，騎行與跑步沿用步行路網。
///
/// 預設會一併請求備選路線，至多保留三條方案供界面挑選。只拿到一條
/// 時，對外表現與只請求一條完全相同：`route` 就是那一條，
/// `hasAlternatives` 為假，界面上不會出現任何方案選擇。
final class RoutePlanner: ObservableObject {
    /// 本次規劃得到的全部方案，首條為 MapKit 的首選。
    @Published private(set) var alternatives: [RouteAlternative] = []
    /// 目前選中的方案在 `alternatives` 中的下標。
    @Published private(set) var selectedIndex = 0
    @Published private(set) var destination: LocationTarget?
    /// 規劃用的起點；nil 表示交給 MapKit 取裝置目前位置。
    @Published private(set) var origin: LocationTarget?
    @Published private(set) var mode: MovementMode = .walking
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var directions: MKDirections?

    /// 目前選中的路線。
    var route: MKRoute? {
        alternatives.indices.contains(selectedIndex) ? alternatives[selectedIndex].route : nil
    }

    /// 是否有不止一條方案可選。
    var hasAlternatives: Bool {
        alternatives.count >= 2
    }

    /// 規劃路線，返回首選的一條。
    /// - Parameter includesAlternatives: 是否同時請求備選路線。只想接著
    ///   原來那條走下去、不是重新挑一條時，應傳 `false`。
    @discardableResult
    func preview(
        to target: LocationTarget,
        from source: LocationTarget? = nil,
        mode requestedMode: MovementMode = .walking,
        includesAlternatives: Bool = true
    ) async -> MKRoute? {
        directions?.cancel()
        // 先斷開舊請求，下面提前返回時它的回調才不會把結果寫回來。
        directions = nil
        alternatives = []
        selectedIndex = 0
        destination = target
        origin = source
        mode = requestedMode
        errorMessage = nil

        if let source, Self.isSamePlace(source, target) {
            isLoading = false
            errorMessage = "起點和終點是同一個位置，無法規劃路線。"
            return nil
        }

        isLoading = true

        let request = MKDirections.Request()
        if let source {
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: source.coordinate))
        } else {
            request.source = .forCurrentLocation()
        }
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target.coordinate))
        request.transportType = requestedMode.transportType
        request.requestsAlternateRoutes = includesAlternatives

        let calculation = MKDirections(request: request)
        directions = calculation

        defer {
            if directions === calculation {
                directions = nil
                isLoading = false
            }
        }

        do {
            let response = try await calculation.calculate()
            guard directions === calculation else { return nil }

            // 不要備選時只看首條，與此前只取 `routes.first` 的行為一致。
            let routes = includesAlternatives ? response.routes : Array(response.routes.prefix(1))
            let built = RouteAlternative.alternatives(from: routes)
            guard let preferred = built.first else {
                errorMessage = requestedMode.routeUnavailableMessage
                return nil
            }

            alternatives = built
            return preferred.route
        } catch is CancellationError {
            return nil
        } catch {
            guard directions === calculation else { return nil }
            errorMessage = Self.failureMessage(for: error, mode: requestedMode)
            return nil
        }
    }

    /// 切換到第 `index` 條方案，返回切換後的路線；下標無效或本來就選著它時返回 nil。
    @discardableResult
    func selectAlternative(at index: Int) -> MKRoute? {
        guard alternatives.indices.contains(index), index != selectedIndex else { return nil }
        selectedIndex = index
        return alternatives[index].route
    }

    /// 只保留目前選中的方案。一開始移動，其餘方案就不再成立：折返後
    /// 規劃器的目的地會改成起點，而備選方案仍是去程方向——這時還允許
    /// 切換，模擬器拿到的就是一條方向相反的路。
    func keepOnlySelectedAlternative() {
        guard hasAlternatives, alternatives.indices.contains(selectedIndex) else { return }
        alternatives = [alternatives[selectedIndex]]
        selectedIndex = 0
    }

    func clear() {
        directions?.cancel()
        directions = nil
        alternatives = []
        selectedIndex = 0
        destination = nil
        origin = nil
        isLoading = false
        errorMessage = nil
    }

    private static func isSamePlace(_ a: LocationTarget, _ b: LocationTarget) -> Bool {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) < 1
    }

    /// 按失敗原因給提示；只有確實是網路錯誤才說「檢查網路」。
    private static func failureMessage(for error: Error, mode: MovementMode) -> String {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if error is URLError || underlying?.domain == NSURLErrorDomain {
            return "連不上路線服務，請檢查網路後重試。"
        }
        if let error = error as? MKError {
            switch error.code {
            case .directionsNotFound:
                return mode.routeUnavailableMessage + "起點和終點可能相距太遠，或之間沒有可走的路。"
            case .loadingThrottled:
                return "路線請求太頻繁，被系統暫時限制了，請等一分鐘再試。"
            case .placemarkNotFound:
                return "無法確定起點或終點的位置，請重新選擇。"
            default:
                break
            }
        }
        if error is CLError {
            return "拿不到你現在的位置，請檢查定位權限，或先把附近的點設為起點。"
        }
        if let reason = nsError.localizedFailureReason, !reason.isEmpty {
            return mode.routeTitle + "規劃失敗：" + reason
        }
        return mode.routeTitle + "規劃失敗，換個起點或終點再試。"
    }
}
