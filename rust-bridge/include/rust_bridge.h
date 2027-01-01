// rust_bridge.h — C interface exposed by librust_bridge.a (see rust-bridge/src/lib.rs)
// Consumed from Swift via IdeviceFFI module (module.modulemap).
#ifndef RUST_BRIDGE_H
#define RUST_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque tunnel state (RPPairing provider + CoreDeviceProxy + RSD session).
typedef struct RpTunnel RpTunnel;

/// Allocate an empty tunnel. Configure with rb_tunnel_configure, open with rb_tunnel_open.
RpTunnel *rb_tunnel_new(void);

/// Store connection params: IPv4 (WireGuard loopback e.g. "10.7.0.1"), port
/// (default 49152), and absolute path of the RPPairing .plist.
/// Returns 0 on success, negative on error (see rb_last_error).
int rb_tunnel_configure(RpTunnel *tunnel,
                        const char *ip,
                        uint16_t port,
                        const char *pairing_path);

/// Open the tunnel: read pairing file, TCP provider, CoreDeviceProxy connect.
/// Returns 0 on success, negative on error.
int rb_tunnel_open(RpTunnel *tunnel);

/// Liveness probe: 1 = chain intact, 0 = not open, -1 = bad args.
int rb_tunnel_check(const RpTunnel *tunnel);

/// Tear down everything and free the tunnel object.
int rb_tunnel_disconnect(RpTunnel *tunnel);

/// Push (lat, lng) system-wide via DVT LocationSimulation.
/// Re-establishes the RSD session each call (safe at 1 Hz).
/// Returns 0 on success, negative on error.
int rb_location_set(RpTunnel *tunnel, double lat, double lng);

/// Send clear_location (restore real GPS). Tunnel stays open for reuse.
/// Returns 0 on success, negative on error.
int rb_location_clear(RpTunnel *tunnel);

/// Pointer to last error message; valid until the next rb_* call.
const char *rb_last_error(void);

/// Free a char* returned by this bridge.
void rb_string_free(char *s);

/// ABI version.
int rb_bridge_version(void);

#ifdef __cplusplus
}
#endif

#endif /* RUST_BRIDGE_H */
