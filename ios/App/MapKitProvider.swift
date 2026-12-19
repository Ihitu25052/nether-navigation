import Foundation
import MapKit
import NavCore

/// Route source 1: Apple MapKit (free, no key; Apple throttles heavy use). No motorbike mode: "automobile" with
/// highways avoided is the closest, "walking" for short trips through alleys.
enum MapKitProvider {
    enum Mode: String, CaseIterable, Identifiable {
        case motorbike, car, walking
        var id: String { rawValue }
        var label: String {
            switch self {
            case .motorbike: "Xe máy (ô tô, tránh cao tốc)"
            case .car: "Ô tô"
            case .walking: "Đi bộ"
            }
        }
    }

    static func route(from: CLLocationCoordinate2D, to: MKMapItem, mode: Mode) async throws -> (Route, MKRoute) {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        req.destination = to
        req.transportType = mode == .walking ? .walking : .automobile
        if mode == .motorbike { req.highwayPreference = .avoid }
        req.requestsAlternateRoutes = false
        let resp = try await MKDirections(request: req).calculate()
        guard let r = resp.routes.first else { throw MKError(.directionsNotFound) }
        let steps = r.steps.map { st in
            Step(points: coordinates(st.polyline).map { ($0.latitude, $0.longitude) }, instruction: st.instructions)
        }
        return (Route(steps: steps, source: .appleMapKit, transport: mode.rawValue), r)
    }

    static func coordinates(_ line: MKPolyline) -> [CLLocationCoordinate2D] {
        var c = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: line.pointCount)
        line.getCoordinates(&c, range: NSRange(location: 0, length: line.pointCount))
        return c
    }

    /// The same JSON the Python reference reads (tools/reference/guidance.py route_from_mapkit): for bug reports.
    static func json(_ r: MKRoute, mode: Mode) -> Data {
        let steps: [[String: Any]] = r.steps.map { st in
            ["instructions": st.instructions, "distance": st.distance,
             "polyline": coordinates(st.polyline).map { [$0.latitude, $0.longitude] }]
        }
        let obj: [String: Any] = ["transportType": mode.rawValue, "steps": steps]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])) ?? Data()
    }

    /// Destination text -> a map item: coordinates as they are, a short link opened first, else Apple's search.
    static func resolve(_ input: DestinationInput, near: CLLocationCoordinate2D?) async throws -> MKMapItem {
        switch input {
        case let .coordinate(lat, lon, name):
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: lat,
                                                                                           longitude: lon)))
            item.name = name
            return item
        case let .shortLink(url, name):
            // the short link redirects to the full Google Maps URL, which carries the pin or the place name
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Mozilla/5.0 (iPhone)", forHTTPHeaderField: "User-Agent")
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let final = resp.url, let next = Destination.parse(final.absoluteString),
               next != .shortLink(final, name: nil) {
                let item = try await resolve(next, near: near)
                if item.name == nil || item.name == "Unknown Location" { item.name = name }
                return item
            }
            guard let name else { throw MKError(.placemarkNotFound) }
            return try await resolve(.search(name), near: near)
        case let .search(text):
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = text
            if let near { req.region = MKCoordinateRegion(center: near, latitudinalMeters: 50_000,
                                                          longitudinalMeters: 50_000) }
            let resp = try await MKLocalSearch(request: req).start()
            guard let item = resp.mapItems.first else { throw MKError(.placemarkNotFound) }
            return item
        }
    }
}
