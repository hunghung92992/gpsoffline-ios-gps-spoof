// LocationSpoofProvider.swift — Abstract protocol for GPS spoofing backends
// See README in project root for usage in iOS system-wide simulation.

import Foundation
import CoreLocation
import Combine

/// Represents a point on the simulated route with optional timestamp.
public struct SpoofWaypoint: Identifiable, Codable, Equatable {
    public let id = UUID()
    public let coordinate: CLLocationCoordinate2D
    public let timestamp: Date?
    public let pauseDuration: TimeInterval? // seconds to pause at waypoint (nil = move through)
    public let address: String? // optional human-readable address

    public init(coordinate: CLLocationCoordinate2D,
                timestamp: Date? = nil,
                pauseDuration: TimeInterval? = nil,
                address: String? = nil) {
        self.coordinate = coordinate
        self.timestamp = timestamp
        self.pauseDuration = pauseDuration
        self.address = address
    }
}

/// Result of a location simulation operation.
public enum LocationSpoofResult {
    case success(lat: Double, lng: Double, speed: Double, course: Double)
    case error(String)
    case notConnected
}

/// State of the tunnel connection.
public struct TunnelState: Equatable {
    public var isConnected: Bool
    public var currentLat: Double
    public var currentLng: Double
    public var speedKmh: Double
    public var courseDeg: Double
    public var lastUpdate: Date
    public var errorMessage: String?

    public init(isConnected: Bool = false,
                lat: Double = 0, lng: Double = 0,
                speedKmh: Double = 0, courseDeg: Double = 0,
                lastUpdate: Date = Date(),
                errorMessage: String? = nil) {
        self.isConnected = isConnected
        self.currentLat = lat
        self.currentLng = lng
        self.speedKmh = speedKmh
        self.courseDeg = courseDeg
        self.lastUpdate = lastUpdate
        self.errorMessage = errorMessage
    }
}

/// Protocol for different GPS spoofing implementations.
public protocol LocationSpoofProvider: ObservableObject {
    /// Current state of the simulation (for UI binding).
    var state: TunnelState { get }

    /// Load a pairing file from the app's document storage.
    /// Returns true on success, false if the file is invalid.
    func loadPairingFile(at url: URL) async -> Bool

    /// Connect to the device via RPPairing tunnel.
    /// Returns true on success.
    func connect() async -> Bool

    /// Disconnect and clean up resources.
    func disconnect()

    /// Set a fixed coordinate.
    func setLocation(lat: Double, lng: Double) async -> LocationSpoofResult

    /// Clear the simulated location (restore real GPS).
    func clearLocation() async -> LocationSpoofResult

    /// Check tunnel liveness.
    func isConnected() -> Bool

    /// Set speed for route playback (km/h) or nil for "match time window".
    var playbackSpeed: Double? { get set }

    /// Set the WireGuard loopback IP (default 10.7.0.1).
    var loopbackIP: String { get set }

    /// Set the RPPairing port (default 49152).
    var rppairingPort: UInt16 { get set }
}