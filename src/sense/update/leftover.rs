//! Sense Remote (Sürüm 14, YŞ, D13-6): files a newer version added that stay behind in the
//! installation folder after an older version was installed over it (a rollback; `update_me`
//! only copies, it never removes).
//!
//! This only reports: the installation folder may hold files that are not the program's (a
//! driver, a printer package), so nothing is deleted on a guess. The log line is the evidence
//! the device test needs ("D13-1 denemesinde klasör karşılaştırılsın"):
//! `[sense-update] kalan_dosya adet=<n> ornek=<up to 10 relative names>`. Names only, no content.

use std::path::{Path, PathBuf};

/// Most files read from one folder (a runaway folder never stalls an update).
const MAX_FILES: usize = 5000;
/// Deepest folder level read.
const MAX_DEPTH: usize = 6;
/// Names shown in the log line.
const SAMPLE: usize = 10;

/// Pure: files in `installed` that `package` does not have (relative names, compared without
/// regard to case and to `/` or `\`), sorted.
pub fn leftover_files(installed: &[String], package: &[String]) -> Vec<String> {
    let key = |name: &str| name.replace('/', "\\").to_lowercase();
    let in_package: std::collections::HashSet<String> = package.iter().map(|n| key(n)).collect();
    let mut left: Vec<String> = installed
        .iter()
        .filter(|name| !in_package.contains(&key(name)))
        .cloned()
        .collect();
    left.sort();
    left
}

/// Pure: the log line (without the prefix the logger adds).
pub fn log_line(left: &[String]) -> String {
    let sample: Vec<&str> = left.iter().take(SAMPLE).map(String::as_str).collect();
    format!("[sense-update] kalan_dosya adet={} ornek={:?}", left.len(), sample)
}

/// Relative file names under `root`; links are not followed, the limits above apply.
pub fn list_files(root: &Path) -> Vec<String> {
    let mut out = Vec::new();
    let mut stack: Vec<(PathBuf, usize)> = vec![(root.to_path_buf(), 0)];
    while let Some((dir, depth)) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            if out.len() >= MAX_FILES {
                return out;
            }
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            let path = entry.path();
            if kind.is_symlink() {
                continue;
            }
            if kind.is_dir() {
                if depth < MAX_DEPTH {
                    stack.push((path, depth + 1));
                }
            } else if let Ok(relative) = path.strip_prefix(root) {
                out.push(relative.to_string_lossy().into_owned());
            }
        }
    }
    out
}

/// Logs what is left in `install` that `package` does not carry. Nothing is changed.
pub fn log_leftovers(package: &Path, install: &Path) {
    let left = leftover_files(&list_files(install), &list_files(package));
    hbb_common::log::info!("{}", log_line(&left));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(list: &[&str]) -> Vec<String> {
        list.iter().map(|n| (*n).to_owned()).collect()
    }

    #[test]
    fn newer_versions_extra_files_are_the_leftovers() {
        let installed = names(&["SenseRemote.exe", "data\\flutter_assets\\a.bin", "new_plugin.dll", "Z.dll"]);
        let package = names(&["senseremote.exe", "data/flutter_assets/a.bin"]);
        assert_eq!(leftover_files(&installed, &package), names(&["Z.dll", "new_plugin.dll"]));
        // Nothing extra, nothing left.
        assert!(leftover_files(&package, &installed).is_empty());
    }

    #[test]
    fn log_line_counts_all_and_shows_ten() {
        let many: Vec<String> = (0..25).map(|i| format!("f{i:02}.dll")).collect();
        let line = log_line(&many);
        assert!(line.starts_with("[sense-update] kalan_dosya adet=25 ornek=["));
        assert!(line.contains("f09.dll") && !line.contains("f10.dll"));
        assert_eq!(log_line(&[]), "[sense-update] kalan_dosya adet=0 ornek=[]");
    }

    #[test]
    fn lists_relative_files_of_a_real_folder() {
        let root = std::env::temp_dir().join(format!("sense-leftover-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(root.join("a").join("b")).unwrap();
        std::fs::write(root.join("top.txt"), b"1").unwrap();
        std::fs::write(root.join("a").join("b").join("deep.txt"), b"1").unwrap();
        let mut files = list_files(&root);
        files.sort();
        let sep = std::path::MAIN_SEPARATOR;
        assert_eq!(files, vec![format!("a{sep}b{sep}deep.txt"), "top.txt".to_owned()]);
        let _ = std::fs::remove_dir_all(&root);
        assert!(list_files(&root).is_empty());
    }
}
