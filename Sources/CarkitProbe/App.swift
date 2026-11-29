import SwiftUI

@main
struct CarkitProbeApp: App {
    @AppStorage("appLanguage") private var languageRaw = AppLanguage.system.rawValue

    private var language: AppLanguage {
        AppLanguage(rawValue: languageRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .appLanguageEnvironment(language)
        }
    }
}
