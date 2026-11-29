import SwiftUI

/// 介面語言（增補批，對齊 Reloc 1.6.x 的六語形狀）：跟隨系統／
/// 繁體中文／简体中文／English／日本語／한국어／العربية。
/// 選擇後以 environment 覆寫 locale 與 layoutDirection 即時生效——
/// 阿拉伯語自動切為由右至左（RTL），其餘為由左至右（LTR），不需
/// 重啟 App（動態 RTL／LTR 切換）。本地化涵蓋主要界面文字
/// （Localizable.strings 六語）；動態狀態文字仍以繁體中文呈現。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHant = "zh-Hant"
    case zhHans = "zh-Hans"
    case en
    case ja
    case ko
    case ar

    var id: String { rawValue }

    /// 選單顯示名（各語言以自身名稱呈現）。
    var title: String {
        switch self {
        case .system: return "跟隨系統"
        case .zhHant: return "繁體中文"
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .ar: return "العربية"
        }
    }

    /// 覆寫用 locale；跟隨系統時回 nil（不覆寫）。
    var locale: Locale? {
        switch self {
        case .system: return nil
        default: return Locale(identifier: rawValue)
        }
    }

    /// 版面方向；跟隨系統時回 nil（不覆寫）。
    var layoutDirection: LayoutDirection? {
        switch self {
        case .system: return nil
        case .ar: return .rightToLeft
        default: return .leftToRight
        }
    }
}

extension View {
    /// 只在使用者有明確選語言時覆寫 locale 與版面方向；跟隨系統
    /// 時完全不動（系統本身是阿拉伯語時也尊重系統的 RTL）。
    func appLanguageEnvironment(_ language: AppLanguage) -> some View {
        Group {
            if let locale = language.locale, let direction = language.layoutDirection {
                self
                    .environment(\.locale, locale)
                    .environment(\.layoutDirection, direction)
            } else {
                self
            }
        }
    }
}
