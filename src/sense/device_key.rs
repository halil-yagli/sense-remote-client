//! Sense Remote (S22, IG-6): on Windows the device's secret key lives with the service only.
//!
//! - Only SYSTEM (`--server`, `--import-config`) makes and stores the key pair. Every other
//!   process has key making switched off ([`start_user_process`]).
//! - The service answers a config sync without the secret half ([`for_client`]).
//! - Once SYSTEM has a complete identity on its own disk it writes the public part (ID + public
//!   key) to HKLM ([`publish`]); after an update only when the update's self-check has passed.
//! - A user's older full copy is taken out of the profile in one place only ([`settle`]), and
//!   only when it is proven to be a copy: the same ID and public key are in HKLM and the running
//!   service answers with them ([`may_drop`]). Anything else stays and is logged: an update that
//!   is rolled back leaves the old version everything it had, and a key the service does not
//!   have is never removed.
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
use std::sync::atomic::{AtomicBool, Ordering};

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

/// What a user process stores of a synced config: never a secret key it did not have. A key it
/// has stays until [`settle`]; one that is not the service's stays together with its ID.
pub fn for_profile(incoming: Config, own: Config) -> Config {
    let incoming = incoming.sense_without_secret();
    if !own.sense_has_secret() {
        return incoming;
    }
    let fields: &[&str] = if own.sense_public_key() == incoming.sense_public_key() {
        &["key_pair", "key_confirmed", "keys_confirmed"]
    } else {
        &["id", "enc_id", "key_pair", "key_confirmed", "keys_confirmed"]
    };
    mac_apply::keep_root_config(&incoming, own, fields)
}

/// Every secret key in `copies` (a profile's config in memory and on disk) belongs to `identity`.
pub fn only_copies_of(copies: &[Config], identity: &DeviceIdentity) -> bool {
    copies.iter().filter(|copy| copy.sense_has_secret()).all(|copy| {
        copy.sense_identity()
            .is_some_and(|(id, pk)| id == identity.id && pk == identity.public_key)
    })
}

/// Whether the profile's secret key may go. `published` alone is not enough: it can be older than
/// the service's file. `live` = what the running service answers, asked for last.
pub fn may_drop(
    copies: &[Config],
    published: Option<&DeviceIdentity>,
    settled: bool,
    live: impl FnOnce() -> Option<DeviceIdentity>,
) -> bool {
    published.is_some_and(|published| {
        settled && only_copies_of(copies, published) && live().as_ref() == Some(published)
    })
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

/// An ID change that could not be published because an update was not settled yet. The runner
/// looks again at every tick, so HKLM does not keep the old ID until the next service start.
#[derive(Default)]
pub struct Unpublished(AtomicBool);

impl Unpublished {
    pub const fn new() -> Self {
        Self(AtomicBool::new(false))
    }

    /// Whether to publish now; otherwise it is remembered.
    pub fn ask(&self, settled: bool) -> bool {
        self.0.store(!settled, Ordering::SeqCst);
        settled
    }

    /// `true` once, as soon as the update is settled. The store is only read while one waits.
    pub fn due(&self, settled: impl FnOnce() -> bool) -> bool {
        self.0.load(Ordering::SeqCst) && settled() && self.0.swap(false, Ordering::SeqCst)
    }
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
    use hbb_common::{log, tokio};
    use std::{
        sync::{Mutex, MutexGuard, Once},
        time::Duration,
    };
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};

    static PROFILE: Mutex<()> = Mutex::new(());
    static PUBLISH: Mutex<()> = Mutex::new(());
    static UNPUBLISHED: Unpublished = Unpublished::new();

    /// Held while this process rewrites its config from a sync or takes the key out of it.
    pub fn lock_profile() -> MutexGuard<'static, ()> {
        PROFILE.lock().unwrap_or_else(|err| err.into_inner())
    }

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

    /// The service's start, after the update's self-check, and every change of its ID.
    pub fn publish_after_self_check() {
        if UNPUBLISHED.ask(update_is_settled(&crate::sense::update::store::read())) {
            publish();
        } else {
            log::warn!("Sense Remote: an update is not settled, device identity not published yet");
        }
    }

    /// Every tick of the update runner (same process): what had to wait for the update.
    pub fn publish_when_settled() {
        if UNPUBLISHED.due(|| update_is_settled(&crate::sense::update::store::read())) {
            std::thread::spawn(publish);
        }
    }

    /// SYSTEM: writes the identity that is on its disk. A key pair that was just made is stored
    /// by a background thread, so the file is looked at a few times.
    pub fn publish() {
        if !crate::platform::is_root() {
            return;
        }
        // One at a time, so that the last one writes what is on the disk last.
        let _publish = PUBLISH.lock().unwrap_or_else(|err| err.into_inner());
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

    /// This process's config, in memory and on disk.
    fn copies() -> [Config; 2] {
        [Config::get(), hbb_common::config::load_path(Config::file())]
    }

    /// The identity the running service has. Only a pipe owned by SYSTEM is asked: a window of
    /// this program can also answer on that name.
    #[tokio::main(flavor = "current_thread")]
    async fn ask_service() -> Option<DeviceIdentity> {
        use crate::ipc::Data;
        let mut service = crate::ipc::connect_main_system(1000).await.ok()?;
        service.send(&Data::SyncConfig(None)).await.ok()?;
        let Ok(Some(Data::SyncConfig(Some(configs)))) = service.next_timeout(1000).await else {
            return None;
        };
        let (config, _) = *configs;
        Some(DeviceIdentity {
            public_key: config.sense_public_key().to_vec(),
            id: config.id,
        })
    }

    /// Takes the secret key out of this user's profile when the service has the same one; `true`
    /// when there is nothing left to do. Not for async code (asks the service, blocking).
    pub fn settle() -> bool {
        let before = copies();
        if !before.iter().any(Config::sense_has_secret) {
            return true;
        }
        let published = published();
        if published.as_ref().is_some_and(|device| !only_copies_of(&before, device)) {
            static WARNED: Once = Once::new();
            WARNED.call_once(|| {
                log::warn!("Sense Remote: this profile's device key is not the service's, kept")
            });
            return false;
        }
        let settled = update_is_settled(&crate::sense::update::store::read());
        if !may_drop(&before, published.as_ref(), settled, ask_service) {
            return false;
        }
        let _profile = lock_profile();
        // Looked at again: a sync or another process may have written meanwhile.
        published.is_some_and(|device| only_copies_of(&copies(), &device))
            && Config::sense_drop_secret()
    }

    /// The profile has a secret key that is not the published one: its ID stays with it.
    pub fn has_other_key() -> bool {
        let own = Config::get();
        own.sense_has_secret()
            && published().is_some_and(|device| own.sense_public_key() != &device.public_key[..])
    }

    /// Start of every process: a user process never makes a key pair, and its older copy goes as
    /// soon as the service has published its own (right after an update that takes a moment).
    pub fn start_user_process() {
        if crate::platform::is_root() {
            return;
        }
        Config::sense_no_keygen();
        std::thread::spawn(|| {
            for wait in 2..26 {
                if settle() {
                    return;
                }
                std::thread::sleep(Duration::from_secs(wait));
            }
        });
    }

    /// A server in a user process needs the device's key; without it, or with another one, the
    /// window waits for the service.
    pub fn may_serve_here() -> bool {
        if crate::platform::is_root() {
            return true;
        }
        let own = Config::get();
        own.sense_has_secret()
            && published().map_or(true, |device| only_copies_of(&[own], &device))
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

        /// The window of this version syncs with the service.
        fn open_window(&mut self) {
            self.profile = for_profile(for_client(self.service.clone()), self.profile.clone());
        }

        fn settle(&mut self) {
            // The service that answers has its key; the config it sends has only the public half.
            let live = || {
                let (id, public_key) = self.service.sense_identity()?;
                Some(DeviceIdentity { id, public_key })
            };
            let published = self.registers();
            if may_drop(&[self.profile.clone()], published.as_ref(), true, live) {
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
            let had = pc.profile.clone();
            pc.settle();
            // The other installation's key exists nowhere else: it stays.
            assert_eq!(pc.profile.sense_has_secret(), case == 2, "case {case}");
            if case == 2 {
                assert_eq!(pc.profile, had);
            }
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
        // Also a full answer (an older service) is not stored in full.
        assert!(!for_profile(own.clone(), Config::default()).sense_has_secret());
    }

    #[test]
    fn a_key_the_service_does_not_have_is_never_lost() {
        // The service's file was lost and it made another key. HKLM still has the old identity
        // (nothing published yet), or already the new one; the window syncs in both cases.
        for published_again in [false, true] {
            let mut pc = Computer::old("111");
            let kept = identity(&pc.profile);
            pc.publish();
            pc.service = full("111");
            if published_again {
                pc.publish();
            }
            pc.settle();
            pc.open_window();
            pc.settle();
            assert_eq!(identity(&pc.profile), kept, "{published_again}");
        }
        // The service does not answer: nothing goes, whatever HKLM says.
        let pc = Computer::old("111");
        let device = identity(&pc.service);
        let copies = [pc.profile.clone()];
        assert!(!may_drop(&copies, device.as_ref(), true, || None));
        assert!(may_drop(&copies, device.as_ref(), true, || device.clone()));
        assert!(!may_drop(&copies, device.as_ref(), false, || device.clone()));
        assert!(!may_drop(&copies, None, true, || device.clone()));
        // One of the two copies (memory, disk) has another key.
        let two = [pc.profile, full("111")];
        assert!(!may_drop(&two, device.as_ref(), true, || device.clone()));
    }

    #[test]
    fn an_id_change_of_the_service_reaches_the_published_identity_and_the_profile() {
        let mut pc = Computer::old("111");
        pc.publish();
        pc.service.id = "1222333444".to_owned();
        // Not published again yet: HKLM and the service disagree, the copy stays.
        pc.settle();
        assert!(pc.profile.sense_has_secret());
        pc.publish();
        assert_eq!(pc.registers().unwrap().id, "1222333444");
        pc.open_window();
        assert_eq!(pc.profile.id, "1222333444");
        pc.settle();
        assert!(!pc.profile.sense_has_secret());

        // The service publishes right after it has taken the new ID.
        let mediator = include_str!("../rendezvous_mediator.rs");
        let change = &mediator[mediator.find("Config::update_id();").unwrap()..];
        let publish = change.find("device_key::publish_after_self_check").unwrap();
        assert!(publish < change.find("self.register_pk(socket)").unwrap());
    }

    // The ID changes while an installation waits for its verdict; no restart follows.
    #[test]
    fn an_id_change_during_an_update_is_published_when_it_is_settled() {
        let mut pc = Computer::old("111");
        pc.publish();
        let waiting = Unpublished::new();
        assert!(!waiting.due(|| panic!("nothing waits: the store is not read")));
        pc.service.id = "1222333444".to_owned();
        assert!(!waiting.ask(false));
        assert!(!waiting.due(|| false));
        assert_eq!(pc.registers().unwrap().id, "111");
        assert!(waiting.due(|| true));
        pc.publish();
        assert_eq!(pc.registers().unwrap().id, "1222333444");
        // Once; and one published directly leaves nothing behind.
        assert!(!waiting.due(|| true));
        assert!(!waiting.ask(false) && waiting.ask(true) && !waiting.due(|| true));

        let runner = include_str!("update/runner.rs");
        let tick = &runner[runner.find("timer.tick()").unwrap()..];
        let publish = tick.find("device_key::publish_when_settled()").unwrap();
        assert!(publish < tick.find("step(Event::Tick)").unwrap());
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
            ("theme", "dark"),
        ]);
        for state in [Ok(Some(SenseRole::Host)), Ok(Some(SenseRole::Both)), Err("x".to_owned())] {
            let kept = keep_service_settings(&state, profile.clone(), &own).options;
            assert_eq!(kept["enable-file-transfer"], "N");
            assert_eq!(kept["enable-terminal"], "N");
            assert_eq!(kept["approve-mode"], "password");
            assert!(!kept.contains_key("whitelist"));
            // The user's own settings still come over.
            assert_eq!(kept["theme"], "dark");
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
        // Keeping the service's identity is Windows only; other systems import as before.
        assert!(core.contains("cfg!(windows) && Config::sense_identity_on_disk().is_some(),"));
        // A main config that was not written ends the import: no settings, nothing published.
        let failed = &core[core.find("Sense Remote: config not written").unwrap()..];
        assert!(failed.find("return;").unwrap() < failed.find("let config2: Config2").unwrap());
        // A rollback closes the windows only once its process has started.
        let apply = include_str!("update/apply_win.rs");
        let started = apply.find("Sense Remote: update {} started").unwrap();
        let closed = apply.find("windows.close();").unwrap();
        assert!(apply.find("launch_privileged_process(session, &command)").unwrap() < closed);
        assert!(closed < started);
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
