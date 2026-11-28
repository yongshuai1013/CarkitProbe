import Foundation
import Security
import CryptoKit

enum PairingError: Error, CustomStringConvertible {
    case notADictionary
    case missing(String)
    case badPEM(String)
    case keyCreate(String)
    case keychain(OSStatus, String)
    case identity(OSStatus)

    var description: String {
        switch self {
        case .notADictionary: return "配對檔不是 plist 字典"
        case .missing(let k): return "配對檔缺欄位 \(k)"
        case .badPEM(let k): return "欄位 \(k) 的 PEM/DER 解析失敗"
        case .keyCreate(let m): return "SecKey 建立失敗：\(m)"
        case .keychain(let s, let w): return "Keychain \(w) 失敗 OSStatus=\(s)"
        case .identity(let s): return "SecIdentity 建立失敗 OSStatus=\(s)"
        }
    }
}

/// 裝置自身配對記錄（經典 lockdown 配對 plist）。
/// 只讀欄位結構；憑證與私鑰只在本機用於開 TLS 會話，不寫入日誌。
struct PairingRecord {
    let hostID: String
    let systemBUID: String
    let hostPrivateKeyPEM: Data
    let hostCertificatePEM: Data
    let deviceCertificatePEM: Data
    let rootCertificatePEM: Data

    init(data: Data) throws {
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = obj as? [String: Any] else { throw PairingError.notADictionary }
        func reqString(_ k: String) throws -> String {
            guard let v = dict[k] as? String else { throw PairingError.missing(k) }
            return v
        }
        func reqData(_ k: String) throws -> Data {
            guard let v = dict[k] as? Data else { throw PairingError.missing(k) }
            return v
        }
        hostID = try reqString("HostID")
        systemBUID = try reqString("SystemBUID")
        hostPrivateKeyPEM = try reqData("HostPrivateKey")
        hostCertificatePEM = try reqData("HostCertificate")
        deviceCertificatePEM = try reqData("DeviceCertificate")
        rootCertificatePEM = try reqData("RootCertificate")
    }

    static func derFromPEM(_ pem: Data, label: String) throws -> Data {
        guard let s = String(data: pem, encoding: .utf8) else { throw PairingError.badPEM(label) }
        let lines = s.components(separatedBy: .newlines).filter {
            !$0.hasPrefix("-----") && !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard let der = Data(base64Encoded: lines.joined()) else { throw PairingError.badPEM(label) }
        return der
    }

    func certificate(fromPEM pem: Data, label: String) throws -> SecCertificate {
        let der = try PairingRecord.derFromPEM(pem, label: label)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            throw PairingError.badPEM(label)
        }
        return cert
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 以 Host 私鑰＋Host 憑證在 App keychain 內組出 TLS 用 SecIdentity。
    func makeIdentity() throws -> SecIdentity {
        let keyDER = try PairingRecord.derFromPEM(hostPrivateKeyPEM, label: "HostPrivateKey")
        let cert = try certificate(fromPEM: hostCertificatePEM, label: "HostCertificate")

        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var keyErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(keyDER as CFData, keyAttrs as CFDictionary, &keyErr) else {
            throw PairingError.keyCreate(keyErr?.takeRetainedValue().localizedDescription ?? "unknown")
        }

        let tag = Data("com.yongshuai.carkitprobe.hostkey".utf8)
        // 清掉舊項目，避免重複匯入時撞 errSecDuplicateItem
        SecItemDelete([kSecClass as String: kSecClassKey,
                       kSecAttrApplicationTag as String: tag] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate,
                       kSecAttrLabel as String: "CarkitProbe Host Cert"] as CFDictionary)

        var status = SecItemAdd([
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: secKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrLabel as String: "CarkitProbe Host Key",
        ] as CFDictionary, nil)
        guard status == errSecSuccess else { throw PairingError.keychain(status, "加入私鑰") }

        status = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert,
            kSecAttrLabel as String: "CarkitProbe Host Cert",
        ] as CFDictionary, nil)
        guard status == errSecSuccess else { throw PairingError.keychain(status, "加入憑證") }

        // 新版 SDK 已移除 SecIdentityCreateWithCertificate，改以 keychain 查詢組 identity
        var out: CFTypeRef?
        status = SecItemCopyMatching([
            kSecClass as String: kSecClassIdentity,
            kSecMatchItemList as String: [cert, secKey],
            kSecReturnRef as String: kCFBooleanTrue!,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &out)
        guard status == errSecSuccess, let out else { throw PairingError.identity(status) }
        return (out as! SecIdentity)
    }
}
