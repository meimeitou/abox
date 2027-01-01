#[unsafe(no_mangle)]
pub extern "C" fn abox_abi_version() -> u32 {
    abox_core::ABI_VERSION
}

use abox_core::lan::{Lan, Mode};
use std::ffi::{CStr, CString, c_char};

/// # Safety
/// The caller supplies a NUL-terminated UTF-8 path to a local file. Release
/// a non-null result with abox_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_file_sha256(path: *const c_char) -> *mut c_char {
    if path.is_null() {
        return std::ptr::null_mut();
    }
    unsafe { CStr::from_ptr(path) }
        .to_str()
        .ok()
        .and_then(|p| abox_core::file_sha256(p.as_ref()).ok())
        .and_then(|s| CString::new(s).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// dir must point to a NUL-terminated UTF-8 application-private path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_start(dir: *const c_char, internet: bool) -> *mut Lan {
    unsafe {
        start_mode(
            dir,
            if internet {
                Mode::Internet
            } else {
                Mode::Local
            },
        )
    }
}

/// # Safety
/// Both pointers must be valid NUL-terminated UTF-8 strings for this call.
/// An invalid hostname fails closed, never falling back to public lookup.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_start_private_v1(
    dir: *const c_char,
    host: *const c_char,
    relay_only: bool,
) -> *mut Lan {
    if host.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(host) = (unsafe { CStr::from_ptr(host) }).to_str() else {
        return std::ptr::null_mut();
    };
    let Ok(mode) = Mode::private(host, relay_only) else {
        return std::ptr::null_mut();
    };
    unsafe { start_mode(dir, mode) }
}

unsafe fn start_mode(dir: *const c_char, mode: Mode) -> *mut Lan {
    if dir.is_null() {
        return std::ptr::null_mut();
    }
    unsafe { CStr::from_ptr(dir) }
        .to_str()
        .ok()
        .and_then(|s| Lan::open(s.into(), mode).ok())
        .map_or(std::ptr::null_mut(), |lan| Box::into_raw(Box::new(lan)))
}

/// # Safety
/// handle must be live. Free the returned string with abox_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_state(handle: *const Lan) -> *mut c_char {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return std::ptr::null_mut();
    };
    serde_json::to_string(&lan.snapshot())
        .ok()
        .and_then(|s| CString::new(s).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// handle must be live and id must point to a NUL-terminated public key.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_trust(
    handle: *const Lan,
    id: *const c_char,
    enabled: bool,
) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    !id.is_null()
        && unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|s| lan.trust(s, enabled).is_ok())
}

/// # Safety
/// handle must be live and id must point to a NUL-terminated public key.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_invite(handle: *const Lan, id: *const c_char) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    !id.is_null()
        && unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|s| lan.invite(s).is_ok())
}

/// # Safety
/// handle must be live and id must point to a NUL-terminated ticket command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_ticket(handle: *const Lan, id: *const c_char) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    !id.is_null()
        && unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|s| lan.ticket(s).is_ok())
}

/// # Safety
/// handle must be live and id must point to a NUL-terminated direct command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_direct(handle: *const Lan, id: *const c_char) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    !id.is_null()
        && unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|s| lan.direct(s).is_ok())
}

/// # Safety
/// Pass a string from abox_lan_state exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) })
    }
}

/// # Safety
/// Pass a handle returned by a start function once, after all other calls finish.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_lan_stop(handle: *mut Lan) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) })
    }
}

// The Android resolver and interface discovery both need a process-lifetime JVM context.
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_example_abox_MainActivity_nativeInit(
    env: jni::JNIEnv<'_>,
    _activity: jni::objects::JObject<'_>,
    context: jni::objects::JObject<'_>,
) -> jni::sys::jboolean {
    static INIT: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *INIT.get_or_init(|| {
        let (Ok(vm), Ok(global)) = (env.get_java_vm(), env.new_global_ref(context)) else {
            return false;
        };
        // A global application (not Activity) reference stays valid for the whole process.
        unsafe {
            ndk_context::initialize_android_context(
                vm.get_java_vm_pointer().cast(),
                global.as_obj().as_raw().cast(),
            );
        }
        std::mem::forget(global);
        true
    }) as u8
}

/// # Safety
/// handle must be live, and all strings valid NUL-terminated UTF-8.
/// token names an app-staged file, never an arbitrary file system path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_send_file(
    handle: *const Lan,
    id: *const c_char,
    token: *const c_char,
    name: *const c_char,
) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    if id.is_null() || name.is_null() || token.is_null() {
        return false;
    }
    let (Ok(id), Ok(token), Ok(name)) = (
        unsafe { CStr::from_ptr(id) }.to_str(),
        unsafe { CStr::from_ptr(token) }.to_str(),
        unsafe { CStr::from_ptr(name) }.to_str(),
    ) else {
        return false;
    };
    lan.send_file(id, token.to_owned(), name.to_owned()).is_ok()
}

/// Enqueue a borrowed file from the private ShareQueue.
///
/// # Safety
/// Handle must be live and strings NUL-terminated UTF-8. Key is a batch UUID
/// and an item token separated by one slash, never a caller-supplied path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_send_queued_file(
    handle: *const Lan,
    id: *const c_char,
    token: *const c_char,
    name: *const c_char,
    key: *const c_char,
) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    let [Some(id), Some(token), Some(name), Some(key)] = [id, token, name, key].map(|p| {
        if p.is_null() {
            None
        } else {
            unsafe { CStr::from_ptr(p) }.to_str().ok()
        }
    }) else {
        return false;
    };
    lan.send_queued_file(id, token.to_owned(), name.to_owned(), key)
        .is_ok()
}

/// Mode 0 declines, 1 accepts, 2 skips a folder and 3 replaces a matching folder.
///
/// # Safety
/// handle must be live, and id a valid NUL-terminated transfer ID.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_respond_mode(
    handle: *const Lan,
    id: *const c_char,
    mode: u8,
) -> bool {
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    !id.is_null()
        && unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|id| lan.respond_mode(id.into(), mode).is_ok())
}

/// # Safety
/// handle must be live for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_network_changed(handle: *const Lan) {
    if let Some(lan) = unsafe { handle.as_ref() } {
        lan.network_changed();
    }
}

/// # Safety
/// Live handle. The listener must only enqueue work, never reenter this API.
/// Pass NULL before destroying the listener.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_clip_listen(handle: *const Lan, wake: Option<extern "C" fn()>) {
    if let Some(lan) = unsafe { handle.as_ref() } {
        lan.clipboard_listener(wake);
    }
}

/// # Safety
/// Handle must be live. JSON must point to len readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_request_submit(
    handle: *const Lan,
    json: *const u8,
    len: usize,
) -> u8 {
    use abox_core::lan::clipboard::Admission;
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return Admission::Closed as u8;
    };
    if json.is_null() || len > 65536 * 6 + 512 {
        return Admission::Invalid as u8;
    }
    serde_json::from_slice(unsafe { std::slice::from_raw_parts(json, len) })
        .map_or(Admission::Invalid, |cmd| lan.enqueue_request(cmd)) as u8
}

/// # Safety
/// Handle must be live. JSON must point to len readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_clip_command(
    handle: *const Lan,
    json: *const u8,
    len: usize,
) -> bool {
    if json.is_null() || len > 65536 * 6 + 512 {
        return false;
    }
    let Some(lan) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    serde_json::from_slice(unsafe { std::slice::from_raw_parts(json, len) })
        .is_ok_and(|cmd| lan.clipboard(cmd))
}

/// # Safety
/// Live handle. Release each non-null JSON event once with abox_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_clip_next(handle: *const Lan) -> *mut c_char {
    unsafe { handle.as_ref() }
        .and_then(Lan::clipboard_event)
        .and_then(|v| CString::new(v).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// Live handle and a readable UTF-8 JSON buffer for the duration of this call.
#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_agent_command(
    handle: *const Lan,
    json: *const u8,
    len: usize,
) -> bool {
    if json.is_null() || len > 14 * 1024 * 1024 {
        return false;
    }
    unsafe { handle.as_ref() }
        .is_some_and(|lan| lan.agent_command(unsafe { std::slice::from_raw_parts(json, len) }))
}

/// # Safety
/// Live handle. Free the result once with abox_string_free.
#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_agent_state(handle: *const Lan) -> *mut c_char {
    unsafe { handle.as_ref() }
        .and_then(|lan| CString::new(lan.agent_state().to_string()).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

#[cfg(feature = "agent")]
use abox_core::lan::agent::Chat;

#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub extern "C" fn abox_chat_open() -> *mut Chat {
    Chat::open().map_or(std::ptr::null_mut(), |chat| Box::into_raw(Box::new(chat)))
}

/// # Safety
/// Pass a live, exclusively owned handle from abox_chat_open only once.
#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_chat_close(handle: *mut Chat) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) })
    }
}

/// # Safety
/// Live chat handle and a readable buffer for the duration of this call.
#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_chat_command(
    handle: *const Chat,
    json: *const u8,
    len: usize,
) -> bool {
    if json.is_null() || len > 14 * 1024 * 1024 {
        return false;
    }
    unsafe { handle.as_ref() }
        .is_some_and(|chat| chat.command(unsafe { std::slice::from_raw_parts(json, len) }))
}

/// # Safety
/// Live chat handle. Free the result once with abox_string_free.
#[cfg(feature = "agent")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_chat_state(handle: *const Chat) -> *mut c_char {
    unsafe { handle.as_ref() }
        .and_then(|chat| CString::new(chat.state().to_string()).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// dir is a live NUL-terminated application-private LAN path. Free with abox_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_storage(dir: *const c_char, days: i32) -> *mut c_char {
    if dir.is_null() {
        return std::ptr::null_mut();
    }
    unsafe { CStr::from_ptr(dir) }
        .to_str()
        .ok()
        .and_then(|s| abox_core::lan::storage::inspect(std::path::Path::new(s), days).ok())
        .and_then(|v| CString::new(v.to_string()).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// A NUL-terminated job from the local sync worker, valid until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn abox_sync_history(job: *const c_char) -> bool {
    !job.is_null()
        && unsafe { CStr::from_ptr(job) }
            .to_str()
            .is_ok_and(|s| abox_core::lan::sync_history::run(s).is_ok())
}
