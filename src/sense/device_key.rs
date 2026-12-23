//! Sense Remote (S22, IG-6): on Windows the device's secret key lives with the service only.
//!
//! - Only SYSTEM (`--server`, `--import-config`) makes and stores the key pair. Every other
//!   process has key making switched off ([`start_user_process`]).
//! - The service answers a config sync without the secret half ([`for_client`]).
//! - Once SYSTEM has a complete identity on its own disk it writes the public part (ID + public
//!   key) to HKLM ([`publish`]); after an update only when the update's self-check has passed.
//! - A user's older full copy is taken out of the profile only when that value is there
//!   ([`settle`]). Before that it stays: an update that is rolled back leaves the old version
//!   everything it had.
//! - The setup wizard has no key: `--import-config` keeps the service's identity, takes a full
//!   source an older version left, or makes a new pair ([`import_plan`]), and registration sends
//!   the published identity.
//!
//! macOS is not covered: there the user's own `--server` signs, so the key has to be readable by
//! that user.

use crate::sense::{
    mac_apply,
    password::guard,
    update::store::{Persisted, StoredState},
};
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    config::{Config, Config2},
};
use serde_json::{json, Value};

/// HKLM value next to `Role`: `{"id": ..., "pk": <base64url>}`. Public data; only
/// administrators can write it.
pub const REG_VALUE_DEVICE: &str = "Device";

/// ID and public key of this computer as the service stores them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceIdentity {
    pub id: String,
    pub public_key: Vec<u8>,
}

impl DeviceIdentity {
    pub fn encode(&self) -> String {
        json!({ "id": self.id, "pk": URL_SAFE_NO_PAD.encode(&self.public_key) }).to_string()
    }

    pub fn parse(value: &str) -> Option<Self> {
        let value: Value = serde_json::from_str(value).ok()?;
        let id = value.get("id")?.as_str()?.to_owned();
        let public_key = URL_SAFE_NO_PAD.decode(value.get("pk")?.as_str()?).ok()?;
        (!id.is_empty() && public_key.len() == 32).then_some(Self { id, public_key })
    }
}

/// What the service answers a config sync with.
pub fn for_client(own: Config) -> Config {
    own.sense_without_secret()
}

/// What a user process stores of a synced config. `published`: the service's identity is in
/// HKLM. Until then an older full copy of the same key stays as it is (see the module text).
pub fn for_profile(incoming: Config, own: Config, published: bool) -> Config {
    if published {
        return incoming.sense_without_secret();
    }
    let keeps_own = !incoming.sense_has_secret()
        && own.sense_has_secret()
        && own.sense_public_key() == incoming.sense_public_key();
    if !keeps_own {
        return incoming;
    }
    mac_apply::keep_root_config(&incoming, own, &["key_pair", "key_confirmed", "keys_confirmed"])
}

/// What `--import-config` does with the service's identity.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImportPlan {
    /// The service has a complete identity: it stays, whatever the wizard's user has.
    KeepService,
    /// Nothing complete at the service, a full copy in the wizard's profile (older versions).
    TakeSource,
    /// No key anywhere: SYSTEM makes one.
    Make,
}

/// `source`: `Err` = not complete, or skipped by `identity::import_runs`.
pub fn import_plan(service_complete: bool, source: Result<(), &'static str>) -> ImportPlan {
    if service_complete {
        ImportPlan::KeepService
    } else if source.is_ok() {
        ImportPlan::TakeSource
    } else {
        ImportPlan::Make
    }
}

/// The wizard's settings file over an installed service: what the panel manages (permissions,
/// access, person limits, proxy) stays the service's, as for a settings message of a user process.
pub fn keep_service_settings(
    state: &guard::RoleState,
    mut incoming: Config2,
    own: &Config2,
) -> Config2 {
    guard::keep_options(state, &mut incoming.options, || own.options.clone());
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let incoming = crate::ipc::sense_keep_socks(incoming, own);
    incoming
}

/// No installation waits for its verdict or for its rollback. Until then the older copies stay
/// and nothing is published; a store that can not be read counts as waiting.
pub fn update_is_settled(stored: &Result<Option<Persisted>, String>) -> bool {
    match stored {
        Ok(None) => true,
        Ok(Some(update)) => {
            !matches!(update.state, StoredState::Installing | StoredState::Unhealthy)
        }
        Err(_) => false,
    }
}

#[cfg(windows)]
pub use win::*;

#[cfg(windows)]
mod win {
    use super::*;
    use hbb_common::log;
    use std::time::Duration;
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};

    /// The service's identity, `None` until a service of this version has stored it.
    pub fn published() -> Option<DeviceIdentity> {
        DeviceIdentity::parse(&crate::sense::read_reg_value(REG_VALUE_DEVICE)?)
    }

    /// Wizard: the installed service's identity; it is written during the installation, or by
    /// the service's first start a moment later.
    pub fn wait_published(seconds: u32) -> Option<DeviceIdentity> {
        for _ in 0..seconds {
            if let Some(identity) = published() {
                return Some(identity);
            }
            std::thread::sleep(Duration::from_secs(1));
        }
        published()
    }

    pub(super) fn write_in(subkey: &str, identity: &DeviceIdentity) -> std::io::Result<()> {
        let (key, _) = RegKey::predef(HKEY_LOCAL_MACHINE).create_subkey(subkey)?;
        key.set_value(REG_VALUE_DEVICE, &identity.encode())
    }

    /// The older copies in the profiles may go: the service has its identity, and no update is
    /// open (the value can be from an earlier installation of this version, before a rollback).
    pub fn may_settle() -> bool {
        published().is_some() && update_is_settled(&crate::sense::update::store::read())
    }

    /// The service's start, after the update's self-check.
    pub fn publish_after_self_check() {
        if update_is_settled(&crate::sense::update::store::read()) {
            publish();
        } else {
            log::warn!("Sense Remote: an update is not settled, device identity not published");
        }
    }

    /// SYSTEM: writes the identity that is on its disk. A key pair that was just made is stored
    /// by a background thread, so the file is looked at a few times.
    pub fn publish() {
        if !crate::platform::is_root() {
            return;
        }
        let mut on_disk = None;
        for _ in 0..50 {
            on_disk = Config::sense_identity_on_disk();
            if on_disk.is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let Some((id, public_key)) = on_disk else {
            log::error!("Sense Remote: the service has no complete identity on disk");
            return;
        };
        let identity = DeviceIdentity { id, public_key };
        if published().as_ref() == Some(&identity) {
            return;
        }
        match write_in(crate::sense::REG_SUBKEY, &identity) {
            Ok(()) => log::info!("Sense Remote: device identity published"),
            Err(err) => log::error!("Sense Remote: device identity not published: {err}"),
        }
    }

    /// `--import-config` with nothing to take: SYSTEM makes the ID and the key pair.
    pub fn make() {
        if crate::platform::is_root() {
            let _ = Config::get_id();
            let _ = Config::get_key_pair();
        }
    }

    /// Takes the secret key out of this user's profile; `true` when there is nothing left to do.
    pub fn settle() -> bool {
        may_settle() && Config::sense_drop_secret()
    }

    /// Start of every process: a user process never makes a key pair, and its older copy goes as
    /// soon as the service has published its own (right after an update that takes a moment).
    pub fn start_user_process() {
        if crate::platform::is_root() {
            return;
        }
        Config::sense_no_keygen();
        if settle() {
            return;
        }
        std::thread::spawn(|| {
            for _ in 0..150 {
                std::thread::sleep(Duration::from_secs(2));
                if settle() {
                    return;
                }
            }
        });
    }

    /// A server in a user process needs the key; without it the window waits for the service.
    pub fn may_serve_here() -> bool {
        crate::platform::is_root() || Config::get().sense_has_secret()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sense::{identity::import_runs, SenseRole};
    use hbb_common::sodiumoxide::crypto::sign;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    /// A config as versions 13-21 have it (their `Config` is the same type; the serde form is
    /// what the file and the IPC carry).
    fn full(id: &str) -> Config {
        let (pk, sk) = sign::gen_keypair();
        serde_json::from_value(json!({
            "id": id, "enc_id": "", "password": "", "salt": "s",
            "key_pair": [sk.0.to_vec(), pk.0.to_vec()],
            "key_confirmed": true, "keys_confirmed": {"rs": true},
        }))
        .unwrap()
    }

    fn identity(config: &Config) -> Option<DeviceIdentity> {
        config
            .sense_identity()
            .map(|(id, public_key)| DeviceIdentity { id, public_key })
    }

    /// `Config::get_key_pair` of versions 13-21 on a config file: an empty secret half = a new
    /// pair, anything else is used as it is.
    fn old_key_pair(config: &Config) -> (Vec<u8>, Vec<u8>) {
        let value = serde_json::to_value(config).unwrap();
        let pair: (Vec<u8>, Vec<u8>) = serde_json::from_value(value["key_pair"].clone()).unwrap();
        if pair.0.is_empty() {
            let (pk, sk) = sign::gen_keypair();
            return (sk.0.to_vec(), pk.0.to_vec());
        }
        pair
    }

    /// One computer: the service's file, one user's file, the HKLM value.
    struct Computer {
        service: Config,
        profile: Config,
        published: Option<String>,
    }

    impl Computer {
        /// Versions 13-21 after the window was open once: the profile has a full copy.
        fn old(id: &str) -> Self {
            let service = full(id);
            Self { profile: service.clone(), service, published: None }
        }

        fn publish(&mut self) {
            self.published = identity(&self.service).map(|identity| identity.encode());
        }

        fn is_published(&self) -> bool {
            self.published.as_deref().and_then(DeviceIdentity::parse).is_some()
        }

        /// The window of this version syncs with the service.
        fn open_window(&mut self) {
            self.profile = for_profile(
                for_client(self.service.clone()),
                self.profile.clone(),
                self.is_published(),
            );
        }

        fn settle(&mut self) {
            if self.is_published() {
                self.profile = self.profile.clone().sense_without_secret();
            }
        }

        /// `--import-config` of this version: `made` = the pair SYSTEM would make.
        fn wizard(&mut self, made: Config) {
            self.published = None; // the install script's first line
            let source = identity(&self.profile).map(|_| ()).ok_or("incomplete");
            match import_plan(identity(&self.service).is_some(), source) {
                ImportPlan::KeepService => {}
                ImportPlan::TakeSource => self.service = self.profile.clone(),
                ImportPlan::Make => self.service = made,
            }
            self.publish();
        }

        fn registers(&self) -> Option<DeviceIdentity> {
            DeviceIdentity::parse(self.published.as_deref()?)
        }
    }

    #[test]
    fn an_update_from_an_older_version_keeps_the_identity_and_clears_the_profile() {
        let mut pc = Computer::old("111");
        let before = identity(&pc.service).unwrap();
        // The window opens before the service has published: nothing is lost yet.
        pc.open_window();
        assert_eq!(identity(&pc.profile), Some(before.clone()));
        pc.publish();
        pc.settle();
        assert!(!pc.profile.sense_has_secret());
        pc.open_window();
        assert!(!pc.profile.sense_has_secret());
        assert_eq!(pc.profile.sense_public_key(), &before.public_key[..]);
        assert_eq!(identity(&pc.service), Some(before.clone()));
        assert_eq!(pc.registers(), Some(before));
    }

    #[test]
    fn an_update_that_is_rolled_back_leaves_the_old_version_its_full_copy() {
        let mut pc = Computer::old("111");
        let (service, profile) = (pc.service.clone(), pc.profile.clone());
        pc.settle();
        pc.open_window();
        assert_eq!((pc.service, pc.profile), (service, profile));
    }

    #[test]
    fn after_a_rollback_the_old_version_has_the_same_identity_again() {
        let mut pc = Computer::old("111");
        let before = pc.service.clone();
        pc.publish();
        pc.settle();
        // 21's service: same file, same pair, no new key.
        assert_eq!(pc.service, before);
        let pair = old_key_pair(&pc.service);
        assert_eq!(pair, old_key_pair(&before));
        // 21's window: the whole config of 21's service goes into the profile, as always.
        pc.profile = pc.service.clone();
        assert_eq!(old_key_pair(&pc.profile), pair);
        // 21 reads the copy left behind as "no key", never as a broken one, and would register
        // a pair of its own (its wizard run before its window was ever opened).
        let left = before.clone().sense_without_secret();
        assert!(left.is_empty());
        assert_eq!(old_key_pair(&left).0.len(), sign::SECRETKEYBYTES);
        assert_eq!(serde_json::to_value(&left).unwrap()["key_confirmed"], json!(false));
        // Forward again: same identity, profile cleared.
        pc.publish();
        pc.settle();
        assert!(!pc.profile.sense_has_secret());
        assert_eq!(pc.registers(), identity(&before));
    }

    #[test]
    fn the_wizard_over_an_installation_keeps_the_service_identity() {
        // Over 13-21 (full profile), over this version (cleared profile), by a user with another
        // key of an older installation and by a user who never opened the app.
        let cleared = |pc: &Computer| pc.profile.clone().sense_without_secret();
        let profiles: [&dyn Fn(&Computer) -> Config; 4] = [
            &|pc: &Computer| pc.profile.clone(),
            &cleared,
            &|_: &Computer| full("222"),
            &|_: &Computer| Config::default(),
        ];
        for (case, profile) in profiles.iter().enumerate() {
            let mut pc = Computer::old("111");
            let before = pc.service.clone();
            pc.profile = profile(&pc);
            pc.wizard(full("333"));
            assert_eq!(pc.service, before, "case {case}");
            assert_eq!(pc.registers(), identity(&before), "case {case}");
            pc.settle();
            assert!(!pc.profile.sense_has_secret(), "case {case}");
        }
    }

    #[test]
    fn the_wizard_on_a_computer_without_a_service_identity() {
        // A full copy an older version left: taken, as before.
        let mut pc = Computer::old("111");
        let kept = identity(&pc.profile);
        pc.service = Config::default();
        pc.wizard(full("333"));
        assert_eq!((identity(&pc.service), pc.registers()), (kept.clone(), kept));
        // Fresh, or only a cleared copy: SYSTEM makes the pair and that one is registered.
        for profile in [Config::default(), full("111").sense_without_secret()] {
            let made = full("333");
            let mut pc = Computer { service: Config::default(), profile, published: None };
            pc.wizard(made.clone());
            assert_eq!(pc.registers(), identity(&made));
            assert!(!pc.profile.sense_has_secret());
        }
    }

    #[test]
    fn the_import_plan_table() {
        let t = |s: u64| -> SystemTime { UNIX_EPOCH + Duration::from_secs(s) };
        let newer = import_runs(false, t(800), t(500), t(900));
        let older = import_runs(false, t(200), t(500), t(900));
        assert_eq!(import_plan(true, newer), ImportPlan::KeepService);
        assert_eq!(import_plan(true, older), ImportPlan::KeepService);
        assert_eq!(import_plan(false, newer), ImportPlan::TakeSource);
        assert_eq!(import_plan(false, older), ImportPlan::Make);
    }

    #[test]
    fn a_client_never_gets_the_secret_key() {
        let own = full("111");
        let sent = serde_json::to_value(for_client(own.clone())).unwrap();
        assert_eq!(sent["key_pair"][0], json!([]));
        assert_eq!(sent["key_pair"][1], json!(own.sense_public_key()));
        // Published: also a full answer (an older service) is not stored in full.
        assert!(!for_profile(own.clone(), Config::default(), true).sense_has_secret());
        // Another key in the profile is not the device's: the service's public key replaces it.
        let other = for_profile(for_client(own.clone()), full("111"), false);
        assert!(!other.sense_has_secret());
        assert_eq!(other.sense_public_key(), own.sense_public_key());
    }

    #[test]
    fn the_published_value_round_trips_and_rejects_anything_else() {
        let identity = identity(&full("a-1_b")).unwrap();
        assert_eq!(DeviceIdentity::parse(&identity.encode()), Some(identity));
        for bad in ["", "{}", "1:2", r#"{"id":"1","pk":"AAAA"}"#, r#"{"id":"","pk":""}"#] {
            assert_eq!(DeviceIdentity::parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn the_wizard_keeps_the_panel_settings_of_an_installed_service() {
        let options = |pairs: &[(&str, &str)]| {
            let mut config = Config2::default();
            for (key, value) in pairs {
                config.options.insert((*key).to_owned(), (*value).to_owned());
            }
            config
        };
        // The panel took file transfer and the terminal away; the profile has the older state.
        let own = options(&[
            ("enable-file-transfer", "N"),
            ("enable-terminal", "N"),
            ("approve-mode", "password"),
        ]);
        let profile = options(&[
            ("enable-file-transfer", "Y"),
            ("enable-terminal", "Y"),
            ("whitelist", "10.0.0.1"),
            ("audio-input", "mic"),
        ]);
        for state in [Ok(Some(SenseRole::Host)), Ok(Some(SenseRole::Both)), Err("x".to_owned())] {
            let kept = keep_service_settings(&state, profile.clone(), &own).options;
            assert_eq!(kept["enable-file-transfer"], "N");
            assert_eq!(kept["enable-terminal"], "N");
            assert_eq!(kept["approve-mode"], "password");
            assert!(!kept.contains_key("whitelist"));
            // The user's own settings still come over.
            assert_eq!(kept["audio-input"], "mic");
        }
    }

    #[test]
    fn nothing_is_published_or_cleared_while_an_update_is_open() {
        let stored = |state| {
            Ok(Some(Persisted {
                state,
                target: Some(22),
                from: Some(21),
                from_id: None,
                from_key_hash: None,
                oid: None,
                source: None,
                attempts: 1,
                last_error: None,
                started_at: None,
                healthy_at: None,
            }))
        };
        assert!(!update_is_settled(&stored(StoredState::Installing)));
        assert!(!update_is_settled(&stored(StoredState::Unhealthy)));
        assert!(!update_is_settled(&Err("unreadable".to_owned())));
        assert!(update_is_settled(&Ok(None)));
        for state in [
            StoredState::Idle,
            StoredState::Installed,
            StoredState::RolledBack,
            StoredState::Failed,
        ] {
            assert!(update_is_settled(&stored(state)));
        }
    }

    // The Windows-only call sites (the PR check runs on Linux).
    #[test]
    fn the_windows_paths_go_through_this_module() {
        let ipc = include_str!("../ipc.rs");
        let sync = &ipc[ipc.find("        Data::SyncConfig(None) => {").unwrap()..];
        let sync = &sync[..sync.find("Data::SyncWinCpuUsage(None)").unwrap()];
        assert!(sync.contains("let config = crate::sense::device_key::for_client(Config::get());"));
        let key = &ipc[ipc.find("        Data::ConfirmedKey(None) => {").unwrap()..];
        assert!(key[..key.find("Data::Socks(s)").unwrap()].contains("(Vec::new(), pk)"));

        let trusted = include_str!("../trusted_devices/config.rs");
        assert!(trusted.contains("crate::sense::device_key::for_profile("));

        let core = include_str!("../core_main.rs");
        assert!(core.contains("crate::sense::device_key::start_user_process();"));
        // Never made at the wizard's side, and never served without a key.
        let sense = include_str!("../sense.rs");
        let store = &sense[sense.find("fn mark_identity_for_import() {").unwrap()..];
        assert!(!store[..store.find("\n}").unwrap()].contains("get_key_pair"));
        let server = include_str!("../server.rs");
        let gate = server.find("device_key::may_serve_here()").unwrap();
        assert!(gate < server.find("crate::common::set_server_running(true);").unwrap());
        // Published only after the update's self-check has passed.
        let runner = include_str!("update/runner.rs");
        let ok = &runner[runner.find("match apply::self_check() {").unwrap()..];
        let ok = &ok[ok.find("Ok(()) => {").unwrap()..ok.find("Err(err) =>").unwrap()];
        assert!(ok.contains("crate::sense::device_key::publish_after_self_check();"));
        // The import keeps the service's settings before it writes the second file.
        let kept = core.find("device_key::keep_service_settings(").unwrap();
        assert!(kept < core.find("store_path(Config2::file(), config2)").unwrap());
        assert!(trusted.contains("crate::sense::device_key::may_settle(),"));
    }

    // Windows CI (elevated runner), a test key: what SYSTEM writes is what a reader gets.
    #[cfg(windows)]
    #[test]
    fn the_identity_is_written_to_hklm() {
        use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};
        if !crate::platform::is_elevated(None).unwrap_or(false) {
            assert!(std::env::var_os("GITHUB_ACTIONS").is_none(), "CI runs elevated");
            return;
        }
        let subkey = format!("SOFTWARE\\SenseRemoteKeyTest-{}", std::process::id());
        let identity = identity(&full("111")).unwrap();
        let written = win::write_in(&subkey, &identity);
        let read = crate::sense::read_reg_value_in(&subkey, REG_VALUE_DEVICE);
        let _ = RegKey::predef(HKEY_LOCAL_MACHINE).delete_subkey_all(&subkey);
        written.unwrap();
        assert_eq!(read.as_deref().and_then(DeviceIdentity::parse), Some(identity));
    }
}
