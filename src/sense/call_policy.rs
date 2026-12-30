//! Sense Remote (#198): whether this app can take part in a voice call.
//!
//! The iPhone app has no microphone path (`Remote::start_voice_call` has no audio service there),
//! so a call answered on it would show as started and stay silent. A calling Host is refused at
//! once and the app does not call; the UI hides the call button (`main_sense_voice_call_supported`).

use base::message_proto::Message;

pub const SUPPORTED: bool = !cfg!(target_os = "ios");

/// The answer to a calling Host when this app takes no calls; `None` = the call goes on as usual.
pub fn refusal(supported: bool, request_ts: i64) -> Option<Message> {
    (!supported).then(|| crate::client::new_voice_call_response(request_ts, false))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_app_without_a_microphone_path_refuses_the_call_it_was_asked_for() {
        let msg = refusal(false, 42).expect("an answer");
        assert!(msg.has_voice_call_response());
        assert!(!msg.voice_call_response().accepted);
        assert_eq!(msg.voice_call_response().req_timestamp, 42);
    }

    #[test]
    fn computers_take_calls_as_before() {
        assert!(SUPPORTED);
        assert!(refusal(SUPPORTED, 42).is_none());
    }
}
