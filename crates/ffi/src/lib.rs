use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::PathBuf;
use std::ptr;

/// Bootstrap the database at `path` (UTF-8). Pass null to use the default Application Support path.
///
/// Returns `0` on success. On failure, writes a UTF-8 message into `error_out` if non-null and
/// returns a negative code.
#[no_mangle]
pub unsafe extern "C" fn webuildfy_db_bootstrap(
    path: *const c_char,
    error_out: *mut *mut c_char,
) -> i32 {
    if !error_out.is_null() {
        *error_out = ptr::null_mut();
    }

    let result = (|| -> Result<PathBuf, String> {
        if path.is_null() {
            webuildfy_db::bootstrap_default().map_err(|e| e.to_string())
        } else {
            let c_str = unsafe { CStr::from_ptr(path) };
            let path_str = c_str.to_str().map_err(|e| e.to_string())?;
            webuildfy_db::bootstrap(path_str).map_err(|e| e.to_string())
        }
    })();

    match result {
        Ok(_) => 0,
        Err(message) => {
            if !error_out.is_null() {
                if let Ok(c_string) = CString::new(message.clone()) {
                    *error_out = c_string.into_raw();
                }
            }
            -1
        }
    }
}

/// Frees a string allocated by this library (e.g. from `webuildfy_db_bootstrap`).
#[no_mangle]
pub unsafe extern "C" fn webuildfy_db_free_string(s: *mut c_char) {
    if s.is_null() {
        return;
    }
    unsafe {
        drop(CString::from_raw(s));
    }
}
