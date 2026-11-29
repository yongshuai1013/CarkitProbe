import CoreLocation
import Foundation

/// 手繪路徑的編輯會話。用戶在地圖上依次點選若干點位，連成一條折線，
/// 完成後轉換為統一的 `SimulatedPath` 交給移動控制器執行。
///
/// 增補批（對齊 Reloc 1.6.x）：分段繪製＋分段撤銷（撤銷棧上限 20
/// 層）、續畫與磁吸續接、接近起點自動閉合繞圈。本 App 的繪圖輸入
/// 是點按地圖（承二批形），分段語意建在其上：一段是兩次「分段」
/// 動作之間的點列；畫完保留形態，雙指平移／縮放地圖後按「分段」
/// 或「續畫」，下一點即由藍色終點續接。
final class PathDrawingSession: ObservableObject {
    @Published private(set) var points: [CLLocationCoordinate2D] = []
    @Published private(set) var isDrawing = false
    /// 路徑已閉合繞圈（最後一點與起點重合）。
    @Published private(set) var closedLoop = false

    /// 分段起點索引（points 內的下标，升序，不含 0）。
    private var segmentBreaks: [Int] = []
    /// 分段撤銷棧：每段開始前存一份快照，上限 20 層。
    private var undoStack: [(points: [CLLocationCoordinate2D], breaks: [Int], closed: Bool)] = []
    private let undoLimit = 20
    /// 續接錨點：剛續畫／分段後，下一個點由上一個終點續接。
    private var pendingAnchor: CLLocationCoordinate2D?

    /// 至少兩個點才能構成可移動的路徑。
    var canFinish: Bool {
        points.count >= 2
    }

    var pointCount: Int {
        points.count
    }

    /// 目前段數（至少 1 段，只要有點）。
    var segmentCount: Int {
        points.isEmpty ? 0 : segmentBreaks.count + 1
    }

    var canUndoSegment: Bool {
        isDrawing && !undoStack.isEmpty
    }

    /// 畫完退出後可由「續畫」入口接回（形態保留、點數足夠）。
    var canResume: Bool {
        !isDrawing && points.count >= 2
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

    private func pushUndoSnapshot() {
        undoStack.append((points: points, breaks: segmentBreaks, closed: closedLoop))
        if undoStack.count > undoLimit {
            undoStack.removeFirst(undoStack.count - undoLimit)
        }
    }

    func begin() {
        points = []
        segmentBreaks = []
        undoStack = []
        closedLoop = false
        pendingAnchor = nil
        isDrawing = true
    }

    /// 續畫：退出繪圖後由保留的形態接回，新段由藍色終點續接。
    func resume() {
        guard canResume else { return }
        pushUndoSnapshot()
        if let last = points.last {
            segmentBreaks.append(points.count)
            pendingAnchor = last
        }
        isDrawing = true
    }

    /// 分段：目前段收尾，下一點起新段（由目前終點續接）。
    func startNewSegment() {
        guard isDrawing, let last = points.last, !closedLoop else { return }
        pushUndoSnapshot()
        segmentBreaks.append(points.count)
        pendingAnchor = last
    }

    func append(_ coordinate: CLLocationCoordinate2D) {
        guard isDrawing, GeoMath.isValid(coordinate), !closedLoop else { return }

        // 第一段的第一點落下前先存快照，讓第一段也能整段撤銷。
        if points.isEmpty {
            pushUndoSnapshot()
        }

        // 接近綠色起點（25 米內）鬆手：吸附到起點、自動閉合繞圈。
        if points.count >= 3, let first = points.first,
           GeoMath.distance(from: coordinate, to: first) <= 25 {
            points.append(first)
            closedLoop = true
            pendingAnchor = nil
            return
        }

        // 與上一個點過近時忽略，避免誤觸產生大量無效點。
        if let last = points.last, GeoMath.distance(from: last, to: coordinate) < 1 {
            return
        }
        // 續接的第一點：折線本就由錨點（上一個終點）連出，磁吸續接
        // 成立；錨點只用一次。
        pendingAnchor = nil
        points.append(coordinate)
    }

    func removeLast() {
        guard isDrawing, !points.isEmpty else { return }
        points.removeLast()
        if closedLoop {
            let stillClosed = points.count >= 4
                && points.last?.latitude == points.first?.latitude
                && points.last?.longitude == points.first?.longitude
            if !stillClosed { closedLoop = false }
        }
        // 段界若落在已刪範圍，回退一段界。
        while let lastBreak = segmentBreaks.last, lastBreak > points.count {
            segmentBreaks.removeLast()
        }
    }

    /// 分段撤銷：回到上一段開始前的快照（棧上限 20 層）。
    func undoSegment() {
        guard isDrawing, let snapshot = undoStack.popLast() else { return }
        points = snapshot.points
        segmentBreaks = snapshot.breaks
        closedLoop = snapshot.closed
        pendingAnchor = nil
    }

    func cancel() {
        points = []
        segmentBreaks = []
        undoStack = []
        closedLoop = false
        pendingAnchor = nil
        isDrawing = false
    }

    /// 結束繪製並生成路徑，點位不足時返回 nil。形態保留，供續畫。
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
