// rust-bridge — High-level C ABI over idevice-ffi for system-wide GPS
// location simulation via an RPPairing tunnel (WireGuard loopback 10.7.0.1).
//
// Signatures verified against jkcoxson/idevice v0.1.69 ffi/ sources:
//   pairing_file::idevice_pairing_file_read / idevice_pairing_file_free
//   provider::idevice_tcp_provider_new (consumes pairing file on success)
//   core_device_proxy::{connect, get_server_rsd_port, create_tcp_adapter, free, adapter_free}
//   rsd::{handshake_new, handshake_free}
//   dvt::remote_server::{connect_rsd, free}
//   dvt::location_simulation::{new, set, clear, free}
//
// idevice-ffi runs its own tokio runtime internally (run_sync), so this
// bridge does NOT need a tokio dependency.

use std::ffi::{c_char, c_int, CStr, CString};
use std::ptr;

use once_cell::sync::Lazy;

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
use idevice_ffi::errors::IdeviceFfiError;
use idevice_ffi::pairing_file::{
    idevice_pairing_file_free, idevice_pairing_file_read, IdevicePairingFile,
};
use idevice_ffi::provider::{
    idevice_provider_free, idevice_tcp_provider_new, IdeviceProviderHandle,
};
use idevice_ffi::rsd::{rsd_handshake_free, rsd_handshake_new, RsdHandshakeHandle};
use idevice_ffi::ReadWriteOpaque;

// ---------------------------------------------------------------------------
// Last-error buffer
// ---------------------------------------------------------------------------
static LAST_ERROR: Lazy<std::sync::Mutex<CString>> =
    Lazy::new(|| std::sync::Mutex::new(CString::new("no error").unwrap()));

fn set_error(msg: &str) {
    let ok = CString::new(msg).unwrap_or_else(|_| CString::new("invalid error msg").unwrap());
    *LAST_ERROR.lock().unwrap() = ok;
}

/// Copy an IdeviceFfiError into LAST_ERROR, free it, return its code.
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
    idevice_ffi::idevice_error_free(err);
    code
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
    sockaddr: SockAddrIn,
    host_label: CString,
    pairing_path: CString,
    provider: *mut IdeviceProviderHandle,
    core_device: *mut CoreDeviceProxyHandle,
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    remote_server: *mut RemoteServerHandle,
    location_sim: *mut LocationSimulationHandle<'static>,
}

impl RpTunnel {
    unsafe fn drop_chain(&mut self) {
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
        if !self.adapter.is_null() {
            adapter_free(self.adapter);
            self.adapter = ptr::null_mut();
        }
        if !self.core_device.is_null() {
            core_device_proxy_free(self.core_device);
            self.core_device = ptr::null_mut();
        }
        if !self.provider.is_null() {
            idevice_provider_free(self.provider);
            self.provider = ptr::null_mut();
        }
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
        provider: ptr::null_mut(),
        core_device: ptr::null_mut(),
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

    let t = &mut *tunnel;
    t.sockaddr = SockAddrIn {
        sin_family: 2, // AF_INET
        sin_port: port.to_be(),
        sin_addr: v4.octets(),
        sin_zero: [0; 8],
    };
    t.pairing_path = match CString::new(path_str) {
        Ok(p) => p,
        Err(_) => {
            set_error("pairing path contains interior NUL");
            return -5;
        }
    };
    0
}

/// Open the tunnel: read pairing file, TCP provider, CoreDeviceProxy connect.
/// Returns 0 on success, negative on error.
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

    // 2) TCP provider toward device RPPairing port (over WireGuard loopback).
    //    NOTE: consumes the pairing file on success — do not free it again.
    let mut provider: *mut IdeviceProviderHandle = ptr::null_mut();
    let err = idevice_tcp_provider_new(
        &t.sockaddr as *const SockAddrIn as *const idevice_ffi::util::idevice_sockaddr,
        pairing,
        t.host_label.as_ptr(),
        &mut provider,
    );
    if !err.is_null() {
        // provider creation failed: pairing file was NOT consumed — free it
        idevice_pairing_file_free(pairing);
        let rc = take_ffi_error(err);
        return rc;
    }
    t.provider = provider;

    // 3) CoreDeviceProxy connect (exercises pairing verification)
    let mut core_device: *mut CoreDeviceProxyHandle = ptr::null_mut();
    let err = core_device_proxy_connect(t.provider, &mut core_device);
    if !err.is_null() {
        let rc = take_ffi_error(err);
        idevice_provider_free(t.provider);
        t.provider = ptr::null_mut();
        return rc;
    }
    t.core_device = core_device;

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
/// Each call builds a fresh adapter stream + RemoteServer, since DVT
/// RemoteServer consumes the socket. Safe at 1 Hz.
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
    if t.provider.is_null() || t.core_device.is_null() {
        set_error("rb_location_set: tunnel not open (call rb_tunnel_open first)");
        return -2;
    }

    // Release previous session
    if !t.location_sim.is_null() {
        location_simulation_free(t.location_sim);
        t.location_sim = ptr::null_mut();
    }
    if !t.remote_server.is_null() {
        remote_server_free(t.remote_server);
        t.remote_server = ptr::null_mut();
    }
    if !t.handshake.is_null() {
        rsd_handshake_free(t.handshake);
        t.handshake = ptr::null_mut();
    }
    if !t.adapter.is_null() {
        adapter_free(t.adapter);
        t.adapter = ptr::null_mut();
    }

    // 1) Fresh TCP adapter over the CoreDeviceProxy tunnel
    let mut adapter: *mut AdapterHandle = ptr::null_mut();
    let err = core_device_proxy_create_tcp_adapter(t.core_device, &mut adapter);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.adapter = adapter;

    // 2) RSD port
    let mut rsd_port: u16 = 0;
    let err = core_device_proxy_get_server_rsd_port(t.core_device, &mut rsd_port);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 3) Connect stream to RSD port
    let mut stream: *mut ReadWriteOpaque = ptr::null_mut();
    let err = idevice_ffi::adapter::adapter_connect(adapter, rsd_port, &mut stream);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    // 4) RSD handshake (consumes the stream)
    let mut handshake: *mut RsdHandshakeHandle = ptr::null_mut();
    let err = rsd_handshake_new(stream, &mut handshake);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.handshake = handshake;

    // 5) RemoteServer (DVT) over RSD
    let mut remote_server: *mut RemoteServerHandle = ptr::null_mut();
    let err = remote_server_connect_rsd(adapter, handshake, &mut remote_server);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.remote_server = remote_server;

    // 6) LocationSimulation client
    let mut loc: *mut LocationSimulationHandle<'static> = ptr::null_mut();
    let err = location_simulation_new(remote_server, &mut loc);
    if !err.is_null() {
        return take_ffi_error(err);
    }
    t.location_sim = loc;

    // 7) Push coordinates
    let err = location_simulation_set(loc, lat, lng);
    if !err.is_null() {
        return take_ffi_error(err);
    }

    set_error("ok");
    0
}

/// Send clear_location (restore real GPS). Keeps provider/core_device alive.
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
        return take_ffi_error(err);
    }

    // Tear down session; keep provider/core_device for reuse
    location_simulation_free(t.location_sim);
    t.location_sim = ptr::null_mut();
    remote_server_free(t.remote_server);
    t.remote_server = ptr::null_mut();
    rsd_handshake_free(t.handshake);
    t.handshake = ptr::null_mut();
    adapter_free(t.adapter);
    t.adapter = ptr::null_mut();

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
