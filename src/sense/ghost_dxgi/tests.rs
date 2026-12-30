use super::*;

const S: Duration = Duration::from_secs(1);

/// A sample whose point (column, row) has the given value.
fn picture(f: impl Fn(usize, usize) -> u8) -> Vec<u8> {
    (0..POINTS).map(|i| f(i % COLS, i / COLS)).collect()
}

#[test]
fn the_same_picture_is_clean() {
    let g = picture(|x, y| 60 + ((x * 7 + y * 3) % 190) as u8);
    let j = judge(&g, &g);
    assert_eq!(j.outcome, Outcome::Clean);
    assert_eq!((j.seen, j.holes, j.cluster, j.unseen_blocks), (POINTS, 0, 0, 0));
}

#[test]
fn a_plain_black_duplication_is_a_hole() {
    let j = judge(&picture(|_, _| 200), &picture(|_, _| 0));
    assert_eq!(j.outcome, Outcome::Hole);
    assert_eq!(j.hole_percent(), 100.0);
}

#[test]
fn only_the_dirty_part_filled_is_a_hole() {
    // What `BlackFallback` lets pass: a part of the screen is there, the rest is black.
    let g = picture(|_, _| 180);
    assert_eq!(judge(&g, &picture(|x, _| if x < 48 { 180 } else { 0 })).outcome, Outcome::Hole);
}

/// `g` with a rectangle of zeros at (left, top).
fn with_black(g: &[u8], left: usize, top: usize, w: usize, h: usize) -> Vec<u8> {
    picture(|x, y| {
        let inside = x >= left && x < left + w && y >= top && y < top + h;
        if inside { 0 } else { g[y * COLS + x] }
    })
}

#[test]
fn one_black_window_is_found_wherever_it_is() {
    // ~400x400 pixels on a 4K screen, over a bright and over a dark picture.
    for level in [180, 45, 30] {
        let g = picture(|_, _| level);
        for top in 0..=ROWS - 10 {
            for left in 0..=COLS - 10 {
                let j = judge(&g, &with_black(&g, left, top, 10, 10));
                assert_eq!(j.outcome, Outcome::Hole, "{level} at {left},{top}");
                assert_eq!((j.holes, j.cluster), (100, 100));
            }
        }
    }
}

#[test]
fn a_dark_window_left_black_is_a_hole() {
    // Three quarters of the screen a dark themed window, the rest bright.
    for grey in [30, 45] {
        let g = picture(|x, _| if x < 72 { grey } else { 200 });
        assert_eq!(judge(&g, &with_black(&g, 0, 0, 72, ROWS)).outcome, Outcome::Hole);
        assert_eq!(judge(&g, &g).outcome, Outcome::Clean);
    }
}

#[test]
fn a_hole_counts_on_a_mostly_black_screen_too() {
    let g = picture(|x, y| if x < 12 && y < 9 { 220 } else { 3 });
    assert_eq!(judge(&g, &picture(|_, _| 0)).outcome, Outcome::Hole);
}

#[test]
fn hdr_brightness_differences_are_not_holes() {
    // The two paths map HDR brightness differently; bright stays far from black.
    let g = picture(|x, _| 48 + (x * 2) as u8);
    for scale in [30u32, 60, 150] {
        let d = picture(|x, _| ((48 + x as u32 * 2) * scale / 100).min(255) as u8);
        assert_eq!(judge(&g, &d).outcome, Outcome::Clean, "scale {scale}");
    }
    // Dark greys through the largest white level difference (6 times in linear light).
    let srgb = |v: f64| if v <= 0.0031308 { v * 12.92 } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 };
    let linear = |v: f64| if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) };
    let g = picture(|x, _| SEEN_MIN + (x % 80) as u8);
    let d: Vec<u8> = g
        .iter()
        .map(|v| (srgb(linear(*v as f64 / 255.0) / 6.0) * 255.0).round() as u8)
        .collect();
    assert_eq!(judge(&g, &d).outcome, Outcome::Clean);
}

#[test]
fn a_few_scattered_differences_are_clean() {
    // A caret, a moving edge: 1 % of the points, spread out.
    let d = picture(|x, y| if (y * COLS + x) % 100 == 0 { 0 } else { 150 });
    assert_eq!(judge(&picture(|_, _| 150), &d).outcome, Outcome::Clean);
}

#[test]
fn a_black_screen_proves_nothing() {
    let dark = picture(|_, _| SEEN_MIN - 1);
    let j = judge(&dark, &picture(|_, _| 0));
    assert_eq!(j.outcome, Outcome::Unknown);
    assert_eq!(j.unseen_percent(), 100.0);
    // A quarter of the screen judged and right: the rest is not covered.
    let corner = picture(|x, y| if x < 48 && y < 27 { 200 } else { 0 });
    let j = judge(&corner, &corner);
    assert_eq!((j.outcome, j.unseen_percent()), (Outcome::Unknown, 75.0));
}

#[test]
fn a_picture_going_dark_is_noticed() {
    let bright = picture(|_, _| 150);
    let black = picture(|_, _| 0);
    // Nearly all of the screen a dark theme, too.
    let theme = picture(|x, _| if x < 92 { 30 } else { 200 });
    assert_eq!(darkened(&bright, &black), Darkened::Most);
    assert_eq!(darkened(&theme, &black), Darkened::Most);
    // A tenth of the screen by itself; a small window only asks for an audit.
    assert_eq!(darkened(&bright, &with_black(&bright, 30, 10, 24, 24)), Darkened::Most);
    assert_eq!(darkened(&bright, &with_black(&bright, 30, 10, 10, 10)), Darkened::Some);
    assert_eq!(darkened(&bright, &with_black(&bright, 30, 10, 4, 4)), Darkened::No);
    assert_eq!(darkened(&bright, &picture(|_, _| 5)), Darkened::No);
    assert_eq!(darkened(&black, &black), Darkened::No);
    assert_eq!(darkened(&[], &black), Darkened::No);
}

#[test]
fn a_hole_is_followed_by_its_place() {
    let g = picture(|_, _| 150);
    let mut t = HoleTrack::default();
    // Slides on: never the same place for long enough.
    for left in (0..80).step_by(12) {
        assert_eq!(t.note(Outcome::Hole, &g, &with_black(&g, left, 5, 12, 12)), 1);
    }
    // Stays, and gets smaller: what is left of it counts.
    let mut t = HoleTrack::default();
    assert_eq!(t.note(Outcome::Hole, &g, &with_black(&g, 5, 5, 20, 20)), 1);
    assert_eq!(t.note(Outcome::Hole, &g, &with_black(&g, 5, 5, 20, 10)), 2);
    assert_eq!(t.note(Outcome::Unknown, &g, &g), 0);
    assert_eq!(t.note(Outcome::Hole, &g, &with_black(&g, 5, 5, 10, 10)), 3);
    assert_eq!(t.note(Outcome::Clean, &g, &g), 0);
    assert_eq!(t.note(Outcome::Hole, &g, &with_black(&g, 5, 5, 10, 10)), 1);
}

#[test]
fn a_missing_sample_is_no_image() {
    assert_eq!(judge(&picture(|_, _| 200), &[]).outcome, Outcome::NoImage);
    assert_eq!(judge(&[], &picture(|_, _| 200)).outcome, Outcome::NoImage);
}

#[test]
fn something_bright_that_moved_is_not_a_hole() {
    // A bright box over black: DXGI saw it left of and at the place GDI caught it.
    let at = |from: usize| picture(move |x, _| if x >= from && x < from + 30 { 255 } else { 0 });
    let gdi = at(40);
    assert_eq!(judge(&gdi, &at(20)).outcome, Outcome::Hole);
    let mut seen = at(20);
    merge_max(&mut seen, &at(41));
    assert_ne!(judge(&gdi, &seen).outcome, Outcome::Hole);
}

#[test]
fn merging_into_nothing_takes_the_sample() {
    let mut seen = Vec::new();
    merge_max(&mut seen, &[1, 9]);
    merge_max(&mut seen, &[5, 2]);
    assert_eq!(seen, vec![5, 9]);
}

#[test]
fn the_grid_reads_colour_not_alpha_and_minds_the_stride() {
    let (w, h, stride) = (COLS, ROWS, COLS * 4 + 64);
    let mut data = vec![0u8; stride * h];
    for px in data.chunks_mut(4) {
        px[3] = 255;
    }
    let i = 2 * stride + 5 * 4;
    data[i + 1] = 77;
    let mut out = Vec::new();
    assert!(sample_32bpp(&data, w, h, stride, &mut out));
    assert_eq!(out.len(), POINTS);
    assert_eq!(out[2 * COLS + 5], 77);
    assert_eq!(out.iter().filter(|v| **v != 0).count(), 1);
    assert!(!sample_32bpp(&data[..100], w, h, stride, &mut out));
    assert!(out.is_empty());
    assert!(!sample_32bpp(&data, w, h, w, &mut out));
    assert!(!sample_32bpp(&data, 0, h, stride, &mut out));
}

/// A machine that went to DXGI, and when.
fn on_dxgi() -> (Machine, Instant) {
    let mut t = Instant::now();
    let mut m = Machine::new(t);
    for i in 0..CLEAN_TO_SWITCH {
        t += S;
        assert!(m.probe_due(t));
        let a = m.on_probe(Outcome::Clean, 0, t);
        assert_eq!(a, if i + 1 == CLEAN_TO_SWITCH { Action::ToDxgi } else { Action::Stay });
    }
    assert!(m.is_dxgi());
    (m, t)
}

#[test]
fn a_run_starts_on_gdi_and_switches_after_clean_probes_in_a_row() {
    let t = Instant::now();
    let m = Machine::new(t);
    assert!(!m.is_dxgi());
    assert!(!m.probe_due(t));
    let (m, t) = on_dxgi();
    assert!(!m.probe_due(t + S * 100));
}

#[test]
fn a_probe_that_is_not_clean_starts_the_count_again() {
    for other in [Outcome::Unknown, Outcome::Hole, Outcome::Error, Outcome::NoImage] {
        let t = Instant::now();
        let mut m = Machine::new(t);
        m.on_probe(Outcome::Clean, 0, t);
        m.on_probe(Outcome::Clean, 0, t);
        m.on_probe(other, 1, t);
        assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::Stay, "{other:?}");
        assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::Stay);
        assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::ToDxgi);
    }
}

#[test]
fn holes_in_one_place_are_repainted_a_few_times_then_gdi_stays_for_good() {
    let mut t = Instant::now();
    let mut m = Machine::new(t);
    assert_eq!(m.on_probe(Outcome::Hole, 1, t), Action::Stay); // looked at again first
    t += RECHECK;
    assert!(m.probe_due(t));
    for i in 0..MAX_KICKS {
        assert_eq!(m.on_probe(Outcome::Hole, 2 + i, t), Action::Kick);
        assert!(!m.probe_due(t + S));
        t += AFTER_KICK;
        assert!(m.probe_due(t));
    }
    assert_eq!(m.on_probe(Outcome::Hole, 2 + MAX_KICKS, t), Action::Lock);
    assert!(!m.probe_due(t + S * 3600));
    assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::Stay);
    assert!(!m.is_dxgi());
}

#[test]
fn a_repaint_that_filled_the_picture_leads_to_dxgi() {
    let t = Instant::now();
    let mut m = Machine::new(t);
    m.on_probe(Outcome::Hole, 1, t);
    assert_eq!(m.on_probe(Outcome::Hole, 2, t), Action::Kick);
    m.on_probe(Outcome::Clean, 0, t);
    m.on_probe(Outcome::Clean, 0, t);
    assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::ToDxgi);
}

#[test]
fn holes_that_move_neither_repaint_nor_lock() {
    let mut t = Instant::now();
    let mut m = Machine::new(t);
    for wait in [5, 10, 20, 40, 40] {
        assert_eq!(m.on_probe(Outcome::Hole, 1, t), Action::Stay);
        t += RECHECK;
        assert!(m.probe_due(t)); // the quick second look
        assert_eq!(m.on_probe(Outcome::Hole, 1, t), Action::Stay);
        assert!(!m.probe_due(t + S * wait - Duration::from_millis(1)));
        t += S * wait;
        assert!(m.probe_due(t));
    }
    assert_eq!(m.kicks(), 0);
}

#[test]
fn a_dark_screen_keeps_gdi_and_is_asked_again_less_and_less() {
    let mut t = Instant::now();
    let mut m = Machine::new(t);
    for wait in [5, 10, 20, 40, 40, 40] {
        assert_eq!(m.on_probe(Outcome::Unknown, 0, t), Action::Stay);
        assert!(!m.probe_due(t + S * wait - Duration::from_millis(1)));
        t += S * wait;
        assert!(m.probe_due(t));
    }
    assert!(!m.is_dxgi());
}

#[test]
fn no_image_never_locks_the_run() {
    let t = Instant::now();
    let mut m = Machine::new(t);
    for _ in 0..MAX_KICKS {
        assert_eq!(m.on_probe(Outcome::NoImage, 0, t), Action::Kick);
    }
    for _ in 0..5 {
        assert_eq!(m.on_probe(Outcome::NoImage, 0, t), Action::Stay);
    }
    assert!(m.probe_due(t + S * 60));
}

#[test]
fn a_candidate_that_cannot_be_set_up_ends_after_three_tries() {
    let t = Instant::now();
    let mut m = Machine::new(t);
    assert_eq!(m.on_probe(Outcome::Error, 0, t), Action::Stay);
    assert_eq!(m.on_probe(Outcome::Error, 0, t), Action::Stay);
    assert_eq!(m.on_probe(Outcome::Error, 0, t), Action::Lock);
    assert!(!m.probe_due(t + S * 3600));
}

#[test]
fn audits_are_close_at_first_then_once_a_minute() {
    let (mut m, start) = on_dxgi();
    assert!(!m.audit_due(start));
    assert!(m.audit_due(start + S));
    assert_eq!(m.on_audit(Outcome::Clean, start + S), Action::Stay);
    assert!(!m.audit_due(start + S * 3));
    assert!(m.audit_due(start + S * 4));
    let late = start + S * 31;
    assert_eq!(m.on_audit(Outcome::Clean, late), Action::Stay);
    assert!(!m.audit_due(late + S * 59));
    assert!(m.audit_due(late + S * 60));
}

#[test]
fn a_hole_on_dxgi_goes_to_gdi_at_once_and_locks_when_it_stays() {
    let (mut m, t) = on_dxgi();
    assert_eq!(m.on_audit(Outcome::Hole, t + S), Action::Suspect);
    assert!(!m.is_dxgi());
    let t = t + S;
    assert!(!m.probe_due(t) && m.probe_due(t + RECHECK));
    assert_eq!(m.on_probe(Outcome::Hole, 2, t), Action::Stay); // no repaint this time
    assert!(m.probe_due(t + RECHECK));
    assert_eq!(m.on_probe(Outcome::Hole, SAME_PLACE, t), Action::Lock);
    let later = t + S * 3600;
    assert!(!m.probe_due(later) && !m.audit_due(later));
    for _ in 0..5 {
        assert_eq!(m.on_probe(Outcome::Clean, 0, later), Action::Stay);
    }
    assert_eq!(m.on_dxgi_error(later), Action::Stay);
    assert!(!m.is_dxgi());
}

#[test]
fn an_audit_that_cannot_tell_keeps_dxgi() {
    let (mut m, t) = on_dxgi();
    for o in [Outcome::Unknown, Outcome::NoImage, Outcome::Error] {
        assert_eq!(m.on_audit(o, t), Action::Stay);
        assert!(m.is_dxgi());
    }
}

#[test]
fn lost_access_goes_to_gdi_and_is_tried_again_a_few_times() {
    let (mut m, mut t) = on_dxgi();
    for expected in [Action::ToGdi, Action::ToGdi, Action::Lock] {
        assert_eq!(m.on_dxgi_error(t), expected);
        assert!(!m.is_dxgi());
        t += AFTER_ERROR;
        for _ in 0..CLEAN_TO_SWITCH {
            m.on_probe(Outcome::Clean, 0, t);
        }
        assert_eq!(m.is_dxgi(), expected == Action::ToGdi);
    }
}

#[test]
fn errors_far_apart_do_not_add_up() {
    let (mut m, mut t) = on_dxgi();
    for _ in 0..10 {
        t += GOOD_STRETCH;
        assert_eq!(m.on_dxgi_error(t), Action::ToGdi);
        t += AFTER_ERROR;
        for _ in 0..CLEAN_TO_SWITCH {
            m.on_probe(Outcome::Clean, 0, t);
        }
        assert!(m.is_dxgi());
    }
}

#[test]
fn records_are_few() {
    let mut g = RecordGate::default();
    for _ in 0..3 {
        assert!(g.wants("aday", Outcome::Clean, false));
    }
    assert!(g.wants("denetim", Outcome::Clean, false)); // the first audit
    assert_eq!((0..100).filter(|_| g.wants("denetim", Outcome::Clean, false)).count(), 10);
    assert!(g.wants("denetim", Outcome::Hole, false));
    // Changing all the time: the limit holds.
    let mut g = RecordGate::default();
    let n = (0..1000)
        .filter(|i| g.wants("aday", if i % 2 == 0 { Outcome::Unknown } else { Outcome::Clean }, false))
        .count();
    assert_eq!(n as u32, MAX_RECORDS);
    assert!(!g.wants("denetim", Outcome::Hole, false));
    assert!(g.wants("denetim", Outcome::Hole, true)); // a lock is never lost
}

#[test]
fn the_record_names_are_fixed() {
    let names = [Outcome::Clean, Outcome::Hole, Outcome::Unknown, Outcome::NoImage, Outcome::Error]
        .map(|o| o.name());
    assert_eq!(names, ["temiz", "delik", "belirsiz", "belirsiz", "hata"]);
}

#[test]
fn suspicions_that_were_none_never_lock_but_come_less_often() {
    let (mut m, mut t) = on_dxgi();
    for i in 1..=10 {
        assert_eq!(m.on_audit(Outcome::Hole, t), Action::Suspect);
        assert_eq!(m.probe_due(t + S), i <= MAX_SUSPECTS, "{i}");
        assert!(m.probe_due(t + AFTER_SUSPECTS));
        for _ in 0..CLEAN_TO_SWITCH {
            m.on_probe(Outcome::Clean, 0, t);
        }
        t += S;
        assert!(m.is_dxgi());
    }
    t += GOOD_STRETCH;
    m.on_audit(Outcome::Hole, t);
    assert!(m.probe_due(t + S));
}

#[test]
fn something_dark_brings_the_audit_forward() {
    let (mut m, start) = on_dxgi();
    let t = start + S * 40;
    m.on_audit(Outcome::Clean, t);
    m.audit_for(Darkened::No, t);
    assert!(!m.audit_due(t + S * 59));
    m.audit_for(Darkened::Some, t);
    assert!(!m.audit_due(t + S * 2) && m.audit_due(t + S * 3));
    m.audit_for(Darkened::Some, t + S); // does not push it back
    assert!(m.audit_due(t + S * 3));
    m.audit_for(Darkened::Most, t);
    assert!(m.audit_due(t));
}

#[test]
fn audits_asked_for_by_dark_pictures_keep_a_distance() {
    let (mut m, start) = on_dxgi();
    let t = start + S * 40;
    m.on_audit(Outcome::Clean, t);
    m.audit_ended(t);
    m.audit_for(Darkened::Most, t);
    assert!(!m.audit_due(t + AUDIT_REST / 2));
    assert!(m.audit_due(t + AUDIT_REST));
    // Asked again and again: neither sooner nor later.
    m.audit_for(Darkened::Most, t + AUDIT_REST / 2);
    assert!(!m.audit_due(t + AUDIT_REST / 2));
    assert!(m.audit_due(t + AUDIT_REST));
    // Long after the last one: at once.
    m.on_audit(Outcome::Clean, t);
    m.audit_for(Darkened::Most, t + S * 5);
    assert!(m.audit_due(t + S * 5));
}

#[test]
fn a_new_duplication_is_proven_from_the_start() {
    let (mut m, t) = on_dxgi();
    m.reprobe(t);
    assert!(!m.is_dxgi());
    assert_eq!(m.on_probe(Outcome::Clean, 0, t), Action::Stay);
    m.lock();
    m.reprobe(t);
    assert!(!m.probe_due(t + S * 60));
}

#[test]
fn a_lock_is_remembered_for_the_ghost_mode_and_the_screen() {
    let mut l = LockMemory::new();
    assert!(!l.holds(7, "a"));
    l.remember(7, "a");
    l.remember(7, "b");
    assert!(l.holds(7, "a") && l.holds(7, "b") && !l.holds(7, "c"));
    assert!(!l.holds(8, "a"));
    l.remember(8, "c");
    assert!(l.holds(8, "c") && !l.holds(8, "a") && !l.holds(7, "a"));
}
