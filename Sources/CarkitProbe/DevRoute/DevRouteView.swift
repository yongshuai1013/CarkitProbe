import CoreLocation
import SwiftUI

/// 開發者路頁面：DDI 掛載、固定位置、路線模擬四方式、跑步環線、
/// 搖桿、手繪、GPX 與位置擾動。路線與搖桿共用同一組方式／速度
/// 控制（UI 合併、引擎同形；此偏離 wloc 的分開控制，記於 BUILD-LOG）。
struct DevRouteView: View {
    @ObservedObject var controller: DevRouteController
    @ObservedObject var planner: RoutePlanner
    @ObservedObject var path: PathSimulationController
    @ObservedObject var joystick: JoystickController
    @ObservedObject var drawing: PathDrawingSession

    @State private var importingGPX = false
    @State private var useCustomSpeed = false
    @State private var customKmh: Double = 5
    @State private var showingPacePanel = false
    @State private var showingPresetSave = false
    @AppStorage("mapSource") private var mapSourceRaw = MapSource.apple.rawValue

    private var mapSource: MapSource {
        MapSource(rawValue: mapSourceRaw) ?? .apple
    }

    init(controller: DevRouteController) {
        _controller = ObservedObject(wrappedValue: controller)
        _planner = ObservedObject(wrappedValue: controller.routePlanner)
        _path = ObservedObject(wrappedValue: controller.pathSim)
        _joystick = ObservedObject(wrappedValue: controller.joystick)
        _drawing = ObservedObject(wrappedValue: controller.drawing)
    }

    var body: some View {
        Form {
            mapSection
            ddiSection
            fixedSection
            movementSection
            routeSection
            loopSection
            joystickSection
            drawingSection
            gpxSection
            jitterSection
        }
        .navigationTitle("開發者路")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingPresetSave = true
                } label: {
                    Image(systemName: "bookmark")
                }
                .disabled(controller.destination == nil)
            }
        }
        .sheet(isPresented: $showingPacePanel) {
            PaceEditorView(path: path)
        }
        .sheet(isPresented: $showingPresetSave) {
            PresetSaveView(controller: controller)
        }
        .onChange(of: path.speed) { newSpeed in
            // 配速面板／預設套用在外部改了速度，本地滑桿狀態跟上。
            useCustomSpeed = newSpeed.isCustom
            customKmh = clampedCustomKmh(newSpeed.kilometresPerHour)
        }
        .onAppear {
            customKmh = clampedCustomKmh(path.speed.kilometresPerHour)
            useCustomSpeed = path.speed.isCustom
        }
        .onChange(of: path.mode) { newMode in
            customKmh = clampedCustomKmh(customKmh, mode: newMode)
            if useCustomSpeed {
                path.speed = MovementMode.customSpeed(kmh: customKmh)
            }
        }
        .onChange(of: path.phase) { newPhase in
            if newPhase == .arrived, path.wantsAnotherLeg {
                _ = path.prepareReturnTrip()
                path.start()
            }
        }
        .sheet(isPresented: $importingGPX) {
            DocumentPicker(
                onPick: { url in
                    importingGPX = false
                    controller.importGPX(url: url)
                },
                onCancel: { importingGPX = false },
                allowedContentTypes: [.item]
            )
        }
    }

    /// 模擬進行中（路線或搖桿）才給航向，標記改用方向箭頭；
    /// 其餘時間 nil（一般圖釘）。起跑預覽只在未開始時出現。
    private var simulatedBearing: Double? {
        if path.locksDestination { return path.currentBearing }
        if joystick.isRunning { return joystick.currentBearing }
        return nil
    }

    private var previewStart: (coordinate: CLLocationCoordinate2D, bearing: Double)? {
        if path.locksDestination || joystick.isRunning { return nil }
        return path.startPreview
    }

    private func clampedCustomKmh(_ value: Double, mode: MovementMode? = nil) -> Double {
        let range = (mode ?? path.mode).customSpeedRange
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

private extension DevRouteView {
    var mapSection: some View {
        Section(header: Text("地圖")) {
            Picker("地圖來源", selection: $mapSourceRaw) {
                ForEach(MapSource.allCases) { source in
                    Text(source.title).tag(source.rawValue)
                }
            }
            .pickerStyle(.segmented)
            ZStack(alignment: .bottomTrailing) {
                DevMapView(
                    center: controller.mapCenter,
                    destination: controller.destination,
                    simulatedCoordinate: path.currentCoordinate ?? joystick.currentCoordinate,
                    simulatedBearing: simulatedBearing,
                    previewStart: previewStart,
                    mapSource: mapSource,
                    drawingPoints: drawing.points,
                    pathCoordinates: path.pathCoordinates,
                    alternatives: planner.alternatives,
                    selectedAlternativeIndex: planner.selectedIndex,
                    loopCandidate: controller.loopCandidate,
                    onTap: { controller.handleMapTap($0) }
                )
                .frame(height: 300)
                if joystick.isRunning {
                    JoystickPadView { vector in
                        joystick.updateVector(vector)
                    }
                    .frame(width: 150, height: 150)
                    .padding(8)
                }
            }
            if let destination = controller.destination {
                Text("目的地：\(destination.name)（\(destination.subtitle)）")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                Text("點按地圖選擇目的地；手繪模式下點按會追加點位。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    var ddiSection: some View {
        Section(header: Text("開發者映像（DDI 15.8）")) {
            Text(controller.ddiStatus).font(.footnote)
            Button {
                controller.ensureMounted()
            } label: {
                HStack {
                    if controller.isMounting { ProgressView() }
                    Text("檢查並掛載 DDI")
                }
            }
            .disabled(controller.isMounting)
            Button("恢復真實位置", role: .destructive) {
                controller.clearLocation()
            }
        }
    }

    var fixedSection: some View {
        Section(header: Text("固定位置")) {
            HStack {
                Text("緯度")
                Spacer()
                TextField("latitude", text: $controller.fixedLatitudeText)
                    .multilineTextAlignment(.trailing)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .keyboardType(.numbersAndPunctuation)
                    .frame(width: 140)
            }
            HStack {
                Text("經度")
                Spacer()
                TextField("longitude", text: $controller.fixedLongitudeText)
                    .multilineTextAlignment(.trailing)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .keyboardType(.numbersAndPunctuation)
                    .frame(width: 140)
            }
            Button("下發固定位置") { controller.setFixedFromText() }
            Text(controller.fixedStatus).font(.footnote).foregroundColor(.secondary)
            if let error = controller.lastDispatchError {
                Text(error).font(.footnote).foregroundColor(.red)
            }
        }
    }
}

private extension DevRouteView {
    var movementSection: some View {
        Section(header: Text("移動方式與速度（路線／搖桿共用）")) {
            Picker("移動方式", selection: $path.mode) {
                ForEach(MovementMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Picker("速度", selection: $path.speed) {
                ForEach(path.mode.speeds) { speed in
                    Text(speed.detailText).tag(speed)
                }
                if path.speed.isCustom {
                    Text(path.speed.detailText).tag(path.speed)
                }
            }

            // 配速／速度膠囊：模擬前與模擬中都可開啟自由配速面板。
            Button {
                showingPacePanel = true
            } label: {
                HStack {
                    Image(systemName: "speedometer")
                    Text(speedCapsuleText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Toggle("自訂速度", isOn: $useCustomSpeed)
                .onChange(of: useCustomSpeed) { enabled in
                    if enabled {
                        path.speed = MovementMode.customSpeed(kmh: customKmh)
                    } else if path.speed.isCustom {
                        path.speed = path.mode.defaultSpeed
                    }
                }
            if useCustomSpeed {
                HStack {
                    Text("自訂")
                    Slider(
                        value: $customKmh,
                        in: path.mode.customSpeedRange,
                        step: path.mode.customSpeedStep
                    )
                    .onChange(of: customKmh) { newValue in
                        if useCustomSpeed {
                            path.speed = MovementMode.customSpeed(kmh: newValue)
                        }
                    }
                    Text(String(format: "%.1f km/h", customKmh))
                        .font(.footnote)
                        .frame(width: 76, alignment: .trailing)
                }
            }
        }
    }

    /// 速度膠囊文案：步行／跑步以配速呈現，其餘以 km/h。
    private var speedCapsuleText: String {
        if path.mode == .walking || path.mode == .running {
            let pace = PaceFormat.secondsPerKilometre(forMetresPerSecond: path.speed.metresPerSecond)
            return "配速 \(PaceFormat.text(secondsPerKilometre: pace)) · \(String(format: "%.1f", path.speed.kilometresPerHour)) km/h"
        }
        return "速度 \(String(format: "%.1f", path.speed.kilometresPerHour)) km/h"
    }

    var routeSection: some View {
        Section(header: Text("路線模擬")) {
            if !controller.routePresets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(controller.routePresets) { preset in
                            Button {
                                controller.applyPreset(preset)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.footnote)
                                        .fontWeight(.medium)
                                    Text(preset.summaryText)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.secondary.opacity(0.12))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("刪除預設", role: .destructive) {
                                    controller.deletePreset(preset)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("點預設一鍵切換整條路線（目的地、方式、配速、往返）；長按可刪除。右上角書籤鈕儲存目前路線。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Button {
                controller.planRoute()
            } label: {
                HStack {
                    if planner.isLoading { ProgressView() }
                    Text("規劃路線")
                }
            }
            .disabled(controller.destination == nil || planner.isLoading)

            if let error = planner.errorMessage {
                Text(error).font(.footnote).foregroundColor(.red)
            }

            if planner.hasAlternatives {
                ForEach(Array(planner.alternatives.enumerated()), id: \.offset) { index, alternative in
                    Button {
                        controller.selectAlternative(index)
                    } label: {
                        HStack {
                            Text(alternative.badge ?? "方案 \(index + 1)")
                            Spacer()
                            Text(String(format: "%.2f 公里 · %.0f 分鐘",
                                        alternative.distance / 1_000,
                                        alternative.duration(at: path.speed) / 60))
                            if index == planner.selectedIndex {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Picker("往返", selection: $path.lapPlan) {
                ForEach(RouteLapPlan.allCases) { plan in
                    Text(plan.title).tag(plan)
                }
            }

            if path.hasUsablePath {
                Text("路徑：\(path.pathSourceTitle ?? path.mode.routeTitle) · \(String(format: "%.2f", path.totalDistance / 1_000)) 公里")
                    .font(.footnote)
                ProgressView(value: path.progress)
                Text("已走 \(String(format: "%.2f", path.distanceTravelled / 1_000)) 公里 · 剩餘約 \(Int((path.remainingDuration / 60).rounded())) 分鐘")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                if let lapText = path.lapProgressText {
                    Text(lapText).font(.footnote).foregroundColor(.secondary)
                }
            }
            Text(phaseText).font(.footnote).foregroundColor(.secondary)

            HStack {
                Button("開始") { controller.startMovement() }
                    .disabled(!path.hasUsablePath || path.locksDestination)
                Spacer()
                Button(path.phase == .paused ? "繼續" : "暫停") { controller.togglePause() }
                    .disabled(!(path.phase == .moving || path.phase == .paused))
                Spacer()
                Button("停止", role: .destructive) { controller.stopMovement() }
                    .disabled(!path.locksDestination)
            }
        }
    }

    var phaseText: String {
        switch path.phase {
        case .idle: return "狀態：待命"
        case .preparing: return "狀態：準備下發起點"
        case .moving: return "狀態：移動中"
        case .paused: return "狀態：已暫停"
        case .arrived: return "狀態：已到達"
        case .stopping: return "狀態：停止中"
        case .failed(let message): return "狀態：失敗——\(message)"
        }
    }
}

private extension DevRouteView {
    var loopSection: some View {
        Section(header: Text("跑步環線")) {
            Stepper(
                value: $controller.loopKilometres,
                in: 1...50,
                step: 0.5
            ) {
                Text("目標距離：\(String(format: "%.1f", controller.loopKilometres)) 公里")
            }
            .onChange(of: controller.loopKilometres) { _ in
                controller.scheduleLoopReplan()
            }
            Picker("常用距離", selection: $controller.loopKilometres) {
                ForEach(controller.loopPresets, id: \.self) { preset in
                    Text(presetLabel(preset)).tag(preset)
                }
            }
            HStack {
                Button {
                    controller.planLoop(resetVariant: true)
                } label: {
                    HStack {
                        if controller.isLoopPlanning { ProgressView() }
                        Text("規劃環線")
                    }
                }
                .disabled(controller.isLoopPlanning)
                Spacer()
                Button("換一條") { controller.planAnotherLoop() }
                    .disabled(controller.isLoopPlanning || controller.loopCandidate == nil)
            }
            if let info = controller.loopCandidateInfo {
                Text(info).font(.footnote)
            }
            Text(controller.loopStatus).font(.footnote).foregroundColor(.secondary)
        }
    }

    func presetLabel(_ value: Double) -> String {
        if value == 21.1 { return "半馬 21.1 公里" }
        if value == 42.2 { return "全馬 42.2 公里" }
        return String(format: "%.0f 公里", value)
    }

    var joystickSection: some View {
        Section(header: Text("搖桿")) {
            Text(joystick.isRunning
                 ? "搖桿進行中：在地圖右下角拖動搖桿盤；放開即停在原地，停止才恢復真實位置。"
                 : "開始後搖桿盤會浮在地圖右下角。")
                .font(.footnote)
                .foregroundColor(.secondary)
            if joystick.isRunning {
                Text("方向刻度：\(joystick.vector.compassIndex) · 出力 \(String(format: "%.2f", joystick.vector.magnitude))")
                    .font(.footnote)
            }
            HStack {
                Button("開始搖桿") { controller.startJoystick() }
                    .disabled(joystick.isRunning)
                Spacer()
                Button("停止搖桿", role: .destructive) { controller.stopJoystick() }
                    .disabled(!joystick.isRunning)
            }
        }
    }

    var drawingSection: some View {
        Section(header: Text("手繪路徑")) {
            Text("已繪 \(drawing.pointCount) 點 · \(drawing.distanceText) · \(drawing.segmentCount) 段\(drawing.closedLoop ? " · 已閉合繞圈" : "")")
                .font(.footnote)
            Text("起點為綠色點、目前終點為藍色點。畫一段後可平移／縮放地圖再「分段」續接；點按到起點 25 米內會自動閉合繞圈。")
                .font(.caption)
                .foregroundColor(.secondary)
            HStack {
                Button("開始手繪") { controller.beginDrawing() }
                    .disabled(drawing.isDrawing)
                Spacer()
                Button("續畫") { controller.resumeDrawing() }
                    .disabled(!drawing.canResume)
            }
            HStack {
                Button("分段") { drawing.startNewSegment() }
                    .disabled(!drawing.isDrawing || drawing.pointCount == 0 || drawing.closedLoop)
                Spacer()
                Button("撤銷一段") { drawing.undoSegment() }
                    .disabled(!drawing.canUndoSegment)
                Spacer()
                Button("撤銷一點") { drawing.removeLast() }
                    .disabled(!drawing.isDrawing || drawing.pointCount == 0)
            }
            HStack {
                Button("完成手繪") { controller.finishDrawing() }
                    .disabled(!drawing.canFinish)
                Spacer()
                Button("取消", role: .destructive) { controller.cancelDrawing() }
                    .disabled(!drawing.isDrawing && drawing.pointCount == 0)
            }
        }
    }

    var gpxSection: some View {
        Section(header: Text("GPX")) {
            Button("匯入 GPX 檔案") { importingGPX = true }
            Text(controller.gpxStatus).font(.footnote).foregroundColor(.secondary)
            Text("也可以在「檔案」中以 CarkitProbe 開啟 .gpx（分享導入）。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    var jitterSection: some View {
        Section(header: Text("位置擾動")) {
            Picker("擾動半徑", selection: $controller.jitterRadius) {
                ForEach(LocationJitter.availableRadii, id: \.self) { radius in
                    Text(LocationJitter.title(forRadius: radius)).tag(radius)
                }
            }
            .pickerStyle(.segmented)
            Text("擾動在下發前於 GCJ-02 座標上疊加，預設關閉。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}

/// 儲存路線預設的表單（標題列書籤鈕開啟）：名稱預填目的地名，
/// 存的是按下儲存這一刻的目的地、方式、速度與往返配置。
struct PresetSaveView: View {
    @ObservedObject var controller: DevRouteController
    @Environment(\.presentationMode) private var presentationMode
    @State private var name = ""
    @State private var failed = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("預設名稱")) {
                    TextField("名稱", text: $name)
                }
                if let destination = controller.destination {
                    Section(header: Text("將儲存的配置")) {
                        Text("目的地：\(destination.name)")
                            .font(.footnote)
                        Text("方式：\(controller.pathSim.mode.title) · 速度 \(String(format: "%.1f", controller.pathSim.speed.kilometresPerHour)) km/h · \(controller.pathSim.lapPlan.title)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text("尚未選擇目的地，無法儲存預設。")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
                if failed {
                    Text("儲存失敗：沒有目的地。")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
            .navigationTitle("儲存路線預設")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        if controller.saveCurrentPreset(name: name) {
                            presentationMode.wrappedValue.dismiss()
                        } else {
                            failed = true
                        }
                    }
                    .disabled(controller.destination == nil)
                }
            }
            .onAppear {
                if name.isEmpty {
                    name = controller.destination?.name ?? ""
                }
            }
        }
    }
}
