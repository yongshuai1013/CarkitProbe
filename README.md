# CarkitProbe

iOS 15 外設定位（carkit 路）的**第一段探針 App**：只探一格——
「受保護服務 `com.apple.carkit.service` 能不能經本機回環、在 App 形狀下開起來」。

## 形狀

- iPhone 本機 App（iOS 15.0+），打開 App、功能跑完即驗收。
- 到達地基照 SideStore 生態在 iOS 15 的現行先例：LocalDevVPN 式
  PacketTunnel 回環（需先開啟 LocalDevVPN）＋ minimuxer 式 lockdown
  客戶端（本 App 內以純 Swift 實作，不綁 Rust 棧）。
- 流程：TCP 連自家 lockdownd（127.0.0.1:62078）→ QueryType →
  GetValue(ProductType) → 以裝置自身配對記錄 StartSession →
  同一條連線升級 TLS（裝置憑證以與配對記錄逐字比對釘選放行；根錨鏈驗證只寫日誌作參考）→
  StartService(com.apple.carkit.service) → 回應原文完整顯示並存檔。

## 判準（預註冊）

- 回 `Port` ＝ 回環門開、App 形活 → 之後才接第二段 iAP2。
- 回 `InvalidService` 類錯誤、或連不上/TLS 不過 ＝ 該格判死，退主機路
  （小米 5 經 USB 的 lockdown→StartService 探門，同一問題的主機形狀）。

## 範疇鐵則

- 本探針**只到 StartService 為止**，不碰 iAP2、不碰 MFi 鑑權。
- 鑑權憑據槽留空：本專案不含任何憑據、不找不驗不整合任何外部憑據。
  即使本格回 Port，下一段（iAP2 鑑權）仍是誠實停點——無合法憑據即
  報「停在鑑權、缺憑據」並乾淨退出，不假裝通過、不跳過。
- 連不到就報連不到、錯誤原文照錄；全程日誌即時寫入 App 沙盒檔案，
  可在 App 內匯出。

## 使用

1. 裝 App（CI 產出未簽名 IPA，自行簽名安裝）。
2. 開啟 LocalDevVPN。
3. 在 App 內匯入本裝置的配對檔（.plist，經典 lockdown 配對記錄）。
4. 按「探測 StartService (carkit)」，看判定與回應原文。

## 完整版（第二段起，施工中）

探針已於 2026-11-29 真機證通（run #15：回 Port 54609、回環門開）。
完整版照公開專案 wloc（ios151/wloc-ios-source）的功能清單與外設棧
介面開發，目標維持 iOS 15：

- **第一批（0.2.0）**：外設棧全鏈——經典 lockdown 連線＋StartService
  直連服務埠＋服務 TLS（釘選）→ iAP2 鏈路握手 → 識別 → MFi 鑑權 →
  Location 組件以 NMEA（GGA/RMC）下發固定位置。MFi 憑據槽照 wloc
  形狀留空（App 根目錄 `certificate.p7b`＋`identity.pk8`、打包時
  注入、不入庫）；無憑據時會話如實停在鑑權步並在日誌／畫面明示。
- iOS 15 沒有的設施（Remote Pairing、CoreAccessories 虛擬外設、
  Live Activity／靈動島、Translation 框架、無碼配對）不假裝：
  在功能對照表標明缺格或以 15 可行形替代（見專案 BUILD-LOG）。
- 後續批次：開發者路（DDI 模擬定位）與路線／搖桿／GPX／搜尋等
  功能群，逐批施工、逐批記錄已做／未做。

## 致謝與授權

- 外設棧（`Sources/CarkitProbe/Accessory/`）源自
  [ios151/wloc-ios-source](https://github.com/ios151/wloc-ios-source)
  （AGPL-3.0），其外設核心源自 Reukix/Reloc（AGPL-3.0），
  NMEA／身份 profile 源自 accessory-location（GPL-3.0）。
  詳見 `NOTICE.md`；AGPL-3.0 全文見 `LICENSE-AGPL-3.0.txt`。
- 探針地基（配對匯入／lockdown 客戶端／TLS 釘選）為本專案自有實作。
