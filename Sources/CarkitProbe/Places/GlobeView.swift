import MapKit
import SwiftUI

/// 清單 3 收藏地球（照 wloc Features/Globe 形，iOS 15 以 MKMapView
/// 衛星俯瞰的球面視角實現；wloc 原版用 iOS 17 MapCamera 地球模式，
/// 15 無此 API，此為最接近形）。
///
/// 全屏地球：收藏與目前模擬位置以標籤立在球面上；點標籤的「前往」
/// 把鏡頭沿弧線飛過去並選中該點（回主流程套用）。
struct GlobeView: View {
    let favourites: [LocationTarget]
    let currentSimulated: LocationTarget?
    var onSelect: (LocationTarget) -> Void
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        ZStack(alignment: .topLeading) {
            GlobeMapView(
                favourites: favourites,
                currentSimulated: currentSimulated,
                onSelect: { target in
                    onSelect(target)
                    presentationMode.wrappedValue.dismiss()
                }
            )
            .edgesIgnoringSafeArea(.all)

            VStack(alignment: .leading, spacing: 4) {
                Text("收藏地球")
                    .font(.headline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(.systemBackground).opacity(0.85)))
                if favourites.isEmpty && currentSimulated == nil {
                    Text("尚無收藏。先收藏幾個地點，它們會立在地球上。")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color(.systemBackground).opacity(0.85)))
                }
            }
            .padding()
        }
        .navigationTitle("收藏地球")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private final class GlobeAnnotation: NSObject, MKAnnotation {
    let target: LocationTarget
    let isCurrent: Bool

    var coordinate: CLLocationCoordinate2D { target.coordinate }
    var title: String? { target.name }
    var subtitle: String? { isCurrent ? "目前模擬位置" : target.subtitle }

    init(target: LocationTarget, isCurrent: Bool) {
        self.target = target
        self.isCurrent = isCurrent
    }
}

private struct GlobeMapView: UIViewRepresentable {
    let favourites: [LocationTarget]
    let currentSimulated: LocationTarget?
    var onSelect: (LocationTarget) -> Void

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.mapType = .satelliteFlyover
        map.delegate = context.coordinator
        map.showsCompass = false
        // 初始鏡頭：高空俯瞰，讓地球以球面呈現。
        let center = favourites.first?.coordinate
            ?? currentSimulated?.coordinate
            ?? CLLocationCoordinate2D(latitude: 25.0478, longitude: 121.5170)
        let camera = MKMapCamera(
            lookingAtCenter: center,
            fromDistance: 18_000_000,
            pitch: 0,
            heading: 0
        )
        map.camera = camera
        map.addAnnotations(makeAnnotations())
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let existing = map.annotations.compactMap { $0 as? GlobeAnnotation }
        let existingIDs = Set(existing.map { $0.target.id + ($0.isCurrent ? "#cur" : "") })
        let wanted = makeAnnotations()
        let wantedIDs = Set(wanted.map { $0.target.id + ($0.isCurrent ? "#cur" : "") })
        if existingIDs != wantedIDs {
            map.removeAnnotations(existing)
            map.addAnnotations(wanted)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    private func makeAnnotations() -> [GlobeAnnotation] {
        var result = favourites.map { GlobeAnnotation(target: $0, isCurrent: false) }
        if let currentSimulated {
            result.append(GlobeAnnotation(target: currentSimulated, isCurrent: true))
        }
        return result
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onSelect: (LocationTarget) -> Void

        init(onSelect: @escaping (LocationTarget) -> Void) {
            self.onSelect = onSelect
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let globe = annotation as? GlobeAnnotation else { return nil }
            let identifier = globe.isCurrent ? "globe-current" : "globe-favourite"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            if let marker = view as? MKMarkerAnnotationView {
                marker.markerTintColor = globe.isCurrent ? .systemBlue : .systemRed
                marker.glyphImage = UIImage(systemName: globe.isCurrent ? "location.fill" : "star.fill")
            }
            view.canShowCallout = true
            let button = UIButton(type: .system)
            button.setTitle("前往", for: .normal)
            view.rightCalloutAccessoryView = button
            return view
        }

        func mapView(
            _ mapView: MKMapView,
            annotationView view: MKAnnotationView,
            calloutAccessoryControlTapped control: UIControl
        ) {
            guard let globe = view.annotation as? GlobeAnnotation else { return }
            // 鏡頭沿弧線飛向該點：先拉高再落下（兩段動畫近似 wloc 的曲線飛行）。
            let target = globe.target.coordinate
            let selected = globe.target
            let select = onSelect
            let high = MKMapCamera(
                lookingAtCenter: target,
                fromDistance: 9_000_000,
                pitch: 0,
                heading: 0
            )
            mapView.setCamera(high, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                let low = MKMapCamera(
                    lookingAtCenter: target,
                    fromDistance: 6_000,
                    pitch: 45,
                    heading: 0
                )
                mapView.setCamera(low, animated: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                select(selected)
            }
        }
    }
}
