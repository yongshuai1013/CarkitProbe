# NOTICE — 第三方來源與授權

本專案的外設棧源自下列公開專案，皆按其授權條款使用並標註出處：

## ios151/wloc-ios-source（AGPL-3.0）

- 來源：https://github.com/ios151/wloc-ios-source
- 本倉 `Sources/CarkitProbe/Accessory/` 下列檔案源自該專案（部分經
  iOS 15 適配修改，修改處在檔案頭與專案 BUILD-LOG 記錄）：
  - Swift：`AccessoryLocationSession.swift`、`AccessoryTypes.swift`、
    `IAP2Link.swift`、`NMEAGenerator.swift`、`MFiCredentialLoader.swift`
  - ObjC：`RLASN1DER.*`、`RLIAP2Wire.*`、`RLLockdownClient.*`、
    `RLMFiSigner.*`、`RLPairingRecord.*`、`RLSocketProtocol.h`、
    `RLTLSSocket.*`
- iOS 15 適配要點：移除 Remote Pairing（iOS 17+）與 CoreAccessories
  虛擬外設（iOS 16+）路段，只保留經典 Lockdown 回環路；MFi 簽署器
  改為可選——憑據槽為空時會話如實停在鑑權步。

## Reukix/Reloc（AGPL-3.0）

- 來源：https://github.com/Reukix/Reloc
- wloc 的外設核心源自 Reloc；iAP2 鏈路／鑑權／Location 棧的原始
  設計出處。

## accessory-location（GPL-3.0）

- 來源：https://github.com/aur3l14no/accessory-location
- NMEA 語句生成與 iAP2 身份 profile 源自該專案（經 wloc 移植）。

## 授權全文

- AGPL-3.0：見 `LICENSE-AGPL-3.0.txt`（隨包附帶）。
- 本專案不含任何 MFi 憑據；憑據槽（App 根目錄 `certificate.p7b`＋
  `identity.pk8`）由使用者自行注入，不入庫、不隨包分發。
