//! Sense Remote (#198): the iPhone app's secrets are in the Keychain, its settings outside iCloud
//! and computer backups.
//!
//! - The sign-in token, the device's secret key and the computers' kept passwords: Keychain items of this device only
//!   (`WhenUnlockedThisDeviceOnly`, not synchronised), through `hbb_common::sense_secrets`. When
//!   the Keychain refuses there is no fallback to a file: the person signs in again.
//! - Keychain items outlive the app. [`MARKER`] lies in the app's own directory, which goes with
//!   the app; when it is missing this is a new installation and items of an earlier one are
//!   deleted before anything is read.
//! - The settings directory is `Application Support/sense` (`native_model.dart`), marked as not
//!   to be backed up.
//! - Earlier builds kept their settings in Documents, which backups and other apps can see. At the
//!   first start the files of those that hold a secret are deleted ([`OLD_FILES`] and
//!   [`OLD_PEERS`]`/*.toml`), nothing else.

use std::{
    io::ErrorKind,
    path::{Path, PathBuf},
};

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

/// In the settings directory: the files of earlier builds in Documents are gone. From then on a
/// file with such a name there is the person's own.
const OLD_FILES_MARKER: &str = "sense-old-files-deleted";

/// What earlier builds kept in Documents and has a secret in it: the device key (and id), the
/// sign-in token (settings, address book and group cache), the signed envelope.
const OLD_FILES: [&str; 5] = [
    "SenseRemote.toml",
    "SenseRemote_local.toml",
    "SenseRemote_ab",
    "SenseRemote_group",
    "grants.json",
];

/// The directory of earlier builds in Documents with a `.toml` per computer, which may hold that
/// computer's password.
const OLD_PEERS: &str = "peers";

/// `<app>/Documents` of `<app>/Library/Application Support/sense/config`; `None` for any other
/// place.
fn documents_of(app_dir: &Path) -> Option<PathBuf> {
    let inside = Path::new("Library/Application Support/sense/config");
    if !app_dir.is_absolute() || !app_dir.ends_with(inside) {
        return None;
    }
    let app = app_dir.ancestors().nth(inside.components().count())?;
    Some(app.join("Documents"))
}

/// Deletes the `.toml` files directly in `peers`, and the directory when nothing else is in it.
/// Symbolic links are neither followed nor deleted.
fn delete_old_peers(peers: &Path) -> std::io::Result<()> {
    match std::fs::symlink_metadata(peers) {
        Ok(meta) if meta.is_dir() => {}
        Ok(_) => return Ok(()),
        Err(err) if err.kind() == ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err),
    }
    let mut others = false;
    for entry in std::fs::read_dir(peers)? {
        let entry = entry?;
        // The entry's own type, not that of a link's target.
        let ours = entry.file_type()?.is_file()
            && entry.path().extension().is_some_and(|ext| ext == "toml");
        if ours {
            std::fs::remove_file(entry.path())?;
        } else {
            others = true;
        }
    }
    if others {
        return Ok(());
    }
    // Not recursive: fails when something is in it after all.
    std::fs::remove_dir(peers)
}

/// Once per installation; tried again at the next start when a file could not be deleted.
fn delete_old_files(app_dir: &Path) -> Result<(), String> {
    let marker = app_dir.join(OLD_FILES_MARKER);
    if marker.exists() {
        return Ok(());
    }
    let documents = documents_of(app_dir).ok_or("unknown settings directory")?;
    for name in OLD_FILES {
        match std::fs::remove_file(documents.join(name)) {
            Err(err) if err.kind() != ErrorKind::NotFound => {
                return Err(format!("{name}: {}", err.kind()));
            }
            _ => {}
        }
    }
    // No file name in the text: it is the id of a computer.
    delete_old_peers(&documents.join(OLD_PEERS))
        .map_err(|err| format!("{OLD_PEERS}: {}", err.kind()))?;
    std::fs::write(&marker, b"1").map_err(|err| format!("mark: {}", err.kind()))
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

    /// Only passes its items on. The bridge generator (cbindgen) does not look into macros: it
    /// would copy these declarations into `bridge_generated.h` of the iPhone and the Mac app,
    /// where their types are unknown and the header does not compile.
    macro_rules! not_in_the_bridge_header {
        ($($item:item)*) => { $($item)* };
    }

    not_in_the_bridge_header! {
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
        if let Err(err) = super::delete_old_files(app_dir) {
            log::error!("Sense Remote: old settings in Documents not deleted: {err}");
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

    /// An app container with the settings directory and a file of every old name in Documents.
    fn container(name: &str) -> (PathBuf, PathBuf, PathBuf) {
        let root = dir(name);
        let app_dir = root.join("Library/Application Support/sense/config");
        let documents = root.join("Documents");
        std::fs::create_dir_all(&app_dir).unwrap();
        std::fs::create_dir_all(&documents).unwrap();
        for file in OLD_FILES {
            std::fs::write(documents.join(file), b"old").unwrap();
        }
        (root, app_dir, documents)
    }

    #[test]
    fn only_the_known_old_files_are_deleted_and_only_once() {
        let (root, app_dir, documents) = container("old");
        let others = ["report.pdf", "SenseRemote.toml.txt", "SenseRemote2.toml", "my grants.json"];
        for file in others {
            std::fs::write(documents.join(file), b"mine").unwrap();
        }
        std::fs::write(app_dir.join("SenseRemote.toml"), b"new").unwrap();
        delete_old_files(&app_dir).unwrap();
        for file in OLD_FILES {
            assert!(!documents.join(file).exists(), "{file}");
        }
        for file in others {
            assert!(documents.join(file).exists(), "{file}");
        }
        assert!(app_dir.join("SenseRemote.toml").exists());
        // A file of the person that comes later under such a name stays.
        std::fs::write(documents.join("grants.json"), b"mine").unwrap();
        delete_old_files(&app_dir).unwrap();
        assert!(documents.join("grants.json").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn an_old_file_that_stays_is_tried_again() {
        let (root, app_dir, documents) = container("stays");
        // A directory can not be deleted as a file.
        std::fs::remove_file(documents.join("grants.json")).unwrap();
        std::fs::create_dir(documents.join("grants.json")).unwrap();
        assert!(delete_old_files(&app_dir).is_err());
        assert!(!app_dir.join(OLD_FILES_MARKER).exists());
        std::fs::remove_dir(documents.join("grants.json")).unwrap();
        delete_old_files(&app_dir).unwrap();
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn the_old_computers_go_with_their_directory() {
        let (root, app_dir, documents) = container("peers");
        let peers = documents.join(OLD_PEERS);
        std::fs::create_dir(&peers).unwrap();
        std::fs::write(peers.join("123456789.toml"), b"old").unwrap();
        std::fs::write(peers.join("base64_eA==.toml"), b"old").unwrap();
        // The new place has a directory of the same name.
        let new = app_dir.join(OLD_PEERS);
        std::fs::create_dir(&new).unwrap();
        std::fs::write(new.join("123456789.toml"), b"new").unwrap();
        delete_old_files(&app_dir).unwrap();
        assert!(!peers.exists());
        assert!(new.join("123456789.toml").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn other_files_among_the_old_computers_stay() {
        let (root, app_dir, documents) = container("peers-others");
        let peers = documents.join(OLD_PEERS);
        std::fs::create_dir_all(peers.join("folder.toml")).unwrap();
        std::fs::write(peers.join("folder.toml/1.toml"), b"mine").unwrap();
        std::fs::write(peers.join("notes.txt"), b"mine").unwrap();
        std::fs::write(peers.join("123456789.toml"), b"old").unwrap();
        delete_old_files(&app_dir).unwrap();
        assert!(!peers.join("123456789.toml").exists());
        assert!(peers.join("notes.txt").exists());
        assert!(peers.join("folder.toml/1.toml").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[cfg(unix)]
    #[test]
    fn links_among_the_old_computers_are_not_followed() {
        use std::os::unix::fs::symlink;
        let (root, app_dir, documents) = container("peers-links");
        let outside = root.join("outside");
        std::fs::create_dir(&outside).unwrap();
        std::fs::write(outside.join("1.toml"), b"mine").unwrap();
        let peers = documents.join(OLD_PEERS);
        // The directory itself is a link.
        symlink(&outside, &peers).unwrap();
        delete_old_peers(&peers).unwrap();
        assert!(outside.join("1.toml").exists());
        std::fs::remove_file(&peers).unwrap();
        // A link in it, to a file.
        std::fs::create_dir(&peers).unwrap();
        symlink(outside.join("1.toml"), peers.join("2.toml")).unwrap();
        std::fs::write(peers.join("3.toml"), b"old").unwrap();
        delete_old_files(&app_dir).unwrap();
        assert!(outside.join("1.toml").exists());
        assert!(std::fs::symlink_metadata(peers.join("2.toml")).is_ok());
        assert!(!peers.join("3.toml").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn nothing_is_deleted_from_an_unknown_place() {
        let root = dir("elsewhere");
        std::fs::write(root.join("grants.json"), b"x").unwrap();
        assert!(delete_old_files(&root).is_err());
        assert_eq!(documents_of(Path::new("Library/Application Support/sense/config")), None);
        assert!(root.join("grants.json").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn the_old_names_are_the_ones_the_app_used() {
        assert_eq!(OLD_FILES[0], format!("{}.toml", crate::common::SENSE_APP_NAME));
        assert_eq!(OLD_FILES[1], format!("{}_local.toml", crate::common::SENSE_APP_NAME));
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
