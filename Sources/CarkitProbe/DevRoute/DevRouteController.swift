import CoreLocation
import Foundation

/// 開發者路的門面控制器：把 DDI 引擎、合併下發器、路線規劃、路徑
/// 模擬、搖桿、手繪與環線規劃接成一套界面可直接使用的狀態與動作。
/// 配對記錄與 lockdown 會話一律沿用第一批共用層。
@MainActor
final class DevRouteController: ObservableObject {
    let routePlanner = RoutePlanner()
    let pathSim = PathSimulationController()
    let joystick = JoystickController()
    let drawing = PathDrawingSession()

    let engine: DevLocationEngine
    let dispatcher: LocationDispatcher
    private let log: (String) -> Void
    private let workQueue = DispatchQueue(label: "carkitprobe.devroute.work")

    @Published var ddiStatus = "尚未檢查 DDI 掛載狀態"
    @Published var isMounting = false
    /// DDI 狀態列（0.7.1）：快取有無／雜湊驗過／掛載進度，取代以往
    /// 這些資訊只寫日誌、界面看不到的形狀。值為動態狀態文字，照
    /// 全 App 慣例以繁中呈現；狀態列框架文字走本地化鍵（見
    /// DevRouteView.ddiSection）。
    @Published var ddiCacheStateText = "未檢查"
    @Published var ddiHashStateText = "未驗"
    @Published var ddiMountStateText = "未檢查"
    @Published var fixedLatitudeText = "25.0478"
    @Published var fixedLongitudeText = "121.5170"
    @Published var fixedStatus = "尚未下發固定位置"
    @Published var destination: LocationTarget?
    @Published var mapCenter = CLLocationCoordinate2D(latitude: 25.0478, longitude: 121.5170)
    @Published var lastDispatchError: String?
    @Published var jitterRadius: Double = 0 {
        didSet { dispatcher.setJitterRadius(jitterRadius) }
    }

    @Published var loopKilometres: Double = 5
    @Published var loopCandidate: LoopRouteCandidate?
    @Published var loopStatus = "尚未規劃跑步環線"
    @Published var isLoopPlanning = false
    private var loopVariant = 0
    private var loopTask: Task<Void, Never>?
    private var loopDebounce: DispatchWorkItem?

    @Published var importedGPXName: String?
    @Published var gpxStatus = "尚未匯入 GPX"

    /// 已儲存的路線預設（增補批快捷欄）。
    @Published var routePresets: [RoutePreset] = RoutePresetStore.load()

    private var host = "127.0.0.1"
    private var pairingData: Data?
    private var suppressNextClear = false
    private var keepAliveHeld = false

    private func acquireKeepAlive() {
        guard !keepAliveHeld else { return }
        BackgroundKeepAlive.shared.acquire()
        keepAliveHeld = true
    }

    private func releaseKeepAlive() {
        guard keepAliveHeld else { return }
        BackgroundKeepAlive.shared.release()
        keepAliveHeld = false
    }

    let loopPresets: [Double] = [1, 2, 3, 5, 8, 10, 15, 21.1, 42.2]

    init(log: @escaping (String) -> Void) {
        self.log = log
        let engine = DevLocationEngine(log: log)
        self.engine = engine
        self.dispatcher = LocationDispatcher(engine: engine)
        wireCallbacks()
        ddiCacheStateText = DDIStore.cacheFilesPresent() ? "有" : "無"
    }

    /// 界面出現時刷新快取在位狀態（僅 stat，不讀內容）；雜湊與
    /// 掛載狀態由掛載流程推進，不在此重驗。
    func refreshDDIPresence() {
        ddiCacheStateText = DDIStore.cacheFilesPresent() ? "有" : "無"
    }

    private func wireCallbacks() {
        dispatcher.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastDispatchError = message
                self.fixedStatus = "下發失敗：\(message)"
                if self.pathSim.locksDestination {
                    self.pathSim.fail(message)
                }
            }
        }
        pathSim.dispatch = { [weak self] coordinate in
            self?.dispatcher.submit(coordinate)
            // 中斷恢復：移動中隨下發更新紀錄的最後回報位置（無紀錄時自動略過）。
            SessionRecoveryStore.updateLastReported(coordinate)
        }
        joystick.dispatch = { [weak self] coordinate in
            self?.dispatcher.submit(coordinate)
        }
        pathSim.onStopped = { [weak self] in self?.handleStopped() }
        joystick.onStopped = { [weak self] in self?.handleStopped() }
    }

    private func handleStopped() {
        // 乾淨停止（stop() 路徑）：清恢復紀錄、放掉後台維持。
        // fail() 不走這裡——失敗屬中斷，紀錄保留供續跑。
        SessionRecoveryStore.clear()
        releaseKeepAlive()
        if suppressNextClear {
            suppressNextClear = false
            return
        }
        dispatcher.clear()
    }

    /// 由主畫面在 host 或配對檔變更時同步上下文。
    func updateContext(host: String, pairingData: Data?) {
        self.host = host
        self.pairingData = pairingData
        dispatcher.updateContext(host: host, pairingData: pairingData)
    }

    private func requirePairingData() throws -> Data {
        guard let pairingData else {
            throw DevLocationError.message("尚無配對記錄，請先在主畫面匯入配對檔")
        }
        return pairingData
    }

    // MARK: - DDI 掛載

    func ensureMounted() {
        guard !isMounting else { return }
        guard let pairingData else {
            ddiStatus = "DDI 掛載失敗：尚無配對記錄，請先在主畫面匯入配對檔"
            return
        }
        isMounting = true
        ddiStatus = "正在檢查 DDI 掛載狀態…"
        ddiMountStateText = "檢查中"
        let host = host
        let engine = engine
        let log = log
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let data = pairingData
                let record = try RLPairingRecord(plistData: data)
                if try engine.isDeveloperImageMounted(host: host, record: record) {
                    self.finishMount("DDI 已掛載，可直接下發模擬位置")
                    return
                }
                DispatchQueue.main.async { self.ddiMountStateText = "未掛載" }
                var problem: String?
                if let cached = DDIStore.loadVerifiedCache(problem: &problem) {
                    log("開發者路：使用已驗證的 DDI 快取（大小與 SHA-256 相符）")
                    DispatchQueue.main.async {
                        self.ddiCacheStateText = "有"
                        self.ddiHashStateText = "已驗過"
                    }
                    try engine.mountDeveloperImage(
                        host: host, record: record,
                        image: cached.image, signature: cached.signature
                    )
                    self.finishMount("DDI 掛載完成")
                    return
                }
                if let problem {
                    log("開發者路：\(problem)，改為下載")
                    DispatchQueue.main.async {
                        if problem.hasPrefix("DDI 快取驗證不過") {
                            self.ddiHashStateText = "驗證不過"
                        } else {
                            self.ddiCacheStateText = "無"
                        }
                    }
                }
                DispatchQueue.main.async {
                    self.ddiStatus = "正在下載 DDI 15.8（約 9.1 MB）…"
                    self.ddiMountStateText = "下載中"
                }
                DDIStore.download { result in
                    switch result {
                    case .failure(let error):
                        self.finishMountFailure(error.localizedDescription)
                    case .success(let downloaded):
                        DispatchQueue.main.async {
                            self.ddiCacheStateText = "有"
                            self.ddiHashStateText = "已驗過"
                            self.ddiMountStateText = "未掛載"
                        }
                        self.workQueue.async {
                            do {
                                try engine.mountDeveloperImage(
                                    host: host, record: record,
                                    image: downloaded.image, signature: downloaded.signature
                                )
                                self.finishMount("DDI 下載、驗證與掛載完成")
                            } catch {
                                self.finishMountFailure(error.localizedDescription)
                            }
                        }
                    }
                }
            } catch {
                self.finishMountFailure(error.localizedDescription)
            }
        }
    }

    private func finishMount(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.isMounting = false
            self?.ddiStatus = message
            self?.ddiMountStateText = "已掛載"
            self?.log("開發者路：\(message)")
        }
    }

    private func finishMountFailure(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.isMounting = false
            self?.ddiStatus = "DDI 掛載失敗：\(message)"
            self?.ddiMountStateText = "掛載失敗"
            self?.log("開發者路：DDI 掛載失敗：\(message)")
        }
    }

    // MARK: - 固定位置與清除

    func setFixedFromText() {
        guard
            let latitude = Double(fixedLatitudeText),
            let longitude = Double(fixedLongitudeText),
            GeoMath.isValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        else {
            fixedStatus = "經緯度格式不正確"
            return
        }
        setFixed(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    func setFixed(_ coordinate: CLLocationCoordinate2D) {
        stopOtherEngines()
        lastDispatchError = nil
        destination = LocationTarget(
            name: "固定位置",
            subtitle: "開發者路固定下發",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        mapCenter = coordinate
        dispatcher.submit(coordinate)
        acquireKeepAlive()
        SessionRecoveryStore.save(.fixed(
            kind: .devFixed,
            at: LocationTarget(
                name: "固定位置",
                subtitle: "開發者路固定下發",
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
        ))
        fixedStatus = "固定位置已送入下發佇列；裝置端會鎖存到清除或重啟"
        log("開發者路：提交固定位置 \(coordinate.latitude), \(coordinate.longitude)")
    }

    /// 恢復真實位置。移動或搖桿進行中時，經它們的停止路徑送出清除，
    /// 保證狀態機同步收尾；否則直接由下發器清除。
    func clearLocation() {
        if pathSim.locksDestination {
            pathSim.stop()
        } else if joystick.isRunning {
            joystick.stop()
        } else {
            dispatcher.clear()
            SessionRecoveryStore.clear()
            releaseKeepAlive()
        }
        fixedStatus = "已送出清除命令，恢復真實位置"
    }

    private func stopOtherEngines(exceptJoystick: Bool = false) {
        if pathSim.locksDestination {
            suppressNextClear = true
            pathSim.stop()
        }
        if !exceptJoystick, joystick.isRunning {
            suppressNextClear = true
            joystick.stop()
        }
    }

    // MARK: - 地圖選點與一般路線

    func handleMapTap(_ coordinate: CLLocationCoordinate2D) {
        mapCenter = coordinate
        if drawing.isDrawing {
            drawing.append(coordinate)
            return
        }
        destination = LocationTarget(
            name: "地圖選點",
            subtitle: String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude),
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        fixedLatitudeText = String(format: "%.6f", coordinate.latitude)
        fixedLongitudeText = String(format: "%.6f", coordinate.longitude)
    }

    func planRoute() {
        guard let destination else {
            routePlanner.clear()
            return
        }
        let origin: LocationTarget?
        if let current = pathSim.currentCoordinate ?? joystick.currentCoordinate {
            origin = LocationTarget(
                name: "目前模擬位置",
                subtitle: "路線起點",
                latitude: current.latitude,
                longitude: current.longitude
            )
        } else {
            origin = nil
        }
        let mode = pathSim.mode
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let route = await self.routePlanner.preview(
                to: destination,
                from: origin,
                mode: mode,
                includesAlternatives: true
            ) {
                self.pathSim.prepare(route: route, destination: destination, mode: mode)
            }
        }
    }

    func selectAlternative(_ index: Int) {
        guard
            let route = routePlanner.selectAlternative(at: index),
            let destination = routePlanner.destination
        else { return }
        pathSim.prepare(route: route, destination: destination, mode: pathSim.mode)
    }

    func startMovement() {
        stopOtherEngines(exceptJoystick: false)
        pathSim.start()
        // 移動真的起來才寫恢復紀錄（phase 已離開 idle／failed 才算）。
        if pathSim.locksDestination, let destination {
            let start = pathSim.currentCoordinate ?? mapCenter
            SessionRecoveryStore.save(.route(
                from: LocationTarget(
                    name: "上次回報位置",
                    subtitle: "中斷恢復起點",
                    latitude: start.latitude,
                    longitude: start.longitude
                ),
                to: destination,
                paceMetresPerSecond: pathSim.speed.metresPerSecond,
                mode: pathSim.mode
            ))
            acquireKeepAlive()
        }
    }

    func togglePause() {
        pathSim.togglePause()
    }

    func stopMovement() {
        pathSim.stop()
    }

    // MARK: - 搖桿

    func startJoystick() {
        if pathSim.locksDestination {
            suppressNextClear = true
            pathSim.stop()
        }
        joystick.mode = pathSim.mode
        joystick.speed = pathSim.speed
        let start = pathSim.currentCoordinate
            ?? joystick.currentCoordinate
            ?? destination?.coordinate
            ?? mapCenter
        joystick.start(from: start)
        acquireKeepAlive()
    }

    func stopJoystick() {
        joystick.stop()
    }

    // MARK: - 手繪路徑

    func beginDrawing() {
        drawing.begin()
    }

    func finishDrawing() {
        let target = drawing.destinationTarget()
        guard let path = drawing.finish(), let target else {
            gpxStatus = "手繪路徑至少需要兩個有效點"
            return
        }
        pathSim.prepare(path: path, destination: target)
        destination = target
    }

    func cancelDrawing() {
        drawing.cancel()
    }

    /// 續畫入口：退出繪圖後由保留的形態接回（增補批）。
    func resumeDrawing() {
        drawing.resume()
    }

    // MARK: - 路線預設（增補批）

    /// 把目前路線配置（目的地＋方式＋速度＋往返）存成預設。
    /// 沒有目的地時回 false（沒有駐地目標可存）。
    @discardableResult
    func saveCurrentPreset(name: String) -> Bool {
        guard let destination else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = RoutePreset(
            name: trimmed.isEmpty ? destination.name : trimmed,
            destinationName: destination.name,
            latitude: destination.latitude,
            longitude: destination.longitude,
            mode: pathSim.mode,
            speedMetresPerSecond: pathSim.speed.metresPerSecond,
            lapPlan: pathSim.lapPlan
        )
        routePresets.append(preset)
        RoutePresetStore.save(routePresets)
        log("開發者路：已儲存路線預設「\(preset.name)」（\(preset.summaryText)）")
        return true
    }

    /// 一鍵套用預設：整組切換目的地、方式、速度與往返，並重新規劃。
    func applyPreset(_ preset: RoutePreset) {
        let target = LocationTarget(
            name: preset.destinationName,
            subtitle: "路線預設",
            latitude: preset.latitude,
            longitude: preset.longitude
        )
        destination = target
        mapCenter = target.coordinate
        fixedLatitudeText = String(format: "%.6f", target.latitude)
        fixedLongitudeText = String(format: "%.6f", target.longitude)
        pathSim.mode = preset.mode
        pathSim.speed = MovementSpeed(
            title: MovementMode.customSpeedTitle,
            metresPerSecond: preset.speedMetresPerSecond
        )
        pathSim.lapPlan = preset.lapPlan
        log("開發者路：套用路線預設「\(preset.name)」（\(preset.summaryText)）")
        planRoute()
    }

    func deletePreset(_ preset: RoutePreset) {
        routePresets.removeAll { $0.id == preset.id }
        RoutePresetStore.save(routePresets)
    }

    // MARK: - GPX 導入與分享導入

    func importGPX(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            importGPX(data: data, fallbackName: url.deletingPathExtension().lastPathComponent)
        } catch {
            gpxStatus = "讀取 GPX 檔案失敗：\(error.localizedDescription)"
            log("開發者路：\(gpxStatus)")
        }
    }

    func importGPX(data: Data, fallbackName: String) {
        do {
            let parsed = try GPXDocument.coordinates(from: data)
            guard let last = parsed.coordinates.last else { throw GPXError.noPoints }
            let name = parsed.name ?? fallbackName
            let path = SimulatedPath(
                coordinates: parsed.coordinates,
                source: .gpxFile(name: name),
                displayName: name
            )
            guard path.isUsable else { throw GPXError.noPoints }
            let target = LocationTarget(
                name: name,
                subtitle: "GPX 軌跡終點",
                latitude: last.latitude,
                longitude: last.longitude
            )
            pathSim.prepare(path: path, destination: target)
            destination = target
            importedGPXName = name
            gpxStatus = "已匯入 GPX：\(name)（\(parsed.coordinates.count) 點）"
            log("開發者路：\(gpxStatus)")
        } catch {
            gpxStatus = "GPX 匯入失敗：\(error.localizedDescription)"
            log("開發者路：\(gpxStatus)")
        }
    }

    // MARK: - 跑步環線

    /// 起點優先序照對照表：已選目的地 → 模擬中位置 → 地圖中心。
    var loopStart: CLLocationCoordinate2D {
        destination?.coordinate
            ?? pathSim.currentCoordinate
            ?? joystick.currentCoordinate
            ?? mapCenter
    }

    func scheduleLoopReplan() {
        loopDebounce?.cancel()
        guard loopCandidate != nil else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.planLoop(resetVariant: true) }
        }
        loopDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: item)
    }

    func planLoop(resetVariant: Bool = false) {
        if resetVariant { loopVariant = 0 }
        runLoopPlan(firstVariant: loopVariant)
    }

    func planAnotherLoop() {
        runLoopPlan(firstVariant: loopVariant + 1)
    }

    private func runLoopPlan(firstVariant: Int) {
        loopTask?.cancel()
        isLoopPlanning = true
        loopStatus = "正在規劃跑步環線…"
        let start = loopStart
        let target = loopKilometres * 1_000
        loopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let candidate = try await LoopRouteBuilder.build(
                    start: start,
                    target: target,
                    firstVariant: firstVariant
                )
                guard !Task.isCancelled else { return }
                self.loopCandidate = candidate
                self.loopVariant = candidate.variant
                let end = candidate.path.endCoordinate ?? start
                let destination = LocationTarget(
                    name: "跑步環線",
                    subtitle: "起訖同點",
                    latitude: end.latitude,
                    longitude: end.longitude
                )
                self.pathSim.prepare(path: candidate.path, destination: destination)
                self.loopStatus = "已規劃 \(String(format: "%.2f", candidate.distance / 1_000)) 公里環線"
                self.isLoopPlanning = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.loopStatus = LoopRouteFailure.message(for: error)
                self.isLoopPlanning = false
            }
        }
    }

    // MARK: - 外部套用與中斷恢復（清單 3／4）

    /// 套用一個外部選定的地點（搜尋／收藏／地球／連結解析／URL 呼叫）：
    /// 設為目的地、移動地圖中心、同步固定位置欄位。是否下發由呼叫端決定。
    func applyExternalTarget(_ target: LocationTarget) {
        destination = target
        mapCenter = target.coordinate
        fixedLatitudeText = String(format: "%.6f", target.latitude)
        fixedLongitudeText = String(format: "%.6f", target.longitude)
        log("開發者路：已套用外部地點「\(target.name)」\(target.coordinate.latitude), \(target.coordinate.longitude)")
    }

    /// 中斷恢復續跑（路線）：以紀錄裡的方式與速度，從最後回報位置
    /// 重新規劃到原目的地並直接開始移動。方式與速度一律取紀錄值，
    /// 不取界面當前值（App 重啟後界面已被重置，wloc 1.0.4 同形教訓）。
    func resumeRoute(record: SessionRecoveryRecord) {
        guard let destinationTarget = record.destination else { return }
        let mode = record.resolvedMode
        pathSim.mode = mode
        if let pace = record.paceMetresPerSecond {
            pathSim.speed = MovementSpeed(
                title: MovementMode.customSpeedTitle,
                metresPerSecond: pace
            )
        }
        let start = record.lastReportedLocation
        mapCenter = start.coordinate
        destination = destinationTarget
        let origin = LocationTarget(
            name: "上次回報位置",
            subtitle: "中斷恢復起點",
            latitude: start.latitude,
            longitude: start.longitude
        )
        log("開發者路：中斷恢復——以\(mode.title) \(record.paceMetresPerSecond ?? 0) m/s 從 \(start.latitude), \(start.longitude) 續跑到「\(destinationTarget.name)」")
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let route = await self.routePlanner.preview(
                to: destinationTarget,
                from: origin,
                mode: mode,
                includesAlternatives: true
            ) {
                self.pathSim.prepare(route: route, destination: destinationTarget, mode: mode)
                self.startMovement()
            } else {
                self.fixedStatus = "中斷恢復失敗：路線重新規劃未成功，請手動重試"
                self.log("開發者路：中斷恢復失敗——路線重新規劃未成功")
            }
        }
    }

    /// 目前模擬狀態摘要（狀態查詢捷徑／URL 用）。
    var statusSummary: String {
        if pathSim.locksDestination {
            let phaseText: String
            switch pathSim.phase {
            case .moving: phaseText = "移動中"
            case .paused: phaseText = "已暫停"
            case .preparing: phaseText = "準備中"
            case .arrived: phaseText = "已到達"
            case .stopping: phaseText = "停止中"
            case .idle: phaseText = "待命"
            case .failed(let message): phaseText = "失敗：\(message)"
            }
            let dest = destination?.name ?? "（無目的地）"
            return "開發者路：\(phaseText)，目的地 \(dest)"
        }
        if joystick.isRunning {
            return "開發者路：搖桿移動中"
        }
        return "開發者路：未在模擬"
    }

    var loopCandidateInfo: String? {
        guard let candidate = loopCandidate else { return nil }
        let kilometres = candidate.distance / 1_000
        let minutes = candidate.distance / max(pathSim.speed.metresPerSecond, 0.1) / 60
        let kcal = LoopRouteGeometry.kilocalories(distance: candidate.distance)
        var text = String(
            format: "實際 %.2f 公里 · 預估 %.0f 分鐘 · 約 %.0f 千卡",
            kilometres, minutes, kcal
        )
        if candidate.retraceRatio >= 0.30 {
            text += " · 注意：約 \(Int((candidate.retraceRatio * 100).rounded()))% 路段重複"
        }
        return text
    }
}
