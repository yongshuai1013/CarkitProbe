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

    // MARK: - Host 私鑰正規化
    // HostPrivateKey 是 PEM 鎧甲的 PKCS#8（data 欄位裝 PEM 文字）；
    // SecKeyCreateWithData 對 RSA 私鑰只吃 PKCS#1 DER，直接餵
    // PKCS#8 回 OSStatus -50（2026-11-28 真機實證）。先判形：
    // PEM 去鎧甲；PKCS#8 抽內層 OCTET STRING（PKCS#1）；
    // 已是 PKCS#1 直接用。判形只記長度與型別，不記內容。

    private enum PrivateKeyKind { case pkcs8, pkcs1, unknown }

    /// 讀一個 DER TLV，回 (tag, 內容起點, 內容長度, 總長度)
    private static func derTLV(_ b: [UInt8], at start: Int)
        -> (tag: UInt8, contentStart: Int, contentLength: Int, totalLength: Int)? {
        guard start + 2 <= b.count else { return nil }
        let tag = b[start]
        var idx = start + 1
        var len = Int(b[idx]); idx += 1
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n >= 1, n <= 4, idx + n <= b.count else { return nil }
            len = 0
            for _ in 0..<n { len = (len << 8) | Int(b[idx]); idx += 1 }
        }
        guard idx + len <= b.count else { return nil }
        return (tag, idx, len, idx - start + len)
    }

    /// 判 DER 形狀：第二元素為 AlgorithmIdentifier(SEQUENCE) 是
    /// PKCS#8；為 modulus INTEGER 是 PKCS#1
    private static func classifyPrivateKeyDER(_ der: Data) -> PrivateKeyKind {
        let b = [UInt8](der)
        guard let outer = derTLV(b, at: 0), outer.tag == 0x30,
              let v = derTLV(b, at: outer.contentStart), v.tag == 0x02,
              let second = derTLV(b, at: outer.contentStart + v.totalLength)
        else { return .unknown }
        if second.tag == 0x30 { return .pkcs8 }
        if second.tag == 0x02 { return .pkcs1 }
        return .unknown
    }

    /// HostPrivateKey 欄位正規化成 PKCS#1 DER；回 (DER, 判形, DER 長度)
    private static func pkcs1DER(fromKeyField raw: Data) throws -> (der: Data, form: String, derCount: Int) {
        let firstByte = raw.first { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }
        let rawIsPEM = (firstByte == 0x2D) // '-'
        let der = rawIsPEM ? try derFromPEM(raw, label: "HostPrivateKey") : raw
        let outer = rawIsPEM ? "PEM" : "DER"
        switch classifyPrivateKeyDER(der) {
        case .pkcs1:
            return (der, "\(outer)/PKCS#1", der.count)
        case .pkcs8:
            let b = [UInt8](der)
            guard let o = derTLV(b, at: 0), o.tag == 0x30,
                  let v = derTLV(b, at: o.contentStart), v.tag == 0x02,
                  let alg = derTLV(b, at: o.contentStart + v.totalLength), alg.tag == 0x30,
                  let oct = derTLV(b, at: o.contentStart + v.totalLength + alg.totalLength), oct.tag == 0x04
            else {
                throw PairingError.keyCreate("PKCS#8 結構異常（原始 \(raw.count) bytes、DER \(der.count) bytes、判形 \(outer)/PKCS#8）")
            }
            return (Data(b[oct.contentStart..<(oct.contentStart + oct.contentLength)]), "\(outer)/PKCS#8→PKCS#1", der.count)
        case .unknown:
            throw PairingError.keyCreate("私鑰判形未知（原始 \(raw.count) bytes、DER \(der.count) bytes、外層 \(outer)、非 PKCS#8／PKCS#1）")
        }
    }

    /// 組 Host 私鑰 SecKey；成敗皆把判形與長度寫進日誌（不含內容）
    func makeHostPrivateKey(log: (String) -> Void) throws -> SecKey {
        let (pkcs1, form, derCount) = try PairingRecord.pkcs1DER(fromKeyField: hostPrivateKeyPEM)
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var keyErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(pkcs1 as CFData, keyAttrs as CFDictionary, &keyErr) else {
            log("私鑰建立失敗：原始欄位 \(hostPrivateKeyPEM.count) bytes、DER \(derCount) bytes、判形 \(form)、餵入 PKCS#1 \(pkcs1.count) bytes")
            throw PairingError.keyCreate(keyErr?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        log("私鑰建立成功：RSA \(SecKeyGetBlockSize(secKey) * 8) bits（判形 \(form)）")
        return secKey
    }

    /// 以 Host 私鑰＋Host 憑證在 App keychain 內組出 TLS 用 SecIdentity。
    func makeIdentity(log: (String) -> Void = { _ in }) throws -> SecIdentity {
        let secKey = try makeHostPrivateKey(log: log)
        let cert = try certificate(fromPEM: hostCertificatePEM, label: "HostCertificate")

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
