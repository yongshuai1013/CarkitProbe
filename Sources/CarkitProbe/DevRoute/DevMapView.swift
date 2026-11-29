import MapKit
import SwiftUI

private final class MapAnnotation: MKPointAnnotation {
    enum Kind {
        case destination
        case simulated
        case drawing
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

        mapView.removeAnnotations(mapView.annotations)
        mapView.removeOverlays(mapView.overlays)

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
            annotation.kind = .simulated
            annotation.coordinate = simulatedCoordinate
            annotation.title = "模擬位置"
            mapView.addAnnotation(annotation)
        }
        for (index, point) in drawingPoints.enumerated() {
            let annotation = MapAnnotation()
            annotation.kind = .drawing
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

        init(onTap: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onTap = onTap
        }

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
            case .drawing:
                let view = MKPinAnnotationView(annotation: annotation, reuseIdentifier: "drawing")
                view.pinTintColor = .systemOrange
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
