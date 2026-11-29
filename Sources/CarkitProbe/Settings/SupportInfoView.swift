import SwiftUI

/// 清單 6 缺格專段：關於／支援範圍。
///
/// 逐項標明 iOS 15 無此設施的功能、它原本需要哪一版 iOS、本 App 的
/// 替代形或缺格狀態。不假裝：缺格就寫缺格，替代形寫清替代的是哪一段。
struct SupportInfoView: View {
    private struct GapItem: Identifiable {
        let id = UUID()
        let title: String
        let requires: String
        let status: String
    }

    private let gaps: [GapItem] = [
        GapItem(
            title: "Live Activity／靈動島（鎖屏常駐卡片）",
            requires: "iOS 16.1+",
            status: "缺格。替代形：App 內狀態列（連線／鏈路／識別／鑑權／已送包數）與完整日誌；停止模擬請回 App 操作。"
        ),
        GapItem(
            title: "Translation 框架（境外搜尋中文地名自動翻譯）",
            requires: "iOS 18+",
            status: "缺格。全球搜尋請直接輸入英文或拼音；國內搜尋（MapKit）不受影響。"
        ),
        GapItem(
            title: "無碼配對（系統提示確認，不輸入六位碼）",
            requires: "iOS 27",
            status: "不適用。替代形：經典配對——匯入裝置既有的配對檔 .plist，全程不需配對碼。"
        ),
        GapItem(
            title: "Remote Pairing（遠端配對＋RSD 隧道）",
            requires: "iOS 17+",
            status: "不適用。替代形：經典 lockdown 配對＋LocalDevVPN 回環，本 App 全部連線皆走此路，已真機證通。"
        ),
        GapItem(
            title: "CoreAccessories 虛擬外設（不配對方案的傳輸段）",
            requires: "iOS 16+",
            status: "替代形：傳輸段改走 lockdown 回環 StartService(com.apple.carkit.service)，上層 iAP2／鑑權／Location 棧與 wloc 共用同一套；已真機證通回 Port。"
        ),
        GapItem(
            title: "內置隧道（App 自帶 PacketTunnelProvider）",
            requires: "packet-tunnel entitlement（免費簽名不可用）",
            status: "缺格。替代形：隧道由 LocalDevVPN 或代理應用提供（見設定頁「隧道來源」），照 wloc 雙包形的標準版形。"
        ),
        GapItem(
            title: ".mobiledevicepairing 配對記錄格式",
            requires: "Remote Pairing（iOS 17+）",
            status: "不適用。經典配對的導出格式為 .plist 與剪貼板文本（見設定頁「配對記錄導出」）。"
        ),
        GapItem(
            title: "AppIntents 快捷指令框架",
            requires: "iOS 16+",
            status: "替代形：NSUserActivity 捐贈的捷徑（開始模擬／恢復真實位置／查詢狀態）＋ carkitprobe:// URL Scheme，快捷指令可直接呼叫。"
        ),
    ]

    var body: some View {
        List {
            Section(header: Text("關於")) {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("0.4.0")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Bundle ID")
                    Spacer()
                    Text("com.yongshuai.carkitprobe")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Text("本機定位模擬工具，僅用於你自己擁有並控制的設備。外設定位需自備 MFi 憑據（App 根目錄 certificate.p7b＋identity.pk8）；憑據槽為空時會話會如實停在鑑權步。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("使用導航、緊急呼叫、出行服務或位置共享前，請務必先恢復真實位置。")
                    .font(.footnote)
                    .foregroundColor(.orange)
            }

            Section(header: Text("iOS 15 支援範圍（缺格與替代形）")) {
                ForEach(gaps) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text("需要：\(item.requires)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(item.status)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(header: Text("授權")) {
                Text("本 App 以 AGPL-3.0 發布。外設棧與多項功能移植自 wloc（AGPL-3.0），其外設核心源自 Reloc（AGPL-3.0），NMEA 生成源自 accessory-location（GPL-3.0）；全文與出處見倉庫 LICENSE-AGPL-3.0.txt 與 NOTICE.md。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("關於／支援範圍")
        .navigationBarTitleDisplayMode(.inline)
    }
}
