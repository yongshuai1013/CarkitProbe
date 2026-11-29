// Loads MFi credentials bundled at the .app root (injected by CI at packaging time, never committed).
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
    // 同步文件夹构建时会把 MFi/ 压平到 .app 根目录，所以按根目录查找，不能带 subdirectory。
    static func load() throws -> MFiCredentials {
        guard let certURL = Bundle.main.url(forResource: "certificate", withExtension: "p7b") else {
            throw MFiCredentialError.missing("certificate.p7b")
        }
        guard let keyURL = Bundle.main.url(forResource: "identity", withExtension: "pk8") else {
            throw MFiCredentialError.missing("identity.pk8")
        }
        let certData = try Data(contentsOf: certURL)
        let keyData = try Data(contentsOf: keyURL)
        guard !certData.isEmpty else { throw MFiCredentialError.invalid("憑證為空") }
        guard !keyData.isEmpty else { throw MFiCredentialError.invalid("私鑰為空") }
        return MFiCredentials(certData: certData, keyData: keyData)
    }
}
