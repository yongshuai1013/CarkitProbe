import SwiftUI
import UIKit

/// 清單 5：隧道來源選擇、隧道地址可配置、配對記錄導出；
/// 附帶清單 3 的全球搜尋端點與清單 4 的後台維持／天氣開關（設定集中一頁）。
///
/// 隧道形狀照 wloc 1.0.5／1.0.6：發布分標準版與隧道版；內置隧道需要
/// packet-tunnel-provider 與 allow-vpn 兩個 entitlement，免費 Apple ID
/// 無法啟用、自簽會直接失敗。本 App 是標準版形：隧道由 LocalDevVPN
/// 或代理應用（Egern、ClashMi 類，把 10.7.0.1 配成回環地址）提供。
struct AppSettingsView: View {
    @AppStorage("tunnelSource") private var tunnelSource = "localDevVPN"
    @AppStorage("tunnelInterfaceAddress") private var interfaceAddress = "10.7.1.1"
    @AppStorage("tunnelPeerAddress") private var peerAddress = "10.7.0.1"
    @AppStorage(GlobalPlaceSearch.storageKey) private var searchEndpoint = ""
    @AppStorage("weather.enabled") private var weatherEnabled = true
    @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.system.rawValue
    @State private var keepAliveEnabled = BackgroundKeepAlive.shared.isEnabled

    @State private var peerInput = ""
    @State private var interfaceInput = ""
    @State private var addressError: String?
    @State private var endpointInput = ""
    @State private var sharingPairing = false
    @State private var sharingStashRules = false
    @State private var exportStatus = ""

    private var pairingFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairing.plist")
    }

    private var hasPairingFile: Bool {
        FileManager.default.fileExists(atPath: pairingFileURL.path)
    }

    var body: some View {
        Form {
            Section(header: Text("隧道來源")) {
                Picker("隧道來源", selection: $tunnelSource) {
                    Text("LocalDevVPN").tag("localDevVPN")
                    Text("代理應用").tag("proxyApp")
                }
                .pickerStyle(.segmented)
                Text(tunnelSourceNote)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("隧道地址")) {
                HStack {
                    Text("本端地址")
                    Spacer()
                    TextField("本端地址", text: $interfaceInput)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.numbersAndPunctuation)
                        .frame(width: 140)
                }
                HStack {
                    Text("對端地址")
                    Spacer()
                    TextField("對端地址", text: $peerInput)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.numbersAndPunctuation)
                        .frame(width: 140)
                }
                if let addressError {
                    Text(addressError)
                        .font(.caption)
                        .foregroundColor(.red)
                }
                HStack {
                    Button("保存地址") { saveAddresses() }
                    Spacer()
                    Button("恢復預設", role: .destructive) {
                        interfaceInput = "10.7.1.1"
                        peerInput = "10.7.0.1"
                        saveAddresses()
                    }
                }
                Text("兩端預設與 LocalDevVPN 一致（10.7.1.1／10.7.0.1）。對端地址即主畫面的 lockdownd 連線目標；改動即時同步到主畫面欄位。本端地址是隧道介面在 LocalDevVPN／代理應用那側的地址，本 App 不自帶隧道，此欄供對照與讓路時填寫。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("內置隧道")) {
                Text("本版沒有內置隧道。內置隧道需要 packet-tunnel 與 allow-vpn entitlement，免費簽名無法啟用（照 wloc 雙包形的標準版形）。請以 LocalDevVPN 或代理應用提供回環隧道。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("全球搜尋")) {
                TextField("Worker 端點（留空用預設）", text: $endpointInput)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .keyboardType(.URL)
                HStack {
                    Button("保存端點") {
                        searchEndpoint = endpointInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    Spacer()
                    Button("恢復預設") {
                        endpointInput = ""
                        searchEndpoint = ""
                    }
                }
                Text("全球搜尋經 Worker 中轉 OpenStreetMap。內置服務撞到頻率上限時，可填入自己部署的 Worker 地址切換。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("介面語言")) {
                Picker("語言", selection: $appLanguageRaw) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                Text("阿拉伯語會切換為由右至左版面，其餘語言為由左至右；切換即時生效，涵蓋主要界面文字。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("顯示與維持")) {
                Toggle("天氣角標", isOn: $weatherEnabled)
                Toggle("後台維持（靜音音訊）", isOn: $keepAliveEnabled)
                    .onChange(of: keepAliveEnabled) { newValue in
                        BackgroundKeepAlive.shared.isEnabled = newValue
                    }
                Text("後台維持預設開啟：模擬進行中切到其他 App 時，以靜音音訊保持運行。關閉後模擬會在數十秒內停止。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("配對記錄導出")) {
                Button("匯出配對記錄（.plist 檔案）") {
                    sharingPairing = true
                }
                .disabled(!hasPairingFile)
                Button("複製配對記錄為文本") {
                    copyPairingAsText()
                }
                .disabled(!hasPairingFile)
                if !exportStatus.isEmpty {
                    Text(exportStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text("重裝或重簽後把 .plist 導回即可，不必重新配對。.mobiledevicepairing 是 Remote Pairing（iOS 17+）的格式，iOS 15 經典配對不適用、不提供該格式。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Stash 防回彈規則")) {
                Text("以 Stash 等代理應用提供隧道時，若模擬位置會回彈（跳回真實位置），把隨附規則貼到 Stash 規則清單最前面，讓隧道對端與回環恆直連。規則是模板（對端／本端地址照你的設定對應修改），不要整份取代現有配置。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Button("分享 Stash 防回彈規則檔") {
                    sharingStashRules = true
                }
                .disabled(stashRuleURL == nil)
            }

            Section {
                NavigationLink("關於／支援範圍（iOS 15 缺格清單）") {
                    SupportInfoView()
                }
            }
        }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            peerInput = peerAddress
            interfaceInput = interfaceAddress
            endpointInput = searchEndpoint
            keepAliveEnabled = BackgroundKeepAlive.shared.isEnabled
        }
        .sheet(isPresented: $sharingPairing) {
            ShareSheet(items: [pairingFileURL])
        }
        .sheet(isPresented: $sharingStashRules) {
            if let stashRuleURL {
                ShareSheet(items: [stashRuleURL])
            }
        }
    }

    private var stashRuleURL: URL? {
        Bundle.main.url(forResource: "stash-anti-rebound", withExtension: "txt")
    }

    private var tunnelSourceNote: String {
        switch tunnelSource {
        case "proxyApp":
            return "由 Egern、ClashMi 等代理應用提供隧道（它們把對端地址配成回環即可，常駐運行、無需被喚起）。此時不要斷開代理——隧道正是它提供的。"
        default:
            return "由 LocalDevVPN 提供回環隧道：開始模擬前先開啟 LocalDevVPN 並連接。其他 VPN 佔用時先斷開，iOS 同時只允許一條 VPN 生效。"
        }
    }

    private func saveAddresses() {
        let interfaceTrimmed = interfaceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let peerTrimmed = peerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidIPv4(interfaceTrimmed), Self.isValidIPv4(peerTrimmed) else {
            addressError = "地址格式不正確（需為 IPv4，如 10.7.0.1）。"
            return
        }
        addressError = nil
        interfaceAddress = interfaceTrimmed
        peerAddress = peerTrimmed
    }

    private func copyPairingAsText() {
        do {
            let data = try Data(contentsOf: pairingFileURL)
            guard let text = String(data: data, encoding: .utf8) else {
                exportStatus = "配對記錄不是 UTF-8 文本，無法複製為文本。"
                return
            }
            UIPasteboard.general.string = text
            exportStatus = "已複製配對記錄文本到剪貼板。"
        } catch {
            exportStatus = "讀取配對記錄失敗：\(error.localizedDescription)"
        }
    }

    private static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let number = Int(part), (0...255).contains(number) else { return false }
            return String(number) == part || part == "0"
        }
    }
}
