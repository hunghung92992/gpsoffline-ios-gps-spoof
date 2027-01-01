// LocationEngineTests.swift — Unit tests for RouteInterpolator,
// SpeedTimeCalculator and area-uniform random coordinate generation.

import XCTest
import CoreLocation
@testable import GPSApp

final class RouteInterpolatorTests: XCTestCase {

    //MARK: - Distance (Haversine)

    func testHaversineKnownDistance() {
        // Hanoi: 21.0285, 105.8542 → Ho Chi Minh: 10.7627, 106.6603 ≈ 1130 km
        let a = CLLocationCoordinate2D(latitude: 21.0285, longitude: 105.8542)
        let b = CLLocationCoordinate2D(latitude: 10.7627, longitude: 106.6603)
        let d = RouteInterpolator.distance(from: a, to: b)
        XCTAssertEqual(d / 1000.0, 1130.0, accuracy: 30.0)
    }

    func testDistanceZero() {
        let a = CLLocationCoordinate2D(latitude: 10.0, longitude: 106.0)
        XCTAssertEqual(RouteInterpolator.distance(from: a, to: a), 0, accuracy: 0.001)
    }

    //MARK: - Bearing

    func testBearingNorth() {
        let a = CLLocationCoordinate2D(latitude: 10.0, longitude: 106.0)
        let b = CLLocationCoordinate2D(latitude: 10.1, longitude: 106.0)
        let brg = RouteInterpolator.bearing(from: a, to: b)
        XCTAssertEqual(brg, 0, accuracy: 0.5)
    }

    func testBearingEast() {
        let a = CLLocationCoordinate2D(latitude: 10.0, longitude: 106.0)
        let b = CLLocationCoordinate2D(latitude: 10.0, longitude: 106.1)
        let brg = RouteInterpolator.bearing(from: a, to: b)
        XCTAssertEqual(brg, 90, accuracy: 0.5)
    }

    func testBearingWest() {
        let a = CLLocationCoordinate2D(latitude: 10.0, longitude: 106.0)
        let b = CLLocationCoordinate2D(latitude: 10.0, longitude: 105.9)
        let brg = RouteInterpolator.bearing(from: a, to: b)
        XCTAssertEqual(brg, 270, accuracy: 0.5)
    }

    // MARK: - Interpolation

    func makeWaypoints() -> [SpoofWaypoint] {
        [
            SpoofWaypoint(coordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: 106.0)),
            SpoofWaypoint(coordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: 106.1)),
            SpoofWaypoint(coordinate: CLLocationCoordinate2D(latitude: 10.1, longitude: 106.1)),
        ]
    }

    func testPositionAtStart() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 36) // 10 m/s
        let p = it.position(at: 0)
        XCTAssertEqual(p.coordinate.latitude, 10.0, accuracy: 1e-6)
        XCTAssertEqual(p.coordinate.longitude, 106.0, accuracy: 1e-6)
        XCTAssertEqual(p.distanceTraveled, 0, accuracy: 0.5)
        XCTAssertEqual(p.course, 90, accuracy: 0.5)
    }

    func testPositionMidway() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 36) // 10 m/s
        let p = it.position(at: 300) // 3000 m traveled
        // total ≈ 11.1 km + 11.1 km ≈ 22.2 km? No — 0.1° lng ≈ 11.1 km at equator is wrong;
        // 0.1° lng at lat 10 ≈ 10.97 km, 0.1° lat ≈ 11.12 km. 3000 m lands mid-first-segment.
        XCTAssertGreaterThan(p.distanceTraveled, 0)
        XCTAssertEqual(p.speedKmh, 36, accuracy: 0.1)
        XCTAssertEqual(p.course, 90, accuracy: 0.5)
        XCTAssertEqual(p.coordinate.latitude, 10.0, accuracy: 1e-4)
    }

    func testPositionBeyondEnd() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 1000)
        let p = it.position(at: 1_000_000)
        XCTAssertEqual(p.remainingDistance, 0, accuracy: 1)
        XCTAssertEqual(p.coordinate.latitude, 10.1, accuracy: 1e-6)
        XCTAssertEqual(p.speedKmh, 0, accuracy: 0.1)
    }

    func testTotalDistancePositive() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 36)
        XCTAssertGreaterThan(it.totalDistanceMeters, 20_000)
        XCTAssertLessThan(it.totalDistanceMeters, 23_000)
    }

    // MARK: - Jitter

    func testJitterDeterministic() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 35)
        let a = it.jitteredSpeed(at: 100, enabled: true)
        let b = it.jitteredSpeed(at: 100, enabled: true)
        XCTAssertEqual(a, b, accuracy: 1e-9)
    }

    func testJitterBounds() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 35)
        for s in stride(from: 0.0, to: 3600.0, by: 7.0) {
            let v = it.jitteredSpeed(at: s, enabled: true)
            XCTAssertGreaterThanOrEqual(v, 35 * 0.9 - 0.01)
            XCTAssertLessThanOrEqual(v, 35 * 1.1 + 0.01)
        }
    }

    func testJitterDisabled() {
        let it = RouteInterpolator(waypoints: makeWaypoints(), defaultSpeed: 35)
        XCTAssertEqual(it.jitteredSpeed(at: 42, enabled: false), 35)
    }
}

final class SpeedTimeCalculatorTests: XCTestCase {

    // MARK: Mode 1 — speed priority

    func testTimeFromSpeed() throws {
        // 36 km at 36 km/h = 1 hour
        let start = Date(timeIntervalSince1970: 0)
        let finish = try SpeedTimeCalculator.timeFromSpeed(
            distanceMeters: 36_000, speedKmh: 36, startTime: start)
        XCTAssertEqual(finish.timeIntervalSince(start), 3600, accuracy: 0.1)
    }

    func testTimeFromSpeedInvalid() {
        let start = Date()
        XCTAssertThrowsError(try SpeedTimeCalculator.timeFromSpeed(
            distanceMeters: 0, speedKmh: 36, startTime: start))
        XCTAssertThrowsError(try SpeedTimeCalculator.timeFromSpeed(
            distanceMeters: 1000, speedKmh: 0, startTime: start))
    }

    func testSpeedNeeded() throws {
        // 60 km in 1 h → 60 km/h
        let start = Date(timeIntervalSince1970: 0)
        let finish = start.addingTimeInterval(3600)
        let v = try SpeedTimeCalculator.speedNeeded(distanceMeters: 60_000, start: start, finish: finish)
        XCTAssertEqual(v, 60, accuracy: 0.01)
    }

    // MARK: Mode 2 — time window

    func testPlanWithAchievableTarget() throws {
        // 36 km, 2 h window, target 36 → avg 36, slack 1 h
        let start = Date(timeIntervalSince1970: 0)
        let finish = start.addingTimeInterval(7200)
        let plan = try SpeedTimeCalculator.planWithTimeWindow(
            distanceMeters: 36_000, start: start, finish: finish,
            pauseAtWaypoints: [], targetSpeedKmh: 36)
        XCTAssertEqual(plan.averageSpeedKmh, 36, accuracy: 0.01)
        XCTAssertNil(plan.warning)
        XCTAssertEqual(plan.moveSeconds, 3600, accuracy: 1)
    }

    func testPlanTargetTooSlowRaisesToMinimum() throws {
        // 72 km in 1 h with target 30 km/h → must raise to 72 km/h + warn
        let start = Date(timeIntervalSince1970: 0)
        let finish = start.addingTimeInterval(3600)
        let plan = try SpeedTimeCalculator.planWithTimeWindow(
            distanceMeters: 72_000, start: start, finish: finish,
            pauseAtWaypoints: [], targetSpeedKmh: 30)
        XCTAssertEqual(plan.averageSpeedKmh, 72, accuracy: 0.01)
        XCTAssertNotNil(plan.warning)
    }

    func testPlanWithPauses() throws {
        // 36 km, 2 h window, 10-min pause → move budget 6600 s → min 19.6 km/h
        let start = Date(timeIntervalSince1970: 0)
        let finish = start.addingTimeInterval(7200)
        let plan = try SpeedTimeCalculator.planWithTimeWindow(
            distanceMeters: 36_000, start: start, finish: finish,
            pauseAtWaypoints: [600], targetSpeedKmh: nil)
        XCTAssertEqual(plan.averageSpeedKmh, 36_000 / 1000 / (6600 / 3600), accuracy: 0.05)
        XCTAssertEqual(plan.totalPauseSeconds, 600)
    }

    func testPlanImpossiblePausesThrow() {
        // Pause longer than the window
        let start = Date(timeIntervalSince1970: 0)
        let finish = start.addingTimeInterval(600)
        XCTAssertThrowsError(try SpeedTimeCalculator.planWithTimeWindow(
            distanceMeters: 36_000, start: start, finish: finish,
            pauseAtWaypoints: [3600], targetSpeedKmh: nil))
    }

    // MARK: fitPauses

    func testFitPausesEven() {
        let pauses = SpeedTimeCalculator.fitPauses(totalPauseBudget: 300, waypointCount: 5)
        XCTAssertNotNil(pauses)
        XCTAssertEqual(pauses?.count, 5)
        XCTAssertEqual(pauses?.reduce(0, +) ?? 0, 300, accuracy: 0.1)
    }

    func testFitPausesZero() {
        let pauses = SpeedTimeCalculator.fitPauses(totalPauseBudget: 0, waypointCount: 3)
        XCTAssertEqual(pauses, [0, 0, 0])
    }

    func testFitPausesOverflowNil() {
        // 1000 s over 2 points with 180 s cap each → impossible
        XCTAssertNil(SpeedTimeCalculator.fitPauses(totalPauseBudget: 1000, waypointCount: 2))
    }
}

final class RandomAreaTests: XCTestCase {

    /// Area-uniform random point in a circle: r = R * sqrt(random), θ uniform.
    func randomPoint(center: CLLocationCoordinate2D, radiusMeters: Double, rng: inout UInt64) -> CLLocationCoordinate2D {
        // Deterministic LCG for testability
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let u1 = Double((rng >> 33) & 0x1FFFFFFF) / Double(0x1FFFFFFF)
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let u2 = Double((rng >> 33) & 0x1FFFFFFF) / Double(0x1FFFFFFF)

        let r = radiusMeters * sqrt(u1)
        let theta = u2 * 2 * .pi
        let dLat = (r * cos(theta)) / 111_320.0
        let dLng = (r * sin(theta)) / (111_320.0 * cos(center.latitude * .pi / 180))
        return CLLocationCoordinate2D(latitude: center.latitude + dLat,
                                      longitude: center.longitude + dLng)
    }

    func testRandomPointsInsideRadius() {
        let center = CLLocationCoordinate2D(latitude: 21.0, longitude: 105.0)
        var rng: UInt64 = 42
        for _ in 0..<1000 {
            let p = randomPoint(center: center, radiusMeters: 1000, rng: &rng)
            let d = RouteInterpolator.distance(from: center, to: p)
            XCTAssertLessThanOrEqual(d, 1000.5, "point outside radius: \(d)")
            XCTAssertGreaterThanOrEqual(d, 0)
        }
    }

    func testRandomPointsDistributedTowardCenter() {
        // Area-uniform: median distance ≈ R / sqrt(2) ≈ 0.707 R
        let center = CLLocationCoordinate2D(latitude: 21.0, longitude: 105.0)
        var rng: UInt64 = 7
        var distances: [Double] = []
        for _ in 0..<2000 {
            let p = randomPoint(center: center, radiusMeters: 5000, rng: &rng)
            distances.append(RouteInterpolator.distance(from: center, to: p))
        }
        distances.sort()
        let median = distances[distances.count / 2]
        XCTAssertEqual(median, 5000 / sqrt(2), accuracy: 150)
    }
}
