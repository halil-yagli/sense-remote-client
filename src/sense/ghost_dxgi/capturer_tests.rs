use super::*;
use std::{cell::RefCell, collections::VecDeque, rc::Rc, sync::mpsc::channel};

const W: usize = COLS;
const H: usize = ROWS;
const S: Duration = Duration::from_secs(1);
const SPF: Duration = Duration::from_millis(16);

/// What the fake Windows does. A picture is one grey level; `half` blacks out its left half.
#[derive(Default)]
struct World {
    gdi: u8,
    /// Images the duplication gives next (none = nothing changed).
    dxgi: VecDeque<Result<Vec<u8>, io::ErrorKind>>,
    /// Shown by GDI from the next look after its copy on.
    later: Option<(u8, Vec<u8>)>,
    /// What an audit gets; `None` = still running.
    audit: Option<Option<u8>>,
    /// GDI copies that fail next.
    gdi_fails: u32,
    /// Fast content over black, one step per GDI copy; DXGI is always at another place.
    moving: Option<usize>,
    open_fails: bool,
    fell: bool,
    rebuilt: bool,
    opens: u32,
    closes: u32,
    repaints: u32,
    audits: u32,
}

struct Fake {
    world: Rc<RefCell<World>>,
    buffer: Vec<u8>,
    pending: Vec<std::sync::mpsc::Sender<Option<Vec<u8>>>>,
}

fn grey(level: u8) -> Vec<u8> {
    vec![level; W * H * 4]
}

fn half(level: u8) -> Vec<u8> {
    (0..W * H * 4)
        .map(|i| if (i / 4) % W < W / 2 { 0 } else { level })
        .collect()
}

/// A bright box over black.
fn boxed(left: usize) -> Vec<u8> {
    (0..W * H * 4)
        .map(|i| {
            let (x, y) = ((i / 4) % W, i / 4 / W);
            if x >= left && x < left + 12 && y < 20 { 255 } else { 0 }
        })
        .collect()
}

impl World {
    /// The next moment of the fast content: where GDI catches it, and where DXGI has it after.
    fn step(&mut self) -> Option<Vec<u8>> {
        let n = self.moving?;
        self.moving = Some(n + 1);
        let at = n * 31 % 84;
        self.dxgi.push_back(Ok(boxed((at + 14) % 84)));
        Some(boxed(at))
    }
}

impl Sources for Fake {
    fn gdi(&mut self, out: &mut Vec<u8>) -> Result<(), String> {
        let mut w = self.world.borrow_mut();
        if w.gdi_fails > 0 {
            w.gdi_fails -= 1;
            return Err("gecici".into());
        }
        *out = w.step().unwrap_or_else(|| grey(w.gdi));
        if let Some((level, image)) = w.later.take() {
            w.gdi = level;
            w.dxgi.push_back(Ok(image));
        }
        Ok(())
    }
    fn open(&mut self) -> Result<(), String> {
        let mut w = self.world.borrow_mut();
        w.opens += 1;
        if w.open_fails {
            return Err("yok".into());
        }
        Ok(())
    }
    fn close(&mut self) {
        let mut w = self.world.borrow_mut();
        w.closes += 1;
        w.dxgi.clear();
    }
    fn dxgi<'a>(&'a mut self, _wait: Duration) -> io::Result<Frame<'a>> {
        // As Windows does it: what changed since the last call comes as one image, the newest.
        let mut w = self.world.borrow_mut();
        while w.dxgi.len() > 1 && matches!(w.dxgi[0], Ok(_)) {
            w.dxgi.pop_front();
        }
        match w.dxgi.pop_front() {
            Some(Ok(image)) => self.buffer = image,
            Some(Err(kind)) => return Err(kind.into()),
            None => return Err(WouldBlock.into()),
        }
        Ok(Frame::PixelBuffer(PixelBuffer::new(&self.buffer, Pixfmt::BGRA, W, H)))
    }
    fn fell_to_gdi(&self) -> bool {
        self.world.borrow().fell
    }
    fn take_rebuilt(&mut self) -> bool {
        std::mem::take(&mut self.world.borrow_mut().rebuilt)
    }
    fn start_audit(&mut self) -> Option<Receiver<Option<Vec<u8>>>> {
        let mut w = self.world.borrow_mut();
        w.audits += 1;
        let (tx, rx) = channel();
        if let Some(image) = w.step() {
            let mut sample = Vec::new();
            sample_32bpp(&image, W, H, W * 4, &mut sample);
            tx.send(Some(sample)).ok();
            return Some(rx);
        }
        match w.audit {
            Some(level) => {
                tx.send(level.map(|l| vec![l; POINTS])).ok();
            }
            None => self.pending.push(tx),
        }
        Some(rx)
    }
    fn repaint(&mut self) {
        self.world.borrow_mut().repaints += 1;
    }
}

struct Run {
    world: Rc<RefCell<World>>,
    mover: Mover<Fake>,
    now: Instant,
}

impl Run {
    fn new(ghost_id: u32) -> Self {
        let world = Rc::new(RefCell::new(World {
            gdi: 100,
            audit: Some(Some(100)),
            ..Default::default()
        }));
        let now = Instant::now();
        let screen = Screen {
            idx: 0,
            name: "test".into(),
            width: W,
            height: H,
            ghost_id,
        };
        let fake = Fake {
            world: world.clone(),
            buffer: Vec::new(),
            pending: Vec::new(),
        };
        crate::sense::diag::sink::take();
        Self {
            mover: Mover::new(screen, fake, now),
            world,
            now,
        }
    }

    /// One turn of the capture loop, `after` the last: the first pixel's level and the left
    /// half's, `None` = `WouldBlock`.
    fn turn(&mut self, after: Duration) -> Option<(u8, u8)> {
        self.now += after;
        match self.mover.frame(self.now, SPF) {
            Ok(Frame::PixelBuffer(f)) => {
                let d = f.data();
                Some((d[d.len() - 4], d[0]))
            }
            Ok(_) => panic!("texture"),
            Err(e) => {
                assert_eq!(e.kind(), WouldBlock);
                None
            }
        }
    }

    fn locked(&self) -> bool {
        locked_before(&self.mover.screen)
    }

    fn shows(&self, image: Vec<u8>) {
        self.world.borrow_mut().dxgi.push_back(Ok(image));
    }

    /// Proven and handed over: the last frame came from DXGI (level 100).
    fn on_dxgi(ghost_id: u32) -> Self {
        let mut r = Self::new(ghost_id);
        assert_eq!(r.turn(SPF), Some((100, 100)));
        r.shows(grey(100));
        for _ in 0..CLEAN_TO_SWITCH {
            r.turn(S);
            assert!(!r.mover.is_dxgi());
        }
        r.shows(grey(101));
        assert_eq!(r.turn(SPF), Some((101, 101)));
        assert!(r.mover.is_dxgi());
        r
    }
}

fn events() -> Vec<String> {
    crate::sense::diag::sink::take()
        .into_iter()
        .filter(|(c, _)| c == "ghost")
        .map(|(_, k)| k)
        .collect()
}

#[test]
fn gdi_frames_go_out_until_dxgi_is_proven() {
    let mut r = Run::new(101);
    assert_eq!(r.turn(SPF), Some((100, 100)));
    assert_eq!(r.world.borrow().opens, 0); // nothing before the first probe is due
    for level in 1..CLEAN_TO_SWITCH {
        r.world.borrow_mut().gdi = 100 + level;
        r.shows(grey(200)); // a candidate frame never goes out
        assert_eq!(r.turn(S), Some((100 + level, 100 + level)));
    }
    assert!(!r.mover.is_dxgi());
}

#[test]
fn a_still_screen_stays_on_gdi_until_dxgi_has_a_frame() {
    let mut r = Run::new(102);
    r.turn(SPF);
    r.shows(grey(100));
    for _ in 0..CLEAN_TO_SWITCH - 1 {
        r.turn(S);
    }
    // The screen changes right after the GDI copy of the last probe and then stands still: that
    // DXGI image is used up by the comparison, the picture must still arrive.
    r.world.borrow_mut().later = Some((150, grey(150)));
    assert_eq!(r.turn(S), None); // the old picture, sent before
    assert_eq!(r.turn(SPF), Some((150, 150)));
    assert!(!r.mover.is_dxgi());
    assert_eq!(r.turn(SPF), None); // nothing new
    r.shows(grey(160));
    assert_eq!(r.turn(SPF), Some((160, 160)));
    assert!(r.mover.is_dxgi());
}

#[test]
fn lost_access_gives_a_gdi_frame_on_the_next_call_even_if_it_looks_the_same() {
    let mut r = Run::on_dxgi(103);
    r.world.borrow_mut().dxgi.push_back(Err(io::ErrorKind::ConnectionReset));
    assert_eq!(r.turn(SPF), None); // the error is not shown to the loop
    assert_eq!(r.turn(SPF), Some((100, 100))); // `saved` still had this picture
    assert!(!r.mover.is_dxgi());
    assert_eq!(r.world.borrow().closes, 1);
    // Tried again later with a new duplication.
    r.shows(grey(100));
    for _ in 0..CLEAN_TO_SWITCH {
        r.turn(S * 5);
    }
    assert_eq!(r.world.borrow().opens, 2);
    r.shows(grey(120));
    assert_eq!(r.turn(SPF), Some((120, 120)));
    assert!(r.mover.is_dxgi());
}

#[test]
fn a_duplication_set_up_again_is_not_trusted() {
    let mut r = Run::on_dxgi(104);
    r.world.borrow_mut().rebuilt = true;
    r.shows(half(100));
    assert_eq!(r.turn(SPF), Some((100, 100)));
    assert!(!r.mover.is_dxgi());
    assert_eq!(r.world.borrow().closes, 0);
    // The same during a probe: what was seen before does not count.
    let mut r = Run::new(105);
    r.turn(SPF);
    r.shows(grey(100));
    r.turn(S);
    r.turn(S);
    r.world.borrow_mut().rebuilt = true;
    r.turn(S);
    r.shows(grey(100));
    r.turn(S);
    r.turn(S);
    r.shows(grey(100));
    r.turn(SPF);
    assert!(!r.mover.is_dxgi());
}

#[test]
fn a_capturer_that_fell_to_gdi_is_not_dxgi() {
    let mut r = Run::on_dxgi(106);
    r.world.borrow_mut().fell = true;
    assert_eq!(r.turn(SPF), Some((100, 100)));
    assert!(!r.mover.is_dxgi());
}

#[test]
fn an_audit_is_judged_with_the_frame_after_it() {
    let mut r = Run::on_dxgi(107);
    // DXGI runs behind: black where the audit sees 100, the image comes one call later.
    r.mover.last = vec![0; POINTS];
    r.turn(S); // starts
    r.shows(grey(100));
    r.turn(SPF); // the sample came, the image too
    assert_eq!(r.world.borrow().audits, 1);
    r.turn(SPF); // judged
    assert!(r.mover.is_dxgi());
    assert!(r.mover.audit.is_none());
}

#[test]
fn an_audit_that_never_ends_is_given_up() {
    let mut r = Run::on_dxgi(108);
    r.world.borrow_mut().audit = None;
    r.turn(S);
    r.turn(S * 9);
    assert!(r.mover.audit.is_some());
    r.turn(S * 2);
    r.turn(SPF);
    assert!(r.mover.audit.is_none());
    assert!(r.mover.is_dxgi());
}

#[test]
fn a_hole_that_stays_locks_this_and_the_next_runs() {
    let mut r = Run::on_dxgi(109);
    events();
    r.shows(half(100));
    r.world.borrow_mut().audit = Some(Some(100));
    // Half of the screen black is held back at once, GDI goes out instead.
    assert_eq!(r.turn(SPF), None);
    assert_eq!(r.turn(SPF), Some((100, 100)));
    assert!(!r.mover.is_dxgi());
    // Compared again, twice: still in the same place.
    r.turn(RECHECK);
    assert!(!r.locked());
    r.turn(RECHECK);
    assert!(r.locked());
    // Not for the next ghost mode, nor for another screen that got the name.
    let screen = |ghost_id, width| Screen { ghost_id, width, ..r.mover.screen.clone() };
    assert!(locked_before(&screen(109, W)));
    assert!(!locked_before(&screen(110, W)));
    assert!(!locked_before(&screen(109, W + 1)));
    let e = events();
    assert_eq!(e.iter().filter(|k| *k == "capture_lock").count(), 1);
    assert_eq!(e.iter().filter(|k| *k == "capture_method").count(), 1);
    assert_eq!(e.iter().filter(|k| *k == "capture_probe").count(), 3);
    r.shows(grey(100));
    for _ in 0..10 {
        r.turn(S * 60);
        assert!(!r.mover.is_dxgi());
    }
}

#[test]
fn a_hole_found_by_an_audit_goes_to_gdi_in_the_same_call() {
    let mut r = Run::on_dxgi(111);
    // Grew bit by bit, so nothing went dark at once.
    r.mover.last = (0..POINTS).map(|i| if i % COLS < 10 { 0 } else { 100 }).collect();
    r.turn(S); // starts
    r.turn(SPF); // came
    assert!(r.mover.is_dxgi());
    assert_eq!(r.turn(SPF), Some((100, 100)));
    assert!(!r.mover.is_dxgi() && !r.locked());
    r.turn(RECHECK);
    r.turn(RECHECK);
    assert!(r.locked());
}

#[test]
fn a_real_cut_to_black_goes_on_with_dxgi() {
    let mut r = Run::on_dxgi(112);
    r.world.borrow_mut().gdi = 0;
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), None); // held back
    assert_eq!(r.turn(SPF), Some((0, 0))); // the same black, from GDI
    assert!(r.mover.is_dxgi());
    r.shows(grey(90));
    assert_eq!(r.turn(SPF), Some((90, 90)));
    // The next cut soon after is not held back, but audited at once.
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), Some((0, 0)));
    r.turn(SPF);
    assert_eq!(r.world.borrow().audits, 1);
    assert!(!r.locked());
}

#[test]
fn flashes_over_black_are_not_audited_back_to_back() {
    let mut r = Run::on_dxgi(120);
    r.world.borrow_mut().gdi = 0;
    r.shows(grey(0));
    r.turn(SPF); // held back
    r.turn(SPF); // checked: the next cuts go out at once
    r.world.borrow_mut().audit = Some(Some(0)); // GDI has black too: no hole
    let millis = 3000;
    for i in 0..millis / 16 {
        r.shows(grey(if i % 2 == 0 { 200 } else { 0 }));
        r.turn(SPF);
        assert!(r.mover.is_dxgi());
    }
    let audits = r.world.borrow().audits;
    assert!((2..=4).contains(&audits), "{audits}");
}

#[test]
fn a_handover_frame_that_went_dark_is_audited_at_once() {
    let mut r = Run::on_dxgi(121);
    r.world.borrow_mut().gdi = 0;
    r.shows(grey(0));
    r.turn(SPF); // held back
    r.turn(SPF); // checked; DXGI goes on with its next image
    assert!(r.mover.handover);
    r.mover.last = vec![100; POINTS];
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), Some((0, 0)));
    assert!(!r.mover.handover);
    assert_eq!(r.world.borrow().audits, 0);
    r.turn(SPF);
    assert_eq!(r.world.borrow().audits, 1);
}

#[test]
fn holes_are_repainted_then_gdi_stays() {
    let mut r = Run::new(113);
    r.turn(SPF);
    r.shows(half(100));
    for _ in 0..MAX_KICKS + 2 {
        assert_eq!(r.turn(S * 2), None);
    }
    assert_eq!(r.world.borrow().repaints, MAX_KICKS as u32);
    assert!(r.locked());
    assert!(events().contains(&"capture_lock".to_owned()));
}

#[test]
fn a_duplication_that_cannot_be_set_up_leaves_gdi_alone() {
    let mut r = Run::new(114);
    r.world.borrow_mut().open_fails = true;
    for level in 101..120 {
        r.world.borrow_mut().gdi = level;
        assert_eq!(r.turn(S * 6), Some((level, level)));
    }
    assert_eq!(r.world.borrow().opens, 3);
    assert!(!r.locked()); // a failure is not a hole
    assert!(events().contains(&"capture_lock".to_owned()));
}

#[test]
fn asked_for_gdi_it_stays_there() {
    let mut r = Run::on_dxgi(115);
    r.mover.set_gdi();
    assert_eq!(r.turn(SPF), Some((100, 100)));
    r.shows(grey(100));
    r.turn(S * 60);
    assert!(!r.mover.is_dxgi());
}

#[test]
fn fast_content_over_black_never_locks() {
    let mut r = Run::on_dxgi(116);
    events();
    r.world.borrow_mut().moving = Some(0);
    r.shows(boxed(40));
    let mut left_dxgi = false;
    for _ in 0..300 {
        r.turn(Duration::from_millis(700));
        left_dxgi |= !r.mover.is_dxgi();
        assert!(!r.locked());
    }
    assert!(left_dxgi); // it did look like a hole
    assert!(!events().contains(&"capture_lock".to_owned()));
    assert_eq!(r.world.borrow().repaints, 0);
    // The content stops: DXGI again.
    r.world.borrow_mut().moving = None;
    r.shows(grey(100));
    for _ in 0..10 {
        r.turn(S * 60);
    }
    r.shows(grey(120));
    assert_eq!(r.turn(SPF), Some((120, 120)));
    assert!(r.mover.is_dxgi());
}

#[test]
fn a_dark_theme_turning_black_is_held_back() {
    let mut r = Run::on_dxgi(117);
    r.world.borrow_mut().gdi = 30;
    r.shows(grey(30));
    assert_eq!(r.turn(SPF), Some((30, 30)));
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), None);
    assert_eq!(r.turn(SPF), Some((30, 30)));
    assert!(!r.mover.is_dxgi());
}

#[test]
fn going_dark_during_an_audit_starts_over() {
    let mut r = Run::on_dxgi(118);
    r.world.borrow_mut().audit = None;
    r.turn(S);
    assert!(r.mover.audit.is_some());
    // A real cut to black: the check decides, not the audit that missed its images.
    r.world.borrow_mut().gdi = 0;
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), None);
    assert!(r.mover.audit.is_none());
    assert_eq!(r.turn(SPF), Some((0, 0)));
    r.world.borrow_mut().gdi = 90;
    r.shows(grey(90));
    assert_eq!(r.turn(SPF), Some((90, 90)));
    assert_eq!(r.world.borrow().audits, 1);
    r.turn(S * 3);
    assert_eq!(r.world.borrow().audits, 2);
    assert!(r.mover.is_dxgi());
}

#[test]
fn one_failed_gdi_copy_during_a_check_is_let_pass() {
    let mut r = Run::on_dxgi(119);
    r.world.borrow_mut().gdi = 0;
    r.shows(grey(0));
    assert_eq!(r.turn(SPF), None);
    r.world.borrow_mut().gdi_fails = 1;
    assert_eq!(r.turn(SPF), None); // the dark picture is still held back
    assert_eq!(r.turn(SPF), Some((0, 0)));
    assert!(r.mover.is_dxgi());
    // Two in a row are an error for the loop.
    r.world.borrow_mut().gdi_fails = 2;
    assert_eq!(r.turn(SPF), None);
    r.now += SPF;
    let e = r.mover.frame(r.now, SPF).err().map(|e| e.kind());
    assert_eq!(e, Some(io::ErrorKind::Other));
}
