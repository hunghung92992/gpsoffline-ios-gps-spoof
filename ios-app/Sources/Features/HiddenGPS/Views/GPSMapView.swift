// GPSMapView.swift — Interactive MapKit view with long-press pin drop,
// random-radius circle overlay, route polyline and live playback dot.

import SwiftUI
import MapKit

/// UIViewRepresentable wrapper around MKMapView for full control:
/// long-press pins, circle overlays for random radius, route polyline,
/// live playback dot, map-type switching.
public struct GPSMapView: UIViewRepresentable {
    @ObservedObject var vm: HiddenGPSViewModel

    public init(vm: HiddenGPSViewModel) {
        self.vm = vm
    }

    public func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = false
        map.mapType = vm.mapType
        map.setRegion(vm.region, animated: false)

        // Long-press to drop pin / add route waypoint
        let lp = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:)))
        lp.minimumPressDuration = 0.6
        map.addGestureRecognizer(lp)

        return map
    }

    public func updateUIView(_ map: MKMapView, context: Context) {
        map.mapType = vm.mapType
        context.coordinator.syncOverlays(on: map, vm: vm)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(vm)
    }

    public final class Coordinator: NSObject, MKMapViewDelegate {
        let vm: HiddenGPSViewModel
        private var lastSyncHash: Int = 0

        init(_ vm: HiddenGPSViewModel) {
            self.vm = vm
        }

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard gr.state == .began, let map = gr.view as? MKMapView else { return }
            let point = gr.location(in: map)
            let coord = map.convert(point, toCoordinateFrom: map)

            Task { @MainActor in
                switch vm.mapMode {
                case .pickFixedPoint:
                    vm.setFixedPoint(at: coord)
                case .pickRandomCenter:
                    vm.randomCenter = SpoofWaypoint(coordinate: coord)
                case .routeBuilder:
                    vm.addRouteWaypoint(at: coord)
                case .none:
                    break
                }
            }
        }

        /// Rebuild overlays when underlying data changes (hash-based).
        @MainActor
        func syncOverlays(on map: MKMapView, vm: HiddenGPSViewModel) {
            let lat1 = vm.fixedPoint?.coordinate.latitude ?? 0
            let lat2 = vm.randomCenter?.coordinate.latitude ?? 0
            let lat3 = vm.routeCurrentPoint?.coordinate.latitude ?? 0
            let hash = lat1.hashValue
                ^ lat2.hashValue
                ^ Int(vm.randomRadius)
                ^ vm.routeDraft.waypoints.count
                ^ lat3.hashValue
                ^ vm.mapMode.hashValue

            if hash == lastSyncHash { return }
            lastSyncHash = hash

            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)

            // Fixed point pin
            if let fp = vm.fixedPoint {
                map.addAnnotation(PinAnnotation(for: fp.coordinate, title: "Điểm GPS"))
            }

            // Random-area circle overlay
            if let rc = vm.randomCenter {
                map.addAnnotation(PinAnnotation(for: rc.coordinate, title: "Tâm Random"))
                let circle = MKCircle(center: rc.coordinate, radius: vm.randomRadius)
                map.addOverlay(circle)
            }

            // Route polyline
            if vm.routeDraft.waypoints.count >= 2 {
                let coords = vm.routeDraft.waypoints.map { $0.coordinate }
                let line = MKPolyline(coordinates: coords, count: coords.count)
                map.addOverlay(line)
            }

            // Route waypoints as pins labeled A, B, C... X
            let count = vm.routeDraft.waypoints.count
            for (i, wp) in vm.routeDraft.waypoints.enumerated() {
                let mid = UnicodeScalar(65 + i).map { String(Character($0)) } ?? "B"
                let label = i == 0 ? "A" : (i == count - 1 ? "X" : mid)
                map.addAnnotation(PinAnnotation(for: wp.coordinate, title: label))
            }

            // Live playback dot
            if let pt = vm.routeCurrentPoint {
                map.addAnnotation(PinAnnotation(for: pt.coordinate, title: "🚗"))
            }
        }

        // MARK: MKMapViewDelegate

        public func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let circle = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: circle)
                r.strokeColor = .systemBlue.withAlphaComponent(0.7)
                r.fillColor = .systemBlue.withAlphaComponent(0.15)
                r.lineWidth = 2
                return r
            }
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = .systemOrange
                r.lineWidth = 4
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        public func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is PinAnnotation else { return nil }
            let id = "pin"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.canShowCallout = true
            view.markerTintColor = .systemBlue
            return view
        }
    }
}

/// Simple pin annotation.
public final class PinAnnotation: NSObject, MKAnnotation {
    @objc public let coordinate: CLLocationCoordinate2D
    @objc public let title: String?

    public init(for coordinate: CLLocationCoordinate2D, title: String) {
        self.coordinate = coordinate
        self.title = title
    }
}
