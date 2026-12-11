// Sense Remote (Sürüm 16, hayalet mod siyah ekran): koşucuda yeniden üretim sondası.
//
// Yalnız test ve tanılama için; uygulamaya girmez. GitHub Actions Windows koşucusunda
// `.github/workflows/sense-hayalet-probe.yml` çalıştırır. Bir ekip bilgisayarında çalıştırılmaz.
//
// Ne yapar:
//   - Sense'in gerçek DXGI yakalayıcısını (`scrap::Capturer` -> `dxgi::Capturer`, HDR yolu
//     `DuplicateOutput1` + [R16G16B16A16_FLOAT, B8G8R8A8_UNORM]) kurar; yakalayıcı perdeyle
//     AYNI süreçte çalışır (Sense'te perde ve video servisi aynı sunucu sürecindedir).
//   - Sense perdesinin birebir pencere stilleriyle bir kopyasını açar (`src/sense/curtain.rs`
//     `create_windows`: WS_POPUP; TOPMOST|TOOLWINDOW|LAYERED|TRANSPARENT|NOACTIVATE; LWA_ALPHA 255;
//     WDA_EXCLUDEFROMCAPTURE). Yalnız boyama farklı: ayırt edilsin diye düz macenta.
//   - Perdenin arkasında masaüstünü renkli bir pencereyle doldurur (durgun ya da sürekli değişen).
//   - Yakalayıcıyı perdeden önce ve sonra yeniden kurar (video servisinin SWITCH'i), ilk N kareyi
//     alır; her karede piksel ortalaması ve sınıf (SIYAH / MASAUSTU / PERDE / KARISIK) yazar.
//   - Ayrıca ham DXGI çoğaltmasıyla AcquireNextFrame zaman aşımı, AccumulatedFrames,
//     LastPresentTime, ProtectedContentMaskedOut ve kirli dikdörtgenleri kaydeder.
//   - `vram` özelliğiyle derlenirse Sense'in doku (VRAM) yolunu da dener (set_output_texture).
//
// Kullanım: hayalet_probe <kanit_klasoru> [varyantlar, ör. abcde]

#[cfg(not(windows))]
fn main() {
    eprintln!("hayalet_probe yalniz Windows'ta calisir");
}

#[cfg(windows)]
fn main() {
    win::main();
}

#[cfg(windows)]
mod win {
    use scrap::{Capturer, Display, Frame, TraitCapturer, TraitPixelBuffer};
    use std::{
        collections::BTreeMap,
        fs::File,
        io::{BufRead, BufReader, ErrorKind, Read, Write},
        mem::{size_of, zeroed},
        path::{Path, PathBuf},
        process::{Child, Command, Stdio},
        ptr::{null, null_mut},
        sync::{
            atomic::{AtomicBool, AtomicU32, Ordering},
            mpsc,
        },
        thread,
        time::{Duration, Instant},
    };
    use winapi::{
        shared::{
            dxgi::{
                CreateDXGIFactory1, IDXGIAdapter, IDXGIAdapter1, IDXGIFactory1, IDXGIOutput,
                IDXGIResource, DXGI_ADAPTER_DESC1, DXGI_OUTPUT_DESC,
            },
            dxgi1_2::{IDXGIOutput1, IDXGIOutputDuplication, DXGI_OUTDUPL_DESC, DXGI_OUTDUPL_FRAME_INFO},
            dxgi1_6::{IDXGIOutput6, DXGI_OUTPUT_DESC1},
            dxgiformat::{DXGI_FORMAT, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_R16G16B16A16_FLOAT},
            minwindef::{BOOL, DWORD, FALSE, HINSTANCE, LPARAM, LRESULT, UINT, WPARAM},
            windef::{HDC, HMONITOR, HWND, LPRECT, RECT},
            winerror::{DXGI_ERROR_ACCESS_LOST, DXGI_ERROR_WAIT_TIMEOUT, S_OK},
        },
        um::{
            d3d11::{
                D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Resource,
                ID3D11Texture2D, D3D11_CPU_ACCESS_READ, D3D11_MAPPED_SUBRESOURCE, D3D11_MAP_READ,
                D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
            },
            d3dcommon::D3D_DRIVER_TYPE_UNKNOWN,
            unknwnbase::IUnknown,
            winuser::{
                BeginPaint, CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW,
                EndPaint, EnumDisplayMonitors, FillRect, GetClientRect, GetMessageW,
                GetMonitorInfoW, InvalidateRect, PeekMessageW, PostThreadMessageW,
                RegisterClassExW, SetLayeredWindowAttributes, SetTimer, SetWindowPos, ShowWindow,
                TranslateMessage, UpdateWindow, MONITORINFO, MSG, PAINTSTRUCT, WNDCLASSEXW,
            },
        },
        Interface,
    };

    // Sense perdesinin değerleri (src/sense/curtain.rs ile aynı).
    const WDA_EXCLUDEFROMCAPTURE: DWORD = 0x0000_0011;
    const WS_POPUP: DWORD = 0x8000_0000;
    const WS_EX_TOPMOST: DWORD = 0x0000_0008;
    const WS_EX_TRANSPARENT: DWORD = 0x0000_0020;
    const WS_EX_TOOLWINDOW: DWORD = 0x0000_0080;
    const WS_EX_LAYERED: DWORD = 0x0008_0000;
    const WS_EX_NOACTIVATE: DWORD = 0x0800_0000;
    const LWA_ALPHA: DWORD = 0x2;
    const SW_SHOWNOACTIVATE: i32 = 4;
    const SWP_NOSIZE: UINT = 0x0001;
    const SWP_NOMOVE: UINT = 0x0002;
    const SWP_NOACTIVATE: UINT = 0x0010;
    const WM_USER: UINT = 0x0400;
    const WM_QUIT: UINT = 0x0012;
    const WM_TIMER: UINT = 0x0113;
    const WM_PAINT: UINT = 0x000F;
    const WM_ERASEBKGND: UINT = 0x0014;
    const WM_CLOSE: UINT = 0x0010;
    const WM_NCHITTEST: UINT = 0x0084;
    const WM_MOUSEACTIVATE: UINT = 0x0021;
    const HTTRANSPARENT: LRESULT = -1;
    const MA_NOACTIVATE: LRESULT = 3;
    const PM_NOREMOVE: UINT = 0;
    const CURTAIN_CLASS: &str = "SenseRemoteMaintenanceCurtain";
    const CURTAIN_TITLE: &str = "Sense Remote";
    const BG_CLASS: &str = "SenseHayaletProbeMasaustu";
    /// Perde: Sense'te logo + parıltı; burada ayırt edilsin diye düz macenta.
    const CURTAIN_RGB: (u8, u8, u8) = (255, 0, 255);
    /// Masaüstü penceresinin renkleri (hareketli varyantta sırayla değişir).
    const BG_COLORS: [(u8, u8, u8); 3] = [(0, 128, 128), (255, 140, 0), (30, 90, 255)];
    /// Video servisi `c.frame(spf)`: 30 fps hedefinde ~33 ms.
    const FRAME_TIMEOUT_MS: u64 = 33;

    #[link(name = "user32")]
    extern "system" {
        fn SetWindowDisplayAffinity(hwnd: HWND, affinity: DWORD) -> BOOL;
        fn GetWindowDisplayAffinity(hwnd: HWND, affinity: *mut DWORD) -> BOOL;
        fn SetProcessDpiAwarenessContext(value: isize) -> BOOL;
    }
    #[link(name = "gdi32")]
    extern "system" {
        fn CreateSolidBrush(color: DWORD) -> *mut std::ffi::c_void;
        fn DeleteObject(obj: *mut std::ffi::c_void) -> BOOL;
    }
    #[link(name = "kernel32")]
    extern "system" {
        fn GetCurrentThreadId() -> DWORD;
        fn GetModuleHandleW(name: *const u16) -> HINSTANCE;
    }

    static ANIMATE: AtomicBool = AtomicBool::new(false);
    static TICK: AtomicU32 = AtomicU32::new(0);

    // ——— Günlük (scrap'ın log::warn/info satırları da görünsün) ———

    struct StderrLog;
    impl hbb_common::log::Log for StderrLog {
        fn enabled(&self, _: &hbb_common::log::Metadata) -> bool {
            true
        }
        fn log(&self, r: &hbb_common::log::Record) {
            eprintln!("[scrap {}] {}", r.level(), r.args());
        }
        fn flush(&self) {}
    }
    static LOGGER: StderrLog = StderrLog;

    // ——— COM ———

    struct Com<T>(*mut T);
    impl<T> Drop for Com<T> {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    (*(self.0 as *mut IUnknown)).Release();
                }
            }
        }
    }

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn wstr(w: &[u16]) -> String {
        let end = w.iter().position(|&c| c == 0).unwrap_or(w.len());
        String::from_utf16_lossy(&w[..end])
    }

    fn colorref((r, g, b): (u8, u8, u8)) -> DWORD {
        r as DWORD | (g as DWORD) << 8 | (b as DWORD) << 16
    }

    fn jesc(s: &str) -> String {
        s.replace('\\', "/").replace('"', "'").replace('\n', " ")
    }

    // ——— Pencereler (perde kopyası ve masaüstü penceresi) ———

    #[derive(Clone, Copy, PartialEq)]
    enum Kind {
        Masaustu,
        Perde,
    }

    struct UiThread {
        tid: DWORD,
        join: Option<thread::JoinHandle<()>>,
        info: String,
    }

    impl UiThread {
        fn stop(mut self) {
            unsafe {
                PostThreadMessageW(self.tid, WM_QUIT, 0, 0);
            }
            if let Some(j) = self.join.take() {
                let _ = j.join();
            }
        }
    }

    unsafe extern "system" fn collect_monitor(
        hmon: HMONITOR,
        _hdc: HDC,
        _r: LPRECT,
        lparam: LPARAM,
    ) -> BOOL {
        let v = &mut *(lparam as *mut Vec<RECT>);
        let mut info: MONITORINFO = zeroed();
        info.cbSize = size_of::<MONITORINFO>() as DWORD;
        if GetMonitorInfoW(hmon, &mut info) != FALSE {
            v.push(info.rcMonitor);
        }
        1
    }

    fn monitors() -> Vec<RECT> {
        let mut v: Vec<RECT> = Vec::new();
        unsafe {
            EnumDisplayMonitors(
                null_mut(),
                null(),
                Some(collect_monitor),
                &mut v as *mut Vec<RECT> as LPARAM,
            );
        }
        v
    }

    unsafe fn fill(hdc: HDC, rc: &RECT, rgb: (u8, u8, u8)) {
        let b = CreateSolidBrush(colorref(rgb));
        FillRect(hdc, rc, b as _);
        DeleteObject(b);
    }

    unsafe extern "system" fn bg_proc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) -> LRESULT {
        match msg {
            WM_PAINT => {
                let mut ps: PAINTSTRUCT = zeroed();
                let hdc = BeginPaint(hwnd, &mut ps);
                let mut rc: RECT = zeroed();
                GetClientRect(hwnd, &mut rc);
                let t = TICK.load(Ordering::Relaxed);
                let animate = ANIMATE.load(Ordering::Relaxed);
                let color = if animate {
                    BG_COLORS[(t / 4) as usize % BG_COLORS.len()]
                } else {
                    BG_COLORS[0]
                };
                fill(hdc, &rc, color);
                // Beyaz şerit: hareketli varyantta kayar, durgunda yerinde durur.
                let w = (rc.right - rc.left).max(1);
                let x = if animate { (t as i32 * 24) % w } else { w / 3 };
                let bar = RECT {
                    left: x,
                    top: 0,
                    right: x + 120,
                    bottom: rc.bottom,
                };
                fill(hdc, &bar, (255, 255, 255));
                EndPaint(hwnd, &ps);
                0
            }
            WM_TIMER => {
                TICK.fetch_add(1, Ordering::Relaxed);
                InvalidateRect(hwnd, null(), FALSE);
                0
            }
            WM_ERASEBKGND => 1,
            WM_CLOSE => 0,
            _ => DefWindowProcW(hwnd, msg, wp, lp),
        }
    }

    // `curtain.rs` `wnd_proc` ile aynı mesaj davranışı; boyama düz renk.
    unsafe extern "system" fn curtain_proc(
        hwnd: HWND,
        msg: UINT,
        wp: WPARAM,
        lp: LPARAM,
    ) -> LRESULT {
        match msg {
            WM_PAINT => {
                let mut ps: PAINTSTRUCT = zeroed();
                let hdc = BeginPaint(hwnd, &mut ps);
                let mut rc: RECT = zeroed();
                GetClientRect(hwnd, &mut rc);
                fill(hdc, &rc, CURTAIN_RGB);
                EndPaint(hwnd, &ps);
                0
            }
            WM_ERASEBKGND => 1,
            WM_NCHITTEST => HTTRANSPARENT,
            WM_MOUSEACTIVATE => MA_NOACTIVATE,
            WM_CLOSE => 0,
            _ => DefWindowProcW(hwnd, msg, wp, lp),
        }
    }

    unsafe fn register(class: &str, proc_: unsafe extern "system" fn(HWND, UINT, WPARAM, LPARAM) -> LRESULT) {
        let class = wide(class);
        let mut wc: WNDCLASSEXW = zeroed();
        wc.cbSize = size_of::<WNDCLASSEXW>() as UINT;
        wc.lpfnWndProc = Some(proc_);
        wc.hInstance = GetModuleHandleW(null());
        wc.lpszClassName = class.as_ptr();
        RegisterClassExW(&wc); // "zaten var" hatası önemsiz
    }

    /// Perde: `curtain.rs` `create_windows` sırasıyla (önce hepsini kur, sonra göster).
    unsafe fn create_curtain(screens: &[RECT]) -> Result<(Vec<HWND>, String), String> {
        register(CURTAIN_CLASS, curtain_proc);
        let class = wide(CURTAIN_CLASS);
        let title = wide(CURTAIN_TITLE);
        let ex = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE;
        let mut windows = Vec::new();
        let mut info = Vec::new();
        for r in screens {
            let hwnd = CreateWindowExW(
                ex,
                class.as_ptr(),
                title.as_ptr(),
                WS_POPUP,
                r.left,
                r.top,
                r.right - r.left,
                r.bottom - r.top,
                null_mut(),
                null_mut(),
                GetModuleHandleW(null()),
                null_mut(),
            );
            if hwnd.is_null() {
                return Err(format!("CreateWindowExW: {}", std::io::Error::last_os_error()));
            }
            windows.push(hwnd);
            if SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA) == FALSE
                || SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE) == FALSE
            {
                return Err(format!("perde kurulumu: {}", std::io::Error::last_os_error()));
            }
            let mut got: DWORD = 0;
            GetWindowDisplayAffinity(hwnd, &mut got);
            info.push(format!(
                "({},{} {}x{}) affinity=0x{:x}",
                r.left,
                r.top,
                r.right - r.left,
                r.bottom - r.top,
                got
            ));
        }
        for &h in &windows {
            ShowWindow(h, SW_SHOWNOACTIVATE);
            UpdateWindow(h);
        }
        restack(&windows);
        Ok((windows, info.join("; ")))
    }

    /// `curtain.rs` `restack` -> Restack::Top (koşucuda tutulacak Sense simgesi yok).
    unsafe fn restack(windows: &[HWND]) {
        for &w in windows {
            SetWindowPos(w, -1isize as HWND, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }

    unsafe fn create_background(screens: &[RECT]) -> Result<(Vec<HWND>, String), String> {
        register(BG_CLASS, bg_proc);
        let class = wide(BG_CLASS);
        let title = wide("Sense hayalet sonda masaustu");
        let mut windows = Vec::new();
        for r in screens {
            let hwnd = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                class.as_ptr(),
                title.as_ptr(),
                WS_POPUP,
                r.left,
                r.top,
                r.right - r.left,
                r.bottom - r.top,
                null_mut(),
                null_mut(),
                GetModuleHandleW(null()),
                null_mut(),
            );
            if hwnd.is_null() {
                return Err(format!("CreateWindowExW: {}", std::io::Error::last_os_error()));
            }
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            UpdateWindow(hwnd);
            // Durgun varyantta zamanlayıcı yok: pencere bir kez boyanır, masaüstü hiç değişmez.
            if ANIMATE.load(Ordering::Relaxed) {
                SetTimer(hwnd, 1, 40, None);
            }
            windows.push(hwnd);
        }
        let info = format!("{} pencere", windows.len());
        Ok((windows, info))
    }

    fn spawn_ui(kind: Kind) -> Result<UiThread, String> {
        let (tx, rx) = mpsc::channel::<Result<(DWORD, String), String>>();
        let join = thread::spawn(move || unsafe {
            let mut msg: MSG = zeroed();
            PeekMessageW(&mut msg, null_mut(), WM_USER, WM_USER, PM_NOREMOVE);
            let screens = monitors();
            let made = match kind {
                Kind::Perde => create_curtain(&screens),
                Kind::Masaustu => create_background(&screens),
            };
            let windows = match made {
                Ok((w, info)) => {
                    let _ = tx.send(Ok((GetCurrentThreadId(), info)));
                    w
                }
                Err(e) => {
                    let _ = tx.send(Err(e));
                    return;
                }
            };
            // Perde: 400 ms'de bir sıra tazeleme (curtain.rs REFRESH_MS).
            let timer = if kind == Kind::Perde {
                SetTimer(null_mut(), 0, 400, None)
            } else {
                0
            };
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                if timer != 0 && msg.hwnd.is_null() && msg.message == WM_TIMER {
                    restack(&windows);
                    continue;
                }
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            for w in windows {
                DestroyWindow(w);
            }
        });
        match rx.recv_timeout(Duration::from_secs(5)) {
            Ok(Ok((tid, info))) => Ok(UiThread {
                tid,
                join: Some(join),
                info,
            }),
            Ok(Err(e)) => Err(e),
            Err(_) => Err("pencere iş parçacığı yanıt vermedi".into()),
        }
    }

    // ——— Kare çözümleme ———

    #[derive(Clone, Copy)]
    enum Fmt {
        Bgra,
        Rgba16F,
    }

    struct Thumb {
        w: usize,
        h: usize,
        rgb: Vec<u8>,
    }

    fn h2f(h: u16) -> f32 {
        let s = (h >> 15) & 1;
        let e = ((h >> 10) & 0x1f) as i32;
        let m = (h & 0x3ff) as f32;
        let v = if e == 0 {
            m / 1024.0 * 2f32.powi(-14)
        } else if e == 31 {
            0.0
        } else {
            (1.0 + m / 1024.0) * 2f32.powi(e - 15)
        };
        if s == 1 {
            -v
        } else {
            v
        }
    }

    fn lin2srgb(v: f32) -> u8 {
        (v.max(0.0).min(1.0).powf(1.0 / 2.2) * 255.0).round() as u8
    }

    /// Kareyi en çok ~320 piksel genişliğe örnekler. `len` taşmayı önler.
    unsafe fn thumb(p: *const u8, pitch: usize, w: usize, h: usize, fmt: Fmt, len: usize) -> Option<Thumb> {
        if p.is_null() || w == 0 || h == 0 {
            return None;
        }
        let bpp = match fmt {
            Fmt::Bgra => 4,
            Fmt::Rgba16F => 8,
        };
        if pitch < w * bpp || (h - 1) * pitch + w * bpp > len {
            return None;
        }
        let step = (w / 320).max(1);
        let (tw, th) = ((w + step - 1) / step, (h + step - 1) / step);
        let mut rgb = Vec::with_capacity(tw * th * 3);
        for ty in 0..th {
            let row = p.add(ty * step * pitch);
            for tx in 0..tw {
                let px = row.add(tx * step * bpp);
                match fmt {
                    Fmt::Bgra => rgb.extend_from_slice(&[*px.add(2), *px.add(1), *px]),
                    Fmt::Rgba16F => {
                        let q = px as *const u16;
                        rgb.extend_from_slice(&[
                            lin2srgb(h2f(q.read_unaligned())),
                            lin2srgb(h2f(q.add(1).read_unaligned())),
                            lin2srgb(h2f(q.add(2).read_unaligned())),
                        ]);
                    }
                }
            }
        }
        Some(Thumb { w: tw, h: th, rgb })
    }

    struct Px {
        ort: f64,
        siyah: f64,
        perde: f64,
        renkli: f64,
        r: f64,
        g: f64,
        b: f64,
        sinif: &'static str,
    }

    fn classify(t: &Thumb) -> Px {
        let n = (t.w * t.h).max(1) as f64;
        let (mut sum, mut sr, mut sg, mut sb) = (0f64, 0f64, 0f64, 0f64);
        let (mut black, mut curtain, mut colored) = (0f64, 0f64, 0f64);
        for c in t.rgb.chunks_exact(3) {
            let (r, g, b) = (c[0] as f64, c[1] as f64, c[2] as f64);
            sr += r;
            sg += g;
            sb += b;
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
            if r.max(g).max(b) < 24.0 {
                black += 1.0;
            } else if r > 200.0 && b > 200.0 && g < 80.0 {
                curtain += 1.0;
            } else {
                colored += 1.0;
            }
        }
        let (siyah, perde, renkli) = (black / n, curtain / n, colored / n);
        let sinif = if perde > 0.5 {
            "PERDE"
        } else if siyah > 0.95 {
            "SIYAH"
        } else if renkli > 0.5 {
            "MASAUSTU"
        } else {
            "KARISIK"
        };
        Px {
            ort: sum / n,
            siyah,
            perde,
            renkli,
            r: sr / n,
            g: sg / n,
            b: sb / n,
            sinif,
        }
    }

    fn save_png(t: &Thumb, path: &Path) {
        let mut rgba = Vec::with_capacity(t.w * t.h * 4);
        for c in t.rgb.chunks_exact(3) {
            rgba.extend_from_slice(&[c[0], c[1], c[2], 255]);
        }
        if let Ok(f) = File::create(path) {
            let _ = repng::encode(f, t.w as u32, t.h as u32, &rgba);
        }
    }

    /// Bir D3D11 dokusunu (Sense doku yolu ya da ham çoğaltma) okunur kopyaya alıp örnekler.
    unsafe fn texture_thumb(dev: *mut ID3D11Device, tex: *mut ID3D11Texture2D) -> Result<(Thumb, String), String> {
        if dev.is_null() || tex.is_null() {
            return Err("aygit/doku yok".into());
        }
        let mut desc: D3D11_TEXTURE2D_DESC = zeroed();
        (*tex).GetDesc(&mut desc);
        let fmt_name = fmt_name(desc.Format);
        let fmt = if desc.Format == DXGI_FORMAT_B8G8R8A8_UNORM {
            Fmt::Bgra
        } else if desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT {
            Fmt::Rgba16F
        } else {
            return Err(format!("bicim {}", fmt_name));
        };
        desc.Usage = D3D11_USAGE_STAGING;
        desc.BindFlags = 0;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        desc.MiscFlags = 0;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        let mut st: *mut ID3D11Texture2D = null_mut();
        let hr = (*dev).CreateTexture2D(&desc, null(), &mut st);
        if hr != S_OK || st.is_null() {
            return Err(format!("CreateTexture2D hr=0x{:x}", hr as u32));
        }
        let st = Com(st);
        let mut ctx: *mut ID3D11DeviceContext = null_mut();
        (*dev).GetImmediateContext(&mut ctx);
        if ctx.is_null() {
            return Err("baglam yok".into());
        }
        let ctx = Com(ctx);
        (*ctx.0).CopyResource(st.0 as *mut ID3D11Resource, tex as *mut ID3D11Resource);
        let mut m: D3D11_MAPPED_SUBRESOURCE = zeroed();
        let hr = (*ctx.0).Map(st.0 as *mut ID3D11Resource, 0, D3D11_MAP_READ, 0, &mut m);
        if hr != S_OK {
            return Err(format!("Map hr=0x{:x}", hr as u32));
        }
        let (w, h) = (desc.Width as usize, desc.Height as usize);
        let len = m.RowPitch as usize * h;
        let t = thumb(m.pData as *const u8, m.RowPitch as usize, w, h, fmt, len);
        (*ctx.0).Unmap(st.0 as *mut ID3D11Resource, 0);
        t.map(|t| (t, fmt_name)).ok_or_else(|| "ornekleme".into())
    }

    fn fmt_name(f: DXGI_FORMAT) -> String {
        if f == DXGI_FORMAT_B8G8R8A8_UNORM {
            "B8G8R8A8".into()
        } else if f == DXGI_FORMAT_R16G16B16A16_FLOAT {
            "R16G16B16A16_FLOAT".into()
        } else {
            format!("{}", f)
        }
    }

    // ——— Kayıt ———

    struct Out {
        dir: PathBuf,
        events: File,
        runs: Vec<Run>,
    }

    #[derive(Default)]
    struct Run {
        varyant: String,
        asama: String,
        yol: String,
        deneme: u32,
        kare: u32,
        bekle: u32,
        hata: u32,
        son_hata: String,
        ilk_kare_ms: Option<u128>,
        ilk_sinif: String,
        son_sinif: String,
        siniflar: BTreeMap<String, u32>,
        ort_toplam: f64,
        ort_sayi: u32,
        // ham çoğaltma
        acc_sifir: u32,
        lp_sifir: u32,
        korumali: u32,
        kapi_piksel: u32,
        kapi_doku: u32,
        acc_toplam: u64,
        kirli: u64,
        bicim: String,
    }

    impl Run {
        fn new(v: &str, asama: &str, yol: String) -> Run {
            Run {
                varyant: v.into(),
                asama: asama.into(),
                yol,
                ..Default::default()
            }
        }

        fn frame(&mut self, out: &mut Out, i: u32, t_ms: u128, th: &Thumb, extra: &str) {
            let px = classify(th);
            self.kare += 1;
            *self.siniflar.entry(px.sinif.into()).or_default() += 1;
            self.ort_toplam += px.ort;
            self.ort_sayi += 1;
            let first = self.ilk_kare_ms.is_none();
            if first {
                self.ilk_kare_ms = Some(t_ms);
                self.ilk_sinif = px.sinif.into();
                save_png(th, &out.dir.join(format!("{}_{}_ilk.png", self.varyant, self.asama)));
            }
            self.son_sinif = px.sinif.into();
            let _ = writeln!(
                out.events,
                "{{\"varyant\":\"{}\",\"asama\":\"{}\",\"deneme\":{},\"t_ms\":{},\"sonuc\":\"kare\",\"ort\":{:.1},\"r\":{:.1},\"g\":{:.1},\"b\":{:.1},\"siyah\":{:.3},\"perde\":{:.3},\"renkli\":{:.3},\"sinif\":\"{}\"{}}}",
                self.varyant, self.asama, i, t_ms, px.ort, px.r, px.g, px.b, px.siyah, px.perde, px.renkli, px.sinif, extra
            );
        }

        fn other(&mut self, out: &mut Out, i: u32, t_ms: u128, sonuc: &str, detay: &str, extra: &str) {
            if sonuc == "bekle" {
                self.bekle += 1;
            } else {
                self.hata += 1;
                self.son_hata = detay.into();
            }
            let _ = writeln!(
                out.events,
                "{{\"varyant\":\"{}\",\"asama\":\"{}\",\"deneme\":{},\"t_ms\":{},\"sonuc\":\"{}\",\"detay\":\"{}\"{}}}",
                self.varyant, self.asama, i, t_ms, sonuc, jesc(detay), extra
            );
        }

        fn finish(mut self, out: &mut Out, th_last: Option<&Thumb>) {
            if let Some(t) = th_last {
                save_png(t, &out.dir.join(format!("{}_{}_son.png", self.varyant, self.asama)));
            }
            if self.son_hata.is_empty() {
                self.son_hata = "-".into();
            }
            eprintln!(
                "== {} {} [{}]: deneme {} kare {} bekle {} hata {} ilk {:?} ms {} son {} {:?}",
                self.varyant, self.asama, self.yol, self.deneme, self.kare, self.bekle, self.hata,
                self.ilk_kare_ms, self.ilk_sinif, self.son_sinif, self.siniflar
            );
            out.runs.push(self);
        }
    }

    // ——— Sense yakalayıcısı (gerçek kod) ———

    struct SenseCap {
        c: Capturer,
        dev: *mut ID3D11Device,
        yol: String,
    }

    impl SenseCap {
        fn open(texture: bool) -> Result<SenseCap, String> {
            let mut ds = Display::all().map_err(|e| format!("Display::all: {}", e))?;
            if ds.is_empty() {
                return Err("ekran yok".into());
            }
            let d = ds.remove(0);
            let name = d.name();
            let (w, h) = (d.width(), d.height());
            #[allow(unused_mut)]
            let mut c = Capturer::new(d).map_err(|e| format!("Capturer::new: {}", e))?;
            #[allow(unused_mut)]
            let mut dev: *mut ID3D11Device = null_mut();
            #[allow(unused_mut)]
            let mut doku = false;
            #[cfg(feature = "vram")]
            if texture && !c.is_gdi() {
                c.set_output_texture(true);
                dev = c.device().device as *mut ID3D11Device;
                doku = true;
            }
            let _ = texture;
            let yol = format!(
                "sense {} {}x{} {}{} hdr_kapali={}",
                name,
                w,
                h,
                if c.is_gdi() { "gdi" } else { "dxgi" },
                if doku { " doku(VRAM)" } else { " piksel" },
                scrap::dxgi::hdr::UNAVAILABLE.load(Ordering::Relaxed)
            );
            Ok(SenseCap { c, dev, yol })
        }

        fn read(&mut self, out: &mut Out, v: &str, asama: &str, n: u32) {
            let mut run = Run::new(v, asama, self.yol.clone());
            let mut last: Option<Thumb> = None;
            let t0 = Instant::now();
            for i in 0..n {
                run.deneme += 1;
                let ts = Instant::now();
                let t_ms = t0.elapsed().as_millis();
                let dev = self.dev;
                match self.c.frame(Duration::from_millis(FRAME_TIMEOUT_MS)) {
                    Ok(Frame::PixelBuffer(pb)) => {
                        let data = pb.data();
                        let stride = pb.stride().first().copied().unwrap_or(0);
                        match unsafe { thumb(data.as_ptr(), stride, pb.width(), pb.height(), Fmt::Bgra, data.len()) } {
                            Some(t) => {
                                run.frame(out, i, t_ms, &t, ",\"yol\":\"piksel\"");
                                last = Some(t);
                            }
                            None => run.other(out, i, t_ms, "hata", "piksel tamponu okunamadi", ""),
                        }
                    }
                    Ok(Frame::Texture((p, rot))) => {
                        match unsafe { texture_thumb(dev, p as *mut ID3D11Texture2D) } {
                            Ok((t, f)) => {
                                run.bicim = f.clone();
                                let extra = format!(",\"yol\":\"doku\",\"bicim\":\"{}\",\"donus\":{}", f, rot);
                                run.frame(out, i, t_ms, &t, &extra);
                                last = Some(t);
                            }
                            Err(e) => run.other(out, i, t_ms, "hata", &format!("doku: {}", e), ""),
                        }
                    }
                    Err(e) if e.kind() == ErrorKind::WouldBlock => {
                        run.other(out, i, t_ms, "bekle", "WouldBlock", "");
                        let el = ts.elapsed();
                        let want = Duration::from_millis(FRAME_TIMEOUT_MS);
                        if el < want {
                            thread::sleep(want - el);
                        }
                    }
                    Err(e) => {
                        run.other(out, i, t_ms, "hata", &format!("{:?}: {}", e.kind(), e), "");
                        thread::sleep(Duration::from_millis(FRAME_TIMEOUT_MS));
                    }
                }
            }
            run.finish(out, last.as_ref());
        }
    }

    fn sense_run(out: &mut Out, v: &str, asama: &str, n: u32, texture: bool) {
        match SenseCap::open(texture) {
            Ok(mut c) => c.read(out, v, asama, n),
            Err(e) => {
                let mut r = Run::new(v, asama, "sense (kurulamadi)".into());
                r.hata = 1;
                r.son_hata = e;
                r.finish(out, None);
            }
        }
    }

    // ——— Ham DXGI çoğaltması (AcquireNextFrame ayrıntıları) ———

    struct RawDup {
        dup: Com<IDXGIOutputDuplication>,
        _ctx: Com<ID3D11DeviceContext>,
        dev: Com<ID3D11Device>,
        yol: String,
    }

    struct FirstOutput {
        adapter: Com<IDXGIAdapter1>,
        output: Com<IDXGIOutput>,
        name: String,
    }

    unsafe fn first_output() -> Result<FirstOutput, String> {
        let mut f: *mut IDXGIFactory1 = null_mut();
        let hr = CreateDXGIFactory1(&IDXGIFactory1::uuidof(), &mut f as *mut *mut _ as *mut *mut _);
        if hr != S_OK || f.is_null() {
            return Err(format!("CreateDXGIFactory1 hr=0x{:x}", hr as u32));
        }
        let f = Com(f);
        let mut ai = 0;
        loop {
            let mut a: *mut IDXGIAdapter1 = null_mut();
            if (*f.0).EnumAdapters1(ai, &mut a) != S_OK || a.is_null() {
                return Err("masaustune bagli cikis yok".into());
            }
            let a = Com(a);
            let mut oi = 0;
            loop {
                let mut o: *mut IDXGIOutput = null_mut();
                if (*a.0).EnumOutputs(oi, &mut o) != S_OK || o.is_null() {
                    break;
                }
                let o = Com(o);
                let mut d: DXGI_OUTPUT_DESC = zeroed();
                (*o.0).GetDesc(&mut d);
                if d.AttachedToDesktop != FALSE {
                    return Ok(FirstOutput {
                        name: wstr(&d.DeviceName),
                        adapter: a,
                        output: o,
                    });
                }
                oi += 1;
            }
            ai += 1;
        }
    }

    impl RawDup {
        unsafe fn open(hdr: bool) -> Result<RawDup, String> {
            let fo = first_output()?;
            let mut dev: *mut ID3D11Device = null_mut();
            let mut ctx: *mut ID3D11DeviceContext = null_mut();
            let hr = D3D11CreateDevice(
                fo.adapter.0 as *mut IDXGIAdapter,
                D3D_DRIVER_TYPE_UNKNOWN,
                null_mut(),
                0,
                null(),
                0,
                D3D11_SDK_VERSION,
                &mut dev,
                null_mut(),
                &mut ctx,
            );
            if hr != S_OK {
                return Err(format!("D3D11CreateDevice hr=0x{:x}", hr as u32));
            }
            let (dev, ctx) = (Com(dev), Com(ctx));
            let mut dup: *mut IDXGIOutputDuplication = null_mut();
            let mut yol = String::new();
            if hdr {
                let mut o6: *mut IDXGIOutput6 = null_mut();
                (*fo.output.0).QueryInterface(&IDXGIOutput6::uuidof(), &mut o6 as *mut *mut _ as *mut *mut _);
                if o6.is_null() {
                    yol.push_str("IDXGIOutput6 yok -> ");
                } else {
                    let o6 = Com(o6);
                    let formats = [DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_B8G8R8A8_UNORM];
                    let hr = (*o6.0).DuplicateOutput1(dev.0 as *mut IUnknown, 0, 2, formats.as_ptr(), &mut dup);
                    if hr == S_OK {
                        yol.push_str("DuplicateOutput1[FP16,BGRA]");
                    } else {
                        dup = null_mut();
                        yol.push_str(&format!("DuplicateOutput1 hr=0x{:x} -> ", hr as u32));
                    }
                }
            }
            if dup.is_null() {
                let mut o1: *mut IDXGIOutput1 = null_mut();
                (*fo.output.0).QueryInterface(&IDXGIOutput1::uuidof(), &mut o1 as *mut *mut _ as *mut *mut _);
                if o1.is_null() {
                    return Err(format!("{}IDXGIOutput1 yok", yol));
                }
                let o1 = Com(o1);
                let hr = (*o1.0).DuplicateOutput(dev.0 as *mut IUnknown, &mut dup);
                if hr != S_OK || dup.is_null() {
                    return Err(format!("{}DuplicateOutput hr=0x{:x}", yol, hr as u32));
                }
                yol.push_str("DuplicateOutput[BGRA]");
            }
            let dup = Com(dup);
            let mut dd: DXGI_OUTDUPL_DESC = zeroed();
            (*dup.0).GetDesc(&mut dd);
            yol = format!(
                "ham {} {} {}x{} bicim={} sistem_bellegi={}",
                fo.name,
                yol,
                dd.ModeDesc.Width,
                dd.ModeDesc.Height,
                fmt_name(dd.ModeDesc.Format),
                dd.DesktopImageInSystemMemory != FALSE
            );
            Ok(RawDup { dup, _ctx: ctx, dev, yol })
        }

        unsafe fn read(&mut self, out: &mut Out, v: &str, asama: &str, n: u32) {
            let mut run = Run::new(v, asama, self.yol.clone());
            let mut last: Option<Thumb> = None;
            let t0 = Instant::now();
            for i in 0..n {
                run.deneme += 1;
                let t_ms = t0.elapsed().as_millis();
                let mut info: DXGI_OUTDUPL_FRAME_INFO = zeroed();
                let mut res: *mut IDXGIResource = null_mut();
                let hr = (*self.dup.0).AcquireNextFrame(FRAME_TIMEOUT_MS as UINT, &mut info, &mut res);
                if hr == DXGI_ERROR_WAIT_TIMEOUT {
                    run.other(out, i, t_ms, "bekle", "WAIT_TIMEOUT", "");
                    continue;
                }
                if hr != S_OK {
                    run.other(out, i, t_ms, "hata", &format!("AcquireNextFrame hr=0x{:x}", hr as u32), "");
                    if hr == DXGI_ERROR_ACCESS_LOST {
                        break;
                    }
                    thread::sleep(Duration::from_millis(FRAME_TIMEOUT_MS));
                    continue;
                }
                let res = Com(res);
                let acc = info.AccumulatedFrames;
                let lp = *info.LastPresentTime.QuadPart();
                let lm = *info.LastMouseUpdateTime.QuadPart();
                let prot = info.ProtectedContentMaskedOut != FALSE;
                let meta = info.TotalMetadataBufferSize;
                let (mut nd, mut area) = (0u32, 0i64);
                if meta > 0 {
                    let cap = meta as usize / size_of::<RECT>() + 1;
                    let mut buf: Vec<RECT> = vec![zeroed(); cap];
                    let mut req: UINT = 0;
                    if (*self.dup.0).GetFrameDirtyRects((cap * size_of::<RECT>()) as UINT, buf.as_mut_ptr(), &mut req) == S_OK {
                        nd = req / size_of::<RECT>() as UINT;
                        for r in &buf[..(nd as usize).min(cap)] {
                            area += ((r.right - r.left) as i64) * ((r.bottom - r.top) as i64);
                        }
                    }
                }
                run.acc_toplam += acc as u64;
                if acc == 0 {
                    run.acc_sifir += 1;
                }
                if lp == 0 {
                    run.lp_sifir += 1;
                }
                if prot {
                    run.korumali += 1;
                }
                // Sense'in iki kapısı: piksel yolu LastPresentTime==0'ı, doku yolu ayrıca
                // AccumulatedFrames==0'ı WouldBlock sayar (libs/scrap/src/dxgi/mod.rs).
                let kapi_piksel = lp != 0;
                let kapi_doku = acc != 0 && lp != 0;
                if kapi_piksel {
                    run.kapi_piksel += 1;
                }
                if kapi_doku {
                    run.kapi_doku += 1;
                }
                run.kirli += nd as u64;
                let extra = format!(
                    ",\"yol\":\"ham\",\"acc\":{},\"last_present\":{},\"last_mouse\":{},\"protected_masked\":{},\"kirli_dikdortgen\":{},\"kirli_alan\":{},\"kapi_piksel\":{},\"kapi_doku\":{}",
                    acc, lp, lm, prot, nd, area, kapi_piksel, kapi_doku
                );
                let mut tex: *mut ID3D11Texture2D = null_mut();
                (*res.0).QueryInterface(&ID3D11Texture2D::uuidof(), &mut tex as *mut *mut _ as *mut *mut _);
                let tex = Com(tex);
                match texture_thumb(self.dev.0, tex.0) {
                    Ok((t, f)) => {
                        run.bicim = f.clone();
                        run.frame(out, i, t_ms, &t, &format!("{},\"bicim\":\"{}\"", extra, f));
                        last = Some(t);
                    }
                    Err(e) => run.other(out, i, t_ms, "hata", &format!("doku: {}", e), &extra),
                }
                drop(tex);
                drop(res);
                (*self.dup.0).ReleaseFrame();
            }
            run.finish(out, last.as_ref());
        }
    }

    fn raw_run(out: &mut Out, v: &str, asama: &str, n: u32, hdr: bool) {
        unsafe {
            match RawDup::open(hdr) {
                Ok(mut d) => d.read(out, v, asama, n),
                Err(e) => {
                    let mut r = Run::new(v, asama, "ham (kurulamadi)".into());
                    r.hata = 1;
                    r.son_hata = e;
                    r.finish(out, None);
                }
            }
        }
    }

    // ——— Perde: aynı süreç ya da ayrı süreç ———

    enum Perde {
        Yok,
        Ayni(UiThread),
        Ayri(Child),
    }

    fn perde_ac(ayri: bool) -> (Perde, String) {
        if !ayri {
            return match spawn_ui(Kind::Perde) {
                Ok(t) => {
                    let info = format!("ayni surec: {}", t.info);
                    (Perde::Ayni(t), info)
                }
                Err(e) => (Perde::Yok, format!("perde acilamadi: {}", e)),
            };
        }
        let exe = match std::env::current_exe() {
            Ok(e) => e,
            Err(e) => return (Perde::Yok, format!("exe: {}", e)),
        };
        let mut child = match Command::new(exe)
            .arg("--perde-sureci")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
        {
            Ok(c) => c,
            Err(e) => return (Perde::Yok, format!("alt surec: {}", e)),
        };
        let mut line = String::new();
        if let Some(o) = child.stdout.take() {
            let _ = BufReader::new(o).read_line(&mut line);
        }
        (Perde::Ayri(child), format!("ayri surec: {}", line.trim()))
    }

    fn perde_kapat(p: Perde) {
        match p {
            Perde::Yok => {}
            Perde::Ayni(t) => t.stop(),
            Perde::Ayri(mut c) => {
                drop(c.stdin.take());
                let _ = c.wait();
            }
        }
    }

    fn perde_sureci() {
        unsafe {
            SetProcessDpiAwarenessContext(-4);
        }
        match spawn_ui(Kind::Perde) {
            Ok(t) => {
                println!("HAZIR {}", t.info);
                let _ = std::io::stdout().flush();
                let mut s = String::new();
                let _ = std::io::stdin().read_to_string(&mut s);
                t.stop();
            }
            Err(e) => {
                println!("HATA {}", e);
            }
        }
    }

    // ——— Senaryo ———

    struct Varyant {
        id: &'static str,
        perde: bool,
        ayri_surec: bool,
        hareket: bool,
        hdr: bool,
        aciklama: &'static str,
    }

    const VARYANTLAR: [Varyant; 5] = [
        Varyant { id: "a", perde: false, ayri_surec: false, hareket: false, hdr: true, aciklama: "perde yok, durgun masaustu, HDR yolu (DuplicateOutput1)" },
        Varyant { id: "b", perde: true, ayri_surec: false, hareket: false, hdr: true, aciklama: "perde ayni surecte, durgun masaustu, HDR yolu" },
        Varyant { id: "c", perde: true, ayri_surec: false, hareket: true, hdr: true, aciklama: "perde ayni surecte, hareketli renkli masaustu, HDR yolu" },
        Varyant { id: "d", perde: true, ayri_surec: false, hareket: true, hdr: false, aciklama: "perde ayni surecte, hareketli masaustu, yalniz BGRA DuplicateOutput (HDR kapali)" },
        Varyant { id: "e", perde: true, ayri_surec: true, hareket: true, hdr: true, aciklama: "perde AYRI surecte (karsilastirma), hareketli masaustu, HDR yolu" },
    ];

    fn run_variant(out: &mut Out, v: &Varyant, notes: &mut Vec<String>) {
        eprintln!("##### varyant {}: {}", v.id, v.aciklama);
        scrap::dxgi::hdr::UNAVAILABLE.store(!v.hdr, Ordering::Relaxed);
        ANIMATE.store(v.hareket, Ordering::Relaxed);
        let bg = match spawn_ui(Kind::Masaustu) {
            Ok(t) => Some(t),
            Err(e) => {
                notes.push(format!("{}: masaustu penceresi acilamadi: {}", v.id, e));
                None
            }
        };
        thread::sleep(Duration::from_millis(1500));

        // Perdeden önce: taze yakalayıcılar (temel).
        sense_run(out, v.id, "1_once_sense", 30, false);
        raw_run(out, v.id, "2_once_ham", 30, v.hdr);

        // Perde açılırken çalışan yakalayıcı (SWITCH'ten önceki servis).
        let mut live = SenseCap::open(false).ok();
        if let Some(c) = live.as_mut() {
            c.read(out, v.id, "3_gecis_once", 15);
        }
        let (perde, info) = if v.perde {
            perde_ac(v.ayri_surec)
        } else {
            (Perde::Yok, "perde yok".into())
        };
        notes.push(format!("{}: {}", v.id, info));
        if let Some(c) = live.as_mut() {
            c.read(out, v.id, "4_gecis_eski_yakalayici", 15);
        }
        drop(live);
        // Günlükte durdurma -> yeni servis arası ~60 ms.
        thread::sleep(Duration::from_millis(60));

        // Perdeden sonra yeniden kurulum (SWITCH). Slayer'daki yol VRAM (doku) olduğu için önce o.
        #[cfg(feature = "vram")]
        sense_run(out, v.id, "5_sonra_sense_doku", 90, true);
        sense_run(out, v.id, "6_sonra_sense_piksel", 90, false);
        raw_run(out, v.id, "7_sonra_ham", 90, v.hdr);
        sense_run(out, v.id, "8_sonra_sense_piksel_2", 30, false);

        perde_kapat(perde);
        thread::sleep(Duration::from_millis(300));
        sense_run(out, v.id, "9_perde_kapali_sense", 30, false);
        if let Some(bg) = bg {
            bg.stop();
        }
        thread::sleep(Duration::from_millis(300));
    }

    unsafe fn environment() -> String {
        let mut s = String::new();
        let mut f: *mut IDXGIFactory1 = null_mut();
        if CreateDXGIFactory1(&IDXGIFactory1::uuidof(), &mut f as *mut *mut _ as *mut *mut _) != S_OK || f.is_null() {
            return "CreateDXGIFactory1 basarisiz".into();
        }
        let f = Com(f);
        let mut ai = 0;
        loop {
            let mut a: *mut IDXGIAdapter1 = null_mut();
            if (*f.0).EnumAdapters1(ai, &mut a) != S_OK || a.is_null() {
                break;
            }
            let a = Com(a);
            let mut ad: DXGI_ADAPTER_DESC1 = zeroed();
            (*a.0).GetDesc1(&mut ad);
            s.push_str(&format!(
                "- bagdastirici {}: {} (vendor 0x{:04x}, device 0x{:04x}, ayrilmis bellek {} MB, bayrak 0x{:x})\n",
                ai,
                wstr(&ad.Description),
                ad.VendorId,
                ad.DeviceId,
                ad.DedicatedVideoMemory / (1024 * 1024),
                ad.Flags
            ));
            let mut oi = 0;
            loop {
                let mut o: *mut IDXGIOutput = null_mut();
                if (*a.0).EnumOutputs(oi, &mut o) != S_OK || o.is_null() {
                    break;
                }
                let o = Com(o);
                let mut d: DXGI_OUTPUT_DESC = zeroed();
                (*o.0).GetDesc(&mut d);
                let r = d.DesktopCoordinates;
                let mut extra = String::from("IDXGIOutput6 yok");
                let mut o6: *mut IDXGIOutput6 = null_mut();
                (*o.0).QueryInterface(&IDXGIOutput6::uuidof(), &mut o6 as *mut *mut _ as *mut *mut _);
                if !o6.is_null() {
                    let o6 = Com(o6);
                    let mut d1: DXGI_OUTPUT_DESC1 = zeroed();
                    if (*o6.0).GetDesc1(&mut d1) == S_OK {
                        extra = format!(
                            "renk_uzayi={} bit={} max_parlaklik={}",
                            d1.ColorSpace as u32, d1.BitsPerColor, d1.MaxLuminance
                        );
                    }
                }
                s.push_str(&format!(
                    "  - cikis {}: {} ({},{} {}x{}) masaustune_bagli={} donus={} {}\n",
                    oi,
                    wstr(&d.DeviceName),
                    r.left,
                    r.top,
                    r.right - r.left,
                    r.bottom - r.top,
                    d.AttachedToDesktop != FALSE,
                    d.Rotation as u32,
                    extra
                ));
                oi += 1;
            }
            ai += 1;
        }
        let mons = monitors();
        s.push_str(&format!("- EnumDisplayMonitors: {} ekran\n", mons.len()));
        match Display::all() {
            Ok(ds) => {
                for (i, d) in ds.iter().enumerate() {
                    s.push_str(&format!(
                        "- scrap::Display {}: {} {}x{} origin {:?}\n",
                        i,
                        d.name(),
                        d.width(),
                        d.height(),
                        d.origin()
                    ));
                }
            }
            Err(e) => s.push_str(&format!("- scrap::Display::all hata: {}\n", e)),
        }
        s
    }

    pub fn main() {
        let args: Vec<String> = std::env::args().collect();
        if args.get(1).map(|s| s.as_str()) == Some("--perde-sureci") {
            perde_sureci();
            return;
        }
        let _ = hbb_common::log::set_logger(&LOGGER)
            .map(|()| hbb_common::log::set_max_level(hbb_common::log::LevelFilter::Debug));
        let dir = PathBuf::from(args.get(1).cloned().unwrap_or_else(|| "kanit".into()));
        let which = args.get(2).cloned().unwrap_or_else(|| "abcde".into());
        let _ = std::fs::create_dir_all(&dir);
        let dpi = unsafe { SetProcessDpiAwarenessContext(-4) } != FALSE;
        let env = unsafe { environment() };
        eprintln!("{}", env);
        let events = File::create(dir.join("olaylar.jsonl")).expect("olaylar.jsonl");
        let mut out = Out {
            dir: dir.clone(),
            events,
            runs: Vec::new(),
        };
        let mut notes = vec![format!("DPI PerMonitorV2: {}", dpi)];
        notes.push(format!("vram ozelligi: {}", cfg!(feature = "vram")));
        for v in VARYANTLAR.iter().filter(|v| which.contains(v.id)) {
            run_variant(&mut out, v, &mut notes);
        }
        write_summary(&out, &env, &notes);
    }

    fn write_summary(out: &Out, env: &str, notes: &[String]) {
        let mut s = String::new();
        s.push_str("## Hayalet mod yeniden uretim sondasi\n\n### Ortam\n\n");
        s.push_str(env);
        s.push_str("\n### Notlar\n\n");
        for n in notes {
            s.push_str(&format!("- {}\n", n));
        }
        s.push_str("\n### Varyantlar\n\n");
        for v in VARYANTLAR.iter() {
            s.push_str(&format!("- **{}**: {}\n", v.id, v.aciklama));
        }
        s.push_str("\n### Kosular\n\n| varyant | asama | yol | deneme | kare | bekle | hata | ilk kare ms | ilk sinif | son sinif | siniflar | ort. parlaklik | acc=0 | LastPresent=0 | Protected | piksel kapisi | doku kapisi | kirli dikd. | son hata |\n|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n");
        for r in &out.runs {
            let ort = if r.ort_sayi > 0 {
                format!("{:.1}", r.ort_toplam / r.ort_sayi as f64)
            } else {
                "-".into()
            };
            let ham = r.yol.starts_with("ham");
            let h = |x: u32| if ham { x.to_string() } else { "-".into() };
            s.push_str(&format!(
                "| {} | {} | {}{} | {} | {} | {} | {} | {} | {} | {} | {:?} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
                r.varyant,
                r.asama,
                r.yol,
                if r.bicim.is_empty() { String::new() } else { format!(" (kare {})", r.bicim) },
                r.deneme,
                r.kare,
                r.bekle,
                r.hata,
                r.ilk_kare_ms.map(|m| m.to_string()).unwrap_or_else(|| "-".into()),
                if r.ilk_sinif.is_empty() { "-" } else { r.ilk_sinif.as_str() },
                if r.son_sinif.is_empty() { "-" } else { r.son_sinif.as_str() },
                r.siniflar,
                ort,
                h(r.acc_sifir),
                h(r.lp_sifir),
                h(r.korumali),
                h(r.kapi_piksel),
                h(r.kapi_doku),
                if ham { r.kirli.to_string() } else { "-".into() },
                jesc(&r.son_hata)
            ));
        }
        let _ = std::fs::write(out.dir.join("ozet.md"), &s);
        println!("{}", s);
    }
}
