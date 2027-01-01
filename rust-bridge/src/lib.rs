// rust-bridge — High-level C ABI over idevice-ffi for system-wide GPS
// location simulation via an RPPairing tunnel (WireGuard loopback 10.7.0.1).
//
// All signatures mirror ffi/examples/location_simulation.c and
// cpp/examples/tunnel_app_service.cpp from jkcoxson/idevice v0.1.69.

use std::ffi::{c_char, c_int, CStr, CString};
use std::ptr;

use once_cell::sync::Lazy;
use tokio::runtime::Runtime;

// ---------------------------------------------------------------------------
// Runtime — single shared multi-thread tokio runtime for run_sync-style calls
// ---------------------------------------------------------------------------
static RUNTIME: Lazy<Runtime> = Lazy::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("failed to build tokio runtime")
});

// ---------------------------------------------------------------------------
// Last-error buffer (single-threaded use assumed from Swift; guarded by mutex)
// ---------------------------------------------------------------------------
static LAST_ERROR: Lazy<std::sync::Mutex<CString>> =
    Lazy::new(|| std::sync::Mutex::new(CString::new("no error").unwrap()));

fn set_error(msg: &str) {
    let ok = CString::new(msg).unwrap_or_else(|_| CString::new("invalid error message").unwrap());
    *LAST_ERROR.lock().unwrap() = ok;
}

/// Copy an FfiError from idevice-ffi into the last-error buffer.
/// `err` must be a valid IdeviceFfiError* (code: i32, message: *const c_char),
/// freed afterwards with idevice_error_free.
unsafe fn take_ffi_error(err: *mut idevice_ffi::IdeviceFfiError) -> c_int {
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
    idevice_ffi::idevice_error_free(err);
    code
}

// ---------------------------------------------------------------------------
// Tunnel opaque handle
// ---------------------------------------------------------------------------
pub struct RpTunnel {
    /// sockaddr_in built from host ip + port (AF_INET), kept for reconnects
    sockaddr: [u8; 16],
    sockaddr_len: u32,
    host_label: CString,
    pairing_path: CString,
    provider: *mut idevice_ffi::IdeviceProviderHandle,
    core_device: *mut idevice_ffi::CoreDeviceProxyHandle,
    adapter: *mut idevice_ffi::AdapterHandle,
    handshake: *mut idevice_ffi::RsdHandshakeHandle,
    remote_server: *mut idevice_ffi::RemoteServerHandle,
    location_sim: *mut idevice_ffi::LocationSimulationHandle<'static>,
}

impl RpTunnel {
    unsafe fn drop_chain(&mut self) {
        if !self.location_sim.is_null() {
            idevice_ffi::location_simulation_free(self.location_sim);
            self.location_sim = ptr::null_mut();
        }
        if !self.remote_server.is_null() {
            idevice_ffi::remote_server_free(self.remote_server);
            self.remote_server = ptr::null_mut();
        }
        if !self.handshake.is_null() {
            idevice_ffi::rsd_handshake_free(self.handshake);
            self.handshake = ptr::null_mut();
        }
        if !self.adapter.is_null() {
            idevice_ffi::adapter_free(self.adapter);
            self.adapter = ptr::null_mut();
        }
        if !self.core_device.is_null() {
            idevice_ffi::core_device_proxy_free(self.core_device);
            self.core_device = ptr::null_mut();
        }
        if !self.provider.is_null() {
            idevice_ffi::idevice_provider_free(self.provider);
            self.provider = ptr::null_mut();
        }
    }
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

/// Allocate an empty tunnel object. Call rb_tunnel_configure then rb_tunnel_open.
#[no_mangle]
pub extern "C" fn rb_tunnel_new() -> *mut RpTunnel {
    let t = Box::new(RpTunnel {
        sockaddr: [0; 16],
        sockaddr_len: 0,
        host_label: CString::new("SwiftGPS").unwrap(),
        pairing_path: CString::new("").unwrap(),
        provider: ptr::null_mut(),
        core_device: ptr::null_mut(),
        adapter: ptr::null_mut(),
        handshake: ptr::null_mut(),
        remote_server: ptr::null_mut(),
        location_sim: ptr::null_mut(),
    });
    Box::into_raw(t)
}

/// Store connection parameters (ip, port, pairing file path).
/// IPv4 expected (WireGuard loopback 10.7.0.1). Returns 0 on success.
///
/// # Safety
/// `tunnel`, `ip`, `pairing_path` must be valid C strings / tunnel pointer.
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

    // Build sockaddr_in: family(2 bytes LE on iOS) + port(BE) + addr(BE) + zero
    let mut sa = [0u8; 16];
    sa[0..2].copy_from_slice(&2u16.to_ne_bytes()); // AF_INET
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

/// Open the RPPairing tunnel and bring up LocationSimulation readiness:
/// pairing file read -> TCP provider -> CoreDeviceProxy -> RSD handshake.
/// (Adapter stream + RemoteServer are created lazily by rb_location_set,
/// since a fresh stream is needed for each simulation session.)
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
    let mut pairing: *mut idevice_ffi::IdevicePairingFile = ptr::null_mut();
    let err = idevice_ffi::idevice_pairing_file_read(t.pairing_path.as_ptr(), &mut pairing);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 2) TCP provider toward device RPPairing port (over WireGuard loopback)
    let mut provider: *mut idevice_ffi::IdeviceProviderHandle = ptr::null_mut();
    let err = idevice_ffi::idevice_tcp_provider_new(
        t.sockaddr.as_ptr() as *const _,
        pairing,
        t.host_label.as_ptr(),
        &mut provider,
    );
    idevice_ffi::idevice_pairing_file_free(pairing);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.provider = provider;

    // 3) CoreDeviceProxy connect (exercises pairing verification)
    let mut core_device: *mut idevice_ffi::CoreDeviceProxyHandle = ptr::null_mut();
    let err = idevice_ffi::core_device_proxy_connect(t.provider, &mut core_device);
    if !err.is_null() {
        let rc = take_ffi_error(err);
        idevice_ffi::idevice_provider_free(t.provider);
        t.provider = ptr::null_mut();
        return rc;
    }
    t.core_device = core_device;

    set_error("tunnel open");
    0
}

/// Cheap liveness probe: 1 = tunnel chain intact, 0 = not open, -1 = bad args.
#[no_mangle]
pub unsafe extern "C" fn rb_tunnel_check(tunnel: *const RpTunnel) -> c_int {
    if tunnel.is_null() {
        return -1;
    }
    let t = &*tunnel;
    if t.provider.is_null() || t.core_device.is_null() {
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

/// Establish (or re-establish) the RSD session and push (lat, lng).
/// Safe to call repeatedly at 1 Hz for route playback; if the previous
/// session dropped, a fresh adapter stream / RemoteServer is created.
///
/// # Safety
/// `tunnel` must be opened via rb_tunnel_open.
#[no_mangle]
pub unsafe extern "C" fn rb_location_set(
    tunnel: *mut RpTunnel,
    lat: f64,
    lng: f64,
) -> c_int {
    if tunnel.is_null() {
        set_error("rb_location_set: null tunnel");
        return -1;
    }
    let t = &mut *tunnel;
    if t.provider.is_null() || t.core_device.is_null() {
        set_error("rb_location_set: tunnel not open (call rb_tunnel_open first)");
        return -2;
    }

    // If a previous session exists, release it; each set uses a fresh stream
    // because DVT RemoteServer consumes the socket.
    if !t.location_sim.is_null() {
        idevice_ffi::location_simulation_free(t.location_sim);
        t.location_sim = ptr::null_mut();
    }
    if !t.remote_server.is_null() {
        idevice_ffi::remote_server_free(t.remote_server);
        t.remote_server = ptr::null_mut();
    }
    if !t.handshake.is_null() {
        idevice_ffi::rsd_handshake_free(t.handshake);
        t.handshake = ptr::null_mut();
    }
    if !t.adapter.is_null() {
        idevice_ffi::adapter_free(t.adapter);
        t.adapter = ptr::null_mut();
    }

    // 1) Fresh TCP adapter over the CoreDeviceProxy tunnel
    let mut adapter: *mut idevice_ffi::AdapterHandle = ptr::null_mut();
    let err = idevice_ffi::core_device_proxy_create_tcp_adapter(t.core_device, &mut adapter);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.adapter = adapter;

    // 2) RSD port
    let mut rsd_port: u16 = 0;
    let err = idevice_ffi::core_device_proxy_get_server_rsd_port(t.core_device, &mut rsd_port);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 3) Connect stream to RSD port
    let mut stream: *mut idevice_ffi::ReadWriteOpaque = ptr::null_mut();
    let err = idevice_ffi::adapter_connect(adapter, rsd_port, &mut stream);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 4) RSD handshake
    let mut handshake: *mut idevice_ffi::RsdHandshakeHandle = ptr::null_mut();
    let err = idevice_ffi::rsd_handshake_new(stream, &mut handshake);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.handshake = handshake;

    // 5) RemoteServer (DVT) over RSD
    let mut remote_server: *mut idevice_ffi::RemoteServerHandle = ptr::null_mut();
    let err = idevice_ffi::remote_server_connect_rsd(adapter, handshake, &mut remote_server);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.remote_server = remote_server;

    // 6) LocationSimulation client
    let mut loc: *mut idevice_ffi::LocationSimulationHandle<'static> = ptr::null_mut();
    let err = idevice_ffi::location_simulation_new(remote_server, &mut loc);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.location_sim = loc;

    // 7) Push coordinates
    let err = idevice_ffi::location_simulation_set(loc, lat, lng);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    set_error("ok");
    0
}

/// Send clear_location (restore real GPS). Keeps the tunnel alive for reuse.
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
    let err = idevice_ffi::location_simulation_clear(t.location_sim);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // Tear the session down but keep provider/core_device for a later reopen.
    idevice_ffi::location_simulation_free(t.location_sim);
    t.location_sim = ptr::null_mut();
    idevice_ffi::remote_server_free(t.remote_server);
    t.remote_server = ptr::null_mut();
    idevice_ffi::rsd_handshake_free(t.handshake);
    t.handshake = ptr::null_mut();
    idevice_ffi::adapter_free(t.adapter);
    t.adapter = ptr::null_mut();

    set_error("ok");
    0
}

// ---------------------------------------------------------------------------
// Error access / string helpers
// ---------------------------------------------------------------------------

/// Returns pointer to the last error message (valid until the next rb_* call).
#[no_mangle]
pub extern "C" fn rb_last_error() -> *const c_char {
    LAST_ERROR.lock().unwrap().as_ptr()
}

/// Free strings returned by rust-bridge (none currently, kept for ABI stability).
#[no_mangle]
pub unsafe extern "C" fn rb_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(std::ffi::CString::from_raw(s));
    }
}

/// ABI version of this bridge (bump when the C surface changes).
#[no_mangle]
pub extern "C" fn rb_bridge_version() -> c_int {
    1
}
