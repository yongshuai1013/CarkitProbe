import Foundation
import Darwin
import Security

enum ProbeResult {
    case port(Int, rawResponse: String)
    case serviceError(String, rawResponse: String)
    case sessionFailed(String)
    case connectFailed(String)
    case tlsFailed(String)
    case failed(String)

    var verdictText: String {
        switch self {
        case .port(let p, _):
            return "✅ 回 Port \(p) — 回環門開，App 形活"
        case .serviceError(let e, _):
            return "❌ lockdownd 回錯誤：\(e)"
        case .sessionFailed(let m):
            return "❌ StartSession 失敗：\(m)"
        case .connectFailed(let m):
            return "❌ 連不上 lockdownd：\(m)"
        case .tlsFailed(let m):
            return "❌ TLS 升級失敗：\(m)"
        case .failed(let m):
            return "❌ \(m)"
        }
    }

    var rawResponse: String? {
        switch self {
        case .port(_, let r), .serviceError(_, let r): return r
        default: return nil
        }
    }
}

enum ProbeError: Error, CustomStringConvertible {
    case io(String)
    case ssl(OSStatus, String)
    case timeout(String)
    case badResponse(String)

    var description: String {
        switch self {
        case .io(let m): return m
        case .ssl(let s, let w): return "\(w) OSStatus=\(s)"
        case .timeout(let w): return "逾時：\(w)"
        case .badResponse(let m): return "回應格式異常：\(m)"
        }
    }
}

/// 純 Swift lockdown 客戶端：POSIX socket 直連 127.0.0.1:62078
/// （LocalDevVPN 回環開啟時，封包經 tunnel 介面到達自家 lockdownd）。
/// 流程：QueryType → GetValue(ProductType) → StartSession → 同連線升級 TLS
/// → StartService(com.apple.carkit.service) → StopSession。
/// 每一步的裝置回應原文都寫進日誌；失敗就如實回報失敗點，不假裝。
final class LockdownProbe {
    private let log: (String) -> Void
    private var fd: Int32 = -1
    private var ssl: SSLContext?
    private var deadline = Date().addingTimeInterval(60)

    init(log: @escaping (String) -> Void) { self.log = log }

    func run(host: String, port: UInt16, pairing: PairingRecord) -> ProbeResult {
        deadline = Date().addingTimeInterval(60)
        defer { closeConnection() }

        // 1) TCP 連線
        do {
            try connectSocket(host: host, port: port)
        } catch let e as ProbeError {
            log("連線失敗：\(e.description)")
            return .connectFailed(e.description)
        } catch {
            return .connectFailed("\(error)")
        }
        log("TCP 已連上 \(host):\(port)")

        do {
            // 2) QueryType
            try sendPlist(["Label": "CarkitProbe", "Request": "QueryType"])
            let qt = try recvPlist()
            log("QueryType 回應：Type=\(qt["Type"] as? String ?? "?")")

            // 3) GetValue ProductType（證明明文 lockdown 通）
            try sendPlist(["Label": "CarkitProbe", "Request": "GetValue", "Key": "ProductType"])
            let gv = try recvPlist()
            if let err = gv["Error"] as? String {
                log("GetValue 回 Error=\(err)（繼續）")
            } else {
                log("GetValue ProductType=\(gv["Value"] as? String ?? "?")")
            }

            // 4) StartSession
            try sendPlist([
                "Label": "CarkitProbe",
                "Request": "StartSession",
                "HostID": pairing.hostID,
                "SystemBUID": pairing.systemBUID,
            ])
            let ss = try recvPlist()
            if let err = ss["Error"] as? String {
                log("StartSession 回 Error=\(err)")
                return .sessionFailed(err)
            }
            let hasSession = (ss["SessionID"] as? String) != nil
            let wantSSL = (ss["EnableSessionSSL"] as? Bool) ?? false
            log("StartSession 成功：SessionID=\(hasSession ? "有" : "無") EnableSessionSSL=\(wantSSL)")
            guard hasSession else { return .sessionFailed("回應無 SessionID") }

            // 5) 同一條連線升級 TLS
            if wantSSL {
                do {
                    try upgradeTLS(pairing: pairing)
                    log("TLS 升級完成")
                } catch let e as ProbeError {
                    log("TLS 升級失敗：\(e.description)")
                    return .tlsFailed(e.description)
                }
            } else {
                log("注意：裝置未要求 SSL，沿用明文（異常形狀，照實記錄）")
            }

            // 6) StartService — 本探針的判讀點
            try sendPlist([
                "Label": "CarkitProbe",
                "Request": "StartService",
                "Service": "com.apple.carkit.service",
            ])
            let svc = try recvPlist()
            let raw = LockdownProbe.xmlString(of: svc)
            log("StartService 原始回應：\n\(raw)")
            saveRawResponse(raw)

            // 7) StopSession（盡力而為）
            try? sendPlist(["Label": "CarkitProbe", "Request": "StopSession",
                            "SessionID": ss["SessionID"] as? String ?? ""])
            _ = try? recvPlist()

            if let err = svc["Error"] as? String {
                return .serviceError(err, rawResponse: raw)
            }
            if let p = svc["Port"] as? Int {
                return .port(p, rawResponse: raw)
            }
            if let p = svc["Port"] as? NSNumber {
                return .port(p.intValue, rawResponse: raw)
            }
            return .failed("StartService 回應既無 Port 也無 Error，原文見日誌")
        } catch let e as ProbeError {
            log("探測中斷：\(e.description)")
            return .failed(e.description)
        } catch {
            log("探測中斷：\(error)")
            return .failed("\(error)")
        }
    }

    // MARK: - Socket 層

    private func connectSocket(host: String, port: UInt16) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ProbeError.io("socket() 失敗 errno=\(errno) \(String(cString: strerror(errno)))")
        }
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            throw ProbeError.io("位址格式不支援（僅 IPv4 字面）：\(host)")
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            let e = errno
            throw ProbeError.io("connect errno=\(e) \(String(cString: strerror(e)))（LocalDevVPN 未開時通常為 refused/timeout）")
        }
    }

    private func closeConnection() {
        if fd >= 0 { close(fd); fd = -1 }
        ssl = nil
    }

    private func waitReadable() throws {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while true {
            let remain = deadline.timeIntervalSinceNow
            if remain <= 0 { throw ProbeError.timeout("等待裝置回應") }
            let rc = poll(&pfd, 1, Int32(min(remain, 5) * 1000))
            if rc > 0 { return }
            if rc == 0 { continue }
            if errno == EINTR { continue }
            throw ProbeError.io("poll errno=\(errno)")
        }
    }

    private func sendAllPlain(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                if Date() > deadline { throw ProbeError.timeout("明文送出") }
                let n = send(fd, base + sent, data.count - sent, 0)
                if n > 0 { sent += n; continue }
                if n < 0 && (errno == EAGAIN || errno == EINTR) { usleep(10_000); continue }
                throw ProbeError.io("send errno=\(errno) \(String(cString: strerror(errno)))")
            }
        }
    }

    private func recvExactPlain(_ count: Int) throws -> Data {
        var out = Data()
        out.reserveCapacity(count)
        var buf = [UInt8](repeating: 0, count: 8192)
        while out.count < count {
            try waitReadable()
            let want = min(buf.count, count - out.count)
            let n = recv(fd, &buf, want, 0)
            if n > 0 { out.append(buf, count: n); continue }
            if n == 0 { throw ProbeError.io("連線被裝置關閉（已收 \(out.count)/\(count) bytes）") }
            if errno == EAGAIN || errno == EINTR { continue }
            throw ProbeError.io("recv errno=\(errno) \(String(cString: strerror(errno)))")
        }
        return out
    }

    // MARK: - plist 訊息框（4-byte BE 長度＋plist 本體；TLS 後自動切換）

    private func sendPlist(_ dict: [String: Any]) throws {
        let body = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        var len = UInt32(body.count).bigEndian
        var packet = Data(bytes: &len, count: 4)
        packet.append(body)
        if let ctx = ssl {
            try sendAllSSL(ctx, packet)
        } else {
            try sendAllPlain(packet)
        }
    }

    private func recvPlist() throws -> [String: Any] {
        let header: Data
        if let ctx = ssl { header = try recvExactSSL(ctx, 4) } else { header = try recvExactPlain(4) }
        let len = header.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard len > 0 && len < 16 * 1024 * 1024 else { throw ProbeError.badResponse("長度欄異常 \(len)") }
        let body: Data
        if let ctx = ssl { body = try recvExactSSL(ctx, Int(len)) } else { body = try recvExactPlain(Int(len)) }
        let obj = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
        guard let dict = obj as? [String: Any] else { throw ProbeError.badResponse("回應不是字典") }
        return dict
    }

    static func xmlString(of dict: [String: Any]) -> String {
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "\(dict)"
    }

    private func saveRawResponse(_ raw: String) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = String(format: "startservice-response-%d.txt", Int(Date().timeIntervalSince1970))
        try? raw.write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: - TLS（SecureTransport，同連線升級）

    private func sendAllSSL(_ ctx: SSLContext, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                if Date() > deadline { throw ProbeError.timeout("TLS 送出") }
                var processed = 0
                let st = SSLWrite(ctx, base + sent, data.count - sent, &processed)
                sent += processed
                if st == errSecSuccess { continue }
                if st == errSSLWouldBlock { usleep(10_000); continue }
                throw ProbeError.ssl(st, "SSLWrite")
            }
        }
    }

    private func recvExactSSL(_ ctx: SSLContext, _ count: Int) throws -> Data {
        var out = Data()
        out.reserveCapacity(count)
        var buf = [UInt8](repeating: 0, count: 8192)
        while out.count < count {
            if Date() > deadline { throw ProbeError.timeout("TLS 收取") }
            var processed = 0
            let st = buf.withUnsafeMutableBytes { raw -> OSStatus in
                SSLRead(ctx, raw.baseAddress!, min(raw.count, count - out.count), &processed)
            }
            if processed > 0 { out.append(buf, count: processed) }
            if st == errSecSuccess { continue }
            if st == errSSLWouldBlock { usleep(10_000); continue }
            if st == errSSLClosedGraceful { throw ProbeError.io("TLS 被裝置關閉（已收 \(out.count)/\(count) bytes）") }
            throw ProbeError.ssl(st, "SSLRead")
        }
        return out
    }

    private func upgradeTLS(pairing: PairingRecord) throws {
        guard let ctx = SSLCreateContext(nil, .clientSide, .streamType) else {
            throw ProbeError.ssl(errSecParam, "SSLCreateContext")
        }
        var st = SSLSetIOFuncs(ctx, probeSSLRead, probeSSLWrite)
        guard st == errSecSuccess else { throw ProbeError.ssl(st, "SSLSetIOFuncs") }
        st = SSLSetConnection(ctx, UnsafeRawPointer(bitPattern: Int(fd)))
        guard st == errSecSuccess else { throw ProbeError.ssl(st, "SSLSetConnection") }
        let identity = try pairing.makeIdentity(log: log)
        st = SSLSetCertificate(ctx, [identity] as CFArray)
        guard st == errSecSuccess else { throw ProbeError.ssl(st, "SSLSetCertificate") }
        st = SSLSetSessionOption(ctx, .breakOnServerAuth, true)
        guard st == errSecSuccess else { throw ProbeError.ssl(st, "SSLSetSessionOption") }

        // 握手：在 ServerAuth 完成點停下來，自行驗裝置憑證（逐字
        // 釘選）後直接再呼叫 SSLHandshake 續行——break 是一次性
        // 停點，不可在此刻 SSLSetSessionOption(false) 關閉它：
        // run #13 真機實證，同一呼叫在握手前（設 true）成功、
        // 握手越過 ServerAuth 完成點後（設 false）回
        // OSStatus=-909 被拒（非 -98xx 系公開 errSSL* 常數）；
        // 差別只在呼叫時機的 context 狀態，iOS 15 實作不接受
        // 握手進行中變更 session option。既有 SecureTransport
        // 客戶端（如 Rust security-framework 的 client builder）
        // 同採「驗完直接重入 SSLHandshake」一路。
        var serverAuthPassed = false
        while true {
            if Date() > deadline { throw ProbeError.timeout("TLS 握手") }
            st = SSLHandshake(ctx)
            if st == errSecSuccess { break }
            if st == errSSLWouldBlock { usleep(10_000); continue }
            if st == -9841 { // errSSLServerAuthCompleted（新版 SDK 已移除此常數名，值 -9841）
                if !serverAuthPassed {
                    try evaluatePeerTrust(ctx, pairing: pairing)
                    serverAuthPassed = true
                }
                continue
            }
            throw ProbeError.ssl(st, "SSLHandshake")
        }
        ssl = ctx
    }

    /// 驗證裝置在 TLS 中出示的憑證：以與配對記錄的 DeviceCertificate
    /// 逐字比對（釘選）為準，相符才放行；以配對記錄的 RootCertificate
    /// 為錨的鏈驗證只記日誌作參考、不作否決——配對根的主體名形狀
    /// 被 SecTrust 拒（run #13 實證 "An invalid certificate subject
    /// name was encountered."），而同場 leaf 逐字相符已成立。
    private func evaluatePeerTrust(_ ctx: SSLContext, pairing: PairingRecord) throws {
        var trust: SecTrust?
        let st = SSLCopyPeerTrust(ctx, &trust)
        guard st == errSecSuccess, let trust else { throw ProbeError.ssl(st, "SSLCopyPeerTrust") }

        let deviceDER = try PairingRecord.derFromPEM(pairing.deviceCertificatePEM, label: "DeviceCertificate")
        let rootCert = try pairing.certificate(fromPEM: pairing.rootCertificatePEM, label: "RootCertificate")

        var leafMatches = false
        var leafSHA = "?"
        if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
           let leaf = chain.first {
            let der = SecCertificateCopyData(leaf) as Data
            leafSHA = PairingRecord.sha256Hex(der)
            leafMatches = (der == deviceDER)
        }
        log("裝置憑證 leaf SHA256=\(leafSHA) 與配對記錄 DeviceCertificate 逐字相同=\(leafMatches)")

        SecTrustSetAnchorCertificates(trust, [rootCert] as CFArray)
        SecTrustSetPolicies(trust, SecPolicyCreateBasicX509())
        var trustErr: CFError?
        let chainOK = SecTrustEvaluateWithError(trust, &trustErr)
        log("以配對 RootCertificate 為錨的鏈驗證=\(chainOK)\(chainOK ? "" : "（\(trustErr?.localizedDescription ?? "?")）")")

        guard leafMatches else {
            throw ProbeError.ssl(errSSLBadCert, "裝置憑證驗證不過（leaf 與配對記錄 DeviceCertificate 逐字不符）")
        }
    }
}

// MARK: - SecureTransport IO callbacks（fd 以 connection ref 傳遞）

private func probeSSLRead(connection: SSLConnectionRef, data: UnsafeMutableRawPointer,
                          dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = Int32(Int(bitPattern: connection))
    let requested = dataLength.pointee
    var total = 0
    while total < requested {
        let n = recv(fd, data + total, requested - total, 0)
        if n > 0 { total += n; continue }
        if n == 0 {
            dataLength.pointee = total
            return errSSLClosedGraceful
        }
        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
            dataLength.pointee = total
            return total > 0 ? errSecSuccess : errSSLWouldBlock
        }
        dataLength.pointee = total
        return errSSLClosedAbort
    }
    dataLength.pointee = total
    return errSecSuccess
}

private func probeSSLWrite(connection: SSLConnectionRef, data: UnsafeRawPointer,
                           dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = Int32(Int(bitPattern: connection))
    let requested = dataLength.pointee
    var total = 0
    while total < requested {
        let n = send(fd, data + total, requested - total, 0)
        if n > 0 { total += n; continue }
        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
            dataLength.pointee = total
            return errSSLWouldBlock
        }
        dataLength.pointee = total
        return errSSLClosedAbort
    }
    dataLength.pointee = total
    return errSecSuccess
}
