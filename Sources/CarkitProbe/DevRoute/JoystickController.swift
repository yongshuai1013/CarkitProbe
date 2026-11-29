import CoreLocation
import Foundation

/// 搖桿一次採樣的向量。`x` 為正表示向東，`y` 為正表示向北，
/// 幅度截斷為 1，下游按比例折算速度。
struct JoystickVector: Equatable {
    var x: Double
    var y: Double

    static let zero = JoystickVector(x: 0, y: 0)

    var magnitude: Double {
        min(1, hypot(x, y))
    }

    /// 相對正北順時針的方位角，單位為弧度。
    var bearingRadians: Double {
        atan2(x, y)
    }

    /// 八向羅盤刻度，與遙控器上的方向標記一一對應。
    var compassIndex: Int {
        let normalized = (bearingRadians + (Double.pi / 8))
            .truncatingRemainder(dividingBy: Double.pi * 2)
        let positive = normalized < 0 ? normalized + (Double.pi * 2) : normalized
        return Int(positive / (Double.pi / 4)) % 8
    }

    var isActive: Bool {
        magnitude > 0.05
    }
}

/// 搖桿移動控制器。按下搖桿後以 0.5 秒節拍按當前向量推進模擬位置，
/// 下發出口是 `dispatch` 閉包（由 DevRouteController 接到
/// LocationDispatcher）。速度浮動 0.92–1.08 照 wloc 原形。
@MainActor
final class JoystickController: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var currentCoordinate: CLLocationCoordinate2D?
    /// 目前航向（度，正北 0）：搖桿出力方向，供地圖方向箭頭旋轉。
    @Published private(set) var currentBearing: Double = 0
    @Published private(set) var vector: JoystickVector = .zero

    /// 與路線模擬共用同一個移動方式與速度（UI 合併、引擎同形）。
    var mode: MovementMode = .walking
    var speed: MovementSpeed = MovementMode.walking.defaultSpeed

    var dispatch: ((CLLocationCoordinate2D) -> Void)?
    /// 停止時回調，供外部送出清除命令（停止即恢復真實位置）。
    var onStopped: (() -> Void)?

    private var timerTask: Task<Void, Never>?
    private var lastTick: Date?

    func start(from coordinate: CLLocationCoordinate2D) {
        guard GeoMath.isValid(coordinate) else { return }
        timerTask?.cancel()
        currentCoordinate = coordinate
        vector = .zero
        isRunning = true
        lastTick = Date()
        dispatch?(coordinate)
        beginTimer()
    }

    func updateVector(_ newVector: JoystickVector) {
        vector = newVector
    }

    func stop() {
        guard isRunning else { return }
        timerTask?.cancel()
        timerTask = nil
        isRunning = false
        vector = .zero
        currentCoordinate = nil
        lastTick = nil
        onStopped?()
    }

    private func beginTimer() {
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard isRunning, let current = currentCoordinate else { return }

        let now = Date()
        let elapsed = lastTick.map { now.timeIntervalSince($0) } ?? 0.5
        lastTick = now

        guard vector.isActive else { return }
        currentBearing = vector.bearingRadians * 180.0 / Double.pi

        let fluctuation = Double.random(in: 0.92...1.08)
        let distance = speed.metresPerSecond * vector.magnitude * elapsed * fluctuation
        let next = GeoMath.coordinate(from: current, bearingRadians: vector.bearingRadians, distance: distance)
        currentCoordinate = next
        dispatch?(next)
    }
}
