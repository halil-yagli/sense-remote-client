//! Sense Remote (Sürüm 22, KG-1): the copy of the package into the installation folder is
//! checked, on Windows, before the computer counts as installed or updated.
//!
//! The install and update scripts copy with `XCOPY /C`, which goes on after an error and still
//! ends with 0: a full disk or a file held open left a half copied program that was then
//! registered with its role and started. `/C` stays (without it the copy stops at the first
//! file); right after it the script runs the package's own program with
//! `--sense-finish-copy "<installation folder>"`:
//! - every file of the package is compared with the installed one (size and content) and copied
//!   again when it differs, a few times with a pause (a scanner or a closing process);
//! - all equal: exit 0, and while an update is `installing` the store gets `CopiedFor` =
//!   `StartedAt`. The self-check needs it: a power cut in the middle of the copy can leave a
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
/// Deepest folder of a package; deeper is not ours.
const MAX_DEPTH: usize = 32;

/// The script line: runs the check, `on_failure` (may be empty) and leaves the script.
pub fn script_line(package_exe: &str, install: &str, on_failure: &str) -> String {
    let before = if on_failure.is_empty() {
        String::new()
    } else {
        format!("{on_failure} & ")
    };
    format!(
        "\"{package_exe}\" {} \"{install}\" || ({before}exit /b {SCRIPT_EXIT_CODE})",
        super::ARG_FINISH_COPY
    )
}

/// Every file below `root`, relative. Unlike `leftover::list_files` a folder that can not be
/// read is an error: nothing may be missing from this list.
fn package_files(root: &Path) -> Result<Vec<PathBuf>, String> {
    let mut out = Vec::new();
    let mut stack = vec![(root.to_path_buf(), 0)];
    while let Some((dir, depth)) = stack.pop() {
        if depth > MAX_DEPTH {
            return Err("package folder too deep".to_owned());
        }
        for entry in fs::read_dir(&dir).map_err(|err| format!("package folder: {err}"))? {
            let entry = entry.map_err(|err| format!("package folder: {err}"))?;
            let kind = entry.file_type().map_err(|err| format!("package file: {err}"))?;
            if kind.is_dir() {
                stack.push((entry.path(), depth + 1));
            } else if kind.is_file() {
                if let Ok(relative) = entry.path().strip_prefix(root) {
                    out.push(relative.to_path_buf());
                }
            }
        }
    }
    if out.is_empty() {
        return Err("package is empty".to_owned());
    }
    out.sort();
    Ok(out)
}

fn fill(file: &mut fs::File, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut len = 0;
    while len < buf.len() {
        match file.read(&mut buf[len..])? {
            0 => break,
            n => len += n,
        }
    }
    Ok(len)
}

fn same_file(a: &Path, b: &Path) -> std::io::Result<bool> {
    let (mut a, mut b) = (fs::File::open(a)?, fs::File::open(b)?);
    if a.metadata()?.len() != b.metadata()?.len() {
        return Ok(false);
    }
    let (mut x, mut y) = (vec![0u8; 256 * 1024], vec![0u8; 256 * 1024]);
    loop {
        let (n, m) = (fill(&mut a, &mut x)?, fill(&mut b, &mut y)?);
        if x[..n] != y[..m] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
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
    let mut wrong: Vec<(PathBuf, PathBuf)> = package_files(package)?
        .into_iter()
        .map(|name| {
            let is_program = name.to_str().is_some_and(|n| n.eq_ignore_ascii_case(renamed.0));
            let target = if is_program { install.join(renamed.1) } else { install.join(&name) };
            (package.join(&name), target)
        })
        .collect();
    let equal = |pair: &(PathBuf, PathBuf)| same_file(&pair.0, &pair.1).unwrap_or(false);
    wrong.retain(|pair| !equal(pair));
    let repaired = wrong.len();
    let mut last = String::new();
    for round in 0..tries {
        if wrong.is_empty() {
            return Ok(repaired);
        }
        if round > 0 {
            std::thread::sleep(pause);
        }
        wrong.retain(|pair| {
            if let Err(err) = copy_again(&pair.0, &pair.1) {
                last = err.to_string();
            }
            !equal(pair)
        });
    }
    if wrong.is_empty() {
        return Ok(repaired);
    }
    let names: Vec<_> = wrong
        .iter()
        .take(5)
        .filter_map(|(_, to)| to.strip_prefix(install).ok())
        .collect();
    Err(format!("{} file(s) not copied, {names:?}: {last}", wrong.len()))
}

/// `--sense-finish-copy "<installation folder>"`.
pub fn run(args: &[String]) -> i32 {
    let [install] = args else {
        return 1;
    };
    let result = std::env::current_exe()
        .map_err(|err| err.to_string())
        .and_then(|exe| {
            let package = exe.parent().ok_or("no package folder")?;
            let name = exe.file_name().and_then(|n| n.to_str()).ok_or("no program name")?;
            let install = Path::new(install);
            if !super::apply_win::is_safe_path(install) || install == package {
                return Err("bad installation folder".to_owned());
            }
            finish(package, install, (name, super::apply_win::INSTALLED_EXE), TRIES, PAUSE)
        });
    let result = result.and_then(|repaired| {
        super::apply_win::copy_finished(true)?;
        Ok(repaired)
    });
    match result {
        Ok(repaired) => {
            hbb_common::log::info!("[sense-update] kopya tamam yeniden={repaired}");
            0
        }
        Err(err) => {
            hbb_common::log::error!("[sense-update] kopya eksik: {err}");
            if let Err(err) = super::apply_win::copy_finished(false) {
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

    #[test]
    fn an_unreadable_or_empty_package_is_never_complete() {
        let dirs = Dirs::new("empty");
        fs::remove_dir_all(dirs.0.join("package")).unwrap();
        assert!(dirs.finish().is_err());
        fs::create_dir_all(dirs.0.join("package")).unwrap();
        assert!(dirs.finish().is_err());
    }

    #[test]
    fn the_script_stops_on_every_failure_code() {
        // `||` also takes a negative code (a crash), `if errorlevel 1` does not.
        assert_eq!(
            script_line("C:\\p\\x.exe", "C:\\Program Files (x86)\\S", ""),
            "\"C:\\p\\x.exe\" --sense-finish-copy \"C:\\Program Files (x86)\\S\" || (exit /b 1381171216)"
        );
        assert!(script_line("a", "b", "sc start S").ends_with("|| (sc start S & exit /b 1381171216)"));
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
            let line = script_line(&fake.to_string_lossy(), &dirs.0.to_string_lossy(), "");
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
