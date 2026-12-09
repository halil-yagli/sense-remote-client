//! Sense Remote (update plan 2026-11-21, §7): how the installed app is signed. Package U4.
//!
//! macOS keeps the privacy permissions (Screen Recording, Accessibility, Input Monitoring) of
//! an app only while a new version satisfies the designated requirement of the old one. An
//! ad-hoc signature is tied to one build, so every ad-hoc update loses them; a build signed
//! with the team's permanent self-signed certificate is expected to keep them (checked on a
//! device, §14). The panel and the app warn before updating a Mac Host unless `sign` is `cert`.
//! Sürüm 15 (A2): from `MAC_DEVID_FROM_VERSION` on the Mac package is signed with the team's
//! Apple Developer ID (`devid`). Moving from `cert` to `devid` changes the designated requirement,
//! so the permissions are given once more; `devid` → `devid` keeps them.
//!
//! The kind is read once from the running executable with `codesign -dv --verbose=4` (the same
//! tool, options and lines the packaging script checks; `Authority=` lines are printed only from
//! verbosity 2 on), not through `SecCode`: no new
//! `extern "C"` declarations (the bridge generator copies those into `bridge_generated.h`), and
//! the reading of the output is a pure function tested on every platform.
//! - `Signature=adhoc` or `adhoc` in the CodeDirectory flags → `adhoc`
//! - the Apple chain `Authority=Developer ID Application: …`, `Authority=Developer ID
//!   Certification Authority`, `Authority=Apple Root CA` and a `TeamIdentifier` → `devid`
//! - any other `Authority=` line (the self-signed certificate) → `cert`
//! - "not signed at all" → `none`
//! - anything else, or `codesign` not runnable → `unknown`
//!
//! MAC-SONRA: the `cert` line is checked on a device with the certificate build (U5, M-U5).
//! MAC-SONRA (Sürüm 15): the `devid` line is checked on the team Mac with the first notarized
//! build (`codesign -dv --verbose=4` output of #194 on the device).

use super::SignKind;

/// `sign` of the heartbeat's `update`. Windows: always `none`; macOS: read once and kept.
pub fn sign_kind() -> SignKind {
    if cfg!(windows) {
        return SignKind::Unsigned;
    }
    #[cfg(target_os = "macos")]
    {
        use std::sync::OnceLock;
        static KIND: OnceLock<SignKind> = OnceLock::new();
        *KIND.get_or_init(read_own_signature)
    }
    #[cfg(not(target_os = "macos"))]
    {
        SignKind::Unknown
    }
}

/// Runs `codesign -dv --verbose=4` on this process's executable. Only the kind is kept; the
/// output (paths, hashes, team) is not logged.
#[cfg(target_os = "macos")]
fn read_own_signature() -> SignKind {
    let Ok(exe) = std::env::current_exe() else {
        return SignKind::Unknown;
    };
    match std::process::Command::new("/usr/bin/codesign")
        .arg("-dv")
        // Sense Remote (Sürüm 15, A2): `-dv` alone prints no `Authority=` lines.
        .arg("--verbose=4")
        .arg(&exe)
        .output()
    {
        // `codesign -d` writes its report to stderr.
        Ok(output) => classify_codesign(
            output.status.success(),
            &String::from_utf8_lossy(&output.stderr),
        ),
        Err(_) => SignKind::Unknown,
    }
}

/// Sense Remote (Sürüm 15, A2): the first version whose Mac package is signed with the Apple
/// Developer ID. Must equal the panel's `SR_MAC_DEVID_FROM_VERSION`.
pub const MAC_DEVID_FROM_VERSION: u32 = 15;

/// Pure: the signature the Mac package of `version` carries (as the panel's `releaseMacSign`).
pub fn release_sign(version: u32) -> SignKind {
    if version >= MAC_DEVID_FROM_VERSION {
        SignKind::DevId
    } else {
        SignKind::Cert
    }
}

/// Pure: the kind from `codesign -dv --verbose=4`'s exit status and stderr.
pub fn classify_codesign(success: bool, report: &str) -> SignKind {
    if report.contains("not signed at all") {
        return SignKind::Unsigned;
    }
    if !success {
        return SignKind::Unknown;
    }
    let adhoc_flags = report.lines().any(|line| {
        line.starts_with("CodeDirectory ")
            && line
                .split_whitespace()
                .filter_map(|part| part.strip_prefix("flags="))
                .any(|flags| flags.contains("adhoc"))
    });
    if adhoc_flags || report.lines().any(|line| line.trim() == "Signature=adhoc") {
        SignKind::Adhoc
    } else if is_developer_id(report) {
        SignKind::DevId
    } else if report.lines().any(|line| line.starts_with("Authority=")) {
        SignKind::Cert
    } else {
        SignKind::Unknown
    }
}

/// Developer ID: the leaf, its Apple intermediate and Apple's root, and a team. A self-signed
/// certificate that merely carries the name has no Apple chain and `TeamIdentifier=not set`.
fn is_developer_id(report: &str) -> bool {
    let has = |wanted: &str| report.lines().any(|line| line.trim_end() == wanted);
    let team = report.lines().any(|line| {
        line.trim_end()
            .strip_prefix("TeamIdentifier=")
            .is_some_and(|id| {
                id.len() == 10 && id.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
            })
    });
    report
        .lines()
        .any(|line| line.starts_with("Authority=Developer ID Application: "))
        && has("Authority=Developer ID Certification Authority")
        && has("Authority=Apple Root CA")
        && team
}

#[cfg(test)]
mod tests {
    use super::*;

    const ADHOC: &str = "Executable=/Applications/SenseRemote.app/Contents/MacOS/SenseRemote\n\
        Identifier=com.sensedepartment.remote\nFormat=app bundle with Mach-O thin (arm64)\n\
        CodeDirectory v=20500 size=1234 flags=0x10002(adhoc,runtime) hashes=30+7 location=embedded\n\
        Signature=adhoc\nInfo.plist entries=30\nTeamIdentifier=not set\n";
    const LINKER: &str = "Executable=/tmp/deps/librustdesk-0123\nIdentifier=librustdesk-0123\n\
        Format=Mach-O thin (arm64)\n\
        CodeDirectory v=20400 size=99 flags=0x20002(adhoc,linker-signed) hashes=3+0 location=embedded\n\
        Signature=adhoc\nTeamIdentifier=not set\n";
    const CERT: &str = "Executable=/Applications/SenseRemote.app/Contents/MacOS/SenseRemote\n\
        CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7 location=embedded\n\
        Signature size=1650\nAuthority=Sense Remote Code Signing\nSigned Time=21 Nov 2026\n\
        TeamIdentifier=not set\n";
    // The shape of `codesign -dv --verbose=4` for a notarized Developer ID build (#194 checks
    // the same lines); team and name are placeholders.
    const DEVID: &str = "Executable=/Applications/SenseRemote.app/Contents/MacOS/SenseRemote\n\
        Identifier=com.sensedepartment.remote\nFormat=app bundle with Mach-O thin (arm64)\n\
        CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7 location=embedded\n\
        VersionPlatform=1\nHash type=sha256 size=32\nCandidateCDHash sha256=0123\n\
        Hash choices=sha256\nCDHash=0123\nSignature size=9000\n\
        Authority=Developer ID Application: Example Team (AB12CD34EF)\n\
        Authority=Developer ID Certification Authority\nAuthority=Apple Root CA\n\
        Timestamp=9 Dec 2026 at 10:00:00\nNotarization Ticket=stapled\nInfo.plist entries=30\n\
        TeamIdentifier=AB12CD34EF\nRuntime Version=15.0.0\n\
        Sealed Resources version=2 rules=13 files=120\nInternal requirements count=1 size=200\n";

    #[test]
    fn reads_the_kind_from_codesign() {
        assert_eq!(classify_codesign(true, ADHOC), SignKind::Adhoc);
        assert_eq!(classify_codesign(true, LINKER), SignKind::Adhoc);
        assert_eq!(classify_codesign(true, CERT), SignKind::Cert);
        assert_eq!(classify_codesign(true, DEVID), SignKind::DevId);
        assert_eq!(
            classify_codesign(false, "/tmp/x: code object is not signed at all\n"),
            SignKind::Unsigned
        );
        assert_eq!(classify_codesign(false, "codesign: no such file\n"), SignKind::Unknown);
        assert_eq!(classify_codesign(true, ""), SignKind::Unknown);
        // An identifier or path that merely contains the word does not count.
        assert_eq!(
            classify_codesign(true, "Identifier=adhoc-tool\nExecutable=/tmp/adhoc\n"),
            SignKind::Unknown
        );
    }

    // Sürüm 15 (A2): only the full Apple chain with a team is `devid`; the self-signed
    // certificate stays `cert` whatever its name.
    #[test]
    fn developer_id_needs_the_apple_chain_and_a_team() {
        let without_team = DEVID.replace("TeamIdentifier=AB12CD34EF", "TeamIdentifier=not set");
        assert_eq!(classify_codesign(true, &without_team), SignKind::Cert);
        let self_signed = CERT.replace(
            "Authority=Sense Remote Code Signing",
            "Authority=Developer ID Application: Example Team (AB12CD34EF)",
        );
        assert_eq!(classify_codesign(true, &self_signed), SignKind::Cert);
        let no_root = DEVID.replace("Authority=Apple Root CA\n", "");
        assert_eq!(classify_codesign(true, &no_root), SignKind::Cert);
        // CRLF does not change the reading.
        assert_eq!(classify_codesign(true, &DEVID.replace('\n', "\r\n")), SignKind::DevId);
        // An ad-hoc flag wins over any chain.
        let adhoc = DEVID.replace("flags=0x10000(runtime)", "flags=0x10002(adhoc,runtime)");
        assert_eq!(classify_codesign(true, &adhoc), SignKind::Adhoc);
    }

    #[test]
    fn release_sign_follows_the_threshold() {
        assert_eq!(release_sign(13), SignKind::Cert);
        assert_eq!(release_sign(14), SignKind::Cert);
        assert_eq!(release_sign(MAC_DEVID_FROM_VERSION), SignKind::DevId);
        assert_eq!(release_sign(16), SignKind::DevId);
    }

    #[cfg(windows)]
    #[test]
    fn windows_is_unsigned() {
        assert_eq!(sign_kind(), SignKind::Unsigned);
    }

    // The test binary on Apple Silicon carries the linker's ad-hoc signature, like an ad-hoc
    // build of the app (plan §11.1 U4: "`sign` adhoc derlemede `adhoc`").
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    #[test]
    fn adhoc_build_reports_adhoc() {
        assert_eq!(sign_kind(), SignKind::Adhoc);
    }
}
