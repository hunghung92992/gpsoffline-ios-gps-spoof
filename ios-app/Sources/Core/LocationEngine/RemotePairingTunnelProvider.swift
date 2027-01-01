// RemotePairingTunnelProvider.swift — Real implementation using IdeviceFFI.xcframework
// Uses C ABI wrapper over jkcoxson/idevice LocationSimulation service.

import Foundation
import CoreLocation
import Combine
import ObjectiveC

// MARK: - FFI Declarations

/// Opaque pointer returned by rb_tunnel_new
private typealias RpTunnelPtr = UnsafeMutableRawPointer

private final class FFI {
    static let shared = FFI()

    private init() {
        // Load the framework at runtime if embedded in app bundle
        // If linked statically, functions are available directly.
    }

    static func rb_tunnel_new() -> RpTunnelPtr? {
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_new")!.assumingMemoryBound(to: (@convention(c) () -> UnsafeMutableRawPointer?).self)
        return fn()
    }

    static func rb_tunnel_free(_ t: RpTunnelPtr?) -> Int32 {
        guard let t = t else { return 0 }
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_free")!.assumingMemoryBound(to: (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
        return fn(t)
    }

    static func rb_tunnel_configure(_ tunnel: RpTunnelPtr?, ip: String, port: UInt16, pairingPath: String) -> Int32 {
        guard let tunnel = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_configure")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>, UInt16, UnsafePointer<CChar>) -> Int32).self
        )
        let ip_c = strdup(ip)!.assumingMemoryBound(to: CChar.self)
        let path_c = strdup(pairingPath)!.assumingMemoryBound(to: CChar.self)
        let result = fn(tunnel, ip_c, port, path_c)
        free(ip_c)
        free(path_c)
        return result
    }

    static func rb_tunnel_open(_ tunnel: RpTunnelPtr?) -> Int32 {
        guard let t = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_open")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self
        )
        return fn(t)
    }

    static func rb_tunnel_check(_ tunnel: RpTunnelPtr?) -> Int32 {
        guard let t = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_check")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self
        )
        return fn(t)
    }

    static func rb_tunnel_disconnect(_ tunnel: RpTunnelPtr?) -> Int32 {
        guard let t = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_tunnel_disconnect")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self
        )
        return fn(t)
    }

    static func rb_location_set(_ tunnel: RpTunnelPtr?, lat: Double, lng: Double) -> Int32 {
        guard let t = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_location_set")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?, Double, Double) -> Int32).self
        )
        return fn(t, lat, lng)
    }

    static func rb_location_clear(_ tunnel: RpTunnelPtr?) -> Int32 {
        guard let t = tunnel else { return -1 }
        let fn = dlsym(RTLD_DEFAULT, "rb_location_clear")!.assumingMemoryBound(
            to: (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self
        )
        return fn(t)
    }

    static func rb_last_error() -> String {
        let fn = dlsym(RTLD_DEFAULT, "rb_last_error")!.assumingMemoryBound(
            to: (@convention(c) () -> UnsafePointer<CChar>).self
        )
        return String(cString: fn())
    }
}

// MARK: - RemotePairingTunnelProvider

/// Real implementation of LocationSpoofProvider using the IdeviceFFI.xcframework
/// (RPPairing tunnel over WireGuard loopback → LocationSimulation service).
public final class RemotePairingTunnelProvider: ObservableObject, LocationSpoofProvider {

    // MARK: - Public ObservableState

    @Published public private(set) var state: TunnelState = .init()
    public var playbackSpeed: Double = 35.0 { didSet { _speedSubject.send(playbackSpeed) } }
    public var loopbackIP: String = "10.7.0.1"
    public var rppairingPort: UInt16 = 49152

    // MARK: - Private

    private var tunnel: RpTunnelPtr?
    private let pairingPathSubject = CurrentValueSubject<String?, Never>(nil)
    private let _speedSubject = CurrentValueSubject<Double, Never>(35.0)

    private var timer: Timer?
    private var currentRoute: [SpoofWaypoint]?
    private var routeIndex = 0
    private var routeStart: Date?
    private var lastCoord: CLLocationCoordinate2D?

    public init() {}

    // MARK: - LocationSpoofProvider

    public func loadPairingFile(at url: URL) async -> Bool {
        let path = url.path
        pairingPathSubject.send(path)
        return FileManager.default.fileExists(atPath: path)
    }

    public func connect() async -> Bool {
        guard tunnel == nil else { return state.isConnected }

        // Create tunnel object
        guard let ptr = FFI.rb_tunnel_new() else {
            state.errorMessage = "Failed to allocate tunnel"
            return false
        }
        tunnel = ptr

        // Configure
        guard let pairingPath = pairingPathSubject.value, !pairingPath.isEmpty else {
            state.errorMessage = "Pairing file not set"
            return false
        }
        let cfg = FFI.rb_tunnel_configure(ptr, ip: loopbackIP, port: rppairingPort, pairingPath: pairingPath)
        guard cfg == 0 else {
            state.errorMessage = "Configure failed: \(FFI.rb_last_error())"
            return false
        }

        // Open tunnel
        let result = FFI.rb_tunnel_open(tunnel)
        guard result == 0 else {
            state.errorMessage = "Open tunnel failed: \(FFI.rb_last_error())"
            return false
        }

        state.isConnected = true
        state.errorMessage = nil
        return true
    }

    public func disconnect() {
        guard let t = tunnel else { return }

        // Clear location first (restore real GPS)
        FFI.rb_location_clear(t)

        // Disconnect tunnel
        FFI.rb_tunnel_disconnect(t)
        tunnel = nil
        state = .init()
        timer?.invalidate()
        timer = nil
        currentRoute = nil
    }

    public func setLocation(lat: Double, lng: Double) async -> LocationSpoofResult {
        guard let t = tunnel else {
            return .notConnected
        }
        let rc = FFI.rb_location_set(t, lat: lat, lng: lng)
        if rc == 0 {
            state.currentLat = lat
            state.currentLng = lng
            state.lastUpdate = Date()
            state.isConnected = true
            return .success(lat: lat, lng: lng, speed: 0, course: 0)
        } else {
            let err = FFI.rb_last_error()
            return .error(err)
        }
    }

    public func clearLocation() async -> LocationSpoofResult {
        guard let t = tunnel else { return .notConnected }
        let rc = FFI.rb_location_clear(t)
        if rc == 0 {
            state.isConnected = true // tunnel stays open for reuse
            return .success(lat: state.currentLat, lng: state.currentLng, speed: 0, course: 0)
        } else {
            return .error(FFI.rb_last_error())
        }
    }

    public func isConnected() -> Bool {
        var c = false
        if let t = tunnel {
            c = FFI.rb_tunnel_check(t) == 1
        }
        state.isConnected = c
        return c
    }
}

// MARK: - Helper Extension for C String duplication

fileprivate func strdup(_ s: String) -> UnsafeMutablePointer<CChar>? {
    let cString = s.cStringUsingEncoding(.utf8)!
    let ptr = malloc(cString.count)!.assumingMemoryBound(to: CChar.self)
    memcpy(ptr, cString, cString.count)
    return ptr
}