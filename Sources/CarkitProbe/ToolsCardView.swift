import SwiftUI

/// 工具卡（介面批）：前置說明、配對檔匯入、StartService 探測、
/// 地點／設定入口、日誌——原主畫面各區搬進底部卡片，接線照舊。
struct ToolsCardView: View {
    @ObservedObject var log: ProbeLog
    var pairingStatus: String
    var tunnelSource: String
    @Binding var host: String
    var pairingAvailable: Bool
    var running: Bool
    var verdict: String
    var lastResponse: String
    var onImport: () -> Void
    var onRunProbe: () -> Void
    var onOpenPlaces: () -> Void
    var onOpenSettings: () -> Void
    var onShareLog: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                CardSection(title: "前置") {
                    Text(tunnelSource == "proxyApp"
                        ? "1. 確認代理應用已連接（回環隧道由它提供，不要斷開）\n2. 匯入本裝置的配對檔（.plist）\n3. 按下探測"
                        : "1. 先開啟 LocalDevVPN（回環）\n2. 匯入本裝置的配對檔（.plist）\n3. 按下探測")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                CardSection(title: "配對檔") {
                    Text(pairingStatus).font(.footnote)
                    Button("匯入配對檔") { onImport() }
                }

                CardSection(title: "探測") {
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
                        onRunProbe()
                    } label: {
                        HStack {
                            if running { ProgressView() }
                            Text("探測 StartService (carkit)")
                        }
                    }
                    .disabled(running || !pairingAvailable)
                    if !verdict.isEmpty {
                        Text(verdict).font(.headline)
                    }
                }

                if !lastResponse.isEmpty {
                    CardSection(title: "StartService 回應原文") {
                        Text(lastResponse)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                CardSection(title: "入口") {
                    Button("開啟地點（搜尋／收藏／地球／天氣）") { onOpenPlaces() }
                    Button("開啟設定") { onOpenSettings() }
                }

                CardSection(title: "日誌") {
                    HStack {
                        Button("匯出日誌") { onShareLog() }
                        Spacer()
                        Button("清除", role: .destructive) { log.clear() }
                    }
                    Text(log.text.isEmpty ? "（尚無日誌）" : log.text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .padding(12)
        }
    }
}
