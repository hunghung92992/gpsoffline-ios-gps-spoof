// RemotePairingTunnelProvider.swift — Real implementation using the Rust bridge.
// Calls the C ABI (rb_tunnel_*, rb_location_*) linked statically from
// librust_bridge.a + libidevice_ffi.a. All FFI calls run on a dedicated
// serial queue because idevice-ffi handles are NOT thread-safe.

import Foundation
import CoreLocation
import Combine

// MARK: - FFI declarations (linked from librust_bridge.a)

@_silgen_name("rb_tunnel_new")
func _rb_tunnel_new() -> OpaquePointer?

@_silgen_name("rb_tunnel_configure")
func _rb_tunnel_configure(_ t: OpaquePointer?, _ ip: UnsafePointer<CChar>?, _ port: UInt16, _ path: UnsafePointer<CChar>?) -> Int32

@_silgen_name("rb_tunnel_open")
func _rb_tunnel_open(_ t: OpaquePointer?) -> Int32

@_silgen_name("rb_tunnel_check")
func _rb_tunnel_check(_ t: OpaquePointer?) -> Int32

@_silgen_name("rb_tunnel_disconnect")
func _rb_tunnel_disconnect(_ t: OpaquePointer?) -> Int32

@_silgen_name("rb_location_set")
func _rb_location_set(_ t: OpaquePointer?, _ lat: Double, _ lng: Double) -> Int32

@_silgen_name("rb_location_clear")
func _rb_location_clear(_ t: OpaquePointer?) -> Int32

@_silgen_name("rb_last_error")
func _rb_last_error() -> UnsafePointer<CChar>?

private func lastError() -> String {
    guard let p = _rb_last_error() else { return "unknown" }
    return String(cString: p)
}

// MARK: - Provider

public final class RemotePairingTunnelProvider: ObservableObject, LocationSpoofProvider {

    @Published public var state = TunnelState()
    public var playbackSpeed: Double?
    public var loopbackIP: String = "10.7.0.1"
    public var rppairingPort: UInt16 = 49152

    /// Serial queue: idevice-ffi handles are not thread-safe.
    private let ffiQueue = DispatchQueue(label: "idevice.ffi.serial")
    private var tunnel: OpaquePointer?
    private var pairingPath: String?

    public init() {}

    // MARK: LocationSpoofProvider

    public func loadPairingFile(at url: URL) async -> Bool {
        let path = url.path
        let exists = FileManager.default.fileExists(atPath: path)
        if exists {
            ffiQueue.sync { pairingPath = path }
        }
        return exists
    }

    public func connect() async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            ffiQueue.async { [self] in
                // Fresh tunnel each connect attempt
                if tunnel != nil {
                    _ = _rb_tunnel_disconnect(tunnel)
                    tunnel = nil
                }

                guard let path = pairingPath, !path.isEmpty else {
                    DispatchQueue.main.async {
                        self.state.errorMessage = "Chưa nạp tệp ghim đôi (.plist)"
                    }
                    cont.resume(returning: false)
                    return
                }

                guard let t = _rb_tunnel_new() else {
                    DispatchQueue.main.async {
                        self.state.errorMessage = "Không cấp phát được tunnel"
                    }
                    cont.resume(returning: false)
                    return
                }
                tunnel = t

                let cfg = path.withCString { cPath in
                    loopbackIP.withCString { cIP in
                        _rb_tunnel_configure(t, cIP, rppairingPort, cPath)
                    }
                }
                guard cfg == 0 else {
                    DispatchQueue.main.async {
                        self.state.errorMessage = "Cấu hình lỗi: \(lastError())"
                    }
                    cont.resume(returning: false)
                    return
                }

                let rc = _rb_tunnel_open(t)
                if rc != 0 {
                    DispatchQueue.main.async {
                        self.state.errorMessage = "Mở đường hầm lỗi: \(lastError())"
                    }
                    cont.resume(returning: false)
                    return
                }

                let connected = _rb_tunnel_check(t) == 1
                DispatchQueue.main.async {
                    self.state.isConnected = connected
                    self.state.lastUpdate = Date()
                }
                cont.resume(returning: connected)
            }
        }
    }

    public func disconnect() {
        ffiQueue.async { [self] in
            if let t = tunnel {
                _ = _rb_tunnel_disconnect(t)
                tunnel = nil
            }
            DispatchQueue.main.async {
                self.state = TunnelState()
            }
        }
    }

    public func setLocation(lat: Double, lng: Double) async -> LocationSpoofResult {
        await withCheckedContinuation { (cont: CheckedContinuation<LocationSpoofResult, Never>) in
            ffiQueue.async { [self] in
                guard let t = tunnel else {
                    cont.resume(returning: .notConnected)
                    return
                }
                let rc = _rb_location_set(t, lat, lng)
                if rc == 0 {
                    DispatchQueue.main.async {
                        self.state.currentLat = lat
                        self.state.currentLng = lng
                        self.state.lastUpdate = Date()
                        self.state.isConnected = true
                    }
                    cont.resume(returning: .success(lat: lat, lng: lng, speed: 0, course: 0))
                } else {
                    let err = lastError()
                    DispatchQueue.main.async {
                        self.state.errorMessage = err
                    }
                    cont.resume(returning: .error(err))
                }
            }
        }
    }

    public func clearLocation() async -> LocationSpoofResult {
        await withCheckedContinuation { (cont: CheckedContinuation<LocationSpoofResult, Never>) in
            ffiQueue.async { [self] in
                guard let t = tunnel else {
                    cont.resume(returning: .notConnected)
                    return
                }
                let rc = _rb_location_clear(t)
                if rc == 0 {
                    cont.resume(returning: .success(lat: 0, lng: 0, speed: 0, course: 0))
                } else {
                    cont.resume(returning: .error(lastError()))
                }
            }
        }
    }

    public func isConnected() -> Bool {
        ffiQueue.sync {
            tunnel != nil && _rb_tunnel_check(tunnel) == 1
        }
    }
}
