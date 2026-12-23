//! Sense Remote (Sürüm 22, KG-1): the copy of the package into the installation folder is
//! checked, on Windows, before the computer counts as installed or updated.
//!
//! The install and update scripts copy with `XCOPY /C`, which goes on after an error and still
//! ends with 0: a full disk or a file held open left a half copied program that was then
//! registered with its role and started. `/C` stays (without it the copy stops at the first
//! file); right after it the script runs the package's own program with
//! `--sense-finish-copy "<installation folder>"`:
//! - every file of the package's list is checked in the installation folder and copied again when
//!   it is missing or differs, a few times with a pause (a scanner or a closing process). The
//!   list (`sense-package.lst`, MD5 and path) is written by the setup file from its own memory
//!   when it unpacks (`libs/portable`), so a file that never reached the package folder, or was
//!   taken away from it since, is missed too. MD5 finds damage here; the package itself was
//!   verified (signature, SHA-256) before it was started;
//! - all there: exit 0, and while the update the script belongs to is still `installing` the
//!   store gets `CopiedFor` = its `StartedAt` (the script carries that time, so a late script of
//!   an earlier try says nothing about a later one). The self-check needs it: a power cut in the middle of the copy can leave a
//!   program that starts, and must not make it "healthy";
//! - otherwise exit 1. An install stops there: no role, no version, no service, so the setup
//!   opens the normal wizard again. An update marks the store `unhealthy`: the guard (of every
//!   version since 3) puts the old version back at its next run.

use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
    time::Duration,
};

/// Exit code of the scripts when the copy is not complete.
pub const SCRIPT_EXIT_CODE: u32 = 0x5253_0010;
const TRIES: u32 = 10;
const PAUSE: Duration = Duration::from_secs(1);

/// The script line: runs the check, `on_failure` (may be empty) and leaves the script.
/// `attempt` = `apply_win::copy_attempt()`.
pub fn script_line(package_exe: &str, install: &str, attempt: i64, on_failure: &str) -> String {
    let before = if on_failure.is_empty() {
        String::new()
    } else {
        format!("{on_failure} & ")
    };
    format!(
        "\"{package_exe}\" {} \"{install}\" {attempt} || ({before}exit /b {SCRIPT_EXIT_CODE})",
        super::ARG_FINISH_COPY
    )
}

/// Written by the packer (`PACKAGE_LIST` in `libs/portable/src/main.rs`).
const PACKAGE_LIST: &str = "sense-package.lst";

/// Pure: the list's files, `(path, md5)`. Anything odd is an error: nothing may be missing.
fn parse_list(text: &str) -> Result<Vec<(PathBuf, String)>, String> {
    let mut out = Vec::new();
    for line in text.lines() {
        let (md5, path) = line.split_once(' ').ok_or("package list: bad line")?;
        let plain = !path.is_empty()
            && !path.contains([':', '\\'])
            && path.split('/').all(|part| !part.is_empty() && part != "." && part != "..");
        if md5.len() != 32 || !md5.bytes().all(|b| b.is_ascii_hexdigit()) || !plain {
            return Err("package list: bad line".to_owned());
        }
        out.push((path.split('/').collect(), md5.to_ascii_lowercase()));
    }
    if out.is_empty() {
        return Err("package list is empty".to_owned());
    }
    Ok(out)
}

fn has_md5(file: &Path, md5: &str) -> bool {
    let Ok(mut file) = fs::File::open(file) else {
        return false;
    };
    let mut context = md5::Context::new();
    let mut buf = vec![0u8; 256 * 1024];
    loop {
        match file.read(&mut buf) {
            Ok(0) => return format!("{:x}", context.compute()) == md5,
            Ok(n) => context.consume(&buf[..n]),
            Err(_) => return false,
        }
    }
}

/// One file again. As `XCOPY /R`: a read-only installed file is no obstacle.
fn copy_again(from: &Path, to: &Path) -> std::io::Result<()> {
    if let Some(dir) = to.parent() {
        fs::create_dir_all(dir)?;
    }
    if let Ok(meta) = fs::metadata(to) {
        let mut permissions = meta.permissions();
        if permissions.readonly() {
            #[allow(clippy::permissions_set_readonly_false)]
            permissions.set_readonly(false);
            fs::set_permissions(to, permissions)?;
        }
    }
    fs::copy(from, to).map(|_| ())
}

/// Makes `install` hold every file of `package`; `renamed` = the package's program and its name
/// once installed. `Ok` = files that had to be copied again.
pub fn finish(
    package: &Path,
    install: &Path,
    renamed: (&str, &str),
    tries: u32,
    pause: Duration,
) -> Result<usize, String> {
    let list = fs::read_to_string(package.join(PACKAGE_LIST))
        .map_err(|err| format!("package list: {err}"))?;
    // (in the package, installed, md5)
    let mut wrong: Vec<(PathBuf, PathBuf, String)> = parse_list(&list)?
        .into_iter()
        .map(|(name, md5)| {
            let is_program = name.to_str().is_some_and(|n| n.eq_ignore_ascii_case(renamed.0));
            let target = if is_program { install.join(renamed.1) } else { install.join(&name) };
            (package.join(&name), target, md5)
        })
        .collect();
    wrong.retain(|(_, to, md5)| !has_md5(to, md5));
    let repaired = wrong.len();
    let mut last = String::new();
    for round in 0..tries {
        if wrong.is_empty() {
            return Ok(repaired);
        }
        if round > 0 {
            std::thread::sleep(pause);
        }
        wrong.retain(|(from, to, md5)| {
            if let Err(err) = copy_again(from, to) {
                last = err.to_string();
            }
            !has_md5(to, md5)
        });
    }
    if wrong.is_empty() {
        return Ok(repaired);
    }
    let names: Vec<_> = wrong
        .iter()
        .take(5)
        .filter_map(|(_, to, _)| to.strip_prefix(install).ok())
        .collect();
    Err(format!("{} file(s) not copied, {names:?}: {last}", wrong.len()))
}

/// The setup was started from the installed program itself (an installation without a role):
/// nothing is copied, so there is nothing to finish.
fn same_folder(a: &Path, b: &Path) -> bool {
    matches!((a.canonicalize(), b.canonicalize()), (Ok(a), Ok(b)) if a == b)
}

/// `--sense-finish-copy "<installation folder>" <attempt>`.
pub fn run(args: &[String]) -> i32 {
    let [install, attempt] = args else {
        return 1;
    };
    let attempt = attempt.parse().unwrap_or(0);
    let result = std::env::current_exe()
        .map_err(|err| err.to_string())
        .and_then(|exe| {
            let package = exe.parent().ok_or("no package folder")?;
            let name = exe.file_name().and_then(|n| n.to_str()).ok_or("no program name")?;
            let install = Path::new(install);
            if !super::apply_win::is_safe_path(install) {
                return Err("bad installation folder".to_owned());
            }
            if same_folder(package, install) {
                return Ok(0);
            }
            finish(package, install, (name, super::apply_win::INSTALLED_EXE), TRIES, PAUSE)
        });
    let result = result.and_then(|repaired| {
        super::apply_win::copy_finished(attempt, true)?;
        Ok(repaired)
    });
    match result {
        Ok(repaired) => {
            hbb_common::log::info!("[sense-update] kopya tamam yeniden={repaired}");
            0
        }
        Err(err) => {
            hbb_common::log::error!("[sense-update] kopya eksik: {err}");
            if let Err(err) = super::apply_win::copy_finished(attempt, false) {
                hbb_common::log::error!("Sense Remote: update state not written: {err}");
            }
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Dirs(PathBuf);

    impl Dirs {
        fn new(name: &str) -> Self {
            let base = std::env::temp_dir().join(format!("sense-copy-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&base);
            for (file, text) in [("rustdesk.exe", "program"), ("lib.dll", "library"), ("data/a/x.bin", "asset")] {
                let path = base.join("package").join(file);
                fs::create_dir_all(path.parent().unwrap()).unwrap();
                fs::write(path, text).unwrap();
            }
            fs::create_dir_all(base.join("install")).unwrap();
            let list: String = [("rustdesk.exe", "program"), ("lib.dll", "library"), ("data/a/x.bin", "asset")]
                .iter()
                .map(|(file, text)| format!("{:x} {file}\n", md5::compute(text)))
                .collect();
            fs::write(base.join("package").join(PACKAGE_LIST), list).unwrap();
            Self(base)
        }
        fn finish(&self) -> Result<usize, String> {
            finish(
                &self.0.join("package"),
                &self.0.join("install"),
                ("rustdesk.exe", "SenseRemote.exe"),
                2,
                Duration::ZERO,
            )
        }
        fn installed(&self, name: &str) -> PathBuf {
            self.0.join("install").join(name)
        }
    }

    impl Drop for Dirs {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn a_copy_cut_at_any_file_is_completed() {
        let dirs = Dirs::new("cut");
        // Nothing there yet, then one half written file, one old file and one missing file.
        assert_eq!(dirs.finish(), Ok(3));
        assert_eq!(dirs.finish(), Ok(0));
        fs::write(dirs.installed("lib.dll"), "lib").unwrap();
        fs::write(dirs.installed("SenseRemote.exe"), "PROGRAM").unwrap();
        fs::remove_file(dirs.installed("data/a/x.bin")).unwrap();
        assert_eq!(dirs.finish(), Ok(3));
        assert_eq!(fs::read_to_string(dirs.installed("lib.dll")).unwrap(), "library");
        assert_eq!(fs::read_to_string(dirs.installed("SenseRemote.exe")).unwrap(), "program");
        assert_eq!(fs::read_to_string(dirs.installed("data/a/x.bin")).unwrap(), "asset");
    }

    #[test]
    fn files_of_others_stay_and_read_only_ones_are_replaced() {
        let dirs = Dirs::new("others");
        fs::write(dirs.installed("driver.sys"), "driver").unwrap();
        fs::write(dirs.installed("lib.dll"), "old").unwrap();
        let mut permissions = fs::metadata(dirs.installed("lib.dll")).unwrap().permissions();
        permissions.set_readonly(true);
        fs::set_permissions(dirs.installed("lib.dll"), permissions).unwrap();
        assert_eq!(dirs.finish(), Ok(3));
        assert_eq!(fs::read_to_string(dirs.installed("driver.sys")).unwrap(), "driver");
    }

    #[test]
    fn a_file_that_can_not_be_written_is_a_failure() {
        let dirs = Dirs::new("blocked");
        // A folder in the place of a file: it can not be replaced, as with a held file.
        fs::create_dir_all(dirs.installed("lib.dll")).unwrap();
        let err = dirs.finish().unwrap_err();
        assert!(err.starts_with("1 file(s) not copied") && err.contains("lib.dll"), "{err}");
        // The rest was still copied.
        assert!(dirs.installed("SenseRemote.exe").is_file());
    }

    // The list says what belongs to the package, not what is left of it.
    #[test]
    fn a_file_missing_from_the_package_is_missed() {
        let dirs = Dirs::new("quarantine");
        let lost = dirs.0.join("package/lib.dll");
        fs::remove_file(&lost).unwrap();
        let err = dirs.finish().unwrap_err();
        assert!(err.starts_with("1 file(s) not copied") && err.contains("lib.dll"), "{err}");
        // Damaged while unpacking (a full disk): the same, though both copies are equal.
        for file in [lost.clone(), dirs.installed("lib.dll")] {
            fs::write(file, "libr").unwrap();
        }
        assert!(dirs.finish().is_err());
        // Copied before it was taken away: complete.
        fs::remove_file(&lost).unwrap();
        fs::write(dirs.installed("lib.dll"), "library").unwrap();
        assert_eq!(dirs.finish(), Ok(0));
    }

    #[test]
    fn without_a_whole_list_nothing_is_complete() {
        let dirs = Dirs::new("list");
        let list = dirs.0.join("package").join(PACKAGE_LIST);
        let good = fs::read_to_string(&list).unwrap();
        let md5 = "0".repeat(32);
        for bad in [
            String::new(),
            good[..good.len() - 4].to_owned() + "\nabc",
            format!("{md5} ../x"),
            format!("{md5} C:/x"),
            format!("{md5} /x"),
            format!("{md5} a\\..\\x"),
            format!("{md5} "),
        ] {
            fs::write(&list, &bad).unwrap();
            assert!(dirs.finish().is_err(), "{bad}");
        }
        fs::remove_file(&list).unwrap();
        assert!(dirs.finish().is_err());
        fs::write(&list, good).unwrap();
        assert_eq!(dirs.finish(), Ok(3));
    }

    // "Kur" from the installed program: before Sürüm 22 it went on, it still does.
    #[test]
    fn an_installation_onto_itself_has_nothing_to_finish() {
        let dirs = Dirs::new("itself");
        let package = dirs.0.join("package");
        assert!(same_folder(&package, &dirs.0.join("install/../package")));
        assert!(!same_folder(&package, &dirs.0.join("install")));
        assert!(!same_folder(&package, &dirs.0.join("missing")));
    }

    #[test]
    fn the_script_stops_on_every_failure_code() {
        // `||` also takes a negative code (a crash), `if errorlevel 1` does not.
        assert_eq!(
            script_line("C:\\p\\x.exe", "C:\\Program Files (x86)\\S", 17, ""),
            "\"C:\\p\\x.exe\" --sense-finish-copy \"C:\\Program Files (x86)\\S\" 17 || (exit /b 1381171216)"
        );
        assert!(script_line("a", "b", 0, "sc start S").ends_with("|| (sc start S & exit /b 1381171216)"));
    }

    // The line in a real script: what follows it runs only after a good copy.
    #[cfg(windows)]
    #[test]
    fn a_failed_check_ends_the_script_before_the_next_step() {
        let dirs = Dirs::new("script");
        for (program, code, done) in [("exit /b 0", 0, true), ("exit /b 5", 1381171216, false), ("exit /b -1073741819", 1381171216, false)] {
            let fake = dirs.0.join("fake.cmd");
            fs::write(&fake, format!("@{program}\r\n")).unwrap();
            let marker = dirs.0.join("next");
            let _ = fs::remove_file(&marker);
            // `call`: the stand-in is a script, the real one a program.
            let line = script_line(&fake.to_string_lossy(), &dirs.0.to_string_lossy(), 0, "");
            let script = dirs.0.join("run.cmd");
            fs::write(
                &script,
                format!("@echo off\r\ncall :work\r\nexit /b %ERRORLEVEL%\r\n:work\r\ncall {line}\r\necho x> \"{}\"\r\nexit /b 0\r\n", marker.display()),
            )
            .unwrap();
            let status = std::process::Command::new("cmd").arg("/C").arg(&script).status().unwrap();
            assert_eq!(status.code(), Some(code), "{program}");
            assert_eq!(marker.exists(), done, "{program}");
        }
    }
}
