//! Sense Remote (#103): named events of the contract (§1), so callers in other modules write one
//! line and the field names stay the same everywhere. Some are used by later work (connection
//! quality, update) and are not called from this crate yet.
#![allow(dead_code)]

use serde_json::{json, Value};

// ---------------------------------------------------------------------------------------------
// conn
// ---------------------------------------------------------------------------------------------

/// `conn/path`: how the connection goes. `yol` = `direct` | `relay` | `lan`.
pub fn conn_path(yol: &str, akis: &str, nat: Option<&str>, relay: Option<&str>) {
    super::event("conn", "path", json!({ "yol": yol, "akis": akis, "nat": nat, "relay": relay }));
}

/// `conn/path` with the reason the relay was (not) chosen (`neden`, the text of
/// `link_quality::relay_reason`); `relay` is the relay server when the path is a relay.
pub fn conn_path_reason(yol: &str, akis: &str, nat: Option<&str>, relay: Option<&str>, neden: Option<&str>) {
    super::event(
        "conn",
        "path",
        json!({ "yol": yol, "akis": akis, "nat": nat, "relay": relay, "neden": neden }),
    );
}

/// `conn/punch`: one hole-punching attempt. `yontem` = `udp` | `tcp` | `ipv6`, `hedef` = `lan` |
/// `wan`, `sonuc` = `basarili` | `basarisiz` | `zaman_asimi` …
pub fn conn_punch(deneme: u32, yontem: &str, hedef: &str, sonuc: &str, ms: u64) {
    super::event(
        "conn",
        "punch",
        json!({ "deneme": deneme, "yontem": yontem, "hedef": hedef, "sonuc": sonuc, "ms": ms }),
    );
}

/// `conn/reconnect` with its reason.
pub fn conn_reconnect(neden: &str) {
    super::event("conn", "reconnect", json!({ "neden": neden }));
}

/// `conn/drop`: an open connection ended without being closed from this side (`akis_hatasi`,
/// `karsi_kapatti`, `karsi_yeniden_basliyor`, `zaman_asimi_30sn` …).
pub fn conn_drop(neden: &str, hata: Option<&str>) {
    super::event("conn", "drop", json!({ "neden": neden, "hata": hata }));
}

/// `conn/fail`: the connection could not be made (error text cleaned like every field).
pub fn conn_fail(hata: &str) {
    super::event("conn", "fail", json!({ "hata": hata }));
}

/// NAT type as the rendezvous reports it (`Config::get_nat_type`, `NatType`).
pub fn nat_name(nat: i32) -> &'static str {
    match nat {
        1 => "asymmetric",
        2 => "symmetric",
        _ => "unknown",
    }
}

// ---------------------------------------------------------------------------------------------
// video
// ---------------------------------------------------------------------------------------------

/// `video/encoder`: `olay` = `kuruldu` | `hata` | `yeniden` …
pub fn video_encoder(olay: &str, kodek: &str, donanim: bool, hata: Option<&str>) {
    super::event(
        "video",
        "encoder",
        json!({ "olay": olay, "kodek": kodek, "donanim": donanim, "hata": hata }),
    );
}

/// `video/encoder` for the outcome of building one: `kuruldu`, or `hata` with the error.
pub fn encoder_built(kodek: &str, donanim: bool, error: Option<&str>) {
    video_encoder(if error.is_some() { "hata" } else { "kuruldu" }, kodek, donanim, error);
}

/// `video/decoder` for a freshly built decoder: `kuruldu`, or `hata` when it came out unusable.
/// Hardware decoding only exists for H264/H265.
pub fn decoder_built(valid: bool, kodek: &str) {
    let donanim = matches!(kodek, "H264" | "H265");
    if valid {
        video_decoder("kuruldu", kodek, donanim, None);
    } else {
        video_decoder("hata", kodek, donanim, Some("olusturulamadi"));
    }
}

/// `video/decoder`: `olay` = `kuruldu` | `hata` …
pub fn video_decoder(olay: &str, kodek: &str, donanim: bool, hata: Option<&str>) {
    super::event(
        "video",
        "decoder",
        json!({ "olay": olay, "kodek": kodek, "donanim": donanim, "hata": hata }),
    );
}

/// `video/capture`: capture method (`dxgi`, `gdi`, `wgc`, `cg`, `sck` …) and display size.
pub fn video_capture(yontem: &str, ekran: usize, genislik: usize, yukseklik: usize) {
    super::event(
        "video",
        "capture",
        json!({ "yontem": yontem, "ekran": ekran, "cozunurluk": format!("{genislik}x{yukseklik}") }),
    );
}

/// `video/first_frame` (#112): a frame reached a UI session's texture for the first time since
/// the texture was (re)bound to the display (session start, display switch, new size). `doku` =
/// `piksel` (RGBA buffer) | `gpu`; the size is unknown for a GPU texture.
pub fn first_frame(ekran: usize, size: Option<(usize, usize)>, doku: &str) {
    super::event(
        "video",
        "first_frame",
        json!({
            "ekran": ekran,
            "cozunurluk": size.map(|(w, h)| format!("{w}x{h}")),
            "doku": doku,
        }),
    );
}

/// `video/keyframe_req` with its reason (`kuyruk_dolu`, `gecikme`, `cozucu_hatasi` …).
pub fn keyframe_req(neden: &str, ekran: usize) {
    super::event("video", "keyframe_req", json!({ "neden": neden, "ekran": ekran }));
}

// ---------------------------------------------------------------------------------------------
// update (U package)
// ---------------------------------------------------------------------------------------------

/// `update/state`: a state change of the updater.
pub fn update_state(eski: &str, yeni: &str) {
    super::event("update", "state", json!({ "eski": eski, "yeni": yeni }));
}

/// `update/wait`: why the update waits (`incoming_connection`, `outgoing_session_marker` …).
pub fn update_wait(neden: &str) {
    super::event("update", "wait", json!({ "neden": neden }));
}

// ---------------------------------------------------------------------------------------------
// Controller session: login and the five-second statistics (src/client/io_loop.rs)
// ---------------------------------------------------------------------------------------------

/// `conn/login`: the Host's platform, version and displays (sizes only).
pub fn peer_info(pi: &base::message_proto::PeerInfo) {
    let ekranlar: Vec<Value> = pi
        .displays
        .iter()
        .map(|d| {
            json!({
                "cozunurluk": format!("{}x{}", d.width, d.height),
                "olcek": d.scale,
                "cevrimici": d.online,
            })
        })
        .collect();
    super::event(
        "conn",
        "login",
        json!({
            "karsi_platform": pi.platform,
            "karsi_surum": pi.version,
            "ekranlar": ekranlar,
            "gecerli_ekran": pi.current_display,
        }),
    );
}

/// What one status tick (once a second) of a Controller session measured.
#[derive(Debug, Clone, Default)]
pub struct Tick {
    /// Frames shown in the last second, summed over the displays.
    pub fps: i32,
    /// Bytes received in the last second.
    pub bytes_per_s: usize,
    pub codec: Option<String>,
    pub chroma: Option<String>,
    pub last_frame_ms: Option<i64>,
    pub loss: Option<f32>,
    pub direct: bool,
    pub stream: String,
    /// Image quality setting of the session (`balanced`, `best`, `low`, `custom`).
    pub quality: String,
}

/// Seconds averaged into one `video/stats` line.
pub const STATS_EVERY: u32 = 5;

/// Five seconds of a Controller session: averages for `video/stats`, the latest round trip for
/// `conn/rtt`, frames dropped by the full decode queue, and `conn/path` once at the start.
#[derive(Debug, Default)]
pub struct StatsWindow {
    seconds: u32,
    fps_sum: i64,
    fps_min: Option<i32>,
    bytes: u64,
    worst_frame_ms: Option<i64>,
    dropped: u32,
    rtt_ms: Option<u32>,
    path_sent: bool,
}

impl StatsWindow {
    /// A delay probe answer (`TestDelay.last_delay`, the round trip in ms the Host measured).
    pub fn on_rtt(&mut self, ms: u32) {
        self.rtt_ms = Some(ms);
    }

    /// The decode queue was full and a frame was dropped (a refresh is asked for).
    pub fn on_drop(&mut self) {
        self.dropped = self.dropped.saturating_add(1);
    }

    /// One second; returns the events due now (pure).
    pub fn tick(&mut self, tick: &Tick, nat: &str) -> Vec<(&'static str, &'static str, Value)> {
        let mut out = Vec::new();
        if !self.path_sent {
            self.path_sent = true;
            out.push((
                "conn",
                "path",
                json!({
                    "yol": if tick.direct { "direct" } else { "relay" },
                    "akis": tick.stream,
                    "nat": nat,
                }),
            ));
        }
        self.seconds += 1;
        self.fps_sum += tick.fps as i64;
        self.fps_min = Some(self.fps_min.map_or(tick.fps, |m| m.min(tick.fps)));
        self.bytes += tick.bytes_per_s as u64;
        if let Some(ms) = tick.last_frame_ms {
            self.worst_frame_ms = Some(self.worst_frame_ms.map_or(ms, |w| w.max(ms)));
        }
        if self.seconds < STATS_EVERY {
            return out;
        }
        let seconds = self.seconds as i64;
        out.push((
            "video",
            "stats",
            json!({
                "fps": ((self.fps_sum as f64 / seconds as f64) * 10.0).round() / 10.0,
                "fps_en_az": self.fps_min,
                "kbps": (self.bytes * 8 / 1000) / seconds as u64,
                "kodek": tick.codec,
                "kroma": tick.chroma,
                "kalite": tick.quality,
                "atlanan": self.dropped,
                "son_kare_ms": self.worst_frame_ms,
                "kayip": tick.loss.map(|l| ((l as f64) * 10.0).round() / 10.0),
                "yol": if tick.direct { "direct" } else { "relay" },
            }),
        ));
        if let Some(ms) = self.rtt_ms {
            out.push(("conn", "rtt", json!({ "ms": ms })));
        }
        let (rtt, path_sent) = (self.rtt_ms, self.path_sent);
        *self = StatsWindow {
            rtt_ms: rtt,
            path_sent,
            ..Default::default()
        };
        out
    }
}

/// One status tick of a Controller session: records what is due.
pub fn controller_tick(window: &mut StatsWindow, tick: &Tick) {
    let nat = nat_name(hbb_common::config::Config::get_nat_type());
    for (c, k, fields) in window.tick(tick, nat) {
        super::event(c, k, fields);
    }
}

// ---------------------------------------------------------------------------------------------
// Sürüm 12 (plan 2026-11-28 §2.6). Codes and numbers only: no command output, file name or path,
// and never the admin terminal ticket.
// ---------------------------------------------------------------------------------------------

/// `shortcut/run`: the Host ran (or refused) a favourite shortcut. `id` is the catalogue id
/// (`win.taskmgr`) or `custom:<uuid>`; `err` is the contract code (`unknown_id`, `no_permission`
/// …).
pub fn shortcut_run(id: &str, ok: bool, err: Option<&str>) {
    super::event("shortcut", "run", json!({ "id": id, "ok": ok, "err": err }));
}

/// `term/admin`: the Host checked an admin terminal ticket (`bad_sig`, `expired`, `replay` …).
pub fn term_admin(ok: bool, err: Option<&str>) {
    super::event("term", "admin", json!({ "ok": ok, "err": err }));
}

/// `ui/card`: which connecting card the session showed (`wrong_password`, `offline` …).
pub fn ui_card(kind: &str) {
    super::event("ui", "card", json!({ "kind": kind }));
}

/// `ui/dialog`: a stock RustDesk dialog was shown instead of a Sense card (target: never).
pub fn ui_dialog(kind: &str) {
    super::event("ui", "dialog", json!({ "kind": kind }));
}

/// `files/readdir`: one remote folder read in the file window (U168a): took `ms`, or failed.
pub fn files_readdir(ok: bool, ms: u64, err: Option<&str>) {
    super::event("files", "readdir", json!({ "ok": ok, "ms": ms, "err": err }));
}

/// `video/fps_cap`: the Host's frame rate limit and why (`quality`, `network`, `encoder` …;
/// U168c).
pub fn video_fps_cap(cap: u32, reason: &str) {
    super::event("video", "fps_cap", json!({ "cap": cap, "reason": reason }));
}

// ---------------------------------------------------------------------------------------------
// Sürüm 14 (ÇK-0; İnşa planı v2 §4.3, tam kapsam §4.4). Defined now, called by the package named
// on each. Codes and numbers only: no picture, device name, address or e-mail.
// ---------------------------------------------------------------------------------------------

/// Every event Sürüm 14 adds, `(category, kind)`.
pub const S14_KINDS: [(&str, &str); 16] = [
    ("video", "render_drop"),
    ("video", "texture_bound"),
    ("video", "refresh_after_bind"),
    ("video", "draw_watch"),
    ("ui", "texture"),
    ("ui", "first_image"),
    ("hb", "sent"),
    ("hb", "fail"),
    ("hb", "watchdog"),
    ("call", "start"),
    ("call", "end"),
    ("cam", "error"),
    ("cam", "drop"),
    ("sec", "unconfigured"),
    ("sec", "conn_refused_policy"),
    ("idle", "visible_action"),
];

/// SB-R · S16: a decoded frame was dropped before it reached a texture (`neden` = `doku_yok`,
/// `olcu_degisti` …); a new key frame is due.
pub fn video_render_drop(ekran: usize, neden: &str) {
    super::event("video", "render_drop", json!({ "ekran": ekran, "neden": neden }));
}

/// SB-R · S16: a texture was bound to `ekran` (`doku` = `piksel` | `gpu`).
pub fn video_texture_bound(ekran: usize, doku: &str) {
    super::event("video", "texture_bound", json!({ "ekran": ekran, "doku": doku }));
}

/// SB-R · S16: a fresh key frame was asked for after a texture bind or size change (`neden` =
/// `doku_kaydi` | `olcu` …).
pub fn video_refresh_after_bind(ekran: usize, neden: &str) {
    super::event("video", "refresh_after_bind", json!({ "ekran": ekran, "neden": neden }));
}

/// SB-R · S16: the safety net stepped in: `adim` 1 (1,5 s, new frame), 2 (3 s, again), 3
/// (4–6 s, texture bound again); `ms` since the first frame arrived undrawn.
pub fn video_draw_watch(ekran: usize, adim: u8, ms: u64) {
    super::event("video", "draw_watch", json!({ "ekran": ekran, "adim": adim, "ms": ms }));
}

/// SB-D (Dart, via `main_sense_diag_event`) · S16: texture life cycle (`olay` = `kuruldu` |
/// `silindi` | `zombi_temizlendi`).
pub fn ui_texture(ekran: usize, olay: &str) {
    super::event("ui", "texture", json!({ "ekran": ekran, "olay": olay }));
}

/// SB-D (Dart) · S16 Q4: the first picture was drawn, `ms` after the session started. The smoke
/// test passes on this line.
pub fn ui_first_image(ekran: usize, ms: u64) {
    super::event("ui", "first_image", json!({ "ekran": ekran, "ms": ms }));
}

/// CV-Ç · S15: a heartbeat reached the panel (`ms` round trip, `deneme` 1 = first try).
pub fn hb_sent(ms: u64, deneme: u32) {
    super::event("hb", "sent", json!({ "ms": ms, "deneme": deneme }));
}

/// CV-Ç · S15: a heartbeat failed (`hata` cleaned like every field); next try in `sonraki_sn`.
pub fn hb_fail(deneme: u32, hata: &str, sonraki_sn: u64) {
    super::event("hb", "fail", json!({ "deneme": deneme, "hata": hata, "sonraki_sn": sonraki_sn }));
}

/// CV-Ç · S15: the watchdog found the heartbeat loop silent for `sn` seconds and restarted it.
pub fn hb_watchdog(sn: u64) {
    super::event("hb", "watchdog", json!({ "sn": sn }));
}

/// GÖR-B · S5 G7 G8: a call was accepted (`video`: the camera was offered on this side).
pub fn call_start(video: bool) {
    super::event("call", "start", json!({ "video": video }));
}

/// GÖR-B · S5 G7: the call ended after `secs`, of which the camera was on `video_secs`.
pub fn call_end(secs: u64, video_secs: u64) {
    super::event("call", "end", json!({ "secs": secs, "video_secs": video_secs }));
}

/// GÖR-B · S5: the camera could not be used (`kind` = `denied` | `busy` | `none` | `open`).
pub fn cam_error(kind: &str) {
    super::event("cam", "error", json!({ "kind": kind }));
}

/// GÖR-B · S5 G8: camera frames dropped (`reason` = `no_call` | `late` …), `count` since the last
/// line.
pub fn cam_drop(reason: &str, count: u32) {
    super::event("cam", "drop", json!({ "reason": reason, "count": count }));
}

/// S15 (Mac kamera): this side's camera went on (`side` = `host` | `controller`, `p` = profile
/// 1–3).
pub fn cam_on(side: &str, p: u8) {
    super::event("cam", "on", json!({ "side": side, "p": p }));
}

/// S15: this side's camera went off; `why` = `off` (turned off, call over) or the camera's
/// state (`none` | `busy` | `denied` | `blocked`).
pub fn cam_off(side: &str, why: &str) {
    super::event("cam", "off", json!({ "side": side, "why": why }));
}

/// S15: the link moved this side's camera from profile `from` to `to` (3 = held, nothing sent);
/// `rtt` = the lowest round trip of the last 10 s the decision used.
pub fn cam_profile(side: &str, from: u8, to: u8, rtt: Option<u32>) {
    super::event("cam", "profile", json!({ "side": side, "from": from, "to": to, "rtt": rtt }));
}

/// GUV-Ç · G1 G7 (#190): this install is not configured (`neden` = `no_role` | `no_envelope` …)
/// and stays closed.
pub fn sec_unconfigured(neden: &str) {
    super::event("sec", "unconfigured", json!({ "neden": neden }));
}

/// GUV-Ç · G2 G7 (#190): an incoming connection was refused by policy (`neden` = `unconfigured` |
/// `no_envelope` | `no_permission` | `ticket` …).
pub fn sec_conn_refused_policy(neden: &str) {
    super::event("sec", "conn_refused_policy", json!({ "neden": neden }));
}

/// GUV-Ç / YŞ · H8 (#193 watchdog): something visible happened with no connection (`eylem` =
/// `pencere_one` | `bildirim` | `ses` | `ekran_uyandi` …). Target: never.
pub fn idle_visible_action(eylem: &str) {
    super::event("idle", "visible_action", json!({ "eylem": eylem }));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn surum_14_kinds_write_valid_lines_and_keep_their_fields() {
        taken();
        video_render_drop(1, "doku_yok");
        video_texture_bound(1, "gpu");
        video_refresh_after_bind(1, "doku_kaydi");
        video_draw_watch(1, 2, 3000);
        ui_texture(1, "kuruldu");
        ui_first_image(1, 820);
        hb_sent(140, 1);
        hb_fail(2, "timeout", 6);
        hb_watchdog(90);
        call_start(true);
        call_end(300, 120);
        cam_error("busy");
        cam_drop("no_call", 3);
        sec_unconfigured("no_role");
        sec_conn_refused_policy("no_envelope");
        idle_visible_action("bildirim");
        let got = taken();
        assert_eq!(got.len(), S14_KINDS.len(), "{got:?}");
        for ((c, k), (wc, wk)) in got.iter().zip(S14_KINDS) {
            assert_eq!((c.as_str(), k.as_str()), (wc, wk));
        }
        // Every name is valid for the panel, and the fields survive cleaning.
        for (c, k, fields, keep) in [
            ("call", "start", json!({"video": true}), "video"),
            ("call", "end", json!({"secs": 300, "video_secs": 120}), "video_secs"),
            ("cam", "error", json!({"kind": "denied"}), "kind"),
            ("cam", "drop", json!({"reason": "no_call", "count": 3}), "reason"),
            ("hb", "fail", json!({"deneme": 2, "hata": "timeout", "sonraki_sn": 6}), "sonraki_sn"),
            ("video", "draw_watch", json!({"ekran": 1, "adim": 2, "ms": 3000}), "adim"),
            ("ui", "first_image", json!({"ekran": 0, "ms": 820}), "ms"),
            ("sec", "conn_refused_policy", json!({"neden": "no_envelope"}), "neden"),
            ("idle", "visible_action", json!({"eylem": "bildirim"}), "eylem"),
        ] {
            let line = crate::sense::diag::line::build_line(1, c, k, "server", None, &fields).unwrap();
            let v: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(v[keep], fields[keep], "{line}");
        }
        for (c, k) in S14_KINDS {
            assert!(crate::sense::diag::line::is_category(c) && crate::sense::diag::line::is_kind(k), "{c}/{k}");
        }
    }

    #[test]
    fn surum_12_kinds_write_valid_lines() {
        taken();
        shortcut_run("custom:0b6f0c1e-1d2a-4f3b-9a1e-2c3d4e5f6a7b", false, Some("unknown_id"));
        term_admin(false, Some("expired"));
        ui_card("wrong_password");
        ui_dialog("custom-nocancel");
        files_readdir(false, 30_000, Some("timeout"));
        video_fps_cap(30, "quality");
        let got = taken();
        let want = [
            ("shortcut", "run"),
            ("term", "admin"),
            ("ui", "card"),
            ("ui", "dialog"),
            ("files", "readdir"),
            ("video", "fps_cap"),
        ];
        assert_eq!(got.len(), want.len(), "{got:?}");
        for ((c, k), (wc, wk)) in got.iter().zip(want) {
            assert_eq!((c.as_str(), k.as_str()), (wc, wk));
        }
        // The fields survive cleaning (none of them is a content or secret name).
        for (c, k, fields, keep) in [
            ("shortcut", "run", json!({"id": "win.taskmgr", "ok": true, "err": null}), "id"),
            ("term", "admin", json!({"ok": false, "err": "replay"}), "err"),
            ("ui", "card", json!({"kind": "offline"}), "kind"),
            ("files", "readdir", json!({"ok": true, "ms": 12, "err": null}), "ms"),
            ("video", "fps_cap", json!({"cap": 30, "reason": "quality"}), "reason"),
        ] {
            let line = crate::sense::diag::line::build_line(1, c, k, "server", None, &fields).unwrap();
            let v: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(v[keep], fields[keep], "{line}");
        }
    }

    fn tick(fps: i32, bytes: usize, last: Option<i64>) -> Tick {
        Tick {
            fps,
            bytes_per_s: bytes,
            codec: Some("H265".to_owned()),
            chroma: Some("4:2:0".to_owned()),
            last_frame_ms: last,
            loss: Some(2.04),
            direct: false,
            stream: "TCP".to_owned(),
            quality: "balanced".to_owned(),
        }
    }

    #[test]
    fn five_seconds_make_one_stats_line_and_a_round_trip() {
        let mut w = StatsWindow::default();
        let first = w.tick(&tick(20, 125_000, Some(30)), "symmetric");
        assert_eq!(first.len(), 1);
        assert_eq!((first[0].0, first[0].1), ("conn", "path"));
        assert_eq!(first[0].2["yol"], "relay");
        assert_eq!(first[0].2["nat"], "symmetric");
        w.on_rtt(180);
        w.on_drop();
        w.on_drop();
        for (fps, last) in [(10, 40), (30, 1400), (20, 20)] {
            assert!(w.tick(&tick(fps, 125_000, Some(last)), "symmetric").is_empty());
        }
        let due = w.tick(&tick(20, 125_000, None), "symmetric");
        assert_eq!(due.len(), 2);
        let (c, k, stats) = &due[0];
        assert_eq!((*c, *k), ("video", "stats"));
        assert_eq!(stats["fps"], 20.0);
        assert_eq!(stats["fps_en_az"], 10);
        assert_eq!(stats["kbps"], 1000);
        assert_eq!(stats["atlanan"], 2);
        assert_eq!(stats["son_kare_ms"], 1400);
        assert_eq!(stats["kodek"], "H265");
        assert_eq!(stats["kayip"], 2.0);
        assert_eq!(due[1].2["ms"], 180);
        // The next window starts clean but keeps the last round trip; no second path line.
        for _ in 0..4 {
            assert!(w.tick(&tick(30, 0, None), "symmetric").is_empty());
        }
        let due = w.tick(&tick(30, 0, None), "symmetric");
        assert_eq!(due[0].2["atlanan"], 0);
        assert_eq!(due[0].2["fps"], 30.0);
        assert!(due[0].2["son_kare_ms"].is_null());
        assert_eq!(due[1].2["ms"], 180);
    }

    #[test]
    fn no_round_trip_before_a_probe() {
        let mut w = StatsWindow::default();
        let mut all = Vec::new();
        for _ in 0..STATS_EVERY {
            all.extend(w.tick(&tick(1, 1, None), "unknown"));
        }
        assert!(all.iter().all(|(_, k, _)| *k != "rtt"));
    }

    #[test]
    fn nat_names() {
        assert_eq!(nat_name(0), "unknown");
        assert_eq!(nat_name(1), "asymmetric");
        assert_eq!(nat_name(2), "symmetric");
    }

    #[test]
    fn stats_lines_are_valid_events() {
        let mut w = StatsWindow::default();
        let mut all = Vec::new();
        w.on_rtt(5);
        for _ in 0..STATS_EVERY {
            all.extend(w.tick(&tick(25, 50_000, Some(10)), "unknown"));
        }
        for (c, k, fields) in all {
            let line = crate::sense::diag::line::build_line(1, c, k, "client", Some("c1-0"), &fields).unwrap();
            assert!(crate::sense::diag::line::clean_event_line(&line).is_some(), "{line}");
        }
    }

    fn taken() -> Vec<(String, String)> {
        crate::sense::diag::sink::take()
    }

    #[test]
    fn named_wrappers_write_their_events() {
        taken();
        conn_punch(1, "udp", "wan", "basarili", 40);
        conn_path_reason("relay", "tcp", Some("symmetric"), Some("relay.example:21117"), Some("own NAT symmetric"));
        keyframe_req("istemci_istedi", 0);
        video_capture("dxgi", 0, 1920, 1080);
        update_state("idle", "available");
        update_wait("incoming_connection");
        let got: Vec<(String, String)> = taken();
        let want = [
            ("conn", "punch"),
            ("conn", "path"),
            ("video", "keyframe_req"),
            ("video", "capture"),
            ("update", "state"),
            ("update", "wait"),
        ];
        assert_eq!(got.len(), want.len());
        for ((c, k), (wc, wk)) in got.iter().zip(want) {
            assert_eq!((c.as_str(), k.as_str()), (wc, wk));
        }
    }

    #[test]
    fn first_frame_is_a_video_event_with_display_and_size() {
        taken();
        first_frame(0, Some((2560, 1440)), "piksel");
        first_frame(1, None, "gpu");
        let got = taken();
        assert_eq!(got.len(), 2);
        assert!(got.iter().all(|(c, k)| c == "video" && k == "first_frame"));
        let line = crate::sense::diag::line::build_line(
            1,
            "video",
            "first_frame",
            "client",
            Some("c1-0"),
            &json!({ "ekran": 0, "cozunurluk": "2560x1440", "doku": "piksel" }),
        )
        .unwrap();
        assert!(crate::sense::diag::line::clean_event_line(&line).is_some(), "{line}");
    }

    #[test]
    fn encoder_and_decoder_outcomes_pick_the_event_name() {
        taken();
        encoder_built("H264", true, None);
        encoder_built("VP9", false, Some("no device"));
        decoder_built(true, "H265");
        decoder_built(false, "VP8");
        let got = taken();
        assert_eq!(got.len(), 4);
        assert!(got.iter().all(|(c, _)| c == "video"));
        assert_eq!(got[0].1, "encoder");
        assert_eq!(got[2].1, "decoder");
    }
}
