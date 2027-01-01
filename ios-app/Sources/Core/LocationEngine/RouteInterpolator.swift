// RouteInterpolator.swift — Calculate positions along a polyline for route playback
// Supports: straight segments (A→B direct), curved segments (MKDirections polyline)
// Outputs: coordinate, speed (km/h), course (degrees from north), ETA.

import Foundation
import CoreLocation

/// Represents a point on the route being driven.
public struct RoutePoint: Equatable {
    public let coordinate: CLLocationCoordinate2D
    public let distanceTraveled: Double          // meters from start
    public let speedKmh: Double                  // km/h at this point
    public let course: Double                    // bearing in degrees (0-360, true north)
    public let elapsed: TimeInterval             // seconds since route start
    public let remainingDistance: Double         // meters to route end
    public let estimatedArrival: Date?           // nil if no finish constraint

    public init(coordinate: CLLocationCoordinate2D,
                distanceTraveled: Double,
                speedKmh: Double,
                course: Double,
                elapsed: TimeInterval,
                remainingDistance: Double,
                estimatedArrival: Date?) {
        self.coordinate = coordinate
        self.distanceTraveled = distanceTraveled
        self.speedKmh = speedKmh
        self.course = course
        self.elapsed = elapsed
        self.remainingDistance = remainingDistance
        self.estimatedArrival = estimatedArrival
    }

    public static func == (lhs: RoutePoint, rhs: RoutePoint) -> Bool {
        lhs.coordinate.latitude == rhs.coordinate.latitude &&
        lhs.coordinate.longitude == rhs.coordinate.longitude &&
        lhs.distanceTraveled == rhs.distanceTraveled &&
        lhs.speedKmh == rhs.speedKmh &&
        lhs.course == rhs.course
    }
}

/// Interpolation modes for connecting waypoints.
public enum RouteInterpolationMode: String, CaseIterable, Identifiable, Codable {
    case straight   // Direct line A→B→C (default)
    case curved     // Follow MKDirections polyline (walking/driving)

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .straight: return "Đường thẳng"
        case .curved: return "Theo bản đồ"
        }
    }
}

/// Core interpolator for GPS simulation playback.
public final class RouteInterpolator {

    // MARK: - Public properties
    public let waypoints: [SpoofWaypoint]
    public let mode: RouteInterpolationMode
    public let defaultSpeed: Double  // km/h
    public let startTime: Date?
    public let finishTime: Date?
    public let now: () -> Date

    // MARK: - Computed

    /// Total route distance in meters (Haversine sum of segments).
    public var totalDistanceMeters: Double {
        guard waypoints.count > 1 else { return 0 }
        var total = 0.0
        for i in 0 ..< waypoints.count - 1 {
            total += Self.distance(from: waypoints[i].coordinate, to: waypoints[i + 1].coordinate)
        }
        return total
    }

    /// Duration at constant defaultSpeed.
    public var expectedDuration: TimeInterval {
        guard defaultSpeed > 0 else { return .infinity }
        return totalDistanceMeters / 1000.0 / defaultSpeed * 3600.0
    }

    // MARK: - Init

    public init(waypoints: [SpoofWaypoint],
                mode: RouteInterpolationMode = .straight,
                defaultSpeed: Double = 35.0,
                startTime: Date? = nil,
                finishTime: Date? = nil,
                now: @escaping () -> Date = Date.init) {
        self.waypoints = waypoints
        self.mode = mode
        self.defaultSpeed = defaultSpeed
        self.startTime = startTime
        self.finishTime = finishTime
        self.now = now
    }

    // MARK: - Static geometry helpers

    /// Haversine distance in meters.
    public static func distance(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let earthRadius = 6_371_000.0
        let dLat = (to.latitude - from.latitude) * .pi / 180
        let dLon = (to.longitude - from.longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(from.latitude * .pi / 180) * cos(to.latitude * .pi / 180)
            * sin(dLon / 2) * sin(dLon / 2)
        let c = 2 * atan2(sqrt(a), sqrt(1 - a))
        return earthRadius * c
    }

    /// Initial bearing A→B in degrees (0-360, clockwise from true north).
    public static func bearing(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let lat1 = from.latitude * .pi / 180
        let lon1 = from.longitude * .pi / 180
        let lat2 = to.latitude * .pi / 180
        let lon2 = to.longitude * .pi / 180

        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let brg = atan2(y, x) * 180 / .pi
        return (brg + 360).truncatingRemainder(dividingBy: 360)
    }

    // MARK: - Core interpolation (pure, unit-testable)

    /// Position along the route at a given elapsed time (seconds).
    /// Pausable: pause offsets shift distance; here purely time→distance→position.
    public func position(at elapsedSeconds: TimeInterval) -> RoutePoint {
        guard waypoints.count >= 2 else {
            let c = waypoints.first?.coordinate ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)
            return RoutePoint(coordinate: c, distanceTraveled: 0, speedKmh: 0,
                              course: 0, elapsed: elapsedSeconds,
                              remainingDistance: totalDistanceMeters, estimatedArrival: nil)
        }

        let speedMs = defaultSpeed * 1000.0 / 3600.0
        let distanceTraveled = speedMs * elapsedSeconds
        var accumulated = 0.0

        for i in 0 ..< waypoints.count - 1 {
            let a = waypoints[i].coordinate
            let b = waypoints[i + 1].coordinate
            let segmentDist = Self.distance(from: a, to: b)

            if distanceTraveled <= accumulated + segmentDist {
                let intoSegment = distanceTraveled - accumulated
                let t = segmentDist > 0 ? intoSegment / segmentDist : 0
                let coord = CLLocationCoordinate2D(
                    latitude: a.latitude + t * (b.latitude - a.latitude),
                    longitude: a.longitude + t * (b.longitude - a.longitude)
                )
                let remaining = totalDistanceMeters - distanceTraveled
                return RoutePoint(
                    coordinate: coord,
                    distanceTraveled: distanceTraveled,
                    speedKmh: defaultSpeed,
                    course: Self.bearing(from: a, to: b),
                    elapsed: elapsedSeconds,
                    remainingDistance: remaining,
                    estimatedArrival: eta(remaining: remaining)
                )
            }
            accumulated += segmentDist
        }

        // Past the end — hold at final waypoint
        let last = waypoints.last!.coordinate
        return RoutePoint(coordinate: last, distanceTraveled: totalDistanceMeters,
                          speedKmh: 0, course: 0, elapsed: elapsedSeconds,
                          remainingDistance: 0, estimatedArrival: Date())
    }

    /// ETA for a given remaining distance at current defaultSpeed.
    private func eta(remaining: Double) -> Date? {
        guard defaultSpeed > 0, remaining > 0 else { return Date() }
        let sec = remaining / 1000.0 / defaultSpeed * 3600.0
        return now().addingTimeInterval(sec)
    }

    // MARK: - Optional speed jitter (±10% "traffic realism")

    /// Apply optional ±10% speed jitter for the given second, deterministic per second.
    public func jitteredSpeed(at elapsedSeconds: TimeInterval, enabled: Bool) -> Double {
        guard enabled else { return defaultSpeed }
        // Deterministic pseudo-random from the second index (stable, repeatable)
        let seed = UInt64(elapsedSeconds) &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let r = Double((seed >> 11) & 0xFFFFF) / Double(0xFFFFF)  // 0…1
        let factor = 0.9 + 0.2 * r
        return defaultSpeed * factor
    }

    // MARK: - Playback loop

    private var timer: Timer?
    private var elapsed: TimeInterval = 0
    private var onUpdate: ((RoutePoint) -> Void)?
    public private(set) var isPlaying = false
    public private(set) var progress: Double = 0.0
    public private(set) var currentPoint: RoutePoint?

    /// Start 1 Hz playback from `startTime` (or now). Calls onUpdate each second.
    public func startPlayback(onUpdate: @escaping (RoutePoint) -> Void) {
        stopPlayback()
        guard waypoints.count >= 2 else {
            onUpdate(position(at: 0))
            return
        }

        self.onUpdate = onUpdate
        elapsed = 0
        isPlaying = true

        let fire = startTime ?? Date()
        let timer = Timer(fireAt: fire, interval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            let pt = self.position(at: self.elapsed)
            self.currentPoint = pt
            self.progress = min(self.elapsed / max(self.expectedDuration, 1), 1.0)
            self.onUpdate?(pt)

            self.elapsed += 1.0
            if pt.remainingDistance <= 0 {
                self.stopPlayback()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Pause playback (keeps elapsed so resume continues at same progress).
    public func pausePlayback() {
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }

    /// Resume from the paused elapsed.
    public func resumePlayback() {
        guard !isPlaying, waypoints.count >= 2, elapsed > 0 else { return }
        startPlaybackFrom(elapsed: elapsed, onUpdate: onUpdate ?? { _ in })
    }

    /// Start (or restart) playback from an arbitrary elapsed offset (auto-reconnect).
    public func startPlaybackFrom(elapsed: TimeInterval, onUpdate: @escaping (RoutePoint) -> Void) {
        stopPlayback()
        self.elapsed = elapsed
        self.onUpdate = onUpdate
        isPlaying = true

        let timer = Timer(fireAt: Date(), interval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            let pt = self.position(at: self.elapsed)
            self.currentPoint = pt
            self.progress = min(self.elapsed / max(self.expectedDuration, 1), 1.0)
            self.onUpdate?(pt)

            self.elapsed += 1.0
            if pt.remainingDistance <= 0 {
                self.stopPlayback()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func stopPlayback() {
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }
}