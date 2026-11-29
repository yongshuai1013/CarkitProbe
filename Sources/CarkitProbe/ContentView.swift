import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var log: ProbeLog
    @StateObject private var accessory: AccessorySessionController
    @StateObject private var dev: DevRouteController
    @State private var pairing: PairingRecord?
    @State private var pairingStatus = "尚未匯入配對檔"
    @State private var host = "127.0.0.1"
    @State private var running = false
    @State private var verdict = ""
    @State private var lastResponse = ""
    @State private var importing = false
    @State private var sharing = false
    @State private var latitudeText = "25.0478"
    @State private var longitudeText = "121.5170"

    init() {
        let log = ProbeLog()
        _log = StateObject(wrappedValue: log)
        _accessory = StateObject(wrappedValue: AccessorySessionController(log: { log.append($0) }))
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
                    Text("1. 先開啟 LocalDevVPN（回環）\n2. 匯入本裝置的配對檔（.plist）\n3. 按下探測")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("配對檔")) {
                    Text(pairingStatus).font(.footnote)
                    Button("匯入配對檔") { importing = true }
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
                }

                Section(header: Text("開發者路（清單 2）")) {
                    NavigationLink("開啟開發者路（DDI＋模擬位置）") {
                        DevRouteView(controller: dev)
                    }
                    Text("經典 lockdown＋DDI 掛載＋模擬位置下發；含路線、環線、搖桿、手繪、GPX 與擾動。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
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
        }
        .onChange(of: host) { _ in syncDevContext() }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "gpx" {
                dev.importGPX(url: url)
            }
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
