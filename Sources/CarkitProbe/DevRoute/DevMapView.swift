import MapKit
import SwiftUI

private final class MapAnnotation: MKPointAnnotation {
    enum Kind {
        case destination
        case simulated
        case headingArrow
        case drawing
        case drawingStart
        case drawingEnd
        case arrow
    }

    var kind: Kind = .destination
    var bearing: Double = 0
}

private final class MapPolyline: MKPolyline {
    enum Style {
        case selectedRoute
        case alternativeRoute
        case path
        case drawing
        case loop
    }

    var style: Style = .path
}

/// 開發者路地圖：顯示目的地、模擬位置、手繪點、備選路線、一般路徑
/// 與環線箭頭；點按地圖把座標交回控制器（一般模式設目的地，
/// 手繪模式追加點位）。
struct DevMapView: UIViewRepresentable {
    var center: CLLocationCoordinate2D
    var destination: LocationTarget?
    var simulatedCoordinate: CLLocationCoordinate2D?
    /// 模擬位置的即時航向（度）。非 nil 時模擬標記改用可旋轉方向
    /// 箭頭（軌跡模擬／搖桿進行中）；nil 時用一般圖釘。
    var simulatedBearing: Double?
    /// 起跑預覽：路徑已備妥未開始時，在起點以首段航向顯示箭頭。
    var previewStart: (coordinate: CLLocationCoordinate2D, bearing: Double)?
    var mapSource: MapSource = .apple
    var drawingPoints: [CLLocationCoordinate2D]
    var pathCoordinates: [CLLocationCoordinate2D]
    var alternatives: [RouteAlternative]
    var selectedAlternativeIndex: Int
    var loopCandidate: LoopRouteCandidate?
    var onTap: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = false
        mapView.pointOfInterestFilter = .includingAll
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.cancelsTouchesInView = false
        mapView.addGestureRecognizer(tap)
        context.coordinator.mapView = mapView
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.updateCenterIfNeeded(center, in: mapView)
        context.coordinator.applyMapSource(mapSource, in: mapView)

        mapView.removeAnnotations(mapView.annotations)
        // 瓦片 overlay 由圖源管理，不跟路線折線一起清。
        mapView.removeOverlays(mapView.overlays.filter { !($0 is MKTileOverlay) })

        if let destination {
            let annotation = MapAnnotation()
            annotation.kind = .destination
            annotation.coordinate = destination.coordinate
            annotation.title = destination.name
            annotation.subtitle = destination.subtitle
            mapView.addAnnotation(annotation)
        }
        if let simulatedCoordinate {
            let annotation = MapAnnotation()
            annotation.coordinate = simulatedCoordinate
            if let simulatedBearing {
                annotation.kind = .headingArrow
                annotation.bearing = simulatedBearing
            } else {
                annotation.kind = .simulated
                annotation.title = "模擬位置"
            }
            mapView.addAnnotation(annotation)
        } else if let previewStart {
            let annotation = MapAnnotation()
            annotation.kind = .headingArrow
            annotation.coordinate = previewStart.coordinate
            annotation.bearing = previewStart.bearing
            mapView.addAnnotation(annotation)
        }
        for (index, point) in drawingPoints.enumerated() {
            let annotation = MapAnnotation()
            if index == 0 {
                annotation.kind = .drawingStart
            } else if index == drawingPoints.count - 1 {
                annotation.kind = .drawingEnd
            } else {
                annotation.kind = .drawing
            }
            annotation.coordinate = point
            annotation.title = "手繪點 \(index + 1)"
            mapView.addAnnotation(annotation)
        }
        if let loopCandidate {
            for arrow in loopCandidate.arrows {
                let annotation = MapAnnotation()
                annotation.kind = .arrow
                annotation.coordinate = arrow.coordinate
                annotation.bearing = arrow.bearing
                mapView.addAnnotation(annotation)
            }
        }

        for (index, alternative) in alternatives.enumerated() {
            let line = MapPolyline(points: alternative.points, count: alternative.points.count)
            line.style = index == selectedAlternativeIndex ? .selectedRoute : .alternativeRoute
            mapView.addOverlay(line)
        }
        if pathCoordinates.count >= 2 {
            let line = MapPolyline(coordinates: pathCoordinates, count: pathCoordinates.count)
            line.style = drawingPoints.isEmpty ? .path : .drawing
            mapView.addOverlay(line)
        }
        if let loopCandidate, loopCandidate.coordinates.count >= 2 {
            let line = MapPolyline(
                coordinates: loopCandidate.coordinates,
                count: loopCandidate.coordinates.count
            )
            line.style = .loop
            mapView.addOverlay(line)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onTap: (CLLocationCoordinate2D) -> Void
        weak var mapView: MKMapView?
        private var appliedCenter: CLLocationCoordinate2D?
        private var appliedSource: MapSource?

        init(onTap: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onTap = onTap
        }

        /// 切換地圖來源：非 Apple 來源以 MKTileOverlay 取代底圖。
        func applyMapSource(_ source: MapSource, in mapView: MKMapView) {
            guard appliedSource != source else { return }
            appliedSource = source
            for overlay in mapView.overlays where overlay is MKTileOverlay {
                mapView.removeOverlay(overlay)
            }
            guard let template = source.tileURLTemplate else { return }
            let tileOverlay = MKTileOverlay(urlTemplate: template)
            tileOverlay.canReplaceMapContent = true
            tileOverlay.maximumZ = source.maximumZoomLevel
            tileOverlay.tileSize = CGSize(width: 256, height: 256)
            mapView.addOverlay(tileOverlay, level: .aboveRoads)
        }

        /// 方向箭頭的旋轉量：航向扣掉地圖相機朝向——使用者雙指旋轉
        /// Apple 地圖視角時，箭頭同步補償、保持指向真實航向（方向鎖定）。
        private func arrowTransform(bearing: Double, mapView: MKMapView) -> CGAffineTransform {
            let effective = (bearing - mapView.camera.heading) * .pi / 180
            return CGAffineTransform(rotationAngle: effective)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            for annotation in mapView.annotations {
                guard let annotation = annotation as? MapAnnotation,
                      annotation.kind == .headingArrow,
                      let view = mapView.view(for: annotation) else { continue }
                view.transform = arrowTransform(bearing: annotation.bearing, mapView: mapView)
            }
        }

        /// 導航箭頭圖形（朝上為正北），畫一次重用。
        private static let arrowImage: UIImage = {
            let size = CGSize(width: 34, height: 34)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 17, y: 2))
                path.addLine(to: CGPoint(x: 28, y: 30))
                path.addLine(to: CGPoint(x: 17, y: 23.5))
                path.addLine(to: CGPoint(x: 6, y: 30))
                path.close()
                UIColor.systemBlue.setFill()
                UIColor.white.setStroke()
                path.lineWidth = 1.6
                path.fill()
                path.stroke()
            }
        }()

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let mapView else { return }
            let point = recognizer.location(in: mapView)
            onTap(mapView.convert(point, toCoordinateFrom: mapView))
        }

        func updateCenterIfNeeded(_ center: CLLocationCoordinate2D, in mapView: MKMapView) {
            if let appliedCenter,
               GeoMath.distance(from: appliedCenter, to: center) < 1 {
                return
            }
            appliedCenter = center
            let region = MKCoordinateRegion(
                center: center,
                latitudinalMeters: 1_200,
                longitudinalMeters: 1_200
            )
            mapView.setRegion(region, animated: false)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tileOverlay = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tileOverlay)
            }
            guard let line = overlay as? MapPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            switch line.style {
            case .selectedRoute:
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 6
            case .alternativeRoute:
                renderer.strokeColor = UIColor.systemGray.withAlphaComponent(0.65)
                renderer.lineWidth = 4
            case .path:
                renderer.strokeColor = .systemGreen
                renderer.lineWidth = 5
            case .drawing:
                renderer.strokeColor = .systemOrange
                renderer.lineWidth = 4
            case .loop:
                renderer.strokeColor = .systemPurple
                renderer.lineWidth = 5
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let annotation = annotation as? MapAnnotation else { return nil }
            switch annotation.kind {
            case .destination:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "destination")
                view.pinTintColor = .systemRed
                view.canShowCallout = true
                return view
            case .simulated:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "simulated")
                view.pinTintColor = .systemBlue
                view.canShowCallout = true
                return view
            case .headingArrow:
                let identifier = "heading-arrow"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.image = Self.arrowImage
                view.centerOffset = .zero
                view.canShowCallout = false
                view.transform = arrowTransform(bearing: annotation.bearing, mapView: mapView)
                return view
            case .drawing:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "drawing")
                view.pinTintColor = .systemOrange
                return view
            case .drawingStart:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "drawingStart")
                view.pinTintColor = .systemGreen
                return view
            case .drawingEnd:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "drawingEnd")
                view.pinTintColor = .systemBlue
                return view
            case .arrow:
                let identifier = "loop-arrow"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
                let label = (view.subviews.first as? UILabel) ?? {
                    let label = UILabel(frame: view.bounds)
                    label.textAlignment = .center
                    label.font = .systemFont(ofSize: 16, weight: .bold)
                    label.textColor = .systemPurple
                    label.text = "▲"
                    view.addSubview(label)
                    return label
                }()
                label.transform = CGAffineTransform(rotationAngle: annotation.bearing * .pi / 180)
                return view
            }
        }
    }
}

/// 地圖浮層搖桿盤：死區 0.14，死區外把出力線性重映射到 0–1；
/// 輸出 x 向東為正、y 向北為正。
struct JoystickPadView: View {
    var onVector: (JoystickVector) -> Void
    @State private var knobVector = JoystickVector.zero

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let radius = side / 2
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.45))
                    .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
                Text("北").font(.caption2).foregroundColor(.white)
                    .offset(y: -radius + 12)
                Text("南").font(.caption2).foregroundColor(.white)
                    .offset(y: radius - 12)
                Text("西").font(.caption2).foregroundColor(.white)
                    .offset(x: -radius + 12)
                Text("東").font(.caption2).foregroundColor(.white)
                    .offset(x: radius - 12)
                Circle()
                    .fill(Color.blue.opacity(0.85))
                    .frame(width: 54, height: 54)
                    .offset(
                        x: knobVector.x * radius * 0.62,
                        y: -knobVector.y * radius * 0.62
                    )
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let raw = JoystickVector(
                            x: value.translation.width / radius,
                            y: -value.translation.height / radius
                        )
                        knobVector = raw
                        onVector(Self.remapped(raw))
                    }
                    .onEnded { _ in
                        knobVector = .zero
                        onVector(.zero)
                    }
            )
        }
    }

    static func remapped(_ raw: JoystickVector) -> JoystickVector {
        let magnitude = hypot(raw.x, raw.y)
        guard magnitude > 0.14 else { return .zero }
        let scaled = min(1, (magnitude - 0.14) / (1 - 0.14))
        let unitX = raw.x / magnitude
        let unitY = raw.y / magnitude
        return JoystickVector(x: unitX * scaled, y: unitY * scaled)
    }
}
