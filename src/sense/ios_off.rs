//! Sense Remote (#198): the iPhone app is a Controller only. The Host modules (they need the IPC
//! channel, the `--server` process or an installer, none of which exist on iOS) are not compiled
//! there; this file stands in for the few names shared code and the Flutter bridge still use.
//! Every answer is "off", with the same JSON shape as the real module, so `flutter_ffi.rs`,
//! `client/io_loop.rs` and `report.rs` need no iOS conditions of their own.

const UNSUPPORTED: &str = "unsupported";

fn unsupported() -> String {
    UNSUPPORTED.to_owned()
}

fn unsupported_json() -> String {
    format!(r#"{{"error":"{UNSUPPORTED}"}}"#)
}

/// Updates come from the App Store.
pub mod update {
    use serde_json::json;

    pub const SUPPORTED: bool = false;
    pub const CAP_UPDATE: &str = "update";
    pub const CAP_UPDATE_NOW: &str = "update_now";
    pub const CAP_ROLLBACK: &str = "rollback";
    pub const MAX_VERSION: u32 = 999_999;

    pub fn current_version() -> u32 {
        crate::sense::report::app_version().unwrap_or(0)
    }
    pub fn installed_version() -> i32 {
        0
    }
    pub fn gui_status_json() -> String {
        json!({
            "current": current_version(),
            "supported": false,
            "state": "idle",
            "mac_permission_warning": false,
        })
        .to_string()
    }
    pub fn request_install(_version: i32) -> String {
        super::unsupported()
    }
    pub fn request_install_now(_version: i32) -> String {
        super::unsupported()
    }
    pub fn request_cancel() -> String {
        super::unsupported()
    }
    pub fn request_check() -> String {
        super::unsupported()
    }

    pub mod manual {
        pub fn upgrade_in_place() -> String {
            "failed".to_owned()
        }
    }
}

/// The permanent password belongs to a Host.
pub mod password {
    pub const SUPPORTED: bool = false;
    pub const CAP_PASSWORD: &str = "password";

    pub mod ui {
        use super::super::{unsupported, unsupported_json};
        use serde_json::json;

        pub fn status() -> String {
            json!({
                "supported": false, "role": "controller", "perm_set": null, "changed_at": null,
                "stage": "locked", "until": null, "user": null,
            })
            .to_string()
        }
        pub fn begin() -> String {
            json!({ "ok": false, "error": super::super::UNSUPPORTED }).to_string()
        }
        pub fn login_status() -> String {
            unsupported_json()
        }
        pub fn unlock() -> String {
            begin()
        }
        pub fn check(_password: &str) -> String {
            unsupported()
        }
        pub fn set(_password: String) -> String {
            begin()
        }
        pub fn cancel() {}
    }
}

/// The role is fixed (`installed_role_state` answers Controller).
pub mod role_change {
    use serde_json::json;

    pub fn ffi_role_status() -> String {
        json!({ "roles": ["controller"], "pending": null, "error": super::UNSUPPORTED }).to_string()
    }
    pub fn ffi_role_change_begin(_target: &str) -> String {
        super::unsupported_json()
    }
    pub fn ffi_role_change_status() -> String {
        json!({ "stage": null, "error": null }).to_string()
    }
    pub fn ffi_role_change_cancel() {}
    pub fn ffi_role_reopen() -> String {
        super::unsupported()
    }
}

/// Panel envelopes (Host permissions) are not applied.
pub mod envelope_apply {
    pub const APPLIES: bool = false;
}

/// Name and location are set on the Host.
pub mod identity_set {
    pub fn ffi_identity() -> String {
        super::unsupported_json()
    }
    pub fn ffi_identity_set(_name: &str, _location_id: &str) -> String {
        super::unsupported_json()
    }
}

pub mod host_recent {
    pub fn ffi_host_recent_conns() -> String {
        "[]".to_owned()
    }
}

pub mod lifecycle {
    pub fn tray_signout() -> String {
        super::unsupported()
    }
    pub fn notify_uninstalled(_remove_from_panel: bool) -> String {
        super::unsupported()
    }
}

pub mod tray_menu {
    pub fn ffi_tray_recent() -> String {
        "[]".to_owned()
    }
    pub fn ffi_notify(_title: &str, _body: &str) -> String {
        super::unsupported()
    }
}

/// The curtain covers a Host's own screens.
pub mod curtain {
    pub fn is_supported() -> bool {
        false
    }
    pub fn is_shown() -> bool {
        false
    }
}

pub mod wol {
    pub const SUPPORTED: bool = false;
    pub const CAP_WOL: &str = "wol";
}

/// The camera of the two-way call. There are no calls on the iPhone at all, neither with a
/// picture nor voice only (`call_policy`); these answers keep the shared call sites unchanged.
pub mod video_call {
    pub mod wire {
        pub const ID_CAM: &str = "sense.cam";
        pub const ID_CTL: &str = "sense.cam-ctl";
    }

    pub mod link {
        use super::wire;
        use base::message_proto::Message;

        type UiSender = hbb_common::tokio::sync::mpsc::UnboundedSender<crate::client::Data>;

        pub fn is_call_id(id: &str) -> bool {
            id == wire::ID_CAM || id == wire::ID_CTL
        }
        pub fn cameras_json() -> String {
            r#"{"cameras":[],"error":"none"}"#.to_owned()
        }

        pub fn ctrl_open(_sid: u64, _tx: UiSender, _view: bool, _platform_additions: &str) {}
        pub fn ctrl_close(_sid: u64) {}
        pub fn ctrl_call(_sid: u64, _active: bool) {}
        pub fn ctrl_on_ctl(_sid: u64, _raw: &[u8]) -> Vec<Message> {
            Vec::new()
        }
        pub fn ctrl_on_frame(_sid: u64, _payload: &[u8]) -> Vec<Message> {
            Vec::new()
        }
        pub fn ctrl_pump(_sid: u64) -> Vec<Message> {
            Vec::new()
        }
        pub fn ctrl_on_delay(_sid: u64, _ms: u32) {}
        pub fn ctrl_tick(_sid: u64, _direct: bool, _fps: i32) -> Vec<Message> {
            Vec::new()
        }
        pub fn ctrl_cam_start(_sid: u64, _device_id: &str) -> String {
            super::super::unsupported()
        }
        pub fn ctrl_cam_stop(_sid: u64) -> String {
            String::new()
        }
        pub fn ctrl_state_json(_sid: u64) -> String {
            super::super::unsupported_json()
        }
        pub fn ctrl_take(_sid: u64, _who: &str) -> Vec<u8> {
            Vec::new()
        }

        pub fn cm_cam_start(_conn_id: i32, _device_id: &str) -> String {
            super::super::unsupported()
        }
        pub fn cm_cam_stop(_conn_id: i32) -> String {
            String::new()
        }
        pub fn cm_state_json(_conn_id: i32) -> String {
            super::super::unsupported_json()
        }
        pub fn cm_take(_conn_id: i32, _who: &str) -> Vec<u8> {
            Vec::new()
        }
    }
}
