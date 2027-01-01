// rust-bridge — High-level C ABI over idevice-ffi for system-wide GPS
// location simulation via an RPPairing tunnel (WireGuard loopback 10.7.0.1).
//
// All signatures and ownership rules match ffi/src/*.rs and
// ffi/examples/location_simulation.c from jkcoxson/idevice v0.1.69.

use std::ffi::{c_char, c_int, CStr, CString};
use std::ptr;

use idevice_ffi::adapter::adapter_connect;
use idevice_ffi::core_device_proxy::{
    adapter_free, core_device_proxy_connect, core_device_proxy_create_tcp_adapter,
    core_device_proxy_free, core_device_proxy_get_server_rsd_port, AdapterHandle,
    CoreDeviceProxyHandle,
};
use idevice_ffi::dvt::location_simulation::{
    location_simulation_clear, location_simulation_free, location_simulation_new,
    location_simulation_set, LocationSimulationHandle,
};
use idevice_ffi::dvt::remote_server::{
    remote_server_connect_rsd, remote_server_free, RemoteServerHandle,
};
use idevice_ffi::provider::{
    idevice_provider_free, idevice_tcp_provider_new, IdeviceProviderHandle,
};
use idevice_ffi::rsd::{rsd_handshake_free, rsd_handshake_new, RsdHandshakeHandle};
use idevice_ffi::{
    idevice_error_free, idevice_pairing_file_free, idevice_pairing_file_read, IdeviceFfiError,
    IdevicePairingFile, ReadWriteOpaque,
};
use once_cell::sync::Lazy;

// ---------------------------------------------------------------------------
// Last-error buffer (serialized from Swift; guarded by mutex)
// ---------------------------------------------------------------------------
static LAST_ERROR: Lazy<std::sync::Mutex<CString>> =
    Lazy::new(|| std::sync::Mutex::new(CString::new("no error").unwrap()));

fn set_error(msg: &str) {
    let ok = CString::new(msg).unwrap_or_else(|_| CString::new("invalid error msg").unwrap());
    *LAST_ERROR.lock().unwrap() = ok;
}

/// Copy an FfiError from idevice-ffi into the last-error buffer and free it.
unsafe fn take_ffi_error(err: *mut IdeviceFfiError) -> c_int {
    if err.is_null() {
        return 0;
    }
    let code = (*err).code;
    let msg_ptr = (*err).message;
    let detail = if msg_ptr.is_null() {
        String::new()
    } else {
        CStr::from_ptr(msg_ptr).to_string_lossy().into_owned()
    };
    set_error(&format!("error {}: {}", code, detail));
    idevice_error_free(err);
    if code == 0 {
        -1
    } else {
        code
    }
}

// ---------------------------------------------------------------------------
// sockaddr_in (AF_INET) built by hand — idevice_sockaddr is an opaque type.
// ---------------------------------------------------------------------------
#[repr(C)]
struct SockAddrIn {
    sin_family: u16,   // AF_INET = 2
    sin_port: u16,     // network byte order
    sin_addr: [u8; 4], // network byte order
    sin_zero: [u8; 8],
}

// ---------------------------------------------------------------------------
// Tunnel opaque handle
// ---------------------------------------------------------------------------
pub struct RpTunnel {
    /// Platform-native sockaddr_in bytes (AF_INET), kept for reconnects
    sockaddr: [u8; 16],
    sockaddr_len: u32,
    host_label: CString,
    pairing_path: CString,
    rsd_port: u16,
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    remote_server: *mut RemoteServerHandle,
    location_sim: *mut LocationSimulationHandle<'static>,
}

impl RpTunnel {
    /// Tear down only the DVT/RSD simulation session (keeps the TCP adapter open).
    unsafe fn drop_sim_session(&mut self) {
        // Free in strict reverse dependency order: location_sim borrows remote_server.
        if !self.location_sim.is_null() {
            location_simulation_free(self.location_sim);
            self.location_sim = ptr::null_mut();
        }
        if !self.remote_server.is_null() {
            remote_server_free(self.remote_server);
            self.remote_server = ptr::null_mut();
        }
        if !self.handshake.is_null() {
            rsd_handshake_free(self.handshake);
            self.handshake = ptr::null_mut();
        }
    }

    /// Tear down everything including the underlying TCP adapter.
    unsafe fn drop_chain(&mut self) {
        self.drop_sim_session();
        if !self.adapter.is_null() {
            adapter_free(self.adapter);
            self.adapter = ptr::null_mut();
        }
        self.rsd_port = 0;
    }

    /// Open RSD handshake -> RemoteServer -> LocationSimulation on the existing adapter.
    unsafe fn ensure_sim_session(&mut self) -> c_int {
        if !self.location_sim.is_null() {
            return 0;
        }
        self.drop_sim_session();

        // 1) Connect stream to RSD port on the software TCP tunnel adapter
        let mut stream: *mut ReadWriteOpaque = ptr::null_mut();
        let err = adapter_connect(self.adapter, self.rsd_port, &mut stream);
        if !err.is_null() {
            return take_ffi_error(err);
        }

        // 2) RSD handshake (note: rsd_handshake_new consumes `stream` via Box::from_raw)
        let mut handshake: *mut RsdHandshakeHandle = ptr::null_mut();
        let err = rsd_handshake_new(stream, &mut handshake);
        if !err.is_null() {
            return take_ffi_error(err);
        }
        self.handshake = handshake;

        // 3) RemoteServer (DVT) over RSD
        let mut remote_server: *mut RemoteServerHandle = ptr::null_mut();
        let err = remote_server_connect_rsd(self.adapter, handshake, &mut remote_server);
        if !err.is_null() {
            self.drop_sim_session();
            return take_ffi_error(err);
        }
        self.remote_server = remote_server;

        // 4) LocationSimulation client (borrows remote_server)
        let mut loc: *mut LocationSimulationHandle<'static> = ptr::null_mut();
        let err = location_simulation_new(remote_server, &mut loc);
        if !err.is_null() {
            self.drop_sim_session();
            return take_ffi_error(err);
        }
        self.location_sim = loc;
        0
    }
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

/// Allocate an empty tunnel object. Configure then open.
#[no_mangle]
pub extern "C" fn rb_tunnel_new() -> *mut RpTunnel {
    let t = Box::new(RpTunnel {
        sockaddr: SockAddrIn {
            sin_family: 0,
            sin_port: 0,
            sin_addr: [0; 4],
            sin_zero: [0; 8],
        },
        host_label: CString::new("SwiftGPS").unwrap(),
        pairing_path: CString::new("").unwrap(),
        rsd_port: 0,
        adapter: ptr::null_mut(),
        handshake: ptr::null_mut(),
        remote_server: ptr::null_mut(),
        location_sim: ptr::null_mut(),
    });
    Box::into_raw(t)
}

/// Store connection parameters (IPv4 host, port, pairing file path).
/// Returns 0 on success, negative on error (see rb_last_error).
///
/// # Safety
/// `tunnel`, `ip`, `pairing_path` must be valid pointers / C strings.
#[no_mangle]
pub unsafe extern "C" fn rb_tunnel_configure(
    tunnel: *mut RpTunnel,
    ip: *const c_char,
    port: u16,
    pairing_path: *const c_char,
) -> c_int {
    if tunnel.is_null() || ip.is_null() || pairing_path.is_null() {
        set_error("rb_tunnel_configure: null argument");
        return -1;
    }
    let ip_str = match CStr::from_ptr(ip).to_str() {
        Ok(s) => s,
        Err(_) => {
            set_error("rb_tunnel_configure: ip is not UTF-8");
            return -2;
        }
    };
    let path_str = match CStr::from_ptr(pairing_path).to_str() {
        Ok(s) => s,
        Err(_) => {
            set_error("rb_tunnel_configure: pairing path is not UTF-8");
            return -3;
        }
    };

    let v4 = match ip_str.parse::<std::net::Ipv4Addr>() {
        Ok(v) => v,
        Err(_) => {
            set_error(&format!("invalid IPv4 address: {}", ip_str));
            return -4;
        }
    };

    // Build platform-correct sockaddr_in:
    // Darwin/BSD (iOS/macOS): sin_len(u8) + sin_family(u8) + sin_port(BE) + sin_addr(BE) + zero
    // Linux/Windows:          sin_family(u16 NE)           + sin_port(BE) + sin_addr(BE) + zero
    let mut sa = [0u8; 16];
    #[cfg(any(
        target_os = "ios",
        target_os = "macos",
        target_os = "tvos",
        target_os = "watchos",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly"
    ))]
    {
        sa[0] = 16; // sin_len = sizeof(struct sockaddr_in)
        sa[1] = 2; // AF_INET
    }
    #[cfg(not(any(
        target_os = "ios",
        target_os = "macos",
        target_os = "tvos",
        target_os = "watchos",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly"
    )))]
    {
        sa[0..2].copy_from_slice(&2u16.to_ne_bytes()); // AF_INET
    }
    sa[2..4].copy_from_slice(&port.to_be_bytes());
    sa[4..8].copy_from_slice(&v4.octets());

    (*tunnel).sockaddr = sa;
    (*tunnel).sockaddr_len = 16;
    (*tunnel).pairing_path = match CString::new(path_str) {
        Ok(p) => p,
        Err(_) => {
            set_error("pairing path contains interior NUL");
            return -5;
        }
    };
    0
}

/// Open the RPPairing tunnel:
/// pairing file read -> TCP provider -> CoreDeviceProxy -> RSD port -> software TCP adapter.
///
/// # Safety
/// `tunnel` must have been configured via rb_tunnel_configure.
#[no_mangle]
pub unsafe extern "C" fn rb_tunnel_open(tunnel: *mut RpTunnel) -> c_int {
    if tunnel.is_null() {
        set_error("rb_tunnel_open: null tunnel");
        return -1;
    }
    let t = &mut *tunnel;
    t.drop_chain();

    // 1) Read pairing file
    let mut pairing: *mut IdevicePairingFile = ptr::null_mut();
    let err = idevice_pairing_file_read(t.pairing_path.as_ptr(), &mut pairing);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 2) TCP provider toward device over WireGuard loopback.
    // NOTE: idevice_tcp_provider_new consumes `pairing` on success; only free on error.
    let mut provider: *mut IdeviceProviderHandle = ptr::null_mut();
    let err = idevice_tcp_provider_new(
        t.sockaddr.as_ptr() as *const _,
        pairing,
        t.host_label.as_ptr(),
        &mut provider,
    );
    if !err.is_null() {
        idevice_pairing_file_free(pairing);
        return take_ffi_error(err);
    }

    // 3) CoreDeviceProxy connect (provider is no longer needed afterwards)
    let mut core_device: *mut CoreDeviceProxyHandle = ptr::null_mut();
    let err = core_device_proxy_connect(provider, &mut core_device);
    idevice_provider_free(provider);
    if !err.is_null() {
        // provider creation failed: pairing file was NOT consumed — free it
        idevice_pairing_file_free(pairing);
        let rc = take_ffi_error(err);
        return rc;
    }

    // 4) Query RSD port BEFORE consuming core_device to build the TCP adapter
    let mut rsd_port: u16 = 0;
    let err = core_device_proxy_get_server_rsd_port(core_device, &mut rsd_port);
    if !err.is_null() {
        core_device_proxy_free(core_device);
        return take_ffi_error(err);
    }

    // 5) Create software TCP tunnel adapter (consumes `core_device` on both ok and err)
    let mut adapter: *mut AdapterHandle = ptr::null_mut();
    let err = core_device_proxy_create_tcp_adapter(core_device, &mut adapter);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    t.adapter = adapter;
    t.rsd_port = rsd_port;

    set_error("tunnel open");
    0
}

/// Liveness probe: 1 = chain intact, 0 = not open, -1 = bad args.
#[no_mangle]
pub unsafe extern "C" fn rb_tunnel_check(tunnel: *const RpTunnel) -> c_int {
    if tunnel.is_null() {
        return -1;
    }
    let t = &*tunnel;
    if t.adapter.is_null() {
        return 0;
    }
    1
}

/// Tear down everything and free the tunnel object itself.
#[no_mangle]
pub unsafe extern "C" fn rb_tunnel_disconnect(tunnel: *mut RpTunnel) -> c_int {
    if tunnel.is_null() {
        set_error("rb_tunnel_disconnect: null tunnel");
        return -1;
    }
    (*tunnel).drop_chain();
    drop(Box::from_raw(tunnel));
    0
}

// ---------------------------------------------------------------------------
// Location simulation
// ---------------------------------------------------------------------------

/// Push (lat, lng) system-wide via DVT LocationSimulation.
/// Keeps the DVT session open across 1 Hz ticks (required by iOS to hold
/// simulated location) and transparently re-establishes if a write fails.
///
/// # Safety
/// `tunnel` must be opened via rb_tunnel_open.
#[no_mangle]
pub unsafe extern "C" fn rb_location_set(tunnel: *mut RpTunnel, lat: f64, lng: f64) -> c_int {
    if tunnel.is_null() {
        set_error("rb_location_set: null tunnel");
        return -1;
    }
    let t = &mut *tunnel;
    if t.adapter.is_null() {
        set_error("rb_location_set: tunnel not open (call rb_tunnel_open first)");
        return -2;
    }

    let rc = t.ensure_sim_session();
    if rc != 0 {
        return rc;
    }

    let err = location_simulation_set(t.location_sim, lat, lng);
    if !err.is_null() {
        // Retry once with a fresh DVT/RSD session on the same adapter
        idevice_error_free(err);
        t.drop_sim_session();
        let rc = t.ensure_sim_session();
        if rc != 0 {
            return rc;
        }
        let err2 = location_simulation_set(t.location_sim, lat, lng);
        if !err2.is_null() {
            return take_ffi_error(err2);
        }
    }

    set_error("ok");
    0
}

/// Send clear_location (restore real GPS). Keeps the adapter alive for reuse.
///
/// # Safety
/// `tunnel` must be opened and have an active simulation session.
#[no_mangle]
pub unsafe extern "C" fn rb_location_clear(tunnel: *mut RpTunnel) -> c_int {
    if tunnel.is_null() {
        set_error("rb_location_clear: null tunnel");
        return -1;
    }
    let t = &mut *tunnel;
    if t.location_sim.is_null() {
        set_error("rb_location_clear: no active simulation session");
        return -2;
    }
    let err = location_simulation_clear(t.location_sim);
    if !err.is_null() {
        let rc = take_ffi_error(err);
        t.drop_sim_session();
        return rc;
    }

    t.drop_sim_session();
    set_error("ok");
    0
}

// ---------------------------------------------------------------------------
// Misc
// ---------------------------------------------------------------------------

/// Pointer to last error message; valid until the next rb_* call.
#[no_mangle]
pub extern "C" fn rb_last_error() -> *const c_char {
    LAST_ERROR.lock().unwrap().as_ptr()
}

/// Free strings returned by this bridge (ABI stability).
#[no_mangle]
pub unsafe extern "C" fn rb_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

/// ABI version of this bridge.
#[no_mangle]
pub extern "C" fn rb_bridge_version() -> c_int {
    1
}
