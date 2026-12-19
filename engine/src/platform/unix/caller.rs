//! Who is on the other end of the engine socket, unix form.
//!
//! The Windows pipe ACL names SYSTEM, administrators and the engine's
//! user; the unix equivalent is the socket file itself (`0600` in a
//! per-user runtime directory, see `super::pipe`) plus the peer
//! credentials the kernel reports for the connection — `SO_PEERCRED`
//! on Linux, `getpeereid` (+ `LOCAL_PEERPID`) on macOS. A caller whose
//! uid is neither ours nor root is treated as below Medium by the
//! dispatcher gate: reads only, unless its image is this product.
//!
//! `sid` carries `uid:<n>` in the field Windows fills with a SID, so
//! the installer's-account comparison (`judge`, settings' data-dir
//! owner check) keeps one shape on both platforms.

use anyhow::{bail, Context, Result};
use std::path::{Path, PathBuf};

/// The only image name the helper answers without `MICS_ENGINE_PATH`.
const ENGINE_IMAGE: &str = "mics-engine";
/// The only image name the engine hands the app's handover to. Flutter
/// names the Linux binary after the package (`mics_app`); the macOS
/// bundle executable keeps the product name. Both are accepted by name
/// — the socket's uid check is the real gate, as the pipe ACL is on
/// Windows.
const APP_IMAGES: [&str; 2] = ["mics_app", "MICS"];

/// Everything the dispatcher/helper needs to decide about one
/// connection. Same fields as Windows.
#[derive(Debug, Clone)]
pub struct Caller {
    pub pid: u32,
    pub image: PathBuf,
    /// `uid:<n>` when the peer uid could be read.
    pub sid: Option<String>,
    /// True when the peer is root.
    pub is_administrator: bool,
    /// `MEDIUM` for our own uid or root, `LOW` for another user,
    /// `None` when the credentials could not be read — never read as
    /// Medium by the gate.
    pub integrity: Option<u32>,
}

/// Why a caller was refused, or that it was not.
#[derive(Debug, PartialEq, Eq)]
pub enum Verdict {
    Allowed,
    NotTheEngine,
    NotTheInstaller(String),
}

/// True when `path` names the engine, comparing only the file name.
pub fn is_engine_image(path: &Path) -> bool {
    path.file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| name == ENGINE_IMAGE)
}

/// True when `path` is the engine this helper serves, proved by
/// identity rather than by name alone. There is no code signature to
/// compare on unix yet (see `super::signature`), so the proof is the
/// same fallback an unsigned Windows build uses: this very image, the
/// engine beside it, or the exact path `MICS_ENGINE_PATH` names. The
/// signer parameters stay for call-site parity and are ignored —
/// both are always `None` here.
pub fn is_authorised(
    path: &Path,
    allowed: Option<&Path>,
    own_exe: Option<&Path>,
    _our_signer: Option<&str>,
    _their_signer: Option<&str>,
) -> bool {
    if allowed.is_some_and(|expected| same_path(path, expected)) {
        return true;
    }
    match own_exe {
        Some(own) => {
            same_path(path, own)
                || (is_engine_image(path)
                    && path.parent().is_some_and(|dir| {
                        own.parent().is_some_and(|own_dir| same_path(dir, own_dir))
                    }))
        }
        None => false,
    }
}

/// [`is_authorised`] with this process's own image read from disk.
pub fn engine_identity_ok(image: &Path) -> bool {
    let own = std::env::current_exe().ok();
    is_authorised(
        image,
        configured_engine_path().as_deref(),
        own.as_deref(),
        None,
        None,
    )
}

/// The engine path the installer recorded, if any.
pub fn configured_engine_path() -> Option<PathBuf> {
    std::env::var_os("MICS_ENGINE_PATH")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
}

/// True when `path` names the app, comparing only the file name.
pub fn is_app_image(path: &Path) -> bool {
    path.file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| APP_IMAGES.contains(&name))
}

/// The app path a caller recorded, if any (`MICS_APP_PATH`).
pub fn configured_app_path() -> Option<PathBuf> {
    std::env::var_os("MICS_APP_PATH")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
}

/// Whether the image on the other end may ask for a handover. By name,
/// or the exact `MICS_APP_PATH` hook — there is no certificate to
/// compare on unix yet, and the socket already proved the uid.
pub fn may_hand_over(
    image: &Path,
    _our_signer: Option<&str>,
    _their_signer: Option<&str>,
    allowed: Option<&Path>,
) -> bool {
    is_app_image(image) || allowed.is_some_and(|expected| same_path(image, expected))
}

/// [`may_hand_over`] with the configured path read from the environment.
pub fn handover_allowed(image: &Path) -> bool {
    may_hand_over(image, None, None, configured_app_path().as_deref())
}

/// Decides one connection. `installer_sid` is `uid:<n>` of the account
/// recorded at install time; `None` means no record and the image
/// check stands alone (the portable/dev flow, as on Windows).
pub fn judge(caller: &Caller, identity_ok: bool, installer_sid: Option<&str>) -> Verdict {
    if !identity_ok {
        return Verdict::NotTheEngine;
    }
    match (installer_sid, caller.sid.as_deref()) {
        (Some(expected), Some(found)) => {
            // Root may drive the helper for any recorded account: root
            // could rewrite the record anyway, so refusing it protects
            // nothing (the BUILTIN\Administrators case on Windows).
            if expected == found || caller.is_administrator {
                Verdict::Allowed
            } else {
                Verdict::NotTheInstaller(found.to_string())
            }
        }
        _ => Verdict::Allowed,
    }
}

/// Peer credentials of a connected unix socket: `(pid, uid)`, each
/// `None` when the kernel will not say. Linux reports both through
/// `SO_PEERCRED`; macOS reports the uid through `getpeereid` and the
/// pid through the `LOCAL_PEERPID` socket option.
pub fn peer_credentials(fd: std::os::unix::io::RawFd) -> (Option<u32>, Option<u32>) {
    #[cfg(target_os = "linux")]
    {
        // SAFETY: `cred` is a valid out-parameter; the length is
        // updated by the kernel and checked before the fields are read.
        unsafe {
            let mut cred: libc::ucred = std::mem::zeroed();
            let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
            let rc = libc::getsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_PEERCRED,
                &mut cred as *mut _ as *mut libc::c_void,
                &mut len,
            );
            if rc == 0 && len as usize >= std::mem::size_of::<libc::ucred>() {
                let pid = u32::try_from(cred.pid).ok().filter(|p| *p != 0);
                return (pid, Some(cred.uid));
            }
        }
        (None, None)
    }
    #[cfg(target_os = "macos")]
    {
        // SAFETY: both out-parameters are valid for the call.
        unsafe {
            let mut uid: libc::uid_t = 0;
            let mut gid: libc::gid_t = 0;
            let uid_ok = libc::getpeereid(fd, &mut uid, &mut gid) == 0;
            // LOCAL_PEERPID (SOL_LOCAL = 0, option 2): not in libc's
            // macOS bindings under a stable name, so the numbers are
            // spelled out with their source (sys/un.h).
            let mut pid: libc::pid_t = 0;
            let mut len = std::mem::size_of::<libc::pid_t>() as libc::socklen_t;
            let pid_ok = libc::getsockopt(
                fd,
                0,
                2,
                &mut pid as *mut _ as *mut libc::c_void,
                &mut len,
            ) == 0;
            (
                if pid_ok {
                    u32::try_from(pid).ok().filter(|p| *p != 0)
                } else {
                    None
                },
                if uid_ok { Some(uid) } else { None },
            )
        }
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    {
        let _ = fd;
        (None, None)
    }
}

/// The caller on the other end of a connected socket, identified from
/// its peer credentials. An unreadable peer is `LOW`/`None` — the
/// gate refuses what it cannot name, as on Windows.
pub fn identify_socket(fd: std::os::unix::io::RawFd) -> Caller {
    let (pid, uid) = peer_credentials(fd);
    let image = pid
        .and_then(|pid| describe(pid).ok())
        .map(|caller| caller.image)
        .unwrap_or_default();
    Caller {
        pid: pid.unwrap_or(0),
        image,
        sid: uid.map(|uid| format!("uid:{uid}")),
        is_administrator: uid == Some(0),
        integrity: uid.map(|uid| {
            if uid == 0 || uid == super::elevation::effective_uid() {
                super::integrity::MEDIUM
            } else {
                super::integrity::LOW
            }
        }),
    }
}

/// The image path and uid of `pid`. Linux reads `/proc`; macOS asks
/// `sysinfo` for the image (another user's process may refuse, which
/// is reported, not guessed).
pub fn describe(pid: u32) -> Result<Caller> {
    if pid == 0 {
        bail!("the socket has no client process id");
    }
    #[cfg(target_os = "linux")]
    let (image, uid) = {
        let image = std::fs::read_link(format!("/proc/{pid}/exe"))
            .with_context(|| format!("read the image of process {pid}"))?;
        let uid = std::fs::read_to_string(format!("/proc/{pid}/status"))
            .ok()
            .and_then(|status| parse_status_uid(&status));
        (image, uid)
    };
    #[cfg(not(target_os = "linux"))]
    let (image, uid) = {
        let mut system = sysinfo::System::new();
        let sys_pid = sysinfo::Pid::from_u32(pid);
        system.refresh_processes_specifics(
            sysinfo::ProcessesToUpdate::Some(&[sys_pid]),
            false,
            sysinfo::ProcessRefreshKind::everything(),
        );
        let image = system
            .process(sys_pid)
            .and_then(|process| process.exe().map(Path::to_path_buf))
            .with_context(|| format!("read the image of process {pid}"))?;
        // No portable "uid of another pid" without procfs; our own uid
        // is known exactly, anyone else's is honestly unknown.
        let uid = (pid == std::process::id()).then(super::elevation::effective_uid);
        (image, uid)
    };
    Ok(Caller {
        pid,
        image,
        sid: uid.map(|uid| format!("uid:{uid}")),
        is_administrator: uid == Some(0),
        integrity: uid.map(|uid| {
            if uid == 0 || uid == super::elevation::effective_uid() {
                super::integrity::MEDIUM
            } else {
                super::integrity::LOW
            }
        }),
    })
}

/// The effective uid from a `/proc/<pid>/status` document (`Uid:` lists
/// real, effective, saved, fs — the second field is the one access
/// checks use).
fn parse_status_uid(status: &str) -> Option<u32> {
    let line = status.lines().find(|line| line.starts_with("Uid:"))?;
    line.split_whitespace().nth(2)?.parse().ok()
}

/// The owner of `path` as `uid:<n>`.
pub fn owner_sid(path: &Path) -> Result<String> {
    use std::os::unix::fs::MetadataExt;
    let meta = std::fs::metadata(path).with_context(|| format!("stat {}", path.display()))?;
    Ok(format!("uid:{}", meta.uid()))
}

/// The account MI CS was installed for: the owner of the machine data
/// directory, when one exists. `None` for a per-user/portable run —
/// `judge` then has no record to compare against.
pub fn installer_account() -> Option<String> {
    let directory = crate::settings::machine_dir();
    if !directory.exists() {
        return None;
    }
    // A root-owned machine directory is the packaged install
    // (StateDirectory=mics): root is not "the installer account" a
    // user engine must match — the `mics` group gate on the helper
    // socket is the record of who may drive it. Only a user-owned
    // machine directory (portable/dev install) names one account.
    match owner_sid(&directory).ok() {
        Some(owner) if owner != "uid:0" => Some(owner),
        _ => None,
    }
}

fn same_path(left: &Path, right: &Path) -> bool {
    // Canonicalise when both exist (symlinked /tmp on macOS, a
    // symlinked install dir); fall back to the literal spelling.
    match (left.canonicalize(), right.canonicalize()) {
        (Ok(a), Ok(b)) => a == b,
        _ => left == right,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn caller(image: &str, uid: Option<u32>) -> Caller {
        Caller {
            pid: 4242,
            image: PathBuf::from(image),
            sid: uid.map(|uid| format!("uid:{uid}")),
            is_administrator: uid == Some(0),
            integrity: Some(super::super::integrity::MEDIUM),
        }
    }

    #[test]
    fn the_engine_and_app_images_are_recognised_by_name() {
        assert!(is_engine_image(Path::new("/opt/mics/mics-engine")));
        assert!(!is_engine_image(Path::new("/opt/mics/mics-engine.exe")));
        assert!(is_app_image(Path::new("/opt/mics/mics_app")));
        assert!(!is_app_image(Path::new("/tmp/evil")));
    }

    #[test]
    fn the_installer_uid_decides_a_copied_engine() {
        let engine = "/home/other/mics-engine";
        assert_eq!(
            judge(&caller(engine, Some(1000)), true, Some("uid:1000")),
            Verdict::Allowed
        );
        assert_eq!(
            judge(&caller(engine, Some(1001)), true, Some("uid:1000")),
            Verdict::NotTheInstaller("uid:1001".into())
        );
        assert_eq!(
            judge(&caller(engine, Some(0)), true, Some("uid:1000")),
            Verdict::Allowed,
            "root is not refused by a uid record"
        );
        assert_eq!(
            judge(&caller(engine, Some(1001)), false, Some("uid:1000")),
            Verdict::NotTheEngine
        );
    }

    #[test]
    fn this_process_describes_itself() {
        let me = describe(std::process::id()).expect("describe self");
        assert_eq!(me.pid, std::process::id());
        assert!(me.sid.is_some());
        assert_eq!(me.integrity, Some(super::super::integrity::MEDIUM));
    }

    #[test]
    fn status_uid_is_the_effective_field() {
        assert_eq!(parse_status_uid("Name:\tx\nUid:\t1000\t0\t0\t0\n"), Some(0));
        assert_eq!(parse_status_uid("no uid here"), None);
    }
}
