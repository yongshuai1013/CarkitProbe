import CoreLocation
import SwiftUI

/// 介面批（0.6.0）共用 chrome：Reloc 式「地圖主畫面＋浮層＋底部卡片」
/// 的共用元件——卡片分區容器、狀態膠囊、圓形浮動鈕、全屏地圖層。
/// 全部自家實作，只排版，不碰引擎。

/// 底部卡片內的分區容器：小標題＋內容，圓角底色與主卡分層。
struct CardSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground).opacity(0.85))
        )
    }
}

/// 浮在地圖上的提示卡（中斷恢復／外部呼叫訊息用）。
struct BannerCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.systemBackground).opacity(0.96))
            )
            .shadow(color: Color.black.opacity(0.22), radius: 8, x: 0, y: 3)
    }
}

extension View {
    func bannerCardStyle() -> some View {
        modifier(BannerCardModifier())
    }
}

/// 底部主卡的背景形狀：只有上方兩角圓角，底邊貼齊螢幕底。
struct TopRoundedBackground: Shape {
    var radius: CGFloat = 20

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// 地圖上的圓形浮動鈕（地點／設定入口）。
struct FloatingCircleButton: View {
    let systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.primary)
                .frame(width: 42, height: 42)
                .background(
                    Circle().fill(Color(.systemBackground).opacity(0.92))
                )
                .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
}

/// 模擬狀態膠囊（浮在地圖左上）：外設下發／搖桿／路線 phase 合成一行，
/// 進行中附停止鈕。文案屬動態狀態文字，照既定慣例以繁中呈現。
struct StatusCapsuleView: View {
    @ObservedObject var accessory: AccessorySessionController
    @ObservedObject var path: PathSimulationController
    @ObservedObject var joystick: JoystickController
    var onStop: () -> Void

    private var isActive: Bool {
        if accessory.isRunning || joystick.isRunning { return true }
        switch path.phase {
        case .preparing, .moving, .paused, .stopping: return true
        case .idle, .arrived, .failed: return false
        }
    }

    private var statusText: String {
        if accessory.isRunning {
            return "外設下發中 · 已送 \(accessory.snapshot.packetsAcknowledged) 包"
        }
        if joystick.isRunning { return "搖桿模擬中" }
        switch path.phase {
        case .preparing: return "準備下發中"
        case .moving: return "移動中"
        case .paused: return "已暫停"
        case .arrived: return "已到達"
        case .stopping: return "停止中"
        case .failed(let message): return "失敗：\(message)"
        case .idle: return "待命"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isActive ? Color.green : Color.gray)
                .frame(width: 9, height: 9)
            Text(statusText)
                .font(.footnote)
                .fontWeight(.medium)
                .lineLimit(1)
            if isActive {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.caption)
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule().fill(Color(.systemBackground).opacity(0.92))
        )
        .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
    }
}

/// 全屏地圖層：DevMapView 打底＋右側地圖來源浮動選單＋搖桿浮層盤
/// （進行中時浮在地圖右下、底部卡之上）。接線與原 DevRouteView
/// 地圖段逐項相同，只是呈現位置改為主畫面。
struct HomeMapLayer: View {
    @ObservedObject var controller: DevRouteController
    @ObservedObject var path: PathSimulationController
    @ObservedObject var joystick: JoystickController
    @ObservedObject var drawing: PathDrawingSession
    @ObservedObject var planner: RoutePlanner
    @Binding var mapSourceRaw: String
    /// 底部卡片高度：浮層控件要避開卡片，浮在卡片上方。
    var bottomInset: CGFloat

    init(controller: DevRouteController, mapSourceRaw: Binding<String>, bottomInset: CGFloat) {
        _controller = ObservedObject(wrappedValue: controller)
        _path = ObservedObject(wrappedValue: controller.pathSim)
        _joystick = ObservedObject(wrappedValue: controller.joystick)
        _drawing = ObservedObject(wrappedValue: controller.drawing)
        _planner = ObservedObject(wrappedValue: controller.routePlanner)
        _mapSourceRaw = mapSourceRaw
        self.bottomInset = bottomInset
    }

    private var mapSource: MapSource {
        MapSource(rawValue: mapSourceRaw) ?? .apple
    }

    /// 模擬進行中（路線或搖桿）才給航向，標記改用方向箭頭；
    /// 其餘時間 nil（一般圖釘）。起跑預覽只在未開始時出現。
    private var simulatedBearing: Double? {
        if path.locksDestination { return path.currentBearing }
        if joystick.isRunning { return joystick.currentBearing }
        return nil
    }

    private var previewStart: (coordinate: CLLocationCoordinate2D, bearing: Double)? {
        if path.locksDestination || joystick.isRunning { return nil }
        return path.startPreview
    }

    var body: some View {
        ZStack {
            DevMapView(
                center: controller.mapCenter,
                destination: controller.destination,
                simulatedCoordinate: path.currentCoordinate ?? joystick.currentCoordinate,
                simulatedBearing: simulatedBearing,
                previewStart: previewStart,
                mapSource: mapSource,
                drawingPoints: drawing.points,
                pathCoordinates: path.pathCoordinates,
                alternatives: planner.alternatives,
                selectedAlternativeIndex: planner.selectedIndex,
                loopCandidate: controller.loopCandidate,
                onTap: { controller.handleMapTap($0) }
            )

            // 地圖來源浮動選單：地圖右側、底部卡之上。
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    mapSourceMenu
                }
                .padding(.trailing, 10)
                Spacer()
                    .frame(height: bottomInset + 10)
            }

            // 搖桿浮層盤：進行中浮在地圖右下（來源選單上方）。
            if joystick.isRunning {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        JoystickPadView { vector in
                            joystick.updateVector(vector)
                        }
                        .frame(width: 150, height: 150)
                    }
                    .padding(.trailing, 10)
                    Spacer()
                        .frame(height: bottomInset + 64)
                }
            }
        }
    }

    private var mapSourceMenu: some View {
        Menu {
            ForEach(MapSource.allCases) { source in
                Button {
                    mapSourceRaw = source.rawValue
                } label: {
                    if source.rawValue == mapSourceRaw {
                        Label(source.title, systemImage: "checkmark")
                    } else {
                        Text(source.title)
                    }
                }
            }
        } label: {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.primary)
                .frame(width: 42, height: 42)
                .background(
                    Circle().fill(Color(.systemBackground).opacity(0.92))
                )
                .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
        }
    }
}
