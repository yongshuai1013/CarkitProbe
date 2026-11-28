import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var log = ProbeLog()
    @State private var pairing: PairingRecord?
    @State private var pairingStatus = "尚未匯入配對檔"
    @State private var host = "127.0.0.1"
    @State private var running = false
    @State private var verdict = ""
    @State private var lastResponse = ""
    @State private var importing = false
    @State private var sharing = false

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
        .onAppear(perform: loadSavedPairing)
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
        } catch {
            log.append("配對檔匯入失敗：\(error)")
            pairingStatus = "匯入失敗：\(error)"
        }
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
