import Foundation
import Security
import CryptoKit

enum PairingError: Error, CustomStringConvertible {
    case notADictionary
    case missing(String)
    case badPEM(String)
    case keyCreate(String)
    case certCreate(String)
    case keychain(OSStatus, String)
    case identity(OSStatus)

    var description: String {
        switch self {
        case .notADictionary: return "配對檔不是 plist 字典"
        case .missing(let k): return "配對檔缺欄位 \(k)"
        case .badPEM(let k): return "欄位 \(k) 的 PEM/DER 解析失敗"
        case .keyCreate(let m): return "SecKey 建立失敗：\(m)"
        case .certCreate(let k): return "憑證建立失敗：\(k)"
        case .keychain(let s, let w): return "Keychain \(w) 失敗 OSStatus=\(s)"
        case .identity(let s): return "身份查詢失敗（三式全滅） OSStatus=\(s)"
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

    // MARK: - 憑證正規化（比照私鑰）
    // 配對記錄的憑證欄位與私鑰同形：data 裝 PEM 文字。餵
    // SecCertificateCreateWithData 前先判形：PEM 去鎧甲解碼
    // 得 DER；已是 DER（首 byte 0x30）直接用。成敗皆入日誌
    // （只記型別與長度，不記內容）。

    /// 憑證欄位正規化成 DER；回 (DER, 判形)
    private static func certificateDER(fromField raw: Data, label: String) throws -> (der: Data, form: String) {
        let firstByte = raw.first { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }
        if firstByte == 0x2D { // '-'
            return (try derFromPEM(raw, label: label), "PEM→DER")
        }
        return (raw, "DER")
    }

    /// 組 SecCertificate；成功／失敗各記一行（判形＋DER 長度）
    func makeCertificate(fromField raw: Data, label: String, log: (String) -> Void) throws -> SecCertificate {
        let (der, form) = try PairingRecord.certificateDER(fromField: raw, label: label)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            log("憑證建立失敗：\(label) 原始 \(raw.count) bytes、判形 \(form)、DER \(der.count) bytes")
            throw PairingError.certCreate(label)
        }
        log("憑證建立成功：\(label)（判形 \(form)、DER \(der.count) bytes）")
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

    // MARK: - 入圈（SecItemAdd 取回 item ref）
    // run #9 真機實證（2026-11-29）：SecItemAdd 回 OSStatus=0
    // 卻被判「私鑰入圈失敗」——add 查詢沒帶 kSecReturnRef 時，
    // SecItemAdd 成功也不回填 result，舊 guard 的 keyItem != nil
    // 把成功誤判成失敗。修法：add 一律帶 kSecReturnRef 取回
    // item ref 再判定；撞 errSecDuplicateItem 視為已在圈內，
    // 改以 dupQuery 查回既有 item ref 續行。每步只用該步 API
    // 的實際回傳值判定，不共用殘留 status 變數。

    /// 入圈一步：成功回 item ref；失敗記該步實際 OSStatus 後拋錯
    private func addToKeychain(query: [String: Any], dupQuery: [String: Any],
                               step: String, log: (String) -> Void) throws -> CFTypeRef {
        var addQuery = query
        addQuery[kSecReturnRef as String] = kCFBooleanTrue!
        var item: CFTypeRef?
        let addStatus = SecItemAdd(addQuery as CFDictionary, &item)
        if addStatus == errSecSuccess, let item {
            log("\(step)成功")
            return item
        }
        if addStatus == errSecDuplicateItem {
            var existing: CFTypeRef?
            let queryStatus = SecItemCopyMatching(dupQuery as CFDictionary, &existing)
            if queryStatus == errSecSuccess, let existing {
                log("\(step)成功（已在圈內，查回既有件）")
                return existing
            }
            log("\(step)失敗：已在圈內但查回失敗 OSStatus=\(queryStatus)")
            throw PairingError.keychain(queryStatus, step)
        }
        log("\(step)失敗：OSStatus=\(addStatus)")
        throw PairingError.keychain(addStatus, step)
    }

    /// 以 Host 私鑰＋Host 憑證在 App keychain 內組出 TLS 用 SecIdentity。
    /// 分段記誌：憑證建立／私鑰入圈／憑證入圈／身份查詢，各記成敗＋OSStatus。
    /// 身份查詢走修復六備援鏈（甲／乙／丙三式＋憑證 SHA-256 驗身）：
    /// 雙件 kSecMatchItemList 查詢字典真機回 -50（run #11 實證）。
    func makeIdentity(log: (String) -> Void = { _ in }) throws -> SecIdentity {
        let secKey = try makeHostPrivateKey(log: log)
        let cert = try makeCertificate(fromField: hostCertificatePEM, label: "HostCertificate", log: log)

        let tag = Data("com.yongshuai.carkitprobe.hostkey".utf8)
        let certLabel = "CarkitProbe Host Cert"
        // 先清同 tag／同 label 舊件，避免重複跑撞 errSecDuplicateItem 汙染
        SecItemDelete([kSecClass as String: kSecClassKey,
                       kSecAttrApplicationTag as String: tag] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate,
                       kSecAttrLabel as String: certLabel] as CFDictionary)

        // 私鑰入圈取回的 item ref 不再餵身份查詢（修復六備援鏈
        // 改以憑證件為錨），鑰匙本體留在圈內供身份配對
        _ = try addToKeychain(
            query: [
                kSecClass as String: kSecClassKey,
                kSecValueRef as String: secKey,
                kSecAttrApplicationTag as String: tag,
                kSecAttrLabel as String: "CarkitProbe Host Key",
            ],
            dupQuery: [
                kSecClass as String: kSecClassKey,
                kSecAttrApplicationTag as String: tag,
                kSecReturnRef as String: kCFBooleanTrue!,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ],
            step: "私鑰入圈", log: log)

        let certItem = try addToKeychain(
            query: [
                kSecClass as String: kSecClassCertificate,
                kSecValueRef as String: cert,
                kSecAttrLabel as String: certLabel,
            ],
            dupQuery: [
                kSecClass as String: kSecClassCertificate,
                kSecAttrLabel as String: certLabel,
                kSecReturnRef as String: kCFBooleanTrue!,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ],
            step: "憑證入圈", log: log)

        // MARK: - 身份查詢備援鏈（修復六）
        // run #11 真機實證：入圈四步全過，身份查詢以 -50
        // （errSecParam）被拒——kSecClassIdentity＋kSecMatchItemList
        // 同時餵 certItem 與 keyItem 兩件的查詢字典本身不合規。
        // 改依序三式，每式各記成功／失敗＋OSStatus；取到身份後
        // 以 SecIdentityCopyCertificate 取回憑證、與 HostCertificate
        // DER 的 SHA-256 比對驗身，相符才採用、不符續用下一式，
        // 三式全滅才判失敗。
        let expectedHash = PairingRecord.sha256Hex(SecCertificateCopyData(cert) as Data)

        func verifyIdentity(_ identity: SecIdentity, attempt: String) -> Bool {
            var idCert: SecCertificate?
            let copyStatus = SecIdentityCopyCertificate(identity, &idCert)
            guard copyStatus == errSecSuccess, let idCert else {
                log("身份驗證：憑證不符（\(attempt)、取回憑證失敗 OSStatus=\(copyStatus)）")
                return false
            }
            let der = SecCertificateCopyData(idCert) as Data
            if PairingRecord.sha256Hex(der) == expectedHash {
                log("身份驗證：憑證相符（\(attempt)）")
                return true
            }
            log("身份驗證：憑證不符（\(attempt)）")
            return false
        }

        let attempts: [(name: String, query: [String: Any])] = [
            // 甲：match list 只餵憑證件單件
            ("甲", [
                kSecClass as String: kSecClassIdentity,
                kSecMatchItemList as String: [certItem],
                kSecReturnRef as String: kCFBooleanTrue!,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]),
            // 乙：不帶 match list，直接取圈內第一個身份（圈內只有自家件）
            ("乙", [
                kSecClass as String: kSecClassIdentity,
                kSecReturnRef as String: kCFBooleanTrue!,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]),
            // 丙：以憑證 label 過濾重試
            ("丙", [
                kSecClass as String: kSecClassIdentity,
                kSecAttrLabel as String: certLabel,
                kSecReturnRef as String: kCFBooleanTrue!,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]),
        ]
        var lastStatus: OSStatus = errSecParam
        for attempt in attempts {
            var out: CFTypeRef?
            let st = SecItemCopyMatching(attempt.query as CFDictionary, &out)
            lastStatus = st
            guard st == errSecSuccess, let out else {
                log("身份查詢失敗（\(attempt.name)式）：OSStatus=\(st)")
                continue
            }
            let identity = (out as! SecIdentity)
            if verifyIdentity(identity, attempt: "\(attempt.name)式") {
                log("身份查詢成功（\(attempt.name)式）：SecIdentity 已組裝")
                return identity
            }
        }
        log("身份查詢失敗：三式全滅 OSStatus=\(lastStatus)")
        throw PairingError.identity(lastStatus)
    }
}
