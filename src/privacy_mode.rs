use crate::ui_interface::get_option;
#[cfg(windows)]
use crate::{
    display_service,
    ipc::{connect, Data},
    platform::is_installed,
};
#[cfg(windows)]
use hbb_common::tokio;
use hbb_common::{anyhow::anyhow, bail, lazy_static, tokio::sync::oneshot, ResultType};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

#[cfg(windows)]
pub mod win_exclude_from_capture;
#[cfg(windows)]
mod win_input;
#[cfg(windows)]
pub mod win_mag;
#[cfg(windows)]
pub mod win_topmost_window;

#[cfg(target_os = "macos")]
pub mod macos;

#[cfg(windows)]
mod win_virtual_display;
#[cfg(windows)]
pub use win_virtual_display::{check_privacy_mode, restore_reg_connectivity};

pub const INVALID_PRIVACY_MODE_CONN_ID: i32 = 0;
pub const OCCUPIED: &'static str = "Privacy occupied by another one.";
pub const TURN_OFF_OTHER_ID: &'static str =
    "Failed to turn off privacy mode that belongs to someone else.";
pub const NO_PHYSICAL_DISPLAYS: &'static str = "no_need_privacy_mode_no_physical_displays_tip";

pub const PRIVACY_MODE_IMPL_WIN_MAG: &str = "privacy_mode_impl_mag";
pub const PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE: &str =
    "privacy_mode_impl_exclude_from_capture";
pub const PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY: &str = "privacy_mode_impl_virtual_display";

// Sense Remote: ghost mode (hayalet mod) = privacy mode with the Sense maintenance curtain
// ("Bakım yapılıyor") on the physical screens, excluded from capture, so the Controller sees the
// real screen and the Sense icon stays above the curtain (wave 3 I10). Windows offers only that
// mode; RustDesk's other modes (magnifier with an external DLL, virtual display = physical
// screens off) are not offered.
#[cfg(windows)]
const SENSE_CURTAIN_ONLY: bool = true;
// Sense Remote (MAC-SONRA-15, Sürüm 9): macOS offers the same ghost mode (Sense curtain,
// local input free since #108, `sense::curtain_mac`) under RustDesk's macOS key; RustDesk's own macOS
// mode (gamma black screen) is not offered.
#[cfg(target_os = "macos")]
fn sense_macos_curtain() -> bool {
    crate::sense::curtain::is_supported()
}

#[derive(Debug, Serialize, Deserialize, Clone)]
#[serde(tag = "t", content = "c")]
pub enum PrivacyModeState {
    OffSucceeded,
    OffByPeer,
    OffUnknown,
}

pub trait PrivacyMode: Sync + Send {
    fn is_async_privacy_mode(&self) -> bool;

    fn init(&self) -> ResultType<()>;
    fn clear(&mut self);
    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool>;
    fn turn_off_privacy(&mut self, conn_id: i32, state: Option<PrivacyModeState>)
        -> ResultType<()>;

    fn pre_conn_id(&self) -> i32;

    fn get_impl_key(&self) -> &str;

    #[cfg(windows)]
    fn add_prepared_virtual_display(&mut self, _index: u32) -> ResultType<()> {
        bail!(
            "Prepared virtual displays are unsupported for {}",
            self.get_impl_key()
        );
    }

    /// Sense Remote (S22): another connection owns the mode from now on; nothing on the screen
    /// changes. False: this mode can not do that (its state belongs to one connection).
    fn set_owner(&mut self, _conn_id: i32) -> bool {
        false
    }

    #[inline]
    fn check_on_conn_id(&self, conn_id: i32) -> ResultType<bool> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id == conn_id {
            return Ok(true);
        }
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            bail!(OCCUPIED);
        }
        Ok(false)
    }

    /// `INVALID_PRIVACY_MODE_CONN_ID` deliberately bypasses the ownership check, meaning
    /// "turn it off whoever owns it": shutdown (`ipc::Data::Close`), `reset_all`, and
    /// `TurnOnGuard`, which undoes a half-finished turn-on however far it got. A caller
    /// acting for one connection must pass that connection's own id, or it can turn off
    /// privacy mode belonging to another.
    #[inline]
    fn check_off_conn_id(&self, conn_id: i32) -> ResultType<()> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && pre_conn_id != conn_id
        {
            bail!(TURN_OFF_OTHER_ID)
        }
        Ok(())
    }
}

lazy_static::lazy_static! {
    pub static ref DEFAULT_PRIVACY_MODE_IMPL: String = {
        #[cfg(windows)]
        {
            if win_exclude_from_capture::is_supported() {
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE
            } else if SENSE_CURTAIN_ONLY {
                // Sense Remote: no Sense curtain before Windows 10 2004, so no ghost mode.
                ""
            } else {
                if display_service::is_privacy_mode_mag_supported() {
                    PRIVACY_MODE_IMPL_WIN_MAG
                } else {
                    if is_installed() {
                        PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
                    } else {
                        ""
                    }
                }
            }.to_owned()
        }
        #[cfg(not(windows))]
        {
            #[cfg(target_os = "macos")]
            {
                // Sense Remote (MAC-SONRA-15): the Sense curtain (a black screen would need a
                // team decision).
                if sense_macos_curtain() {
                    macos::PRIVACY_MODE_IMPL.to_owned()
                } else {
                    "".to_owned()
                }
            }
            #[cfg(not(target_os = "macos"))]
            {
                "".to_owned()
            }
        }
    };

    static ref PRIVACY_MODE: Arc<Mutex<Option<Box<dyn PrivacyMode>>>> = {
        let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
        if !get_supported_privacy_mode_impl().iter().any(|(k, _)| k == &cur_impl) {
            cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
        }

        let privacy_mode = match PRIVACY_MODE_CREATOR.lock().unwrap().get(&(&cur_impl as &str)) {
            Some(creator) => Some(creator(&cur_impl)),
            None => None,
        };
        Arc::new(Mutex::new(privacy_mode))
    };
}

pub type PrivacyModeCreator = fn(impl_key: &str) -> Box<dyn PrivacyMode>;
lazy_static::lazy_static! {
    static ref PRIVACY_MODE_CREATOR: Arc<Mutex<HashMap<&'static str, PrivacyModeCreator>>> = {
        #[cfg(not(windows))]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(target_os = "macos")]
        {
            // Sense Remote (MAC-SONRA-15): the key creates the Sense curtain mode.
            if sense_macos_curtain() {
                map.insert(macos::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(crate::sense::curtain_mac::PrivacyModeImpl::new(impl_key))
                });
            }
        }
        #[cfg(windows)]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(windows)]
        {
            if win_exclude_from_capture::is_supported() {
                map.insert(win_exclude_from_capture::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_exclude_from_capture::PrivacyModeImpl::new(impl_key))
                });
            } else if !SENSE_CURTAIN_ONLY {
                map.insert(win_mag::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_mag::PrivacyModeImpl::new(impl_key))
                });
            }

            // Sense Remote: the virtual display mode turns the physical screens off (a black
            // screen), which needs a team decision; it is not offered (I10).
            if !SENSE_CURTAIN_ONLY {
                map.insert(win_virtual_display::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_virtual_display::PrivacyModeImpl::new(impl_key))
                });
            }
        }
        Arc::new(Mutex::new(map))
    };
}

#[inline]
pub fn init() -> Option<ResultType<()>> {
    Some(PRIVACY_MODE.lock().unwrap().as_ref()?.init())
}

#[inline]
pub fn clear() -> Option<()> {
    Some(PRIVACY_MODE.lock().unwrap().as_mut()?.clear())
}

#[inline]
pub fn switch(impl_key: &str) {
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        if privacy_mode.get_impl_key() == impl_key {
            return;
        }
    }

    if let Some(creator) = PRIVACY_MODE_CREATOR.lock().unwrap().get(impl_key) {
        *privacy_mode_lock = Some(creator(impl_key));
    }
}

fn get_supported_impl(impl_key: &str) -> String {
    let supported_impls = get_supported_privacy_mode_impl();
    if supported_impls.iter().any(|(k, _)| k == &impl_key) {
        return impl_key.to_owned();
    };
    // TODO: Is it a good idea to use fallback here? Because user do not know the fallback.
    // fallback
    let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
    if !get_supported_privacy_mode_impl()
        .iter()
        .any(|(k, _)| k == &cur_impl)
    {
        // fallback
        cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
    }
    cur_impl
}

#[cfg(windows)]
pub fn prepare_virtual_display(
    impl_key: &str,
    conn_id: i32,
) -> ResultType<Option<oneshot::Receiver<ResultType<Option<u32>>>>> {
    const LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(1);
    if get_supported_impl(impl_key) != PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
        || !crate::virtual_display_manager::is_amyuni_idd()
        || !crate::virtual_display_manager::is_virtual_display_supported()
        || get_privacy_mode_conn_id()
            .is_some_and(|owner| owner != INVALID_PRIVACY_MODE_CONN_ID && owner != conn_id)
    {
        return Ok(None);
    }
    let (tx, rx) = oneshot::channel();
    std::thread::Builder::new()
        .name("privacy-prepare".to_owned())
        .spawn(move || {
            let result =
                crate::virtual_display_manager::amyuni_idd::prepare_privacy_monitor(|| {
                    tx.is_closed()
                });
            if let Err(Err(error)) = tx.send(result) {
                hbb_common::throttled_log!(
                    LOG_INTERVAL,
                    debug,
                    "Privacy mode preparation ended after cancellation: {}",
                    error
                );
            }
        })?;
    Ok(Some(rx))
}

pub async fn turn_on_privacy(
    impl_key: &str,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    #[cfg(windows)]
    if get_supported_impl(impl_key) == PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
        && crate::virtual_display_manager::is_amyuni_idd()
    {
        return turn_on_privacy_async(impl_key.to_string(), conn_id, prepared_display).await;
    }
    if is_async_privacy_mode() {
        turn_on_privacy_async(
            impl_key.to_string(),
            conn_id,
            #[cfg(windows)]
            prepared_display,
        )
        .await
    } else {
        turn_on_privacy_sync(
            impl_key,
            conn_id,
            #[cfg(windows)]
            prepared_display,
        )
    }
}

#[inline]
fn is_async_privacy_mode() -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map_or(false, |m| m.is_async_privacy_mode())
}

#[inline]
async fn turn_on_privacy_async(
    impl_key: String,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    let (tx, rx) = oneshot::channel();
    std::thread::spawn(move || {
        let res = turn_on_privacy_sync(
            &impl_key,
            conn_id,
            #[cfg(windows)]
            prepared_display,
        );
        let _ = tx.send(res);
    });
    // Wait at most 7.5 seconds for the result.
    // Because it may take a long time to turn on the privacy mode with amyuni idd.
    // Some laptops may take time to plug in a virtual display.
    match hbb_common::timeout(7500, rx).await {
        Ok(res) => match res {
            Ok(res) => res,
            Err(e) => Some(Err(anyhow!(e.to_string()))),
        },
        Err(e) => Some(Err(anyhow!(e.to_string()))),
    }
}

fn turn_on_privacy_sync(
    impl_key: &str,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    // Check if privacy mode is already on or occupied by another one
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();

    // Check or switch privacy mode implementation
    let impl_key = get_supported_impl(impl_key);

    let mut cur_impl_key = "".to_string();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        cur_impl_key = privacy_mode.get_impl_key().to_string();
        let check_on_conn_id = privacy_mode.check_on_conn_id(conn_id);
        match check_on_conn_id.as_ref() {
            Ok(true) => {
                if cur_impl_key == impl_key {
                    // Same peer, same implementation.
                    return Some(Ok(true));
                } else {
                    // Same peer, switch to new implementation.
                }
            }
            Err(_) => return Some(check_on_conn_id),
            _ => {}
        }
    }

    if cur_impl_key != impl_key {
        if let Some(creator) = PRIVACY_MODE_CREATOR
            .lock()
            .unwrap()
            .get(&(&impl_key as &str))
        {
            if let Some(privacy_mode) = privacy_mode_lock.as_mut() {
                privacy_mode.clear();
            }

            *privacy_mode_lock = Some(creator(&impl_key));
        } else {
            return Some(Err(anyhow!("Unsupported privacy mode: {}", impl_key)));
        }
    }

    let privacy_mode = privacy_mode_lock.as_mut()?;
    #[cfg(windows)]
    if let Some(index) = prepared_display {
        if let Err(error) = privacy_mode.add_prepared_virtual_display(index) {
            return Some(Err(error));
        }
    }

    // turn on privacy mode
    Some(privacy_mode.turn_on_privacy(conn_id))
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn close_other_remote_connections_for_privacy(owner_id: i32) {
    use crate::server::{AuthConnType, AUTHED_CONNS};

    let privacy_mode_lock = PRIVACY_MODE.lock().unwrap();
    // Ownership can change while the caller validates the capturer.
    if privacy_mode_lock.as_ref().map(|mode| mode.pre_conn_id()) != Some(owner_id) {
        return;
    }
    for connection in AUTHED_CONNS.lock().unwrap().iter() {
        if connection.conn_type != AuthConnType::Remote || connection.conn_id == owner_id {
            continue;
        }
        if let Err(err) = connection.sender.send(crate::ipc::Data::Close) {
            hbb_common::log::debug!(
                "Failed to close connection {} for privacy mode: {}",
                connection.conn_id,
                err
            );
        }
    }
}

#[inline]
pub fn turn_off_privacy(conn_id: i32, state: Option<PrivacyModeState>) -> Option<ResultType<()>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_mut()?
            .turn_off_privacy(conn_id, state),
    )
}

/// Sense Remote (S22): privacy mode goes from connection `from` to `to` without being switched
/// off in between. False: `from` does not own it (any more), or the mode can not be handed over.
pub fn hand_over(from: i32, to: i32) -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_mut()
        .map_or(false, |mode| hand_over_to(mode.as_mut(), from, to))
}

fn hand_over_to(mode: &mut dyn PrivacyMode, from: i32, to: i32) -> bool {
    from != INVALID_PRIVACY_MODE_CONN_ID
        && to != INVALID_PRIVACY_MODE_CONN_ID
        && mode.pre_conn_id() == from
        && mode.set_owner(to)
}

#[inline]
pub fn check_on_conn_id(conn_id: i32) -> Option<ResultType<bool>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_ref()?
            .check_on_conn_id(conn_id),
    )
}

// Sense Remote (Sürüm 17, panic 2026-12-12): also called from async code (`ipc::Data::Close`
// turns ghost mode off with a state), where starting a runtime here panicked; there the send
// runs on a thread of its own (`sense::off_runtime`).
#[cfg(windows)]
fn set_privacy_mode_state(
    conn_id: i32,
    state: PrivacyModeState,
    impl_key: String,
    ms_timeout: u64,
) -> ResultType<()> {
    crate::sense::off_runtime::run(move || {
        set_privacy_mode_state_(conn_id, state, impl_key, ms_timeout)
    })
    .unwrap_or_else(|_| Err(anyhow!("set_privacy_mode_state: thread panicked")))
}

#[cfg(windows)]
#[tokio::main(flavor = "current_thread")]
async fn set_privacy_mode_state_(
    conn_id: i32,
    state: PrivacyModeState,
    impl_key: String,
    ms_timeout: u64,
) -> ResultType<()> {
    let mut c = connect(ms_timeout, "_cm").await?;
    c.send(&Data::PrivacyModeState((conn_id, state, impl_key)))
        .await
}

pub fn get_supported_privacy_mode_impl() -> Vec<(&'static str, &'static str)> {
    #[cfg(target_os = "windows")]
    {
        let mut vec_impls = Vec::new();

        if win_exclude_from_capture::is_supported() {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE,
                "privacy_mode_impl_mag_tip",
            ));
        } else if !SENSE_CURTAIN_ONLY {
            if display_service::is_privacy_mode_mag_supported() {
                vec_impls.push((PRIVACY_MODE_IMPL_WIN_MAG, "privacy_mode_impl_mag_tip"));
            }
        }

        // Sense Remote: only the Sense maintenance curtain is offered (I10).
        if !SENSE_CURTAIN_ONLY
            && is_installed()
            && crate::platform::windows::is_self_service_running()
        {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY,
                "privacy_mode_impl_virtual_display_tip",
            ));
        }

        vec_impls
    }
    #[cfg(target_os = "macos")]
    {
        // No translation is intended for privacy_mode_impl_macos_tip as it is a 
        // placeholder for macOS specific privacy mode implementation which currently
        // doesn't provide multiple modes like Windows does.
        // Sense Remote (MAC-SONRA-15): the Sense curtain is the one mode offered.
        if sense_macos_curtain() {
            vec![(macos::PRIVACY_MODE_IMPL, "privacy_mode_impl_macos_tip")]
        } else {
            Vec::new()
        }
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        Vec::new()
    }
}

#[inline]
pub fn get_cur_impl_key() -> Option<String> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key().to_owned())
}

#[inline]
pub fn is_current_privacy_mode_impl(impl_key: &str) -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key() == impl_key)
        .unwrap_or(false)
}

#[inline]
#[cfg(not(windows))]
pub fn check_privacy_mode_err(
    _privacy_mode_id: i32,
    _display_idx: usize,
    _timeout_millis: u64,
) -> String {
    "".to_owned()
}

#[inline]
#[cfg(windows)]
pub fn check_privacy_mode_err(
    privacy_mode_id: i32,
    display_idx: usize,
    timeout_millis: u64,
) -> String {
    // win magnifier implementation requires a test of creating a capturer.
    if is_current_privacy_mode_impl(PRIVACY_MODE_IMPL_WIN_MAG) {
        crate::video_service::test_create_capturer(privacy_mode_id, display_idx, timeout_millis)
    } else {
        "".to_owned()
    }
}

#[inline]
pub fn is_privacy_mode_supported() -> bool {
    !DEFAULT_PRIVACY_MODE_IMPL.is_empty()
}

#[inline]
pub fn get_privacy_mode_conn_id() -> Option<i32> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id())
}

#[inline]
pub fn is_in_privacy_mode() -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id() != INVALID_PRIVACY_MODE_CONN_ID)
        .unwrap_or(false)
}

#[cfg(test)]
mod sense_tests {
    use super::*;

    /// Counts how often it is switched on and off.
    #[derive(Default)]
    struct Fake {
        owner: i32,
        fixed: bool,
        off: u32,
    }

    impl PrivacyMode for Fake {
        fn is_async_privacy_mode(&self) -> bool {
            false
        }
        fn init(&self) -> ResultType<()> {
            Ok(())
        }
        fn clear(&mut self) {}
        fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
            if !self.check_on_conn_id(conn_id)? {
                self.owner = conn_id;
            }
            Ok(true)
        }
        fn turn_off_privacy(
            &mut self,
            conn_id: i32,
            _state: Option<PrivacyModeState>,
        ) -> ResultType<()> {
            self.check_off_conn_id(conn_id)?;
            self.off += 1;
            self.owner = INVALID_PRIVACY_MODE_CONN_ID;
            Ok(())
        }
        fn pre_conn_id(&self) -> i32 {
            self.owner
        }
        fn get_impl_key(&self) -> &str {
            ""
        }
        fn set_owner(&mut self, conn_id: i32) -> bool {
            if !self.fixed {
                self.owner = conn_id;
            }
            !self.fixed
        }
    }

    // S22: the mode changes hands without going off, and the lost connection can not end it.
    #[test]
    fn hand_over_keeps_the_mode_on() {
        let mut mode = Fake::default();
        mode.turn_on_privacy(7).unwrap();
        assert!(!hand_over_to(&mut mode, 6, 9), "not the owner");
        assert!(!hand_over_to(&mut mode, 7, INVALID_PRIVACY_MODE_CONN_ID));
        assert_eq!(mode.owner, 7);
        assert!(hand_over_to(&mut mode, 7, 9));
        assert_eq!((mode.owner, mode.off), (9, 0));
        assert!(mode.turn_off_privacy(7, None).is_err());
        assert!(mode.turn_on_privacy(9).unwrap());
        assert_eq!((mode.owner, mode.off), (9, 0));
        mode.turn_off_privacy(9, None).unwrap();
        // Off is not a mode anybody can hand over.
        assert!(!hand_over_to(&mut mode, INVALID_PRIVACY_MODE_CONN_ID, 9));
        let mut fixed = Fake {
            owner: 7,
            fixed: true,
            off: 0,
        };
        assert!(!hand_over_to(&mut fixed, 7, 9));
        assert_eq!(fixed.owner, 7);
    }
}
