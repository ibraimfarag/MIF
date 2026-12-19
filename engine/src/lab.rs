//! Developer Lab: Windows Sandbox detonation for developers.
//!
//! Honest by construction: availability is the presence of
//! `WindowsSandbox.exe` itself, never a guess from the edition name.
//! When it is absent the UI says so and nothing pretends to run.
//! The generated `.wsb` disables networking, clipboard and printers,
//! maps the sample's folder read-only, and (for a file) starts it
//! inside the sandbox only. A Markdown report with the SHA-256 is
//! written beside the config so the run is auditable afterwards.

use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};

pub fn sandbox_exe() -> PathBuf {
    let root = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    Path::new(&root).join("System32").join("WindowsSandbox.exe")
}

pub fn status() -> Value {
    let exe = sandbox_exe();
    json!({
        // Windows Sandbox is a Windows feature; on unix this is
        // always false and `open` refuses naming that.
        "available": cfg!(windows) && exe.exists(),
        "sandbox_exe": exe.to_string_lossy(),
        "network": "disabled",
        "mapped_read_only": true,
    })
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

pub fn wsb_config(host_folder: &Path, run_file: Option<&str>) -> String {
    let folder = xml_escape(&host_folder.to_string_lossy());
    let logon = match run_file {
        Some(name) => format!(
            "<LogonCommand><Command>cmd /c start \"\" \"C:\\Users\\WDAGUtilityAccount\\Desktop\\Lab\\{}\"</Command></LogonCommand>",
            xml_escape(name)
        ),
        None => "<LogonCommand><Command>explorer.exe C:\\Users\\WDAGUtilityAccount\\Desktop\\Lab</Command></LogonCommand>".into(),
    };
    format!(
        "<Configuration>\n  <Networking>Disable</Networking>\n  <ClipboardRedirection>Disable</ClipboardRedirection>\n  <PrinterRedirection>Disable</PrinterRedirection>\n  <VGpu>Disable</VGpu>\n  <ProtectedClient>Enable</ProtectedClient>\n  <MemoryInMB>4096</MemoryInMB>\n  <MappedFolders><MappedFolder><HostFolder>{folder}</HostFolder><SandboxFolder>C:\\Users\\WDAGUtilityAccount\\Desktop\\Lab</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder></MappedFolders>\n  {logon}\n</Configuration>\n"
    )
}

fn lab_dir() -> Result<PathBuf> {
    let base = std::env::var("LOCALAPPDATA").context("LOCALAPPDATA is not set")?;
    let dir = Path::new(&base).join("MICS").join("lab");
    std::fs::create_dir_all(&dir)?;
    Ok(dir)
}

/// Open `path` (file or folder) in Windows Sandbox, network off.
/// Returns the config and report paths. Refuses when Sandbox is absent.
pub fn open(path: &str) -> Result<Value> {
    let exe = sandbox_exe();
    if !exe.exists() {
        bail!("Windows Sandbox is not available on this machine ({} not found). Enable the Windows Sandbox optional feature on Windows Pro/Enterprise/Education, or use a virtual machine.", exe.display());
    }
    let target = Path::new(path);
    if !target.exists() {
        bail!("path does not exist: {path}");
    }
    let (folder, run_file, hash) = if target.is_file() {
        let parent = target.parent().context("file has no parent folder")?;
        let name = target
            .file_name()
            .context("file has no name")?
            .to_string_lossy()
            .into_owned();
        let data = std::fs::read(target).with_context(|| format!("reading {path}"))?;
        (parent.to_path_buf(), Some(name), Some(hex::encode(Sha256::digest(&data))))
    } else {
        (target.to_path_buf(), None, None)
    };
    let dir = lab_dir()?;
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let config_path = dir.join(format!("lab-{stamp}.wsb"));
    std::fs::write(&config_path, wsb_config(&folder, run_file.as_deref()))?;
    let report_path = dir.join(format!("lab-{stamp}.md"));
    let report = format!(
        "# MICS Developer Lab report\n\n- Target: `{path}`\n- SHA-256: `{}`\n- Sandbox config: `{}`\n- Networking: disabled\n- Mapped folder: `{}` (read-only)\n- Copyright: (c) 2026 KullWorks\n",
        hash.as_deref().unwrap_or("folder target"),
        config_path.display(),
        folder.display()
    );
    std::fs::write(&report_path, report)?;
    std::process::Command::new(&exe).arg(&config_path).spawn().context("starting Windows Sandbox")?;
    Ok(json!({
        "status": "started",
        "config": config_path.to_string_lossy(),
        "report": report_path.to_string_lossy(),
        "sha256": hash,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_disables_network_and_maps_read_only() {
        let cfg = wsb_config(Path::new(r"C:\Samples"), Some("a&b.exe"));
        assert!(cfg.contains("<Networking>Disable</Networking>"));
        assert!(cfg.contains("<ReadOnly>true</ReadOnly>"));
        assert!(cfg.contains("a&amp;b.exe"));
    }
}
