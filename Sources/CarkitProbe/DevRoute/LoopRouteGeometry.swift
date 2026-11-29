import Foundation

/// 跑步環線裡不碰 MapKit 的那一半：途經點怎麼擺、半徑怎麼逼近目標
/// 長度、重複路段怎麼量、方向箭頭放哪。全是純函數，進出的只有數字和
/// 陣列。請求路線、拼接折線在 `LoopRouteBuilder`。
enum LoopRouteGeometry {
    // MARK: - 參數

    /// 起點之外的途經點數。三個點加起點圍成四邊形：比三角形圓，每圈
    /// 4 段請求，也不會多到碰系統對路線請求的限流。
    static let waypointCount = 3

    /// 同一個方位最多規劃幾輪（每輪重新擺點、重新請求）。
    static let maxIterations = 4

    /// 實際長度與目標的差在這個比例內就收工；目標很短時按下限算。
    static let toleranceFraction = 0.05
    static let toleranceMinimum = 100.0

    /// 輪數用完仍沒到上面的精度時，差在這個範圍內也認。
    static let acceptableFraction = 0.12
    static let acceptableMinimum = 250.0

    /// 所有方位都試過、沒有一條夠準時，差在這個範圍內的最接近的一條
    /// 照樣給用戶，卡片上會寫明差了多少；再差就當規劃失敗。
    static let usableFraction = 0.30
    static let usableMinimum = 500.0

    /// 圓半徑的上下限，單位米。
    static let minimumRadius = 60.0
    static let maximumRadius = 15_000.0

    /// 城市路網的繞行係數（路上實際要走的長度 ÷ 直線長度）。只用來猜
    /// 第一輪的半徑，猜得不準沒關係：之後每一輪都按實測的長度校正。
    static let assumedDetour = 1.3

    /// 「換一條」時圓心方位轉過的角度。黃金角讓相繼的幾次互相錯得最開。
    static let variantAngle = 137.50776405

    /// 重複路段的判定：折線按 `retraceSpacing` 米取樣；某個樣點與路程
    /// 上至少隔了 `retraceMinimumGap` 米的更早的樣點不到 `retraceReach`
    /// 米，就算在重複走同一段路。
    static let retraceSpacing = 20.0
    static let retraceMinimumGap = 150.0
    static let retraceReach = 15.0

    /// 方向箭頭的疏密：整條路線大約畫 `arrowCount` 個，間距夾在上下限之間。
    static let arrowCount = 10.0
    static let arrowMinimumSpacing = 250.0
    static let arrowMaximumSpacing = 4_000.0

    /// 消耗估算：每公斤體重每公里約 1.036 千卡，體重按 60 公斤算。
    static let assumedBodyMass = 60.0
    static let kilocaloriesPerKilogramKilometre = 1.036

    // MARK: - 途經點

    /// 以起點為原點、用「方位角 + 距離」表示的一個點。方位角是弧度，
    /// 正北為 0，順時針為正，可以直接交給
    /// `GeoMath.coordinate(from:bearingRadians:distance:)`。
    struct Offset {
        let bearing: Double
        let distance: Double
    }

    /// 第一輪用的半徑：讓內接多邊形的周長乘上繞行係數，正好等於目標長度。
    static func initialRadius(target: Double) -> Double {
        let vertices = Double(waypointCount + 1)
        let perimeterPerRadius = 2.0 * vertices * sin(Double.pi / vertices)
        let radius = target / (perimeterPerRadius * assumedDetour)
        return min(max(radius, minimumRadius), maximumRadius)
    }

    /// 環線的途經點。圓經過起點，圓心在起點的 `bearingDegrees` 方向、
    /// 相距一個半徑；途經點把圓等分，從起點出發按 `clockwise` 的方向
    /// 依次排開，返回的順序就是要走的順序。
    static func waypointOffsets(radius: Double, bearingDegrees: Double, clockwise: Bool) -> [Offset] {
        let centre = bearingDegrees * Double.pi / 180.0
        let startAngle = centre + Double.pi
        let step = 2.0 * Double.pi / Double(waypointCount + 1)
        let direction = clockwise ? 1.0 : -1.0
        var offsets: [Offset] = []
        for index in 1...waypointCount {
            let angle = startAngle + direction * step * Double(index)
            let east = radius * sin(centre) + radius * sin(angle)
            let north = radius * cos(centre) + radius * cos(angle)
            offsets.append(Offset(bearing: atan2(east, north), distance: hypot(east, north)))
        }
        return offsets
    }

    /// 第 `variant` 次嘗試的圓心方位（度，0 到 360 之間）。第 0 次朝正北，之後每次轉一個黃金角。
    static func circleBearingDegrees(variant: Int) -> Double {
        (Double(variant) * variantAngle).truncatingRemainder(dividingBy: 360.0)
    }

    /// 單數次換個繞行方向：同一個方位也能出兩條不一樣的環線。
    static func isClockwise(variant: Int) -> Bool {
        variant % 2 == 0
    }

    // MARK: - 逼近目標長度

    /// `length` 與 `target` 的差是否在「比例或下限、取大者」之內。
    static func isWithin(length: Double, of target: Double, fraction: Double, minimum: Double) -> Bool {
        abs(length - target) <= max(target * fraction, minimum)
    }

    /// 夠準了，不用再迭代。
    static func isClose(length: Double, to target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: toleranceFraction, minimum: toleranceMinimum)
    }

    /// 輪數用完後，差這麼多還能直接用。
    static func isAcceptable(length: Double, of target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: acceptableFraction, minimum: acceptableMinimum)
    }

    /// 所有方位試完後，最接近的一條差這麼多還值得給用戶看。
    static func isUsable(length: Double, of target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: usableFraction, minimum: usableMinimum)
    }

    /// 下一輪該用的半徑；`nil` 表示不用再試了（已經夠準、輪數用完，
    /// 或者半徑已經頂到頭）。`radii` 與 `lengths` 是已經試過的幾輪，
    /// 按先後順序一一對應。
    static func nextRadius(target: Double, radii: [Double], lengths: [Double]) -> Double? {
        if lengths.isEmpty || lengths.count != radii.count { return nil }
        let lastRadius = radii[radii.count - 1]
        let lastLength = lengths[lengths.count - 1]
        if lastLength <= 0 || isClose(length: lastLength, to: target) { return nil }
        if lengths.count >= maxIterations { return nil }

        // 環線長度大致與半徑成正比，先按比例縮放；有了兩輪數據就改用
        // 割線，它把「繞路」這類不隨半徑變化的部分也算進去了。
        var proposed = lastRadius * target / lastLength
        if lengths.count >= 2 {
            let previousRadius = radii[radii.count - 2]
            let previousLength = lengths[lengths.count - 2]
            if abs(lastRadius - previousRadius) > 1.0 {
                let slope = (lastLength - previousLength) / (lastRadius - previousRadius)
                if slope > 0 { proposed = lastRadius + (target - lastLength) / slope }
            }
        }

        // 一步別邁太大：路網稀疏的地方長度會跳，放開了容易來回震盪。
        proposed = min(max(proposed, lastRadius * 0.5), lastRadius * 2.0)
        proposed = min(max(proposed, minimumRadius), maximumRadius)
        if abs(proposed - lastRadius) < 1.0 { return nil }
        return proposed
    }

    /// 試過的幾輪裡最接近目標的是哪一輪（並列取靠前的）；一輪都沒有時為 nil。
    static func bestIndex(target: Double, lengths: [Double]) -> Int? {
        if lengths.isEmpty { return nil }
        var best = 0
        for index in 1..<lengths.count {
            if abs(lengths[index] - target) < abs(lengths[best] - target) { best = index }
        }
        return best
    }

    // MARK: - 重複路段

    /// 一串等距取樣點，平面米制座標。
    struct Track {
        let xs: [Double]
        let ys: [Double]
    }

    /// 折線按 `spacing` 米等距取樣，第一個樣點就是起點。座標數對不上或間距不合法時原樣返回。
    static func resampled(xs: [Double], ys: [Double], spacing: Double) -> Track {
        if xs.count < 2 || xs.count != ys.count || spacing <= 0 {
            return Track(xs: xs, ys: ys)
        }
        var sampleXs: [Double] = []
        var sampleYs: [Double] = []
        var next = 0.0
        var travelled = 0.0
        for index in 1..<xs.count {
            let dx = xs[index] - xs[index - 1]
            let dy = ys[index] - ys[index - 1]
            let length = hypot(dx, dy)
            if length <= 0 { continue }
            while next <= travelled + length {
                let fraction = (next - travelled) / length
                sampleXs.append(xs[index - 1] + dx * fraction)
                sampleYs.append(ys[index - 1] + dy * fraction)
                next += spacing
            }
            travelled += length
        }
        return Track(xs: sampleXs, ys: sampleYs)
    }

    /// 路程裡有多大比例是在重複走已經走過的路（0 到 1）。只算「後來的
    /// 那一遍」：原路去、原路回的一段路，回來的那一遍算重複，去的那一
    /// 遍不算。環線收尾時與開頭共用的那段起點街道也會算進來，這是對
    /// 的——它確實走了兩遍。
    static func retraceRatio(xs: [Double], ys: [Double]) -> Double {
        let track = resampled(xs: xs, ys: ys, spacing: retraceSpacing)
        let count = track.xs.count
        let gap = Int(retraceMinimumGap / retraceSpacing)
        if count <= gap { return 0 }

        let reachSquared = retraceReach * retraceReach
        var repeated = 0
        for later in gap..<count {
            for earlier in 0...(later - gap) {
                let dx = track.xs[later] - track.xs[earlier]
                let dy = track.ys[later] - track.ys[earlier]
                if dx * dx + dy * dy < reachSquared {
                    repeated += 1
                    break
                }
            }
        }
        return Double(repeated) / Double(count)
    }

    // MARK: - 方向箭頭

    /// 方向箭頭落在離起點多少米的地方。起點處留半個間距、終點前留四
    /// 分之一個間距，免得箭頭壓在起點旗子上。
    static func arrowDistances(total: Double) -> [Double] {
        var distances: [Double] = []
        let spacing = min(max(total / arrowCount, arrowMinimumSpacing), arrowMaximumSpacing)
        var position = spacing / 2.0
        while position + spacing / 4.0 <= total {
            distances.append(position)
            position += spacing
        }
        return distances
    }

    /// 地圖點空間裡的一個方向向量對應的方位角（度，0 到 360 之間，
    /// 正北為 0，順時針為正）。地圖點的 y 軸朝南，所以北方對應 `dy` 為負。
    static func headingDegrees(dx: Double, dy: Double) -> Double {
        let degrees = atan2(dx, -dy) * 180.0 / Double.pi
        return degrees < 0 ? degrees + 360.0 : degrees
    }

    // MARK: - 估算

    /// 跑完這段距離消耗的千卡，粗略估算。
    static func kilocalories(distance: Double) -> Double {
        assumedBodyMass * (distance / 1_000.0) * kilocaloriesPerKilogramKilometre
    }
}
