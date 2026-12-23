//! Sense Remote (Sürüm 22): when the panel narrows what a person may do, the proof that person
//! already holds (`grants`, up to 12 hours) must not be taken any more, and a connection opened
//! with it ends.
//!
//! The device envelope names such people: `sense_person_floor: [{uid, iat}]` = "a proof of `uid`
//! issued before `iat` is not valid". The panel adds the field only for a computer that reports
//! `person_floor`: earlier builds refuse an envelope with a field they do not know. Each envelope
//! carries the whole list; one without it clears it.
//!
//! `iat` = `BLOCKED_IAT`: the person is not a member of any project of this computer (YH v3 P9:
//! "Bilgisayarlara bağlanma: üyesi olduğu projelerin bilgisayarları"), so no proof counts here,
//! however new. The panel leaves the entry out again when the person becomes a member.
//!
//! The list is stored as an option next to the envelope's settings, written, undone and protected
//! together with them (`envelope::is_panel_option`), so it is still there after a restart. It is
//! checked at the login (`actor::verify_proof_now`) and every second while a connection is open.

use hbb_common::config::Config;
use serde_derive::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

/// Where the list of the last applied envelope is kept (JSON; no option = no list).
pub const OPTION_PERSON_FLOOR: &str = "sense-person-floor";
/// Same limits as the panel's schema.
const MAX_ENTRIES: usize = 200;
const MAX_UID_CHARS: usize = 64;
const MAX_SAFE_INTEGER: i64 = 9_007_199_254_740_991;
/// The panel's `PERSON_BLOCKED_IAT`: no proof of the person counts on this computer.
const BLOCKED_IAT: i64 = MAX_SAFE_INTEGER;

/// One person: proofs issued before `iat` (Unix seconds) are not valid.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Entry {
    pub uid: String,
    pub iat: i64,
}

/// The verified person of a connection: who, and when the proof was issued.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub uid: String,
    pub iat: i64,
}

/// The panel's schema: 1 to 200 people, each at most once.
pub fn list_is_valid(list: &[Entry]) -> bool {
    let mut seen = HashSet::new();
    (1..=MAX_ENTRIES).contains(&list.len())
        && list.iter().all(|entry| {
            // zod counts UTF-16 units.
            (1..=MAX_UID_CHARS).contains(&entry.uid.encode_utf16().count())
                && (1..=MAX_SAFE_INTEGER).contains(&entry.iat)
                && seen.insert(entry.uid.as_str())
        })
}

/// The settings an envelope writes: its options and this list ("" removes the stored one).
pub fn with_floor(
    config_options: &BTreeMap<String, String>,
    list: Option<&[Entry]>,
) -> BTreeMap<String, String> {
    let mut options = config_options.clone();
    let stored = list
        .and_then(|list| serde_json::to_string(list).ok())
        .unwrap_or_default();
    options.insert(OPTION_PERSON_FLOOR.to_owned(), stored);
    options
}

/// Why a person's proof does not count here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ended {
    /// Issued before the panel changed the person's access; a new one may count.
    Outdated,
    /// The person may not reach this computer; a new proof does not help.
    Blocked,
}

/// Whether a proof still counts under the stored list (`None`). Pure.
pub fn ended(stored: &str, person: &Person) -> Option<Ended> {
    if stored.is_empty() {
        return None;
    }
    match serde_json::from_str::<Vec<Entry>>(stored) {
        Ok(list) => list
            .iter()
            .find(|entry| entry.uid == person.uid && person.iat < entry.iat)
            .map(|entry| match entry.iat {
                BLOCKED_IAT => Ended::Blocked,
                _ => Ended::Outdated,
            }),
        // Only this module writes it, from a verified envelope. Refusing everybody would shut the
        // computer off until the next envelope.
        Err(_) => {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(60),
                error,
                "Sense Remote: the stored list of ended proofs can not be read"
            );
            None
        }
    }
}

/// `ended` with the list of the last applied envelope.
pub fn ended_now(person: &Person) -> Option<Ended> {
    ended(&Config::get_option(OPTION_PERSON_FLOOR), person)
}

pub fn admits_now(person: &Person) -> bool {
    ended_now(person).is_none()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(uid: &str, iat: i64) -> Entry {
        Entry { uid: uid.to_owned(), iat }
    }

    fn person(uid: &str, iat: i64) -> Person {
        Person { uid: uid.to_owned(), iat }
    }

    fn admits(stored: &str, person: &Person) -> bool {
        ended(stored, person).is_none()
    }

    fn stored(list: &[Entry]) -> String {
        with_floor(&BTreeMap::new(), Some(list))
            .remove(OPTION_PERSON_FLOOR)
            .unwrap()
    }

    #[test]
    fn only_the_named_person_with_an_older_proof_is_refused() {
        let list = stored(&[entry("usr_a", 1_000), entry("usr_c", 5_000)]);
        assert!(!admits(&list, &person("usr_a", 999)));
        // A proof issued from then on counts again.
        assert!(admits(&list, &person("usr_a", 1_000)));
        // Nobody else is touched, however old the proof or alike the id.
        for uid in ["usr_b", "usr_A", "usr_", "usr_a ", "usr_aa", ""] {
            assert!(admits(&list, &person(uid, 1)), "{uid:?}");
        }
        assert!(!admits(&list, &person("usr_c", 4_999)));
    }

    #[test]
    fn a_person_without_a_project_of_this_computer_is_refused_with_any_proof() {
        let list = [entry("usr_a", BLOCKED_IAT), entry("usr_b", 1_000)];
        assert!(list_is_valid(&list));
        let list = stored(&list);
        for iat in [1, 1_000, 4_000_000_000] {
            assert_eq!(ended(&list, &person("usr_a", iat)), Some(Ended::Blocked));
        }
        assert_eq!(ended(&list, &person("usr_b", 999)), Some(Ended::Outdated));
        assert_eq!(ended(&list, &person("usr_b", 1_000)), None);
        assert_eq!(ended(&list, &person("usr_c", 1)), None);
    }

    #[test]
    fn no_list_and_a_damaged_one_refuse_nobody() {
        for text in ["", "[]", "x", "{}", r#"[{"uid":"usr_a"}]"#] {
            assert!(admits(text, &person("usr_a", 1)), "{text}");
        }
    }

    #[test]
    fn an_envelope_without_a_list_clears_the_stored_one() {
        let options = BTreeMap::from([("enable-audio".to_owned(), "Y".to_owned())]);
        let cleared = with_floor(&options, None);
        assert_eq!(cleared[OPTION_PERSON_FLOOR], "");
        assert_eq!(cleared["enable-audio"], "Y");
        assert_eq!(
            with_floor(&options, Some(&[entry("usr_a", 7)]))[OPTION_PERSON_FLOOR],
            r#"[{"uid":"usr_a","iat":7}]"#
        );
    }

    #[test]
    fn list_limits_are_the_panels() {
        let many = |n: usize| (0..n).map(|i| entry(&format!("u{i}"), 1)).collect::<Vec<_>>();
        assert!(!list_is_valid(&[]));
        assert!(list_is_valid(&many(200)));
        assert!(!list_is_valid(&many(201)));
        assert!(!list_is_valid(&[entry("a", 1), entry("a", 2)]));
        assert!(!list_is_valid(&[entry("", 1)]));
        assert!(list_is_valid(&[entry(&"u".repeat(64), 1)]));
        assert!(!list_is_valid(&[entry(&"u".repeat(65), 1)]));
        assert!(!list_is_valid(&[entry("a", 0)]));
        assert!(!list_is_valid(&[entry("a", MAX_SAFE_INTEGER + 1)]));
    }

    // The app and its other processes can not change it: the settings message and the config sync
    // keep the privileged process's value, as for every setting of the panel.
    #[test]
    fn a_user_process_can_not_change_the_list() {
        use crate::sense::{envelope, mac_apply, SenseRole};
        use std::collections::HashMap;
        assert!(envelope::is_panel_option(OPTION_PERSON_FLOOR));
        let own = HashMap::from([(OPTION_PERSON_FLOOR.to_owned(), stored(&[entry("usr_a", 9)]))]);
        for state in [Ok(Some(SenseRole::Host)), Ok(Some(SenseRole::Both)), Ok(None)] {
            for sent in [HashMap::new(), HashMap::from([(OPTION_PERSON_FLOOR.to_owned(), "[]".to_owned())])] {
                let mut incoming = sent;
                crate::sense::password::guard::keep_options(&state, &mut incoming, || own.clone());
                assert_eq!(incoming, own);
            }
        }
        let mut synced = HashMap::new();
        mac_apply::keep_root_options(&mut synced, &own);
        assert_eq!(synced, own);
    }

    // Written with the envelope's settings on every path (service, root daemon, the process
    // following it), checked at the login and in both connection loops.
    #[test]
    fn call_sites_stay_wired() {
        let sync = include_str!("../hbbs_http/sync.rs").replace("\r\n", "\n");
        assert_eq!(sync.matches("verified.body.settings()").count(), 2);
        let mac = include_str!("mac_apply.rs").replace("\r\n", "\n");
        assert_eq!(mac.matches("&verified.body.settings()").count(), 1);
        let actor = include_str!("actor.rs").replace("\r\n", "\n");
        let now = actor.find("pub fn verify_proof_now(").unwrap();
        assert!(actor[now..now + 900].contains("person_floor::ended_now("));
        let conn = include_str!("../server/connection.rs").replace("\r\n", "\n");
        assert_eq!(conn.matches("person_floor::ended_now(").count(), 1);
        assert!(conn.contains("self.sense_person = Some(actor.person());"));
        assert!(conn.contains("terminal_service::set_owner("));
    }
}
