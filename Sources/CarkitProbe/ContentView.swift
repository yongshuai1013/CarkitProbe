import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var log: ProbeLog
    @StateObject private var accessory: AccessorySessionController
    @StateObject private var virtualProbe: VirtualEntryProbeController
    @StateObject private var dev: DevRouteController
    @StateObject private var places = PlaceStore()
    @State private var pairing: PairingRecord?
    @State private var pairingStatus = "尚未匯入配對檔"
    /// 連線目標即清單 5 的隧道對端地址（同一 UserDefaults key，設定頁改動即時同步）。
    @AppStorage("tunnelPeerAddress") private var host = "10.7.0.1"
    @AppStorage("tunnelSource") private var tunnelSource = "localDevVPN"
    @State private var running = false
    @State private var verdict = ""
    @State private var lastResponse = ""
    @State private var importing = false
    @State private var sharing = false
    @State private var latitudeText = "25.0478"
    @State private var longitudeText = "121.5170"
    @State private var recoveryRecord: SessionRecoveryRecord?
    @State private var externalMessage: String?
    @State private var showingPlaces = false

    init() {
        let log = ProbeLog()
        _log = StateObject(wrappedValue: log)
        _accessory = StateObject(wrappedValue: AccessorySessionController(log: { log.append($0) }))
        _virtualProbe = StateObject(wrappedValue: VirtualEntryProbeController(log: { log.append($0) }))
        _dev = StateObject(wrappedValue: DevRouteController(log: { log.append($0) }))
    }

    private var savedPairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairing.plist")
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("前置")) {
                    Text(tunnelSource == "proxyApp"
                        ? "1. 確認代理應用已連接（回環隧道由它提供，不要斷開）\n2. 匯入本裝置的配對檔（.plist）\n3. 按下探測"
                        : "1. 先開啟 LocalDevVPN（回環）\n2. 匯入本裝置的配對檔（.plist）\n3. 按下探測")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("配對檔")) {
                    Text(pairingStatus).font(.footnote)
                    Button("匯入配對檔") { importing = true }
                }

                if let record = recoveryRecord {
                    Section(header: Text("未結束的模擬（中斷恢復）")) {
                        Text(record.summaryText)
                            .font(.footnote)
                        Text("上次模擬沒有乾淨結束（App 被關閉或中斷）。裝置端的模擬位置可能還鎖存著。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("繼續上次模擬") { resumeRecovery() }
                        Button("丟棄紀錄", role: .destructive) {
                            SessionRecoveryStore.clear()
                            recoveryRecord = nil
                        }
                    }
                }

                if let externalMessage {
                    Section(header: Text("外部呼叫")) {
                        Text(externalMessage)
                            .font(.footnote)
                    }
                }

                Section(header: Text("探測")) {
                    HStack {
                        Text("lockdownd")
                        Spacer()
                        TextField("host", text: $host)
                            .multilineTextAlignment(.trailing)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .frame(width: 130)
                        Text(":62078").foregroundColor(.secondary)
                    }
                    Button {
                        runProbe()
                    } label: {
                        HStack {
                            if running { ProgressView() }
                            Text("探測 StartService (carkit)")
                        }
                    }
                    .disabled(running || pairing == nil)
                    if !verdict.isEmpty {
                        Text(verdict).font(.headline)
                    }
                }

                Section(header: Text("外設定位（固定位置下發）")) {
                    Text("MFi 憑據：\(accessory.signerStatus)")
                        .font(.footnote)
                    Button("重新檢查憑據槽") { accessory.refreshSignerStatus() }
                    HStack {
                        Text("緯度")
                        Spacer()
                        TextField("latitude", text: $latitudeText)
                            .multilineTextAlignment(.trailing)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .keyboardType(.numbersAndPunctuation)
                            .frame(width: 130)
                    }
                    HStack {
                        Text("經度")
                        Spacer()
                        TextField("longitude", text: $longitudeText)
                            .multilineTextAlignment(.trailing)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .keyboardType(.numbersAndPunctuation)
                            .frame(width: 130)
                    }
                    Button("開始下發固定位置") { startAccessory() }
                        .disabled(accessory.isRunning || pairing == nil)
                    Button("停止下發", role: .destructive) { accessory.stop() }
                        .disabled(!accessory.isRunning)
                    Text(accessoryStatusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if let err = accessory.snapshot.lastError {
                        Text(err).font(.footnote).foregroundColor(.red)
                    }
                    Toggle("導航級定位", isOn: $accessory.navigationGradeEnabled)
                    Text("僅外設路。開啟後系統更願意採用模擬位置，但更耗電。下次開始模擬時生效。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("虛擬外設入口探針（CoreAccessories）")) {
                    Text("查 iOS 15 上有沒有不配對方案用的 CoreAccessories 虛擬外設入口（ACCTransportClient）。只探入口：框架／類別／方法／試建一次會話，建完即拆，不常駐。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("探測虛擬外設入口") { virtualProbe.run() }
                        .disabled(virtualProbe.running)
                    if virtualProbe.running {
                        ProgressView()
                    }
                    ForEach(Array(virtualProbe.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.footnote)
                    }
                    if !virtualProbe.verdict.isEmpty {
                        Text(virtualProbe.verdict).font(.headline)
                    }
                }

                Section(header: Text("開發者路（清單 2）")) {
                    NavigationLink("開啟開發者路（DDI＋模擬位置）") {
                        DevRouteView(controller: dev)
                    }
                    Text("經典 lockdown＋DDI 掛載＋模擬位置下發；含路線、環線、搖桿、手繪、GPX 與擾動。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("地點（清單 3）")) {
                    NavigationLink("搜尋／收藏／歷史／地球／天氣") {
                        PlacesView(
                            store: places,
                            anchor: dev.mapCenter,
                            currentSimulated: currentSimulatedTarget,
                            onApply: applyTarget
                        )
                    }
                    Text("套用地點會同步到開發者路目的地與外設路座標欄，並記入歷史。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("設定（清單 5）")) {
                    NavigationLink("隧道／搜尋端點／配對導出／支援範圍") {
                        AppSettingsView()
                    }
                }

                if !lastResponse.isEmpty {
                    Section(header: Text("StartService 回應原文")) {
                        Text(lastResponse)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                Section(header: Text("日誌")) {
                    HStack {
                        Button("匯出日誌") { sharing = true }
                        Spacer()
                        Button("清除", role: .destructive) { log.clear() }
                    }
                    Text(log.text.isEmpty ? "（尚無日誌）" : log.text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("CarkitProbe")
        }
        .navigationViewStyle(.stack)
        .onAppear {
            loadSavedPairing()
            syncDevContext()
            if recoveryRecord == nil {
                recoveryRecord = SessionRecoveryStore.record
            }
            ExternalEntry.donateRestoreShortcut()
            ExternalEntry.donateStatusShortcut()
        }
        .onChange(of: host) { _ in syncDevContext() }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "gpx" {
                dev.importGPX(url: url)
                return
            }
            if url.isFileURL { return }
            handleExternalURL(url)
        }
        .onContinueUserActivity(ExternalEntry.Activity.restore) { _ in
            accessory.stop()
            dev.clearLocation()
            externalMessage = "已恢復真實位置（快捷指令）"
            log.append("快捷指令：restore——已停止模擬並恢復真實位置")
        }
        .onContinueUserActivity(ExternalEntry.Activity.status) { _ in
            externalMessage = statusSummaryText
        }
        .onContinueUserActivity(ExternalEntry.Activity.simulate) { activity in
            if let lat = activity.userInfo?["latitude"] as? Double,
               let lon = activity.userInfo?["longitude"] as? Double {
                let name = activity.userInfo?["name"] as? String ?? "捷徑位置"
                beginExternalSession(at: LocationTarget(
                    name: name,
                    subtitle: "快捷指令",
                    latitude: lat,
                    longitude: lon
                ))
            }
        }
        .sheet(isPresented: $showingPlaces) {
            NavigationView {
                PlacesView(
                    store: places,
                    anchor: dev.mapCenter,
                    currentSimulated: currentSimulatedTarget,
                    onApply: applyTarget
                )
            }
            .navigationViewStyle(.stack)
        }
        .sheet(isPresented: $importing) {
            DocumentPicker(
                onPick: { url in
                    importing = false
                    handlePicked(url)
                },
                onCancel: {
                    importing = false
                },
                allowedContentTypes: [.item]
            )
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [log.logFileURL])
        }
    }

    private func loadSavedPairing() {
        guard pairing == nil,
              let data = try? Data(contentsOf: savedPairingURL),
              let record = try? PairingRecord(data: data) else { return }
        pairing = record
        pairingStatus = "已載入先前匯入的配對檔（HostID \(String(record.hostID.prefix(8)))…）"
    }

    private func handlePicked(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let record = try PairingRecord(data: data)
            try data.write(to: savedPairingURL, options: .atomic)
            pairing = record
            pairingStatus = "已匯入（HostID \(String(record.hostID.prefix(8)))…）"
            log.append("配對檔匯入成功並解析完成（欄位齊全）")
            syncDevContext()
        } catch {
            log.append("配對檔匯入失敗：\(error)")
            pairingStatus = "匯入失敗：\(error)"
        }
    }

    private func syncDevContext() {
        dev.updateContext(host: host, pairingData: try? Data(contentsOf: savedPairingURL))
    }

    // MARK: - 清單 3 套用地點

    private var currentSimulatedTarget: LocationTarget? {
        if let coordinate = dev.pathSim.currentCoordinate {
            return LocationTarget(
                name: "目前模擬位置",
                subtitle: "開發者路",
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
        }
        return nil
    }

    /// 套用一個地點（搜尋／收藏／歷史／地球／連結解析共用）：
    /// 記入歷史、設為開發者路目的地、外設欄位同步成裝置座標（WGS-84）。
    private func applyTarget(_ target: LocationTarget) {
        places.addToHistory(target)
        dev.applyExternalTarget(target)
        let wgs = CoordinateTransform.gcj02ToWGS84(lat: target.latitude, lon: target.longitude)
        latitudeText = String(format: "%.6f", wgs.latitude)
        longitudeText = String(format: "%.6f", wgs.longitude)
        ExternalEntry.donateSimulateShortcut(for: target)
        log.append("已套用地點「\(target.name)」：App 內 \(target.latitude), \(target.longitude)（GCJ-02）")
    }

    // MARK: - 清單 4 中斷恢復

    private func resumeRecovery() {
        guard let record = recoveryRecord else { return }
        recoveryRecord = nil
        switch record.kind {
        case .accessoryFixed:
            guard let data = try? Data(contentsOf: savedPairingURL) else {
                externalMessage = "恢復失敗：讀不到已匯入的配對檔。"
                return
            }
            let location = record.lastReportedLocation
            accessory.start(
                host: host,
                pairingData: data,
                latitude: location.latitude,
                longitude: location.longitude
            )
            log.append("中斷恢復：外設路固定位置續跑 \(location.latitude), \(location.longitude)")
        case .devFixed:
            dev.setFixed(record.lastReportedLocation.coordinate)
            log.append("中斷恢復：開發者路固定位置續跑")
        case .devRoute:
            dev.resumeRoute(record: record)
        }
    }

    // MARK: - 清單 4 外部入口（URL Scheme／快捷指令）

    private var statusSummaryText: String {
        let accessoryText = accessory.isRunning
            ? "外設路：下發中（已送 \(accessory.snapshot.packetsAcknowledged) 包）"
            : "外設路：未在模擬"
        return accessoryText + "；" + dev.statusSummary
    }

    private func handleExternalURL(_ url: URL) {
        guard url.scheme?.lowercased() == ExternalEntry.scheme else { return }
        switch url.host?.lowercased() {
        case "simulate":
            handleSimulateURL(url)
        case "restore":
            accessory.stop()
            dev.clearLocation()
            externalMessage = "已恢復真實位置（外部呼叫）"
            log.append("外部呼叫：restore——已停止模擬並恢復真實位置")
        case "favourites", "favorites":
            externalMessage = nil
            showingPlaces = true
        case "status":
            externalMessage = statusSummaryText
        default:
            break
        }
    }

    private func handleSimulateURL(_ url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        externalMessage = nil

        // 按收藏名定位：快捷指令把名字寫在自己的選單裡再發過來。
        if let requested = ExternalEntry.queryValue(["favourite", "favorite", "fav"], in: items)
            ?? ExternalEntry.favouriteName(inRawURL: url) {
            switch places.matchFavourite(named: requested) {
            case .found(let target):
                beginExternalSession(at: target)
            case .notFound(let message):
                externalMessage = message
            }
            return
        }

        if let target = ExternalEntry.locationTarget(from: items) {
            beginExternalSession(at: target)
            return
        }

        let candidates = ["url", "link", "text", "q", "address"]
        let parameterText = candidates
            .compactMap { name in items.first(where: { $0.name.lowercased() == name })?.value }
            .first(where: { !$0.isEmpty })

        guard let text = parameterText else {
            // 兜底：參數丟失時直接在整個地址裡找座標。
            let decoded = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            if let hit = MapLinkParser.extractCoordinate(from: decoded) {
                beginExternalSession(at: PlaceTargetConversion.target(
                    name: hit.name ?? "指定位置",
                    subtitle: "URL 呼叫",
                    latitude: hit.latitude,
                    longitude: hit.longitude,
                    datum: hit.datum
                ))
            } else {
                externalMessage = "連結裡沒有可用的座標。"
            }
            return
        }

        Task {
            if let hit = await MapLinkParser.parse(text) {
                await MainActor.run {
                    beginExternalSession(at: PlaceTargetConversion.target(
                        name: hit.name ?? "指定位置",
                        subtitle: "URL 呼叫",
                        latitude: hit.latitude,
                        longitude: hit.longitude,
                        datum: hit.datum
                    ))
                }
            } else {
                await MainActor.run {
                    externalMessage = "無法從這段內容識別座標。支持蘋果地圖與高德的分享連結，或直接給出「緯度,經度」。"
                }
            }
        }
    }

    /// 外部呼叫開始模擬：套用目標並走開發者路固定下發（wloc 配對方案的
    /// 15 等價路）。DDI 未掛載時下發器會如實回報失敗，不假裝。
    private func beginExternalSession(at target: LocationTarget) {
        applyTarget(target)
        dev.setFixed(target.coordinate)
        externalMessage = "已開始模擬：\(target.name)"
        log.append("外部呼叫：開始模擬於「\(target.name)」")
    }

    private var accessoryStatusText: String {
        let s = accessory.snapshot
        func mark(_ on: Bool) -> String { on ? "✓" : "…" }
        return "連線 \(mark(s.lockdownConnected))｜鏈路 \(mark(s.linkReady))｜識別 \(mark(s.identified))｜鑑權 \(mark(s.authenticated))｜已送 \(s.packetsAcknowledged) 包"
    }

    private func startAccessory() {
        guard let data = try? Data(contentsOf: savedPairingURL) else {
            log.append("外設會話未啟動：讀不到已匯入的配對檔")
            return
        }
        let lat = Double(latitudeText) ?? 25.0478
        let lon = Double(longitudeText) ?? 121.5170
        accessory.start(host: host, pairingData: data, latitude: lat, longitude: lon)
    }

    private func runProbe() {
        guard let pairing else { return }
        running = true
        verdict = ""
        lastResponse = ""
        log.append("=== 探測開始（目標 \(host):62078）===")
        let hostCopy = host
        let logRef = log
        Task.detached {
            let probe = LockdownProbe(log: { logRef.append($0) })
            let result = probe.run(host: hostCopy, port: 62078, pairing: pairing)
            await MainActor.run {
                verdict = result.verdictText
                lastResponse = result.rawResponse ?? ""
                running = false
                logRef.append("判定：\(result.verdictText)")
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    var onCancel: () -> Void
    var allowedContentTypes: [UTType] = [.data]

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
