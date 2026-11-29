// Loads MFi credentials bundled at the .app root or in the MFi/ subfolder (injected at packaging time, never committed).
// Derived from ios151/wloc-ios-source (AGPL-3.0). See NOTICE.md.
import Foundation

enum MFiCredentialError: LocalizedError {
    case missing(String)
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .missing(let name): return "MFi 憑據文件 \(name) 未找到，請檢查構建配置"
        case .invalid(let detail): return "MFi 憑據無效：\(detail)"
        }
    }
}

struct MFiCredentials {
    let certData: Data
    let keyData: Data
}

enum MFiCredentialLoader {
    // 查找順序與 Reloc 同形：先 .app 根目錄，再 MFi/ 子資料夾。
    // （同步文件夾構建會把 MFi/ 壓平到根目錄，兩處都認。）
    private static func resourceURL(_ name: String, _ ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "MFi")
    }

    static func load() throws -> MFiCredentials {
        guard let certURL = resourceURL("certificate", "p7b") else {
            throw MFiCredentialError.missing("certificate.p7b")
        }
        guard let keyURL = resourceURL("identity", "pk8") else {
            throw MFiCredentialError.missing("identity.pk8")
        }
        let certData = try Data(contentsOf: certURL)
        let keyData = try Data(contentsOf: keyURL)
        guard !certData.isEmpty else { throw MFiCredentialError.invalid("憑證為空") }
        guard !keyData.isEmpty else { throw MFiCredentialError.invalid("私鑰為空") }
        return MFiCredentials(certData: certData, keyData: keyData)
    }
}
