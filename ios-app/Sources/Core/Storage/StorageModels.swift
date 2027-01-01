// StorageModels.swift — SwiftData models for saved places and routes.
// Persisted locally, no cloud sync (privacy).

import Foundation
import CoreLocation
import SwiftData

/// A saved place: name, coordinate, default random radius, note.
@Model
public final class SavedPlace {
    public var id: UUID = UUID()
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var defaultRandomRadius: Double  // meters (0 = fixed point)
    public var note: String
    public var createdAt: Date

    public init(name: String,
                latitude: Double,
                longitude: Double,
                defaultRandomRadius: Double = 0,
                note: String = "",
                createdAt: Date = Date()) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.defaultRandomRadius = defaultRandomRadius
        self.note = note
        self.createdAt = createdAt
    }

    public var coordinate: CLLocationCoordinate2D {
        get { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        set { latitude = newValue.latitude; longitude = newValue.longitude }
    }
}

/// A saved route: name, ordered waypoints, road-following mode,
/// default speed, and time-window config.
@Model
public final class SavedRoute {
    public var id: UUID = UUID()
    public var name: String
    /// Ordered waypoints as encoded array (lat, lng, name)
    public var waypointsJSON: Data
    public var followRoads: Bool           // true = MKDirections polyline, false = straight
    public var defaultSpeedKmh: Double
    /// Optional fixed time window (stored as epoch seconds, 0 = not set)
    public var startTimeEpoch: Date
    public var finishTimeEpoch: Date
    public var createdAt: Date

    public init(name: String,
                waypoints: [SpoofWaypoint],
                followRoads: Bool = false,
                defaultSpeedKmh: Double = 35,
                startTime: Date? = nil,
                finishTime: Date? = nil,
                createdAt: Date = Date()) {
        self.id = UUID()
        self.name = name
        self.waypointsJSON = Self.encodeWaypoints(waypoints)
        self.followRoads = followRoads
        self.defaultSpeedKmh = defaultSpeedKmh
        self.startTimeEpoch = startTime ?? Date(timeIntervalSince1970: 0)
        self.finishTimeEpoch = finishTime ?? Date(timeIntervalSince1970: 0)
        self.createdAt = createdAt
    }

    public var waypoints: [SpoofWaypoint] {
        get { Self.decodeWaypoints(waypointsJSON) }
        set { waypointsJSON = Self.encodeWaypoints(newValue) }
    }

    public var startTime: Date? {
        startTimeEpoch.timeIntervalSince1970 == 0 ? nil : startTimeEpoch
    }

    public var finishTime: Date? {
        finishTimeEpoch.timeIntervalSince1970 == 0 ? nil : finishTimeEpoch
    }

    public var totalDistance: Double {
        let wps = waypoints
        guard wps.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0 ..< wps.count - 1 {
            total += RouteInterpolator.distance(from: wps[i].coordinate,
                                                to: wps[i + 1].coordinate)
        }
        return total
    }

    // MARK: - Waypoint serialization

    struct WaypointDTO: Codable {
        let lat: Double
        let lng: Double
        let address: String?
        let pause: Double?
    }

    static func encodeWaypoints(_ wps: [SpoofWaypoint]) -> Data {
        let dtos = wps.map {
            WaypointDTO(lat: $0.coordinate.latitude,
                        lng: $0.coordinate.longitude,
                        address: $0.address,
                        pause: $0.pauseDuration)
        }
        return (try? JSONEncoder().encode(dtos)) ?? Data()
    }

    static func decodeWaypoints(_ data: Data) -> [SpoofWaypoint] {
        guard let dtos = try? JSONDecoder().decode([WaypointDTO].self, from: data) else { return [] }
        return dtos.map {
            SpoofWaypoint(
                coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng),
                timestamp: nil,
                pauseDuration: $0.pause,
                address: $0.address
            )
        }
    }
}

// MARK: - Data access helpers

public enum StorageError: Error {
    case notFound
    case saveFailed(String)
}

/// Simple container for SwiftData model container.
public enum StorageContainer {
    public static func makeContainer() throws -> ModelContainer {
        let schema = Schema([SavedPlace.self, SavedRoute.self])
        let config = ModelConfiguration("GPSData", schema: schema)
        return try ModelContainer(for: schema, configurations: [config])
    }
}