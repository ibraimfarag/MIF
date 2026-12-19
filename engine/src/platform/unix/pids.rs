//! The pids that exist right now: `/proc` on Linux, `sysinfo` elsewhere
//! (macOS has no `/proc`). The guard's cheap pass — the expensive reads
//! happen only for pids that are new since the previous tick.

use anyhow::Result;

/// Every pid the OS currently knows about.
pub fn list_pids() -> Result<Vec<u32>> {
    #[cfg(target_os = "linux")]
    {
        let mut pids = Vec::new();
        for entry in std::fs::read_dir("/proc")? {
            let entry = entry?;
            if let Ok(pid) = entry.file_name().to_string_lossy().parse::<u32>() {
                pids.push(pid);
            }
        }
        if !pids.is_empty() {
            return Ok(pids);
        }
    }
    let mut system = sysinfo::System::new();
    system.refresh_processes_specifics(
        sysinfo::ProcessesToUpdate::All,
        true,
        sysinfo::ProcessRefreshKind::nothing(),
    );
    Ok(system.processes().keys().map(|pid| pid.as_u32()).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_process_is_in_the_list() {
        let pids = list_pids().expect("enumerate processes");
        assert!(pids.contains(&std::process::id()));
    }
}
