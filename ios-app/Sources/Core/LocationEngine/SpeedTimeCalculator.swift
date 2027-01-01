// SpeedTimeCalculator.swift — Solve the S (distance) / v (speed) / t (time) constraint
// for route planning with two modes:
//   1. Speed-priority: start time + speed → distance & ETA
//   2. Time-window-priority: fixed start/end, distribute pauses or adjust avg speed
// Pure functions — fully unit-testable, no I/O.

import Foundation

/// Common speed presets in km/h.
public enum SpeedPreset: Double, CaseIterable, Identifiable, Codable {
    case walking = 5.0, biking = 15.0, motorbike = 35.0, car = 60.0, custom = -1.0

    public var id: String { rawValue.description }
    public var title: String {
        switch self {
        case .walking: return "Đi bộ 5 km/h"
        case .biking: return "Xe máy gấp 15 km/h"
        case .motorbike: return "Xe máy 35 km/h"
        case .car: return "Ô tô 60 km/h"
        case .custom: return "Tùy chỉnh"
        }
    }
}

/// Result of the S-v-t solve for a route.
public struct SpeedTimePlan: Equatable {
    public let start: Date
    public let finish: Date
    public let totalDistanceMeters: Double
    public let averageSpeedKmh: Double
    public let totalPauseSeconds: TimeInterval
    public let moveSeconds: TimeInterval
    public let warning: String?

    public init(start: Date,
                finish: Date,
                totalDistanceMeters: Double,
                averageSpeedKmh: Double,
                totalPauseSeconds: TimeInterval,
                moveSeconds: TimeInterval,
                warning: String? = nil) {
        self.start = start
        self.finish = finish
        self.totalDistanceMeters = totalDistanceMeters
        self.averageSpeedKmh = averageSpeedKmh
        self.totalPauseSeconds = totalPauseSeconds
        self.moveSeconds = moveSeconds
        self.warning = warning
    }
}

/// Error during speed-time calculation.
public enum SpeedTimeError: Error, LocalizedError {
    case distanceNotPositive
    case finishBeforeStart
    case speedNotPositive
    case impossibleToAchieve(desiredAvgSpeed: Double, minPossibleSpeed: Double)

    public var errorDescription: String? {
        switch self {
        case .distanceNotPositive: return "Quãng đường không hợp lệ (≤ 0 m)"
        case .finishBeforeStart: return "Thời gian kết thúc phải sau thời gian bắt đầu"
        case .speedNotPositive: return "Tốc độ không hợp lệ"
        case .impossibleToAchieve(let desired, let minSpeed):
            return "Không thể đạt tốc độ trung bình \(desired) km/h, tốc độ tối thiểu cần thiết: \(minSpeed) km/h"
        }
    }
}

// MARK: - Calculator

public enum SpeedTimeCalculator {

    // MARK: Mode 1: Speed-priority

    /// Given start time, constant speed, and distance, compute finish time.
    /// Formula: t = d / v
    public static func timeFromSpeed(distanceMeters: Double,
                                     speedKmh: Double,
                                     startTime: Date) throws -> Date {
        guard distanceMeters > 0 else { throw SpeedTimeError.distanceNotPositive }
        guard speedKmh > 0 else { throw SpeedTimeError.speedNotPositive }

        let hours = distanceMeters / 1000.0 / speedKmh
        return startTime.addingTimeInterval(hours * 3600)
    }

    /// Given start and finish times, compute required average speed (km/h).
    public static func speedNeeded(distanceMeters: Double,
                                   start: Date,
                                   finish: Date) throws -> Double {
        guard distanceMeters > 0 else { throw SpeedTimeError.distanceNotPositive }
        let elapsed = finish.timeIntervalSince(start)
        guard elapsed > 0 else { throw SpeedTimeError.finishBeforeStart }
        return (distanceMeters / 1000.0) / (elapsed / 3600.0)
    }

    // MARK: Mode 2: Time-window-priority

    /// Solve S/v/t with a fixed time window:
    /// - If targetSpeed ≥ requiredAvgSpeed: use target (leftover time = slack).
    /// - Else: raise speed to the minimum needed and warn.
    public static func planWithTimeWindow(distanceMeters: Double,
                                          start: Date,
                                          finish: Date,
                                          pauseAtWaypoints: [TimeInterval],
                                          targetSpeedKmh: Double?) throws -> SpeedTimePlan {
        guard distanceMeters > 0 else { throw SpeedTimeError.distanceNotPositive }
        let totalPause = pauseAtWaypoints.reduce(0, +)
        let availableTime = finish.timeIntervalSince(start)
        guard availableTime > 0 else { throw SpeedTimeError.finishBeforeStart }

        // Minimum moving speed needed given pauses already eat into the window
        let moveBudget = availableTime - totalPause
        guard moveBudget > 0 else {
            throw SpeedTimeError.impossibleToAchieve(
                desiredAvgSpeed: targetSpeedKmh ?? 0,
                minPossibleSpeed: (distanceMeters / 1000.0) / (availableTime / 3600.0)
            )
        }
        let minSpeed = (distanceMeters / 1000.0) / (moveBudget / 3600.0)

        let chosenSpeed: Double
        var warning: String?
        if let target = targetSpeedKmh, target >= minSpeed {
            chosenSpeed = target
        } else {
            chosenSpeed = minSpeed
            if let target = targetSpeedKmh {
                warning = "Tốc độ mục tiêu \(String(format: "%.1f", target)) km/h không đủ. "
                    + "Điều chỉnh lên \(String(format: "%.1f", minSpeed)) km/h để đến đúng giờ."
            } else {
                warning = "Dùng tốc độ tối thiểu \(String(format: "%.1f", minSpeed)) km/h để đến đúng giờ kết thúc."
            }
        }

        let moveTime = (distanceMeters / 1000.0) / chosenSpeed * 3600.0

        return SpeedTimePlan(
            start: start,
            finish: finish,
            totalDistanceMeters: distanceMeters,
            averageSpeedKmh: chosenSpeed,
            totalPauseSeconds: totalPause,
            moveSeconds: moveTime,
            warning: warning
        )
    }

    /// Distribute a pause budget evenly across waypoints (capped per point).
    /// Returns nil if the budget cannot fit within the cap.
    public static func fitPauses(totalPauseBudget: TimeInterval,
                                 waypointCount: Int,
                                 maxPausePerPoint: TimeInterval = 180) -> [TimeInterval]? {
        guard waypointCount > 0 else { return nil }
        if totalPauseBudget <= 0 {
            return Array(repeating: 0.0, count: waypointCount)
        }

        let perPoint = totalPauseBudget / Double(waypointCount)
        if perPoint > maxPausePerPoint { return nil }

        var result = Array(repeating: perPoint, count: waypointCount)
        // Assign rounding remainder to the first waypoint
        let assigned = perPoint * Double(waypointCount)
        let remainder = totalPauseBudget - assigned
        if remainder > 0 { result[0] += remainder }
        return result
    }
}