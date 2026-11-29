import CoreLocation
import CryptoKit
import Foundation

/// 開發者路（清單 2）的協議引擎：經典 lockdown 會話（沿用第一批的
/// RLPairingRecord／RLLockdownClient／RLTLSSocket，不另起爐灶）＋
/// mobile_image_mounter 掛載 DDI ＋ dt.simulatelocation 下發座標。
///
/// 協議正本：pymobiledevice3（services/mobile_image_mounter.py、
/// services/simulate_location.py），案頭定版見 simloc-desk.md。
/// 全部方法為阻塞式，必須在背景佇列呼叫；每一步的裝置回應狀態都入
/// 日誌，失敗如實拋錯，不假裝成功。

enum DevLocationError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// DDI 15.8 的存放與完整性驗證。版本規則：裝置 iOS 的 major.minor
/// 精確對版（15.8.8 → 15.8，一格不差）；來源與雜湊錨為案頭
/// 2026-11-27 自 doronz88/DeveloperDiskImage 倉庫實測值（simloc-desk §2.2）。
enum DDIStore {
    static let dmgRemote = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/DeveloperDiskImages/15.8/DeveloperDiskImage.dmg")!
    static let sigRemote = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/DeveloperDiskImages/15.8/DeveloperDiskImage.dmg.signature")!
    static let dmgExpectedSize = 9_099_610
    static let sigExpectedSize = 128
    static let dmgExpectedSHA256 = "ce681dc880df4ca94d52f7baecedeff04a26e770a01f53bd93952ef4e8688eeb"
    static let sigExpectedSHA256 = "ab8f34b290af7a244b50d40a9a349b9c2b18b907d0e34ebf3a8ddb6a0644d3a9"

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("DDI-15.8", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var imageURL: URL { directory.appendingPathComponent("DeveloperDiskImage.dmg") }
    static var signatureURL: URL { directory.appendingPathComponent("DeveloperDiskImage.dmg.signature") }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 驗證一組映像＋簽名是否與案頭錨逐項相符（大小與 SHA-256）。
    static func verify(image: Data, signature: Data) -> String? {
        if image.count != dmgExpectedSize {
            return "DDI 映像大小不符：\(image.count)（應為 \(dmgExpectedSize)）"
        }
        if signature.count != sigExpectedSize {
            return "DDI 簽名大小不符：\(signature.count)（應為 \(sigExpectedSize)）"
        }
        let imageHash = sha256Hex(image)
        if imageHash != dmgExpectedSHA256 {
            return "DDI 映像 SHA-256 不符：\(imageHash)"
        }
        let sigHash = sha256Hex(signature)
        if sigHash != sigExpectedSHA256 {
            return "DDI 簽名 SHA-256 不符：\(sigHash)"
        }
        return nil
    }

    /// 快取兩檔是否在位且大小相符（僅 stat，不讀內容、不驗雜湊）；
    /// 供界面狀態列顯示「快取有無」，雜湊是否驗過另由掛載流程判定。
    static func cacheFilesPresent() -> Bool {
        func sizeMatches(_ url: URL, _ expected: Int) -> Bool {
            guard
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let size = (attributes[.size] as? NSNumber)?.intValue
            else { return false }
            return size == expected
        }
        return sizeMatches(imageURL, dmgExpectedSize) && sizeMatches(signatureURL, sigExpectedSize)
    }

    /// 讀取已快取且驗證通過的 DDI；缺檔或驗證不過返回 nil（不符原因經
    /// `problem` 帶出，供日誌如實記錄）。
    static func loadVerifiedCache(problem: inout String?) -> (image: Data, signature: Data)? {
        guard
            let image = try? Data(contentsOf: imageURL),
            let signature = try? Data(contentsOf: signatureURL)
        else {
            problem = "本機尚無 DDI 快取"
            return nil
        }
        if let issue = verify(image: image, signature: signature) {
            problem = "DDI 快取驗證不過：\(issue)"
            return nil
        }
        problem = nil
        return (image, signature)
    }

    /// 自案頭釘死的來源下載 DDI 兩檔，驗證通過才落盤快取。
    static func download(
        completion: @escaping (Result<(image: Data, signature: Data), DevLocationError>) -> Void
    ) {
        fetch(dmgRemote) { imageResult in
            switch imageResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let image):
                fetch(sigRemote) { sigResult in
                    switch sigResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let signature):
                        if let issue = verify(image: image, signature: signature) {
                            completion(.failure(.message("下載的 DDI 驗證不過：\(issue)")))
                            return
                        }
                        try? image.write(to: imageURL, options: .atomic)
                        try? signature.write(to: signatureURL, options: .atomic)
                        completion(.success((image, signature)))
                    }
                }
            }
        }
    }

    private static func fetch(
        _ url: URL,
        completion: @escaping (Result<Data, DevLocationError>) -> Void
    ) {
        let task = URLSession.shared.dataTask(with: url) { data, response, error in
            if let error {
                completion(.failure(.message("下載 \(url.lastPathComponent) 失敗：\(error.localizedDescription)")))
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                completion(.failure(.message("下載 \(url.lastPathComponent) 失敗：HTTP \(http.statusCode)")))
                return
            }
            guard let data else {
                completion(.failure(.message("下載 \(url.lastPathComponent) 失敗：無數據")))
                return
            }
            completion(.success(data))
        }
        task.resume()
    }
}

/// 阻塞式協議引擎。所有方法在呼叫方佇列上同步執行（內含網路 IO），
/// 不要在主執行緒呼叫。
final class DevLocationEngine {
    static let mounterServiceName = "com.apple.mobile.mobile_image_mounter"
    static let simulateServiceName = "com.apple.dt.simulatelocation"

    let log: (String) -> Void

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    // MARK: - 連線（沿用第一批共用層）

    func lockdownClient(host: String, record: RLPairingRecord, verbose: Bool) throws -> RLLockdownClient {
        let logRef = log
        do {
            return try RLLockdownClient(
                connectedToHost: host,
                port: 62078,
                pairingRecord: record,
                timeout: 20,
                logHandler: verbose ? { event, details in
                    logRef("開發者路 lockdown 事件 \(event)：\(details)")
                } : { event, details in
                    // 量測事件脫離 verbose（0.7.2）：client_chain 與
                    // first_read_probe 是 -9806 格的判讀證據，檢查路徑
                    // （verbose:false）也必須入日誌，否則消去槍有沒有
                    // 上場、第一讀前傳輸層是什麼狀態都判不了。其餘
                    // lockdown 事件維持原開關行為（不入日誌）。
                    if event == "lockdown_service_client_chain"
                        || event == "lockdown_service_first_read_probe" {
                        logRef("開發者路 lockdown 事件 \(event)：\(details)")
                    }
                }
            )
        } catch {
            throw DevLocationError.message("lockdown 會話建立失敗：\(error.localizedDescription)")
        }
    }

    func startService(_ client: RLLockdownClient, _ name: String) throws -> RLTLSSocket {
        do {
            return try client.startService(name, timeout: 20)
        } catch {
            throw DevLocationError.message("StartService(\(name)) 失敗：\(error.localizedDescription)")
        }
    }

    // MARK: - plist 框（lockdown 服務協議：4-byte BE 長度＋plist 本體）

    func sendPlist(_ socket: RLTLSSocket, _ dict: [String: Any]) throws {
        let body: Data
        do {
            body = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        } catch {
            throw DevLocationError.message("plist 序列化失敗：\(error.localizedDescription)")
        }
        var packet = Data()
        packet.append(be32(UInt32(body.count)))
        packet.append(body)
        do {
            try socket.write(packet, timeout: 20)
        } catch {
            throw DevLocationError.message("送出 plist 失敗：\(error.localizedDescription)")
        }
    }

    func recvPlist(_ socket: RLTLSSocket) throws -> [String: Any] {
        let header = try readExact(socket, 4, timeout: 30)
        let length = (UInt32(header[0]) << 24)
            | (UInt32(header[1]) << 16)
            | (UInt32(header[2]) << 8)
            | UInt32(header[3])
        guard length > 0, length < 16 * 1024 * 1024 else {
            throw DevLocationError.message("回應長度欄異常：\(length)")
        }
        let body = try readExact(socket, Int(length), timeout: 30)
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
        } catch {
            throw DevLocationError.message("回應 plist 解析失敗：\(error.localizedDescription)")
        }
        guard let dict = object as? [String: Any] else {
            throw DevLocationError.message("回應不是字典：\(object)")
        }
        return dict
    }

    func sendRecvPlist(_ socket: RLTLSSocket, _ dict: [String: Any]) throws -> [String: Any] {
        try sendPlist(socket, dict)
        return try recvPlist(socket)
    }

    private func readExact(_ socket: RLTLSSocket, _ length: Int, timeout: TimeInterval) throws -> Data {
        var timedOut = ObjCBool(false)
        let data: Data?
        do {
            data = try socket.readExactLength(UInt(length), timeout: timeout, timedOut: &timedOut)
        } catch {
            throw DevLocationError.message("讀取失敗：\(error.localizedDescription)")
        }
        if timedOut.boolValue {
            throw DevLocationError.message("讀取逾時（\(length) bytes）")
        }
        guard let data, data.count == length else {
            throw DevLocationError.message("連線中斷（應讀 \(length) bytes）")
        }
        return data
    }

    func be32(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 4)
    }

    /// 回應字典的精簡摘要，供日誌留證（不印映像內容本身）。
    func summary(of response: [String: Any]) -> String {
        var parts: [String] = []
        for key in ["Status", "Error", "DetailedError", "ImagePresent"] {
            if let value = response[key] {
                parts.append("\(key)=\(value)")
            }
        }
        if let signature = response["ImageSignature"] as? Data {
            parts.append("ImageSignature=\(signature.count)B")
        } else if let list = response["ImageSignature"] as? [Any] {
            parts.append("ImageSignature=[\(list.count) 項]")
        }
        return parts.isEmpty ? "（無關鍵欄位）\(response.keys.sorted())" : parts.joined(separator: " ")
    }
}

extension DevLocationEngine {
    // MARK: - DDI 掛載狀態

    /// 查 Developer 映像是否已掛載（LookupImage 有回簽名即已掛載）。
    func isDeveloperImageMounted(host: String, record: RLPairingRecord) throws -> Bool {
        let client = try lockdownClient(host: host, record: record, verbose: false)
        defer { client.close() }
        let socket = try startService(client, Self.mounterServiceName)
        defer { socket.close() }
        let response = try sendRecvPlist(socket, ["Command": "LookupImage", "ImageType": "Developer"])
        log("LookupImage 回應：\(summary(of: response))")
        if let present = response["ImagePresent"] as? Bool, !present {
            return false
        }
        if let signature = response["ImageSignature"] as? Data, !signature.isEmpty {
            return true
        }
        if let list = response["ImageSignature"] as? [Any],
           let first = list.first as? Data, !first.isEmpty {
            return true
        }
        return false
    }

    // MARK: - DDI 掛載（ReceiveBytes 上傳 → MountImage，全程同一條服務連線）

    func mountDeveloperImage(host: String, record: RLPairingRecord, image: Data, signature: Data) throws {
        let client = try lockdownClient(host: host, record: record, verbose: true)
        defer { client.close() }
        let socket = try startService(client, Self.mounterServiceName)
        defer { socket.close() }

        let ack = try sendRecvPlist(socket, [
            "Command": "ReceiveBytes",
            "ImageType": "Developer",
            "ImageSize": NSNumber(value: image.count),
            "ImageSignature": signature
        ])
        log("ReceiveBytes 回應：\(summary(of: ack))")
        let ackStatus = ack["Status"] as? String ?? ""
        guard ackStatus == "ReceiveBytesAck" || ackStatus == "ReceiveBytesAcknowledged" else {
            throw DevLocationError.message("裝置拒絕接收映像：\(summary(of: ack))")
        }

        log("開始上傳 DDI 映像（\(image.count) bytes）")
        var offset = 0
        let chunkSize = 256 * 1024
        while offset < image.count {
            let end = min(offset + chunkSize, image.count)
            do {
                try socket.write(image.subdata(in: offset..<end), timeout: 60)
            } catch {
                throw DevLocationError.message("上傳映像中斷（\(offset)/\(image.count)）：\(error.localizedDescription)")
            }
            offset = end
        }

        let uploaded = try recvPlist(socket)
        log("上傳完成回應：\(summary(of: uploaded))")
        guard uploaded["Status"] as? String == "Complete" else {
            throw DevLocationError.message("裝置未確認映像上傳完成：\(summary(of: uploaded))")
        }

        let mounted = try sendRecvPlist(socket, [
            "Command": "MountImage",
            "ImageType": "Developer",
            "ImageSignature": signature
        ])
        log("MountImage 回應：\(summary(of: mounted))")
        if mounted["Status"] as? String == "Complete" {
            return
        }
        if let detailed = mounted["DetailedError"] as? String, detailed.contains("already mounted") {
            log("裝置回報映像已掛載，視為完成")
            return
        }
        throw DevLocationError.message("MountImage 未完成：\(summary(of: mounted))")
    }

    // MARK: - 座標下發／清除（每條命令一條新連線，送出即生效、不讀回應）

    /// 設座標：命令 0（uint32 BE）＋長度前綴緯度 ASCII＋長度前綴經度 ASCII。
    /// 座標為 WGS-84（轉換在下發器一層完成）。
    func setLocation(host: String, record: RLPairingRecord, latitudeWGS: Double, longitudeWGS: Double) throws {
        let client = try lockdownClient(host: host, record: record, verbose: false)
        defer { client.close() }
        let socket = try startService(client, Self.simulateServiceName)
        defer { socket.close() }

        let latText = "\(latitudeWGS)"
        let lonText = "\(longitudeWGS)"
        var packet = Data()
        packet.append(be32(0))
        packet.append(be32(UInt32(latText.utf8.count)))
        packet.append(latText.data(using: .ascii) ?? Data())
        packet.append(be32(UInt32(lonText.utf8.count)))
        packet.append(lonText.data(using: .ascii) ?? Data())
        do {
            try socket.write(packet, timeout: 15)
        } catch {
            throw DevLocationError.message("下發座標失敗：\(error.localizedDescription)")
        }
    }

    /// 清除模擬、恢復真實位置：新連線只送命令 1（uint32 BE）。
    func clearLocation(host: String, record: RLPairingRecord) throws {
        let client = try lockdownClient(host: host, record: record, verbose: false)
        defer { client.close() }
        let socket = try startService(client, Self.simulateServiceName)
        defer { socket.close() }
        do {
            try socket.write(be32(1), timeout: 15)
        } catch {
            throw DevLocationError.message("清除模擬失敗：\(error.localizedDescription)")
        }
    }
}

/// 下發器：把移動控制器高頻產生的座標（GCJ-02）收斂成協議命令。
///
/// simulatelocation 每條命令要開一條新 lockdown 連線，速度有限；這裡
/// 在串行佇列上合併——發送中只保留最新一個待發座標，舊的直接丟棄，
/// 保證裝置端拿到的永遠是最新位置。下發前依序做：擾動（GCJ-02 空間）
/// → GCJ-02 轉 WGS-84 → 引擎下發。清除會作廢所有待發座標。
final class LocationDispatcher {
    private let engine: DevLocationEngine
    private let queue = DispatchQueue(label: "carkitprobe.devroute.dispatch")

    private var host = "127.0.0.1"
    private var pairingData: Data?
    private var cachedRecord: RLPairingRecord?
    private var cachedRecordData: Data?

    private var pending: CLLocationCoordinate2D?
    private var sending = false
    private var generation: UInt64 = 0
    private var jitterRadius: Double = 0

    /// 下發失敗時回報（在主執行緒呼叫），供界面如實呈現。
    var onFailure: ((String) -> Void)?

    init(engine: DevLocationEngine) {
        self.engine = engine
    }

    /// 更新連線上下文（host 或配對檔變更時呼叫）；配對記錄解析失敗會
    /// 在下一次下發時如實回報。
    func updateContext(host: String, pairingData: Data?) {
        queue.async { [weak self] in
            self?.host = host
            self?.pairingData = pairingData
        }
    }

    func setJitterRadius(_ radius: Double) {
        queue.async { [weak self] in self?.jitterRadius = radius }
    }

    /// 提交一個 GCJ-02 座標（固定位置、路徑、搖桿共用）。
    func submit(_ coordinateGCJ: CLLocationCoordinate2D) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pending = coordinateGCJ
            self.pump()
        }
    }

    /// 清除模擬：作廢待發座標，送出清除命令。
    func clear() {
        queue.async { [weak self] in
            guard let self else { return }
            self.generation &+= 1
            self.pending = nil
            guard let context = self.context() else {
                self.reportFailure("清除失敗：尚無配對記錄")
                return
            }
            do {
                try self.engine.clearLocation(host: context.host, record: context.record)
                self.engine.log("開發者路：已清除模擬位置，恢復真實位置")
            } catch {
                self.reportFailure(error.localizedDescription)
            }
        }
    }

    // MARK: - 內部（皆在 queue 上）

    private func context() -> (host: String, record: RLPairingRecord)? {
        guard let pairingData else { return nil }
        if let cachedRecord, cachedRecordData == pairingData {
            return (host, cachedRecord)
        }
        do {
            let record = try RLPairingRecord(plistData: pairingData)
            cachedRecord = record
            cachedRecordData = pairingData
            return (host, record)
        } catch {
            engine.log("開發者路：配對記錄解析失敗：\(error.localizedDescription)")
            return nil
        }
    }

    private func pump() {
        guard !sending, let target = pending else { return }
        guard let context = context() else {
            pending = nil
            reportFailure("下發失敗：尚無可用配對記錄")
            return
        }
        sending = true
        pending = nil
        let sendGeneration = generation

        let jittered = LocationJitter.apply(to: target, radiusMetres: jitterRadius)
        let wgs = CoordinateTransform.gcj02ToWGS84(lat: jittered.latitude, lon: jittered.longitude)
        do {
            try engine.setLocation(
                host: context.host,
                record: context.record,
                latitudeWGS: wgs.latitude,
                longitudeWGS: wgs.longitude
            )
            engine.log("開發者路已下發：\(wgs.latitude), \(wgs.longitude)")
        } catch {
            reportFailure(error.localizedDescription)
        }

        sending = false
        if sendGeneration == generation, pending != nil {
            pump()
        }
    }

    private func reportFailure(_ message: String) {
        engine.log("開發者路下發失敗：\(message)")
        let handler = onFailure
        DispatchQueue.main.async { handler?(message) }
    }
}
