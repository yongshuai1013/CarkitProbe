import CoreLocation
import Foundation
import MapKit

enum PathSimulationPhase: Equatable {
    case idle
    case preparing
    case moving
    case paused
    case arrived
    case stopping
    case failed(String)
}

/// 沿一條既定路徑推進模擬位置。控制器只關心「路徑」與「速度」兩件事，
/// 不關心路徑來自 MapKit 路線、GPX 檔案還是手繪。下發出口是
/// `dispatch` 閉包（由 DevRouteController 接到 LocationDispatcher），
/// 下發失敗時外部經 `fail(_:)` 如實回報。
@MainActor
final class PathSimulationController: ObservableObject {
    @Published private(set) var phase: PathSimulationPhase = .idle
    @Published private(set) var currentCoordinate: CLLocationCoordinate2D?
    /// 目前航向（度，正北 0）。移動 tick 依相鄰兩點方位更新，供地圖
    /// 方向箭頭標記旋轉；起跑預覽時為路徑首段方位。
    @Published private(set) var currentBearing: Double = 0
    @Published private(set) var distanceTravelled: CLLocationDistance = 0
    @Published private(set) var totalDistance: CLLocationDistance = 0

    /// 需要由地圖自行繪製的路徑座標。只在手繪與 GPX 時填充：MapKit
    /// 路線由 routePlanner 的選中方案畫折線，再畫一遍只會重疊。
    @Published private(set) var pathCoordinates: [CLLocationCoordinate2D] = []

    /// 路徑來源的名稱，例如「手繪路徑」「GPX 軌跡」。MapKit 路線留空，
    /// 由界面按目前移動方式顯示「步行路線」一類。
    @Published private(set) var pathSourceTitle: String?

    /// 目前移動方式。切換後：自訂速度夾進新方式的範圍保留，否則重置為預設檔。
    @Published var mode: MovementMode = .walking {
        didSet {
            guard oldValue != mode else { return }
            speed = mode.migratedSpeed(from: speed)
        }
    }

    @Published var speed: MovementSpeed = MovementMode.walking.defaultSpeed

    /// 往返計劃。到達終點後是否自動折返、折返幾次。
    @Published var lapPlan: RouteLapPlan = .oneWay

    /// 已走完的段數。走完整條路線一次算一段，一次往返是兩段。折返時
    /// 不清零，只有換路線或重置才歸零。
    @Published private(set) var completedLegs: Int = 0

    private(set) var path: SimulatedPath?
    private(set) var destination: LocationTarget?
    private var routeStart: LocationTarget?
    private var movementTask: Task<Void, Never>?

    /// 下發出口：每個新座標（GCJ-02）經此送出。
    var dispatch: ((CLLocationCoordinate2D) -> Void)?
    /// 停止（含到達後不再續跑的收尾）時回調，供外部送出清除命令。
    var onStopped: (() -> Void)?

    /// 中段起跑預覽：路徑已載入但尚未開始（idle）時，起點位置與
    /// 首段航向——地圖據此在起點顯示方向箭頭，與 Reloc 的「路線
    /// 中途起跑預覽」同形。移動開始後改由 currentCoordinate 給位置。
    var startPreview: (coordinate: CLLocationCoordinate2D, bearing: Double)? {
        guard phase == .idle, let currentPath = path, currentPath.isUsable else { return nil }
        let coords = currentPath.coordinates
        guard let first = coords.first else { return nil }
        for next in coords.dropFirst() where GeoMath.distance(from: first, to: next) > 0.5 {
            return (first, GeoMath.bearingDegrees(from: first, to: next))
        }
        return (first, currentBearing)
    }

    /// 是否已載入可用路徑。界面據此決定顯示路線卡片還是選點卡片。
    var hasUsablePath: Bool {
        totalDistance > 0
    }

    var progress: Double {
        guard totalDistance > 0 else { return 0 }
        return min(max(distanceTravelled / totalDistance, 0), 1)
    }

    var remainingDistance: CLLocationDistance {
        max(totalDistance - distanceTravelled, 0)
    }

    var remainingDuration: TimeInterval {
        guard speed.metresPerSecond > 0 else { return 0 }
        return remainingDistance / speed.metresPerSecond
    }

    var locksDestination: Bool {
        switch phase {
        case .preparing, .moving, .paused, .arrived, .stopping:
            return true
        case .idle, .failed:
            return false
        }
    }

    /// 到達終點後是否還該繼續折返。只在 `.arrived` 時為真——移動途中
    /// 判斷沒有意義，而停止、失敗時更不該自動續跑。
    var wantsAnotherLeg: Bool {
        phase == .arrived && lapPlan.allowsAnotherLeg(after: completedLegs)
    }

    /// 形如「第 2 趟 / 共 4 趟」。單程不顯示，不限次數時只報目前趟數。
    var lapProgressText: String? {
        guard lapPlan != .oneWay else { return nil }

        guard let total = lapPlan.totalLegs else {
            return "第 " + String(completedLegs + 1) + " 趟"
        }
        let current = min(completedLegs + 1, total)
        return "第 " + String(current) + " 趟 / 共 " + String(total) + " 趟"
    }

    // MARK: - 準備路徑

    /// 載入任意來源的路徑。
    func prepare(path newPath: SimulatedPath, destination newDestination: LocationTarget) {
        movementTask?.cancel()
        movementTask = nil

        path = newPath
        totalDistance = newPath.totalDistance
        distanceTravelled = 0
        completedLegs = 0
        currentCoordinate = nil
        destination = newDestination

        if let startCoordinate = newPath.startCoordinate {
            routeStart = LocationTarget(
                name: "路線起點",
                subtitle: newDestination.name + " 的起點",
                latitude: startCoordinate.latitude,
                longitude: startCoordinate.longitude
            )
        } else {
            routeStart = nil
        }

        if case .route(let routeMode) = newPath.source {
            mode = routeMode
            // MapKit 路線由 routePlanner 畫，這裡不再給地圖第二份座標。
            pathCoordinates = []
            pathSourceTitle = nil
        } else {
            pathCoordinates = newPath.coordinates
            pathSourceTitle = newPath.source.title
        }

        // 預覽航向先取首段方位，箭頭在起跑前就指向正確方向。
        let previewCoords = newPath.coordinates
        if let first = previewCoords.first {
            for next in previewCoords.dropFirst()
            where GeoMath.distance(from: first, to: next) > 0.5 {
                currentBearing = GeoMath.bearingDegrees(from: first, to: next)
                break
            }
        }

        phase = newPath.isUsable
            ? .idle
            : .failed("該路線缺少足夠細節，無法模擬移動。")
    }

    /// 從 MapKit 路線載入，內部轉換為統一路徑模型。
    func prepare(
        route: MKRoute,
        destination newDestination: LocationTarget,
        mode routeMode: MovementMode
    ) {
        let converted = SimulatedPath(
            route: route,
            mode: routeMode,
            displayName: newDestination.name
        )
        prepare(path: converted, destination: newDestination)
    }

    /// 到達終點後原路返回。
    func prepareReturnTrip() -> LocationTarget? {
        guard
            phase == .arrived,
            let currentPath = path,
            let returnDestination = routeStart,
            let previousDestination = destination,
            currentPath.isUsable
        else { return nil }

        movementTask?.cancel()
        movementTask = nil

        path = currentPath.reversed()
        totalDistance = currentPath.totalDistance
        distanceTravelled = 0
        currentCoordinate = nil
        destination = returnDestination
        routeStart = previousDestination
        // 畫出來是同一條線，但順序跟著路徑一起翻轉，免得別處按首尾取點時取反。
        pathCoordinates.reverse()
        phase = .idle
        return returnDestination
    }

    // MARK: - 運行控制

    func start() {
        guard
            let currentPath = path,
            currentPath.isUsable,
            destination != nil,
            phase == .idle || isFailed
        else { return }
        guard let startCoordinate = currentPath.startCoordinate else {
            phase = .failed("該路線缺少起點，無法開始移動。")
            return
        }

        movementTask?.cancel()
        distanceTravelled = 0
        currentCoordinate = startCoordinate
        phase = .preparing

        // 先把起點下發出去；下發器是命令式連線，送出即生效。
        dispatch?(startCoordinate)
        phase = .moving
        beginMovement()
    }

    func togglePause() {
        switch phase {
        case .moving:
            phase = .paused
        case .paused:
            phase = .moving
        case .idle, .preparing, .arrived, .stopping, .failed:
            break
        }
    }

    /// 停止移動。wloc 形：停止即恢復真實位置——清除命令由外部
    /// （DevRouteController）經 `onStopped` 送出。
    func stop() {
        guard locksDestination || isFailed else { return }
        movementTask?.cancel()
        movementTask = nil
        phase = .idle
        currentCoordinate = nil
        distanceTravelled = 0
        onStopped?()
    }

    /// 下發層回報失敗時進入失敗態，原因如實呈現。
    func fail(_ message: String) {
        guard locksDestination || phase == .preparing else { return }
        movementTask?.cancel()
        movementTask = nil
        phase = .failed(message)
    }

    func reset() {
        movementTask?.cancel()
        movementTask = nil
        path = nil
        destination = nil
        routeStart = nil
        currentCoordinate = nil
        distanceTravelled = 0
        totalDistance = 0
        completedLegs = 0
        pathCoordinates = []
        pathSourceTitle = nil
        phase = .idle
    }

    // MARK: - 內部

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func beginMovement() {
        movementTask?.cancel()
        movementTask = Task { @MainActor [weak self] in
            var lastTick = Date()

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }

                let now = Date()
                let elapsed = now.timeIntervalSince(lastTick)
                lastTick = now

                if self.phase == .paused {
                    continue
                }
                guard
                    self.phase == .moving,
                    let destination = self.destination,
                    let currentPath = self.path
                else { return }

                self.distanceTravelled = min(
                    self.totalDistance,
                    self.distanceTravelled + (self.speed.metresPerSecond * elapsed)
                )

                guard let coordinate = currentPath.coordinate(at: self.distanceTravelled) else {
                    self.phase = .failed("無法沿此路線移動。")
                    return
                }

                if let previous = self.currentCoordinate,
                   GeoMath.distance(from: previous, to: coordinate) > 0.3 {
                    self.currentBearing = GeoMath.bearingDegrees(from: previous, to: coordinate)
                }
                self.currentCoordinate = coordinate
                let reachedDestination = self.distanceTravelled >= self.totalDistance
                self.dispatch?(reachedDestination ? destination.coordinate : coordinate)

                if reachedDestination {
                    self.currentCoordinate = destination.coordinate
                    // 必須先記一段再改 phase：界面監聽的是 phase 的變化，
                    // 回調裡會讀 wantsAnotherLeg 決定要不要自動折返，
                    // 反過來寫的話它讀到的還是上一段的計數。
                    self.completedLegs += 1
                    self.phase = .arrived
                    return
                }
            }
        }
    }
}
