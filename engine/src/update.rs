//! Self-update apply: download the release ZIP, verify SHA256, then stage it
//! under %PROGRAMDATA%\MICS\update. Applying replaces the engine + app binaries
//! via the rename trick (current exe -> .old) and relaunches the UI.
//!
//! The manifest shape is the section-6 contract:
//! {version, arch, flavor, url, sha256, size, notes_en, notes_ar}
//!
//! `arch`/`flavor` are part of the contract, not decoration: one signed feed
//! must never offer the modern x64 portable zip to an ARM64 install, a 32-bit
//! legacy install, or a Windows 7 legacy install (the Flutter UI in that zip
//! cannot run there, and replacing the engine with another architecture
//! bricks the copy). A manifest that does not name this build's arch and
//! flavor is refused, including an old manifest that names neither.
//!
//! The manifest is only read after the detached signature published beside it
//! verifies against the certificate that signed this engine (D-047,
//! `docs/THREAT-MODEL.md` F-3). The `sha256` field catches a transfer that went
//! wrong; the signature is the part that says the feed is ours to trust.

use anyhow::{bail, Context, Result};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::path::PathBuf;

use crate::platform::process::ToolCall;
use crate::platform::signature::{
    require_signed_by_pin, update_pin, verify_detached, Pin, VerifiedSigner,
};
use crate::sync::SyncManager;

/// How long the staged archive may take to unpack. A ~24 MB zip takes seconds; a
/// PowerShell that never returns must not hold the update request open.
const UPDATE_EXTRACT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(300);

/// The `Expand-Archive` call, with its deadline. Zipping and unzipping through
/// PowerShell is the engine's supported path because the alternative is a zip
/// dependency in the shipped binary; the deadline is what makes shelling out
/// safe.
pub(crate) fn extract_call(zip_path: &str, out_dir: &str) -> ToolCall {
    ToolCall::new(
        "powershell Expand-Archive (update: extract)",
        "powershell",
        UPDATE_EXTRACT_TIMEOUT,
    )
    .args(["-NoProfile", "-Command"])
    .arg(format!(
        // Single quotes inside a PowerShell single-quoted string are escaped
        // by doubling them; a staging path under a profile like O'Brien
        // must not break (or bend) the command.
        "Expand-Archive -Path '{}' -DestinationPath '{}' -Force",
        zip_path.replace('\'', "''"),
        out_dir.replace('\'', "''")
    ))
}

fn staging_dir() -> PathBuf {
    crate::settings::Settings::base_dir().join("update")
}

/// The architecture name this build publishes and accepts in a manifest.
/// `cfg!(target_arch)` is the engine's own architecture, which is the one
/// the replacement binaries must match.
pub(crate) fn build_arch() -> &'static str {
    if cfg!(target_arch = "aarch64") {
        "arm64"
    } else if cfg!(target_arch = "x86") {
        "x86"
    } else {
        "x64"
    }
}

/// Which product shape this engine belongs to. The legacy (Windows 7)
/// engine is the same crate built for a win7 target, which `cfg` cannot
/// tell apart from a modern Windows build, so `scripts/make-legacy.ps1`
/// stamps it at compile time. Anything unstamped is the modern build.
pub(crate) fn build_flavor() -> &'static str {
    match option_env!("MICS_BUILD_FLAVOR") {
        Some("legacy") => "legacy",
        _ => "modern",
    }
}

/// The feed file this build reads by default. Modern x64 keeps the
/// historic `update.json`; every other target gets its own file, so a
/// release can publish all of them side by side and no install is ever
/// offered another target's archive in the first place.
pub(crate) fn feed_file_name() -> String {
    match (build_flavor(), build_arch()) {
        ("modern", "x64") => "update.json".to_string(),
        ("legacy", arch) => format!("update-legacy-{arch}.json"),
        (_, arch) => format!("update-{arch}.json"),
    }
}

/// Refuse a manifest built for another architecture or product shape.
/// Pure so the refusal matrix is unit-tested, not discovered by a user
/// whose install was just overwritten with binaries it cannot run.
fn check_manifest_target(manifest: &serde_json::Value) -> Result<()> {
    let arch = manifest["arch"].as_str().unwrap_or_default();
    if arch != build_arch() {
        bail!(
            "the update feed offers a {arch:?} build and this is a {} build - refusing it;              download the {} package from the release page instead",
            build_arch(),
            build_arch()
        );
    }
    let flavor = manifest["flavor"].as_str().unwrap_or_default();
    if flavor != build_flavor() {
        bail!(
            "the update feed offers the {flavor:?} product and this is the {} product -              refusing it; the {} package is a separate download on the release page",
            build_flavor(),
            build_flavor()
        );
    }
    Ok(())
}

/// The COFF machine type a replacement PE must carry for this build.
fn expected_machine() -> u16 {
    if cfg!(target_arch = "aarch64") {
        0xAA64
    } else if cfg!(target_arch = "x86") {
        0x014C
    } else {
        0x8664
    }
}

/// Read a PE's machine type, refusing anything that is not a PE at all.
/// The manifest check above trusts the feed's label; this checks the bytes
/// that are about to replace the running binaries.
fn pe_machine(path: &std::path::Path) -> Result<u16> {
    let bytes = std::fs::read(path).with_context(|| format!("read {}", path.display()))?;
    if bytes.len() < 0x40 || &bytes[0..2] != b"MZ" {
        bail!("{} is not a PE executable", path.display());
    }
    let pe = u32::from_le_bytes([bytes[0x3C], bytes[0x3D], bytes[0x3E], bytes[0x3F]]) as usize;
    if pe + 6 > bytes.len() || &bytes[pe..pe + 4] != b"PE\0\0" {
        bail!("{} has no PE header", path.display());
    }
    Ok(u16::from_le_bytes([bytes[pe + 4], bytes[pe + 5]]))
}

/// True when this engine runs from an MSIX package (its files live under
/// `WindowsApps`, owned and replaced by the package manager). Self-update
/// must never overwrite a packaged install: the Store owns that copy's
/// lifecycle, and writing into it either fails on ACLs or breaks the
/// package's integrity for the next Store update.
fn is_packaged_path(path: &std::path::Path) -> bool {
    // Split on both separators: a Windows path is one component on Unix,
    // where backslash is not a separator (the Linux CI leg caught this).
    path.to_string_lossy()
        .split(['\\', '/'])
        .any(|part| part.eq_ignore_ascii_case("WindowsApps"))
}

fn refuse_if_packaged() -> Result<()> {
    if let Ok(exe) = std::env::current_exe()
        && is_packaged_path(&exe)
    {
        bail!(
            "this copy was installed as an MSIX package, so it updates through the                  Microsoft Store, not by replacing its own files"
        );
    }
    Ok(())
}

/// Downloads the manifest and returns its parsed fields (update.check).
///
/// The URL is `Settings::update_url()`: the user's own when they typed one, and
/// otherwise the channel's compiled-in default (D-046). `manifest_url` is echoed
/// back so the screen that asked can show which feed answered — an update answer
/// has to be checkable by the person reading it, not just plausible.
#[allow(unreachable_code)] // unix refusal above the Windows feed
pub async fn check() -> Result<serde_json::Value> {
    // No update channel exists for unix yet (signed package first,
    // PLATFORM-PARITY.md §3 blocker 7); refusing here keeps a Windows
    // feed from ever being offered to a unix engine.
    #[cfg(unix)]
    bail!(
        "self-update is not available on this platform yet; update through          the package you installed from"
    );
    refuse_if_packaged()?;
    let url = crate::settings::current().update_url();
    if crate::settings::update_checks_disabled(&url) {
        return Ok(json!({"status": "disabled",
            "detail": "update checks are switched off (MICS_UPDATE_MANIFEST_URL=off)"}));
    }
    let sm = SyncManager::new()?;
    // The bytes first, and the signature over exactly those bytes, before anything
    // parses them: a manifest that is not signed by the key this engine pins is
    // refused whatever its fields say (D-047).
    let raw = sm.fetch_bytes(&url, "the update manifest").await?;
    let verified = verify_manifest(&sm, &url, &raw).await?;
    let manifest: serde_json::Value =
        serde_json::from_slice(&raw).with_context(|| format!("{url} is not manifest json"))?;
    check_manifest_target(&manifest)?;
    let current = env!("CARGO_PKG_VERSION");
    let latest = manifest["version"].as_str().unwrap_or(current);
    // The download URL is part of the signed manifest, but a signed manifest
    // pointing at cleartext or a non-http scheme is still refused: the
    // signature proves who published it, not that the transport is safe.
    if let Some(download_url) = manifest["url"].as_str() {
        crate::settings::check_url("update download url", download_url)?;
    }
    Ok(json!({
        // Strictly greater, never merely different: a replayed old signed
        // manifest must not roll the install back to a vulnerable build.
        "status": if is_newer(latest, current) { "available" } else { "up_to_date" },
        "current": current,
        "latest": latest,
        "arch": build_arch(),
        "flavor": build_flavor(),
        "manifest_url": url,
        "download_url": manifest["url"].as_str(),
        "sha256": manifest["sha256"].as_str(),
        "notes_en": manifest["notes_en"].as_str(),
        "notes_ar": manifest["notes_ar"].as_str(),
        // Who signed the feed, and whether that was checked against a pin. The
        // screen prints the same fields it already prints; a probe reads them to
        // tell "verified against the pin" from "verified by name only".
        "signature": "verified",
        "signer": verified.signer.name,
        "signer_thumbprint": verified.signer.thumbprint,
        "pinned": verified.pinned,
    }))
}

/// The detached signature a feed publishes beside its manifest (D-047).
///
/// `<manifest>.sig`, the way a checksum names the file it describes, so the
/// manifest format does not change and a feed that publishes `update.json` says
/// nothing about its own signature. A query string or a fragment stays where it
/// is, so a feed served as `.../update.json?channel=beta` is described as
/// `.../update.json.sig?channel=beta` rather than guessed at.
pub fn signature_url(manifest_url: &str) -> String {
    let cut = manifest_url.find(['?', '#']).unwrap_or(manifest_url.len());
    format!("{}.sig{}", &manifest_url[..cut], &manifest_url[cut..])
}

/// A manifest whose signature verified, and the pin it was judged by.
struct Verified {
    signer: VerifiedSigner,
    /// True when the signer's thumbprint was compared against a pin this engine
    /// has; false when the engine carries no certificate of its own and only the
    /// release name could be checked.
    pinned: bool,
}

/// Fetches the signature beside `manifest_url` and verifies it over `raw`.
///
/// The pin is [`update_pin`]: the environment's test hook, or the certificate over
/// this executable, or — for a build with neither — the release name. A build with
/// no pin of its own still verifies the signature and still has to recognise that
/// name; an update feed that cannot be checked is refused with that reason, not read
/// anyway.
async fn verify_manifest(sm: &SyncManager, manifest_url: &str, raw: &[u8]) -> Result<Verified> {
    let sig_url = signature_url(manifest_url);
    let signature = sm
        .fetch_bytes(&sig_url, "the update manifest signature")
        .await
        .with_context(|| {
            format!(
                "the feed at {manifest_url} publishes no signature at {sig_url}: \
                 refusing an update manifest nothing signed"
            )
        })?;
    let signer = verify_detached(raw, &signature)
        .with_context(|| format!("the manifest at {manifest_url} was refused"))?;
    let pinned = judge(&update_pin()?, &signer, manifest_url)?;
    Ok(Verified { signer, pinned })
}

/// Whether a verified signer is the one this engine trusts, and which pin decided
/// it: `Ok(true)` when the thumbprint was compared, `Ok(false)` when this engine
/// has no certificate of its own and the release name had to stand in.
///
/// Pure on purpose: the refusals below are the whole policy of F-3's feed half,
/// and they are checked in unit tests rather than only against a live feed.
fn judge(pin: &Pin, signer: &VerifiedSigner, manifest_url: &str) -> Result<bool> {
    if pin.accepts(signer.name.as_deref(), Some(&signer.thumbprint)) {
        return Ok(matches!(pin, Pin::Thumbprint(_) | Pin::Thumbprints(_)));
    }
    match pin {
        // The stable token is what the UI maps to a friendly, localised
        // explanation; the detail after it stays for logs and probes.
        Pin::Thumbprint(_) | Pin::Thumbprints(_) => bail!(
            "[update-signer-untrusted] the manifest at {manifest_url} was refused: it is signed by {}, and this engine pins {}",
            describe(signer),
            pin.describe()
        ),
        Pin::Name(cn) => bail!(
            "the manifest at {manifest_url} was refused: it is signed by {}, and this engine \
             carries no signature of its own to pin, so the signer must be {cn}",
            describe(signer)
        ),
    }
}

/// A signer as a refusal has to name it: the name a person can read first, then
/// the thumbprint, so two certificates that share a subject stay tellable apart.
fn describe(signer: &VerifiedSigner) -> String {
    match signer.name.as_deref() {
        Some(name) => format!("{name:?} (thumbprint {})", signer.thumbprint),
        None => format!("a certificate with thumbprint {}", signer.thumbprint),
    }
}

/// `latest` is a strictly newer release than `current`, compared as numeric
/// version components. An unparsable version is never newer.
fn is_newer(latest: &str, current: &str) -> bool {
    fn parts(v: &str) -> Option<Vec<u64>> {
        v.trim()
            .trim_start_matches('v')
            .split(['.', '-', '+'])
            .take(3)
            .map(|p| p.parse::<u64>().ok())
            .collect()
    }
    match (parts(latest), parts(current)) {
        (Some(l), Some(c)) => l > c,
        _ => false,
    }
}

/// Downloads + verifies + stages the update. Returns the staged path.
pub async fn download_and_verify() -> Result<PathBuf> {
    let info = check().await?;
    if info["status"] != "available" {
        bail!("no update available");
    }
    let url = info["download_url"]
        .as_str()
        .context("manifest missing url")?;
    let expected = info["sha256"]
        .as_str()
        .context("manifest missing sha256")?
        .to_lowercase();

    let sm = SyncManager::new()?;
    let bytes = sm.download(url).await?;
    let actual = hex::encode(Sha256::digest(&bytes));
    if actual != expected {
        bail!("SHA256 mismatch: expected {expected}, got {actual}");
    }

    let dir = staging_dir();
    std::fs::create_dir_all(&dir)?;
    let dest = dir.join("update.zip");
    std::fs::write(&dest, &bytes).context("stage update.zip")?;
    // The record apply() trusts: exactly the version and hash this verified
    // download produced. A zip that merely sits in the staging folder, or
    // one swapped after staging, has no matching record and is refused.
    let record = json!({
        "version": info["latest"].as_str().unwrap_or_default(),
        "sha256": actual,
        "arch": build_arch(),
        "flavor": build_flavor(),
    });
    std::fs::write(
        dir.join("staged.json"),
        serde_json::to_vec(&record).context("encode staged record")?,
    )
    .context("stage update record")?;
    Ok(dest)
}

/// Applies a staged update: extracts over the app dir with the rename trick
/// for the two running binaries, then relaunches the UI. Best-effort on files
/// the extractor can't replace (they keep the .old rename).
#[allow(unreachable_code)]
pub fn apply() -> Result<String> {
    #[cfg(unix)]
    bail!(
        "self-update is not available on this platform yet; update through          the package you installed from"
    );
    refuse_if_packaged()?;
    // Only the archive download_and_verify staged, with its record intact:
    // a caller-supplied path would let any pipe client point apply at an
    // arbitrary zip, and the two-binary signature check below would not
    // have covered the DLLs copied beside them.
    let staged_zip = staging_dir().join("update.zip");
    let record_raw = std::fs::read(staging_dir().join("staged.json"))
        .context("no verified update is staged - run update.download first")?;
    let record: serde_json::Value =
        serde_json::from_slice(&record_raw).context("staged update record is unreadable")?;
    let version = record["version"].as_str().unwrap_or_default();
    if !is_newer(version, env!("CARGO_PKG_VERSION")) {
        bail!("staged update {version} is not newer than the running build - refusing a downgrade");
    }
    let staged_bytes = std::fs::read(&staged_zip).context("read staged update")?;
    let staged_hash = hex::encode(Sha256::digest(&staged_bytes));
    if record["arch"].as_str() != Some(build_arch())
        || record["flavor"].as_str() != Some(build_flavor())
    {
        bail!("staged update was downloaded for a different architecture or product shape - refusing it");
    }
    if record["sha256"].as_str() != Some(staged_hash.as_str()) {
        bail!("staged update does not match the verified download record - refusing it");
    }
    let staged_zip = &staged_zip;
    let app_exe = std::env::current_exe().context("resolve engine exe")?;
    let engine_dir = app_exe.parent().context("engine dir")?;
    let app_dir = engine_dir.join("mics_app.exe");
    let target_dir = if app_dir.exists() {
        engine_dir.to_path_buf()
    } else {
        // UI lives next to the engine in the packaged layout; in dev the app
        // is elsewhere — extract next to the engine and let the user move it.
        engine_dir.to_path_buf()
    };

    let extract_dir = staging_dir().join("extracted");
    let _ = std::fs::remove_dir_all(&extract_dir);
    std::fs::create_dir_all(&extract_dir)?;

    let zip_path = staged_zip.to_string_lossy().replace('\\', "/");
    let out_dir = extract_dir.to_string_lossy().replace('\\', "/");
    let extracted = extract_call(&zip_path, &out_dir)
        .run()
        .context("extract update")?;
    if !extracted.success {
        bail!("extract failed: {}", extracted.text.trim());
    }

    // The zip root may be MICS-portable/ or flat — find mics-engine.exe.
    let src_root = find_root(&extract_dir).context("update zip missing mics-engine.exe")?;

    // F-3: the extracted binaries must be signed by the certificate this engine
    // pins *and* pass Windows' own chain check before they may replace the running
    // ones. The manifest's SHA-256 only proves the archive is the one the manifest
    // described; this proves who produced the binaries inside. The pin is the same
    // one the manifest's signature was judged by (D-051): with a real certificate in
    // use the *thumbprint* is what is compared, because the release name can no
    // longer be `MI CS Code Signing` at all.
    let pin = update_pin()?;
    // Every executable in the tree, not only the two named binaries: a
    // genuine old engine beside a planted DLL was the hole. Scripts and
    // installers have no place in a portable update at all.
    fn verify_tree(dir: &std::path::Path, pin: &Pin) -> Result<()> {
        for entry in std::fs::read_dir(dir)? {
            let entry = entry?;
            let path = entry.path();
            if entry.file_type().map(|t| t.is_symlink()).unwrap_or(false) {
                bail!(
                    "update payload refused: {} is a link, not a file this package owns",
                    path.display()
                );
            }
            if path.is_dir() {
                verify_tree(&path, pin)?;
                continue;
            }
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or_default()
                .to_ascii_lowercase();
            match ext.as_str() {
                "exe" | "dll" => {
                    let machine = pe_machine(&path)?;
                    if machine != expected_machine() {
                        bail!(
                            "update payload refused: {} is machine 0x{machine:04X},                              this {} build needs 0x{:04X}",
                            path.display(),
                            build_arch(),
                            expected_machine()
                        );
                    }
                    require_signed_by_pin(&path, pin).with_context(|| {
                        format!("update payload refused: {}", path.display())
                    })?
                }
                "bat" | "cmd" | "ps1" | "psm1" | "msi" | "msix" | "com" | "scr" | "vbs"
                | "js" | "jse" | "wsf" | "wsh" | "hta" | "lnk" | "url" | "reg" | "inf"
                | "sys" | "ocx" | "cpl" => {
                    bail!("update payload refused: {} is not a portable-update file", path.display())
                }
                _ => {}
            }
        }
        Ok(())
    }
    verify_tree(&src_root, &pin)?;

    // Copy everything over, renaming locked binaries to .old first.
    copy_over(&src_root, &target_dir)?;

    // Relaunch the UI.
    let ui = target_dir.join("mics_app.exe");
    if ui.exists() {
        let _ = std::process::Command::new(&ui).spawn();
    }
    Ok(format!("applied to {}", target_dir.display()))
}

fn find_root(dir: &PathBuf) -> Option<PathBuf> {
    if dir.join("mics-engine.exe").exists() {
        return Some(dir.clone());
    }
    for sub in std::fs::read_dir(dir).ok()?.flatten() {
        if sub.path().is_dir()
            && let Some(found) = find_root(&sub.path()) {
                return Some(found);
            }
    }
    None
}

fn copy_over(src: &PathBuf, dst: &PathBuf) -> Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let from = entry.path();
        let to = dst.join(entry.file_name());
        if from.is_dir() {
            copy_over(&from, &to)?;
            continue;
        }
        if to.exists() {
            // Rename trick: a running exe can be renamed but not deleted.
            // The backup name keeps the whole file name (`a.dll.old`, not
            // `a.old`): `with_extension` made `mics_app.exe` and a sibling
            // `mics_app.dll` fight over one backup. A file that cannot be
            // renamed is a failed update, not a silent partial one - the
            // caller must not report success over a mixed-version install.
            let mut old_name = entry.file_name();
            old_name.push(".old");
            let old = dst.join(old_name);
            let _ = std::fs::remove_file(&old);
            std::fs::rename(&to, &old).with_context(|| {
                format!(
                    "could not move the running {} aside - close MICS and apply the update again",
                    to.display()
                )
            })?;
        }
        std::fs::copy(&from, &to).with_context(|| format!("copy {}", to.display()))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::signature::EXPECTED_SIGNER_CN;

    fn signer(name: &str, thumbprint: &str) -> VerifiedSigner {
        VerifiedSigner {
            name: Some(name.to_string()),
            thumbprint: thumbprint.to_string(),
        }
    }

    const OURS: &str = "abcdef0123456789abcdef0123456789abcdef01";

    #[test]
    fn only_a_strictly_newer_version_is_an_update() {
        assert!(is_newer("0.2.1", "0.2.0"));
        assert!(is_newer("0.3.0", "0.2.9"));
        assert!(is_newer("1.0.0", "0.9.9"));
        assert!(!is_newer("0.2.0", "0.2.0"));
        assert!(!is_newer("0.1.7", "0.2.0"));
        assert!(!is_newer("garbage", "0.2.0"));
        assert!(!is_newer("", "0.2.0"));
    }

    #[test]
    fn a_manifest_for_another_arch_or_flavor_is_refused() {
        let ours = json!({"arch": build_arch(), "flavor": build_flavor()});
        assert!(check_manifest_target(&ours).is_ok());
        for bad in [
            json!({"arch": "sparc", "flavor": build_flavor()}),
            json!({"arch": build_arch(), "flavor": "other"}),
            json!({}),
            json!({"version": "9.9.9"}),
        ] {
            assert!(
                check_manifest_target(&bad).is_err(),
                "must refuse {bad}"
            );
        }
    }

    #[test]
    fn a_packaged_install_is_recognised_by_its_path() {
        assert!(is_packaged_path(std::path::Path::new(
            r"C:\Program Files\WindowsApps\MICS.Desktop_0.2.0.0_x64__abc\mics-engine.exe"
        )));
        assert!(!is_packaged_path(std::path::Path::new(
            r"C:\Program Files\MICS\mics-engine.exe"
        )));
    }

    #[test]
    fn the_signature_sits_where_the_manifest_does() {
        // Plain, with a query, with a fragment, and with both: the signature is
        // the manifest's own name plus `.sig`, so a feed cannot ask for one file
        // and sign another (D-047).
        assert_eq!(
            signature_url("https://host/u/update.json"),
            "https://host/u/update.json.sig"
        );
        assert_eq!(
            signature_url("http://127.0.0.1:9/good.json?x=1"),
            "http://127.0.0.1:9/good.json.sig?x=1"
        );
        assert_eq!(
            signature_url("https://host/update.json#top"),
            "https://host/update.json.sig#top"
        );
        assert_eq!(
            signature_url("https://host/update.json?a=1#b"),
            "https://host/update.json.sig?a=1#b"
        );
    }

    #[test]
    fn a_manifest_is_judged_by_the_thumbprint_pin() {
        // The pin decides, and a signature by another key is refused with both
        // thumbprints named so the refusal can be checked.
        let ours = signer(EXPECTED_SIGNER_CN, OURS);
        let pin = Pin::Thumbprint(OURS.to_string());
        assert!(
            judge(&pin, &ours, "u").unwrap(),
            "the pinned certificate must be accepted"
        );

        let other = signer(EXPECTED_SIGNER_CN, &"b".repeat(40));
        let refused = judge(&pin, &other, "https://host/u.json")
            .expect_err("a signature by another key must be refused");
        let message = format!("{refused:#}");
        assert!(message.contains(OURS), "names the pin: {message}");
        assert!(message.contains(&"b".repeat(40)), "names the signer: {message}");
    }

    #[test]
    fn the_right_release_name_does_not_save_the_wrong_thumbprint() {
        // D-016's residual, now refused: a certificate that a CA issued with the
        // release CN in it is not the certificate this engine pins. The name is
        // identical, so only the thumbprint can tell them apart — which is the
        // whole reason decision (c) moved the pin (D-051).
        let impostor = signer(EXPECTED_SIGNER_CN, &"e".repeat(40));
        let refused = judge(
            &Pin::Thumbprint(OURS.to_string()),
            &impostor,
            "https://host/u.json",
        )
        .expect_err("the same CN from another key is not the pinned certificate");
        let message = format!("{refused:#}");
        assert!(
            message.contains(EXPECTED_SIGNER_CN) && message.contains(OURS),
            "the refusal names the name it did not accept and the pin it wanted: {message}"
        );
    }

    #[test]
    fn a_development_engine_falls_back_to_the_name_and_says_so() {
        // No pin: a dev engine has no signature of its own. The name still has to
        // be the release name, and the answer reports the weaker check as weaker.
        let pin = Pin::Name(EXPECTED_SIGNER_CN);
        let ours = signer(EXPECTED_SIGNER_CN, OURS);
        assert!(
            !judge(&pin, &ours, "u").unwrap(),
            "a name-only check must report itself as the weaker one"
        );

        let impostor = signer("Some Other Signer", &"c".repeat(40));
        let refused = judge(&pin, &impostor, "https://host/u.json")
            .expect_err("a different name must be refused when there is no pin");
        let message = format!("{refused:#}");
        assert!(
            message.contains("Some Other Signer") && message.contains(EXPECTED_SIGNER_CN),
            "the refusal names both the signer and the expected name: {message}"
        );

        // A certificate with no readable name is never ours.
        let nameless = VerifiedSigner {
            name: None,
            thumbprint: "d".repeat(40),
        };
        assert!(judge(&pin, &nameless, "u").is_err());
    }
}
