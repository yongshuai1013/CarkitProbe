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
            status: "不適用。替代形：經典 lockdown 配對＋LocalDevVPN 回環（開發者路與外設 lockdown 路，已真機證通）；外設路另有 CoreAccessories 虛擬端點可選（免隧道、免配對檔）。"
        ),
        GapItem(
            title: "CoreAccessories 虛擬外設（不配對方案的傳輸段）",
            requires: "公開下限 iOS 16+",
            status: "已接（0.7.0 起）：探針實測 iOS 15.8.8 上入口在——ACCTransportClient 全套可用、會話建立／publish／資料來回皆通；外設路預設走虛擬端點（免隧道、免配對檔），lockdown 回環保留為另一路可選。上層 iAP2／鑑權／Location 棧兩路共用。"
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
                    Text("0.5.0")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Bundle ID")
                    Spacer()
                    Text("com.yongshuai.carkitprobe")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Text("本機定位模擬工具，僅用於你自己擁有並控制的設備。外設定位需自備 MFi 憑據（App 根目錄或 MFi/ 子資料夾內的 certificate.p7b＋identity.pk8，兩處皆認）；憑據槽為空時會話會如實停在鑑權步。")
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

            Section(header: Text("增補批（Reloc 1.6.x 對齊）")) {
                Text("自繪瓦片地圖（OSM／ArcGIS／衛星）＋方向箭頭：地圖來源可在開發者路切換；模擬、搖桿與起跑預覽時標記改用方向箭頭，隨航向旋轉，旋轉地圖視角時保持方向鎖定。瓦片需網路載入。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("手繪分段：分段續接、起訖點綠／藍標示、接近起點自動閉合、分段撤銷（上限 20 層）、退出後可續畫。本 App 繪圖輸入為點按地圖，分段語意建於其上。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("自由配速面板與預設路線：步行／跑步可按配速（分／秒精確到 1 秒、常用配速、km/h 直輸）調整，模擬中途也可開；預設路線快捷欄一鍵切換整組配置。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("NMEA 擬真遙測：衛星數與 HDOP 隨時間緩慢變化、速度／航向帶微漂移、大地水準面分離值由內建 EGM96 模型（1° 格網）給值，不再寫死。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Stash 防回彈：設定頁可分享規則模板（隧道對端與回環恆直連），貼入 Stash 規則清單最前面使用；它是模板、不是完整配置。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("多語言：繁體／简体／English／日本語／한국어／العربية 六語（設定頁切換、即時生效）；阿拉伯語自動切為由右至左版面。涵蓋主要界面文字，動態狀態文字仍為繁體中文。")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
