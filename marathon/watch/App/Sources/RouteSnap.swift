// Sparse routes rebuilt along the streets. Runs recorded before 0.12 kept one GPS point every 15 s
// (about 40 m apart running), so straight lines between them cut corners through buildings. For each
// gap over 20 m, Apple Maps' walking directions between the two points give the path a runner would
// have taken; it is used when it is plausibly what happened (no more than 1.5× the straight line
// plus 30 m), otherwise the straight line stays (a path across a park, a track). Done once per run,
// in the background, and cached in Application Support.

import CoreLocation
import Foundation
import MapKit
import CoachCore

@MainActor
final class RouteSnap: ObservableObject {
    static let shared = RouteSnap()

    /// startedAt → for each route gap i (point i to i+1), the coordinates along it, both ends included.
    @Published private(set) var segments: [String: [[[Double]]]] = [:]
    private var working: Set<String> = []

    private var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("snapped-routes.json")
    }

    init() {
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode([String: [[[Double]]]].self, from: d) { segments = s }
    }

    static let gapM = 20.0

    /// Whether this run's line has gaps worth rebuilding.
    static func needsSnap(_ s: CompactSession) -> Bool {
        let c = RunLook.coords(s)
        guard c.count >= 2 else { return false }
        var long = 0
        for i in 1..<c.count where dist(c[i - 1], c[i]) > gapM { long += 1 }
        return long >= max(3, c.count / 5)
    }

    static func dist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// The coordinates from route point `from` to `to` (inclusive), along the streets when rebuilt.
    func coords(_ s: CompactSession, from: Int, to: Int) -> [CLLocationCoordinate2D] {
        let c = RunLook.coords(s)
        guard let seg = segments[s.startedAt], seg.count == c.count - 1, from < to else { return Array(c[from...to]) }
        var out = [c[from]]
        for i in from..<to {
            out += seg[i].dropFirst().map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }
        }
        return out
    }

    func snapIfNeeded(_ s: CompactSession) {
        guard segments[s.startedAt] == nil, !working.contains(s.startedAt), Self.needsSnap(s) else { return }
        working.insert(s.startedAt)
        Task {
            let c = RunLook.coords(s)
            var seg: [[[Double]]] = [], snapped = 0, kept = 0
            for i in 0..<(c.count - 1) {
                let a = c[i], b = c[i + 1], d = Self.dist(a, b)
                var path = [[a.latitude, a.longitude], [b.latitude, b.longitude]]
                if d > Self.gapM, let p = await Self.walk(a, b), p.distance <= d * 1.5 + 30 {
                    let pts = p.polyline.points(), n = p.polyline.pointCount
                    path = [[a.latitude, a.longitude]] + (0..<n).map { pts[$0].coordinate }.map { [$0.latitude, $0.longitude] } + [[b.latitude, b.longitude]]
                    snapped += 1
                } else if d > Self.gapM {
                    kept += 1
                }
                seg.append(path)
            }
            segments[s.startedAt] = seg
            working.remove(s.startedAt)
            if let d = try? JSONEncoder().encode(segments) { try? d.write(to: url, options: .atomic) }
            DiagnosticsLog.shared.record("route", "rebuilt \(s.startedAt): \(snapped) gaps along streets, \(kept) kept straight")
        }
    }

    /// Walking directions between two points, paced and retried when Apple Maps throttles.
    private static func walk(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) async -> MKRoute? {
        let r = MKDirections.Request()
        r.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        r.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        r.transportType = .walking
        for attempt in 0..<3 {
            do {
                try? await Task.sleep(for: .milliseconds(250))
                return try await MKDirections(request: r).calculate().routes.first
            } catch let e as MKError where e.code == .loadingThrottled {
                try? await Task.sleep(for: .seconds(10 * (attempt + 1)))
            } catch {
                return nil
            }
        }
        return nil
    }
}
