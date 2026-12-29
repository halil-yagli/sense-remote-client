//! Sense Remote (#198): the iPhone app's secrets are in the Keychain, its settings outside iCloud
//! and computer backups.
//!
//! - The sign-in token and the device's secret key: Keychain items of this device only
//!   (`WhenUnlockedThisDeviceOnly`, not synchronised), through `hbb_common::sense_secrets`. When
//!   the Keychain refuses there is no fallback to a file: the person signs in again.
//! - Keychain items outlive the app. [`MARKER`] lies in the app's own directory, which goes with
//!   the app; when it is missing this is a new installation and items of an earlier one are
//!   deleted before anything is read.
//! - The settings directory is `Application Support/sense` (`native_model.dart`), marked as not
//!   to be backed up.

use std::path::Path;

/// In the settings directory: this installation has cleared the Keychain of earlier ones.
const MARKER: &str = "sense-installed";

/// Before the first use of the secrets in a run: `clear` deletes what an earlier installation
/// left. Without the marker written the secrets stay closed, so nothing old is ever read.
fn prepare(dir: &Path, clear: impl FnOnce() -> Result<(), String>) -> Result<(), String> {
    let marker = dir.join(MARKER);
    if marker.exists() {
        return Ok(());
    }
    clear()?;
    std::fs::write(&marker, b"1").map_err(|err| format!("installation mark: {}", err.kind()))
}

#[cfg(target_os = "ios")]
pub use ios::start;

#[cfg(target_os = "ios")]
mod ios {
    use core_foundation::{
        base::{CFType, CFTypeRef, TCFType},
        boolean::CFBoolean,
        data::{CFData, CFDataRef},
        dictionary::{CFDictionary, CFDictionaryRef},
        string::{CFString, CFStringRef},
        url::{CFURLRef, CFURL},
    };
    use hbb_common::{config::Config, log, sense_secrets};
    use std::{path::Path, sync::Mutex};

    /// `kSecAttrService` of every item of this app.
    const SERVICE: &str = "sense-remote";
    const OK: i32 = 0;
    const NOT_FOUND: i32 = -25300;

    #[link(name = "Security", kind = "framework")]
    extern "C" {
        static kSecClass: CFStringRef;
        static kSecClassGenericPassword: CFStringRef;
        static kSecAttrService: CFStringRef;
        static kSecAttrAccount: CFStringRef;
        static kSecAttrAccessible: CFStringRef;
        static kSecAttrAccessibleWhenUnlockedThisDeviceOnly: CFStringRef;
        static kSecValueData: CFStringRef;
        static kSecReturnData: CFStringRef;
        fn SecItemCopyMatching(query: CFDictionaryRef, result: *mut CFTypeRef) -> i32;
        fn SecItemAdd(attributes: CFDictionaryRef, result: *mut CFTypeRef) -> i32;
        fn SecItemUpdate(query: CFDictionaryRef, attributes: CFDictionaryRef) -> i32;
        fn SecItemDelete(query: CFDictionaryRef) -> i32;
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        static kCFURLIsExcludedFromBackupKey: CFStringRef;
        fn CFURLSetResourcePropertyForKey(
            url: CFURLRef,
            key: CFStringRef,
            value: CFTypeRef,
            error: *mut CFTypeRef,
        ) -> u8;
    }

    type Pair = (CFString, CFType);

    fn constant(value: CFStringRef) -> CFString {
        // SAFETY: a constant string of the system frameworks.
        unsafe { CFString::wrap_under_get_rule(value) }
    }

    /// Every item of this app, or the one called `name`.
    fn query(name: Option<&str>) -> Vec<Pair> {
        // SAFETY: reads constants of the Security framework.
        let (class, password, service, account) = unsafe {
            (kSecClass, kSecClassGenericPassword, kSecAttrService, kSecAttrAccount)
        };
        let mut pairs = vec![
            (constant(class), constant(password).as_CFType()),
            (constant(service), CFString::new(SERVICE).as_CFType()),
        ];
        if let Some(name) = name {
            pairs.push((constant(account), CFString::new(name).as_CFType()));
        }
        pairs
    }

    fn value(bytes: &[u8]) -> Vec<Pair> {
        // SAFETY: reads constants of the Security framework.
        let (data, accessible, this_device) = unsafe {
            (kSecValueData, kSecAttrAccessible, kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        };
        vec![
            (constant(data), CFData::from_buffer(bytes).as_CFType()),
            (constant(accessible), constant(this_device).as_CFType()),
        ]
    }

    /// Only the status: never a value.
    fn failed(what: &str, status: i32) -> String {
        format!("Keychain {what}: {status}")
    }

    fn read(name: &str) -> Result<Option<Vec<u8>>, String> {
        let mut pairs = query(Some(name));
        // SAFETY: reads a constant of the Security framework.
        let return_data = unsafe { kSecReturnData };
        pairs.push((constant(return_data), CFBoolean::true_value().as_CFType()));
        let query = CFDictionary::from_CFType_pairs(&pairs);
        let mut result: CFTypeRef = std::ptr::null();
        // SAFETY: `query` lives through the call; `result` is a CFData we own when it succeeds.
        let status = unsafe { SecItemCopyMatching(query.as_concrete_TypeRef(), &mut result) };
        match status {
            OK if !result.is_null() => {
                // SAFETY: see above (`kSecReturnData` of one item).
                let data = unsafe { CFData::wrap_under_create_rule(result as CFDataRef) };
                Ok(Some(data.bytes().to_vec()))
            }
            NOT_FOUND => Ok(None),
            status => Err(failed("read", status)),
        }
    }

    fn write(name: &str, bytes: &[u8]) -> Result<(), String> {
        let item = CFDictionary::from_CFType_pairs(&query(Some(name)));
        let new = CFDictionary::from_CFType_pairs(&value(bytes));
        // SAFETY: both dictionaries live through the call.
        let status =
            unsafe { SecItemUpdate(item.as_concrete_TypeRef(), new.as_concrete_TypeRef()) };
        if status == OK {
            return Ok(());
        }
        if status != NOT_FOUND {
            return Err(failed("update", status));
        }
        let mut pairs = query(Some(name));
        pairs.extend(value(bytes));
        let item = CFDictionary::from_CFType_pairs(&pairs);
        // SAFETY: `item` lives through the call; no result is asked for.
        match unsafe { SecItemAdd(item.as_concrete_TypeRef(), std::ptr::null_mut()) } {
            OK => Ok(()),
            status => Err(failed("add", status)),
        }
    }

    fn delete(name: Option<&str>) -> Result<(), String> {
        let query = CFDictionary::from_CFType_pairs(&query(name));
        // SAFETY: `query` lives through the call.
        match unsafe { SecItemDelete(query.as_concrete_TypeRef()) } {
            OK | NOT_FOUND => Ok(()),
            status => Err(failed("delete", status)),
        }
    }

    /// Runs `f` once the items of an earlier installation are gone (tried again at every use
    /// until it worked).
    fn opened<T>(f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
        static READY: Mutex<bool> = Mutex::new(false);
        {
            let mut ready = READY.lock().unwrap_or_else(|e| e.into_inner());
            if !*ready {
                super::prepare(&Config::path(""), || delete(None))?;
                *ready = true;
            }
        }
        f()
    }

    /// `main_get_data_dir_ios`, right after `APP_DIR` is set and before any config is read.
    pub fn start(app_dir: &Path) {
        if let Err(err) = std::fs::create_dir_all(app_dir) {
            log::error!("Sense Remote: the settings directory could not be made: {err}");
        }
        // The logs lie next to the settings directory (`Config::log_path`).
        if let Some(root) = app_dir.parent() {
            if !exclude_from_backup(root) {
                log::error!("Sense Remote: the settings could not be kept out of backups");
            }
        }
        sense_secrets::install(sense_secrets::Store {
            get: |name| opened(|| read(name)),
            set: |name, bytes| opened(|| write(name, bytes)),
            remove: |name| opened(|| delete(Some(name))),
        });
    }

    fn exclude_from_backup(dir: &Path) -> bool {
        let Some(url) = CFURL::from_path(dir, true) else {
            return false;
        };
        // SAFETY: `url` and the constants live through the call; no error object is asked for.
        unsafe {
            CFURLSetResourcePropertyForKey(
                url.as_concrete_TypeRef(),
                kCFURLIsExcludedFromBackupKey,
                CFBoolean::true_value().as_CFTypeRef(),
                std::ptr::null_mut(),
            ) != 0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn dir(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("sense-ios-{name}-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_new_installation_clears_the_old_items_once() {
        let dir = dir("fresh");
        let cleared = Cell::new(0);
        for _ in 0..2 {
            prepare(&dir, || {
                cleared.set(cleared.get() + 1);
                Ok(())
            })
            .unwrap();
        }
        assert_eq!(cleared.get(), 1);
        std::fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn old_items_that_can_not_be_cleared_keep_the_secrets_closed() {
        let dir = dir("closed");
        assert!(prepare(&dir, || Err("status -1".to_owned())).is_err());
        // Not marked: cleared again next time, never read as if they were ours.
        assert!(!dir.join(MARKER).exists());
        assert!(prepare(&dir, || Ok(())).is_ok());
        // No place for the mark: closed as well.
        assert!(prepare(&dir.join("missing"), || Ok(())).is_err());
        std::fs::remove_dir_all(dir).ok();
    }
}
