import SwiftUI

/// 外設卡（介面批）：原主畫面「外設定位」區與「虛擬外設入口探針」區
/// 搬進底部卡片，控件與接線逐項照舊，只是呈現位置改變。
struct AccessoryCardView: View {
    @ObservedObject var accessory: AccessorySessionController
    @ObservedObject var virtualProbe: VirtualEntryProbeController
    var pairingAvailable: Bool
    @Binding var latitudeText: String
    @Binding var longitudeText: String
    var onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                CardSection(title: "外設定位（固定位置下發）") {
                    Text("MFi 憑據：\(accessory.signerStatus)")
                        .font(.footnote)
                    Button("重新檢查憑據槽") { accessory.refreshSignerStatus() }
                    Picker("傳輸方式", selection: $accessory.transport) {
                        Text("虛擬端點").tag(AccessoryTransport.virtual)
                        Text("lockdown 回環").tag(AccessoryTransport.lockdown)
                    }
                    .pickerStyle(.segmented)
                    .disabled(accessory.isRunning)
                    Text("虛擬端點不需 LocalDevVPN 與配對檔；lockdown 回環需先開 LocalDevVPN 並匯入配對檔。")
                        .font(.caption)
                        .foregroundColor(.secondary)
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
                    Button("開始下發固定位置") { onStart() }
                        .disabled(accessory.isRunning || (accessory.transport == .lockdown && !pairingAvailable))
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

                CardSection(title: "虛擬外設入口探針（CoreAccessories）") {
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
            }
            .padding(12)
        }
    }

    private var accessoryStatusText: String {
        let s = accessory.snapshot
        func mark(_ on: Bool) -> String { on ? "✓" : "…" }
        return "連線 \(mark(s.lockdownConnected))｜鏈路 \(mark(s.linkReady))｜識別 \(mark(s.identified))｜鑑權 \(mark(s.authenticated))｜已送 \(s.packetsAcknowledged) 包"
    }
}
