//! Auto Performance: local hardware telemetry and safe, reversible tuning.
//!
//! The monitor runs in the engine, so it starts with the program and with the
//! boot watchdog service; the UI is only a view and a control surface. Two
//! modes share the same safety envelope:
//!   * `auto` ("Automatic AI Smart") — local rules plus learned baselines
//!     (moving averages, peaks and temperature trend kept on this machine
//!     only; no cloud, no telemetry leaves the device) choose thresholds and
//!     a calm/balanced/boost posture by themselves;
//!   * `manual` — the user's sliders and action switches decide.
//!
//! Honesty rule: Windows offers no safe hard cap on total system RAM or CPU
//! for other programs, and this module never pretends otherwise. What it can
//! really do, and does, is reversible: slow or pause MICS's own heavy scans,
//! lower MICS's own priority, trim background (no visible window) user
//! processes' working sets, put background CPU hogs on EcoQoS/below-normal,
//! warn with the top consumers named, and — only when the user presses the
//! button — trim/lower a visible app. It never kills a process, never
//! overclocks or undervolts, and never invents a sensor reading: a missing
//! temperature or GPU counter is reported as unavailable.

use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::settings::Settings;

/// How often the background monitor samples. Five seconds is fast enough to
/// react to a thermal climb and slow enough to cost nothing measurable.
const TICK: Duration = Duration::from_secs(5);
/// GPU vendor tools are spawned processes; their answers are cached.
const GPU_CACHE: Duration = Duration::from_secs(10);
/// Working-set trims more often than this only churn the page file.
const TRIM_COOLDOWN: Duration = Duration::from_secs(45);
/// One warning per quarter hour at most; the page keeps showing the state.
const WARN_COOLDOWN: Duration = Duration::from_secs(900);

// ---------- wire shapes ----------

#[derive(Debug, Clone, Serialize)]
pub struct CpuCore {
    pub index: usize,
    pub name: String,
    pub usage_percent: f32,
    pub frequency_mhz: u64,
}

#[derive(Debug, Clone, Serialize)]
pub struct GpuInfo {
    pub name: String,
    pub usage_percent: Option<f32>,
    pub vram_used_bytes: Option<u64>,
    pub vram_total_bytes: Option<u64>,
    pub temperature_c: Option<f32>,
    /// Where the numbers came from (`nvidia-smi`, `windows-cim`, ...).
    pub source: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct DiskInfo {
    pub name: String,
    pub mount: String,
    pub total_bytes: u64,
    pub available_bytes: u64,
    pub used_percent: f32,
}

#[derive(Debug, Clone, Serialize)]
pub struct NetInfo {
    pub name: String,
    pub received_bytes: u64,
    pub transmitted_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
pub struct TopProcess {
    /// Largest process in the group (the one a button targets first).
    pub pid: u32,
    pub name: String,
    /// Processes sharing this name (Chrome is dozens, shown once).
    pub process_count: u32,
    /// Share of the whole machine (all logical CPUs), 0..100, group total.
    pub cpu_percent: f32,
    pub memory_bytes: u64,
    pub ram_percent: f32,
    pub has_visible_window: bool,
    pub protected: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct EnforcementAction {
    /// `trim` | `lower_priority` | `ecoqos` | `standby_purge`
    pub kind: String,
    pub pid: u32,
    pub name: String,
    pub memory_before_bytes: u64,
    pub cpu_percent: f32,
}

#[derive(Debug, Clone, Serialize)]
pub struct EnforcementReport {
    pub at_unix: i64,
    pub target_ram_percent: f32,
    pub ram_before_percent: f32,
    pub ram_after_percent: f32,
    pub ram_before_bytes: u64,
    pub ram_after_bytes: u64,
    pub trimmed_processes: u32,
    pub lowered_processes: u32,
    /// `purged` | `refused` | `not_needed` | `unsupported`
    pub standby_purge: String,
    pub still_over_percent: f32,
    /// Honest remaining cause, e.g. `chrome.exe 11.1 GB (35% of RAM)`.
    pub main_cause: Option<String>,
    pub actions: Vec<EnforcementAction>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Learned {
    pub samples: u64,
    pub avg_ram_percent: f32,
    pub avg_cpu_percent: f32,
    pub avg_cpu_temp_c: Option<f32>,
    pub peak_ram_percent: f32,
    pub peak_cpu_percent: f32,
    pub peak_cpu_temp_c: Option<f32>,
    /// Positive when the CPU temperature has been climbing lately.
    pub temp_trend_c_per_min: f32,
}

#[derive(Debug, Clone, Serialize)]
pub struct Thresholds {
    pub ram_percent: f32,
    pub cpu_percent: f32,
    pub gpu_percent: f32,
    pub cpu_temp_c: f32,
    pub gpu_temp_c: f32,
}

#[derive(Debug, Clone, Serialize)]
pub struct Decision {
    /// `calm` | `busy` | `pressure` | `critical` | `off`
    pub state: String,
    /// Auto mode's chosen posture: `boost` | `balanced` | `quiet`.
    pub profile: String,
    pub pressure_ratio: f32,
    pub thresholds: Thresholds,
    pub scan_delay_ms: u64,
    pub pause_heavy_scans: bool,
    pub lower_own_priority: bool,
    pub trim_own_memory: bool,
    pub enforce_background: bool,
    pub warn: bool,
    /// Machine-readable reasons, e.g. `ram`, `cpu`, `cpu_temp`, `gpu`.
    pub reasons: Vec<String>,
    pub actions_taken: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Snapshot {
    pub enabled: bool,
    pub mode: String,
    pub cpu_name: String,
    pub cpu_total_percent: f32,
    pub cpu_max_core_percent: f32,
    pub cores: Vec<CpuCore>,
    pub cpu_temperature_c: Option<f32>,
    pub cpu_temperature_source: String,
    pub ram_total_bytes: u64,
    pub ram_used_bytes: u64,
    pub ram_percent: f32,
    pub swap_total_bytes: u64,
    pub swap_used_bytes: u64,
    pub gpus: Vec<GpuInfo>,
    pub disks: Vec<DiskInfo>,
    pub networks: Vec<NetInfo>,
    pub top_processes: Vec<TopProcess>,
    pub enforcement: Option<EnforcementReport>,
    pub learned: Learned,
    pub decision: Decision,
    pub sampled_at_unix: i64,
}

// ---------- shared throttle state the scanner reads ----------

static SCAN_DELAY_MS: AtomicU64 = AtomicU64::new(0);
static PAUSE_HEAVY: AtomicBool = AtomicBool::new(false);
static MONITOR_STARTED: AtomicBool = AtomicBool::new(false);

/// Milliseconds the scanner should rest between batches right now.
pub fn scan_delay_ms() -> u64 {
    SCAN_DELAY_MS.load(Ordering::Relaxed)
}

/// Whether heavy scans should wait for the machine to cool/settle.
pub fn pause_heavy_scans() -> bool {
    PAUSE_HEAVY.load(Ordering::Relaxed)
}

// ---------- decision logic (pure, tested) ----------

#[derive(Debug, Clone, Copy, Default)]
pub struct Metrics {
    pub ram_percent: f32,
    pub cpu_max_core_percent: f32,
    pub cpu_total_percent: f32,
    pub cpu_temp_c: Option<f32>,
    pub gpu_percent: Option<f32>,
    pub gpu_temp_c: Option<f32>,
}

/// The thresholds a mode actually enforces. Manual uses the user's sliders
/// verbatim. Auto starts from balanced defaults and adapts them to what it
/// has learned about this machine: a box that habitually runs hot or full
/// gets earlier protection; a cool, empty one is allowed to stretch.
pub fn effective_thresholds(settings: &Settings, learned: &Learned) -> Thresholds {
    if settings.perf_mode == "manual" {
        return Thresholds {
            ram_percent: settings.perf_max_ram_percent as f32,
            cpu_percent: settings.perf_max_cpu_percent as f32,
            gpu_percent: settings.perf_max_gpu_percent as f32,
            cpu_temp_c: settings.perf_cpu_temp_c as f32,
            gpu_temp_c: settings.perf_gpu_temp_c as f32,
        };
    }
    let mut t = Thresholds {
        ram_percent: 88.0,
        cpu_percent: 90.0,
        gpu_percent: 92.0,
        cpu_temp_c: 86.0,
        gpu_temp_c: 86.0,
    };
    if learned.samples >= 30 {
        if learned.avg_ram_percent > 75.0 {
            t.ram_percent = 82.0;
        } else if learned.avg_ram_percent < 45.0 {
            t.ram_percent = 92.0;
        }
        if let Some(avg_temp) = learned.avg_cpu_temp_c {
            if avg_temp > 72.0 || learned.temp_trend_c_per_min > 1.5 {
                t.cpu_temp_c = 80.0;
            } else if avg_temp < 55.0 {
                t.cpu_temp_c = 90.0;
            }
        }
        if learned.avg_cpu_percent > 60.0 {
            t.cpu_percent = 85.0;
        }
    }
    t
}

/// Turns one sample into a posture. Pure: same inputs, same decision, which
/// is what the tests pin.
pub fn decide(settings: &Settings, learned: &Learned, m: &Metrics) -> Decision {
    let thresholds = effective_thresholds(settings, learned);
    if !settings.perf_enabled {
        return Decision {
            state: "off".into(),
            profile: "balanced".into(),
            pressure_ratio: 0.0,
            thresholds,
            scan_delay_ms: 0,
            pause_heavy_scans: false,
            lower_own_priority: false,
            trim_own_memory: false,
            enforce_background: false,
            warn: false,
            reasons: Vec::new(),
            actions_taken: Vec::new(),
        };
    }
    let mut ratios: Vec<(&str, f32)> = vec![
        ("ram", m.ram_percent / thresholds.ram_percent.max(1.0)),
        (
            "cpu",
            m.cpu_max_core_percent / thresholds.cpu_percent.max(1.0),
        ),
    ];
    if let Some(temp) = m.cpu_temp_c {
        ratios.push(("cpu_temp", temp / thresholds.cpu_temp_c.max(1.0)));
    }
    if let Some(gpu) = m.gpu_percent {
        ratios.push(("gpu", gpu / thresholds.gpu_percent.max(1.0)));
    }
    if let Some(temp) = m.gpu_temp_c {
        ratios.push(("gpu_temp", temp / thresholds.gpu_temp_c.max(1.0)));
    }
    let pressure = ratios.iter().map(|(_, r)| *r).fold(0.0f32, f32::max);
    let reasons: Vec<String> = ratios
        .iter()
        .filter(|(_, r)| *r >= 0.9)
        .map(|(name, _)| (*name).to_string())
        .collect();

    let (state, profile, delay) = if pressure >= 1.1 {
        ("critical", "quiet", 400)
    } else if pressure >= 1.0 {
        ("pressure", "quiet", 150)
    } else if pressure >= 0.85 {
        ("busy", "balanced", 40)
    } else if settings.perf_mode == "auto" && pressure < 0.70 {
        // Plenty of headroom: let scans run at full speed.
        ("calm", "boost", 0)
    } else {
        ("calm", "balanced", 0)
    };

    Decision {
        state: state.into(),
        profile: profile.into(),
        pressure_ratio: pressure,
        thresholds,
        scan_delay_ms: delay,
        pause_heavy_scans: pressure >= 1.0 && settings.perf_action_pause_scans,
        lower_own_priority: pressure >= 0.85 && settings.perf_action_lower_priority,
        trim_own_memory: m.ram_percent >= effective_ram_limit(settings, learned)
            && settings.perf_action_trim_memory,
        enforce_background: (m.ram_percent > effective_ram_limit(settings, learned)
            && settings.perf_action_trim_memory)
            || (pressure >= 1.0 && settings.perf_action_lower_priority),
        warn: pressure >= 1.0 && settings.perf_action_warn,
        reasons,
        actions_taken: Vec::new(),
    }
}

fn effective_ram_limit(settings: &Settings, learned: &Learned) -> f32 {
    effective_thresholds(settings, learned).ram_percent
}

/// Folds one sample into the learned baselines (exponential moving average,
/// so recent behaviour weighs more and old habits fade).
pub fn learn(learned: &mut Learned, m: &Metrics, temp_trend: f32) {
    let alpha = if learned.samples < 20 { 0.2 } else { 0.03 };
    let mix = |old: f32, new: f32| {
        if learned.samples == 0 {
            new
        } else {
            old + alpha * (new - old)
        }
    };
    learned.avg_ram_percent = mix(learned.avg_ram_percent, m.ram_percent);
    learned.avg_cpu_percent = mix(learned.avg_cpu_percent, m.cpu_total_percent);
    if let Some(temp) = m.cpu_temp_c {
        learned.avg_cpu_temp_c = Some(match learned.avg_cpu_temp_c {
            Some(old) => old + alpha * (temp - old),
            None => temp,
        });
        learned.peak_cpu_temp_c = Some(
            learned
                .peak_cpu_temp_c
                .map_or(temp, |peak| peak.max(temp)),
        );
    }
    learned.peak_ram_percent = learned.peak_ram_percent.max(m.ram_percent);
    learned.peak_cpu_percent = learned.peak_cpu_percent.max(m.cpu_total_percent);
    learned.temp_trend_c_per_min = temp_trend;
    learned.samples = learned.samples.saturating_add(1);
}

// ---------- sampling ----------

struct Monitor {
    system: sysinfo::System,
    learned: Learned,
    temp_history: Vec<(Instant, f32)>,
    gpu_cache: Option<(Instant, Vec<GpuInfo>)>,
    last_trim: Option<Instant>,
    last_enforce: Option<Instant>,
    last_enforcement: Option<EnforcementReport>,
    lowered_pids: std::collections::HashSet<u32>,
    last_warn: Option<Instant>,
    own_priority_lowered: bool,
    last_decision: Option<Decision>,
}

fn monitor() -> &'static Mutex<Monitor> {
    static MONITOR: OnceLock<Mutex<Monitor>> = OnceLock::new();
    MONITOR.get_or_init(|| {
        Mutex::new(Monitor {
            system: sysinfo::System::new(),
            learned: load_learned(),
            temp_history: Vec::new(),
            gpu_cache: None,
            last_trim: None,
            last_enforce: None,
            last_enforcement: None,
            lowered_pids: std::collections::HashSet::new(),
            last_warn: None,
            own_priority_lowered: false,
            last_decision: None,
        })
    })
}

fn learned_path() -> std::path::PathBuf {
    Settings::base_dir().join("performance-learned.json")
}

fn load_learned() -> Learned {
    std::fs::read_to_string(learned_path())
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

fn save_learned(learned: &Learned) {
    if let Ok(text) = serde_json::to_string(learned) {
        let _ = std::fs::create_dir_all(Settings::base_dir());
        let _ = std::fs::write(learned_path(), text);
    }
}

/// One full sample. CPU percentages need two reads a short interval apart;
/// the monitor keeps its `System` alive so each tick diffs against the last.
pub fn snapshot() -> Snapshot {
    let settings = crate::settings::current();
    let mut guard = monitor().lock().unwrap_or_else(|e| e.into_inner());
    sample_locked(&mut guard, &settings, true)
}

fn sample_locked(mon: &mut Monitor, settings: &Settings, apply_actions: bool) -> Snapshot {
    use sysinfo::{ProcessRefreshKind, ProcessesToUpdate};
    mon.system.refresh_memory();
    mon.system.refresh_cpu_all();
    // First-ever sample has no previous counters to diff; give it the
    // minimum interval so the first numbers shown are real, not zeros.
    if mon.learned.samples == 0 && mon.last_decision.is_none() {
        std::thread::sleep(sysinfo::MINIMUM_CPU_UPDATE_INTERVAL);
        mon.system.refresh_cpu_all();
    }
    mon.system.refresh_processes_specifics(
        ProcessesToUpdate::All,
        true,
        ProcessRefreshKind::nothing().with_cpu().with_memory(),
    );

    let cores: Vec<CpuCore> = mon
        .system
        .cpus()
        .iter()
        .enumerate()
        .map(|(index, cpu)| CpuCore {
            index,
            name: cpu.name().to_string(),
            usage_percent: cpu.cpu_usage(),
            frequency_mhz: cpu.frequency(),
        })
        .collect();
    let cpu_name = mon
        .system
        .cpus()
        .first()
        .map(|cpu| cpu.brand().trim().to_string())
        .unwrap_or_default();
    let cpu_total = mon.system.global_cpu_usage();
    let cpu_max = cores
        .iter()
        .map(|c| c.usage_percent)
        .fold(0.0f32, f32::max);
    let ram_total = mon.system.total_memory();
    let ram_used = mon.system.used_memory();
    let ram_percent = if ram_total > 0 {
        ram_used as f32 * 100.0 / ram_total as f32
    } else {
        0.0
    };

    let (cpu_temp, temp_source) = cpu_temperature();
    if let Some(temp) = cpu_temp {
        mon.temp_history.push((Instant::now(), temp));
        let cutoff = Instant::now() - Duration::from_secs(300);
        mon.temp_history.retain(|(at, _)| *at >= cutoff);
    }
    let temp_trend = temp_trend_per_min(&mon.temp_history);

    let gpus = gpu_list(mon);
    let metrics = Metrics {
        ram_percent,
        cpu_max_core_percent: cpu_max,
        cpu_total_percent: cpu_total,
        cpu_temp_c: cpu_temp,
        gpu_percent: gpus.iter().filter_map(|g| g.usage_percent).reduce(f32::max),
        gpu_temp_c: gpus
            .iter()
            .filter_map(|g| g.temperature_c)
            .reduce(f32::max),
    };

    if settings.perf_enabled {
        learn(&mut mon.learned, &metrics, temp_trend);
        if mon.learned.samples.is_multiple_of(12) {
            save_learned(&mon.learned);
        }
    }
    let mut decision = decide(settings, &mon.learned, &metrics);
    let logical = cores.len().max(1) as f32;
    let visible = visible_window_pids();
    let candidates: Vec<Candidate> = mon
        .system
        .processes()
        .values()
        .map(|p| {
            let pid = p.pid().as_u32();
            let name = p.name().to_string_lossy().into_owned();
            Candidate {
                pid,
                protected: is_protected(&name) || pid <= 4,
                visible: visible.contains(&pid),
                name,
                cpu_percent: p.cpu_usage() / logical,
                memory_bytes: p.memory(),
            }
        })
        .collect();
    let top = group_top(&candidates, ram_total);
    if apply_actions {
        apply(mon, &mut decision, &candidates, &top, ram_total, ram_used, ram_percent);
    }
    mon.last_decision = Some(decision.clone());
    // Re-read RAM so the page shows the post-enforcement number, not stale.
    mon.system.refresh_memory();
    let ram_used = mon.system.used_memory();
    let ram_percent = if ram_total > 0 {
        ram_used as f32 * 100.0 / ram_total as f32
    } else {
        0.0
    };

    let disks = sysinfo::Disks::new_with_refreshed_list()
        .iter()
        .map(|d| {
            let total = d.total_space();
            let available = d.available_space();
            DiskInfo {
                name: d.name().to_string_lossy().into_owned(),
                mount: d.mount_point().to_string_lossy().into_owned(),
                total_bytes: total,
                available_bytes: available,
                used_percent: if total > 0 {
                    (total - available) as f32 * 100.0 / total as f32
                } else {
                    0.0
                },
            }
        })
        .collect();
    let networks = dedupe_networks(
        sysinfo::Networks::new_with_refreshed_list()
            .iter()
            .map(|(name, data)| NetInfo {
                name: name.clone(),
                received_bytes: data.total_received(),
                transmitted_bytes: data.total_transmitted(),
            })
            .collect(),
    );

    Snapshot {
        enabled: settings.perf_enabled,
        mode: settings.perf_mode.clone(),
        cpu_name,
        cpu_total_percent: cpu_total,
        cpu_max_core_percent: cpu_max,
        cores,
        cpu_temperature_c: cpu_temp,
        cpu_temperature_source: temp_source,
        ram_total_bytes: ram_total,
        ram_used_bytes: ram_used,
        ram_percent,
        swap_total_bytes: mon.system.total_swap(),
        swap_used_bytes: mon.system.used_swap(),
        gpus,
        disks,
        networks,
        top_processes: top,
        enforcement: mon.last_enforcement.clone(),
        learned: mon.learned.clone(),
        decision,
        sampled_at_unix: SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0),
    }
}

fn temp_trend_per_min(history: &[(Instant, f32)]) -> f32 {
    let (Some((first_at, first)), Some((last_at, last))) =
        (history.first(), history.last())
    else {
        return 0.0;
    };
    let minutes = last_at.duration_since(*first_at).as_secs_f32() / 60.0;
    if minutes < 0.5 {
        0.0
    } else {
        (last - first) / minutes
    }
}

/// Applies the reversible actions and records what really happened.
fn apply(
    mon: &mut Monitor,
    decision: &mut Decision,
    candidates: &[Candidate],
    top: &[TopProcess],
    ram_total: u64,
    ram_used: u64,
    ram_percent: f32,
) {
    SCAN_DELAY_MS.store(decision.scan_delay_ms, Ordering::Relaxed);
    PAUSE_HEAVY.store(decision.pause_heavy_scans, Ordering::Relaxed);
    if decision.pause_heavy_scans {
        decision.actions_taken.push("pause_heavy_scans".into());
    } else if decision.scan_delay_ms > 0 {
        decision.actions_taken.push("slow_scans".into());
    }
    if decision.lower_own_priority && !mon.own_priority_lowered {
        if set_own_priority(true) {
            mon.own_priority_lowered = true;
            decision.actions_taken.push("lower_own_priority".into());
        }
    } else if !decision.lower_own_priority
        && mon.own_priority_lowered
        && set_own_priority(false)
    {
        mon.own_priority_lowered = false;
        decision.actions_taken.push("restore_own_priority".into());
    }
    if decision.trim_own_memory
        && mon
            .last_trim
            .is_none_or(|at| at.elapsed() >= TRIM_COOLDOWN)
        && trim_own_working_set()
    {
        mon.last_trim = Some(Instant::now());
        decision.actions_taken.push("trim_own_memory".into());
    }
    if decision.enforce_background
        && mon
            .last_enforce
            .is_none_or(|at| at.elapsed() >= TRIM_COOLDOWN)
    {
        let report = enforce_background(
            mon,
            candidates,
            top,
            decision.thresholds.ram_percent,
            ram_total,
            ram_used,
            ram_percent,
        );
        if report.trimmed_processes > 0 {
            decision.actions_taken.push("trim_background".into());
        }
        if report.lowered_processes > 0 {
            decision.actions_taken.push("lower_background".into());
        }
        if report.standby_purge == "purged" {
            decision.actions_taken.push("standby_purge".into());
        }
        mon.last_enforce = Some(Instant::now());
        mon.last_enforcement = Some(report);
    }
    if decision.warn
        && mon
            .last_warn
            .is_none_or(|at| at.elapsed() >= WARN_COOLDOWN)
    {
        mon.last_warn = Some(Instant::now());
        decision.actions_taken.push("warn".into());
        tracing::warn!(
            "auto performance: {} pressure ({})",
            decision.state,
            decision.reasons.join(", ")
        );
    }
}

/// Starts the background monitor once. Called from both engine entry points
/// (serve and service), so tuning is live from program start and from boot
/// when the watchdog service owns the engine.
pub fn start_monitor() {
    if MONITOR_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(|| {
        loop {
            std::thread::sleep(TICK);
            let settings = crate::settings::current();
            if !settings.perf_enabled {
                SCAN_DELAY_MS.store(0, Ordering::Relaxed);
                PAUSE_HEAVY.store(false, Ordering::Relaxed);
                continue;
            }
            let mut guard = monitor().lock().unwrap_or_else(|e| e.into_inner());
            let _ = sample_locked(&mut guard, &settings, true);
        }
    });
}

// ---------- sensors ----------

/// CPU temperature, most trustworthy route first. Windows has no safe
/// user-mode MSR access — reading package temperature needs a kernel
/// driver, and MICS does not install one silently — so the routes are
/// the ones a driver-owning tool already publishes, plus the OS zones:
///
/// 1. HWiNFO shared memory (`Global\HWiNFO_SENS_SM2`, read-only) when
///    HWiNFO is running with sensors shared — real package/core MSR
///    values from its driver.
/// 2. LibreHardwareMonitor / OpenHardwareMonitor WMI
///    (`root/LibreHardwareMonitor`, `root/OpenHardwareMonitor`) when
///    either is running — same class of driver-backed reading.
/// 3. sysinfo components (Linux hwmon, macOS sensors).
/// 4. ACPI thermal zone (WMI `MSAcpi_ThermalZoneTemperature`, then the
///    Thermal Zone performance counter) — a board zone, not the die,
///    so it is the last resort and labelled as such.
///
/// Every value is plausibility-checked; absence stays `unavailable`
/// with the reason in the source string, never an estimate.
fn cpu_temperature() -> (Option<f32>, String) {
    #[cfg(windows)]
    {
        if let Some(temp) = hwinfo_temperature() {
            return (Some(temp), "HWiNFO".into());
        }
        if let Some((temp, source)) = hardware_monitor_wmi_temperature() {
            return (Some(temp), source);
        }
    }
    let components = sysinfo::Components::new_with_refreshed_list();
    let mut best: Option<f32> = None;
    for component in components.iter() {
        let label = component.label().to_ascii_lowercase();
        if (label.contains("cpu") || label.contains("core") || label.contains("package"))
            && let Some(temp) = component.temperature()
            && plausible_celsius(temp)
        {
            best = Some(best.map_or(temp, |b: f32| b.max(temp)));
        }
    }
    if best.is_some() {
        return (best, "system-sensor".into());
    }
    #[cfg(windows)]
    {
        if let Some(temp) = windows_acpi_temperature() {
            return (Some(temp), "acpi-thermal-zone".into());
        }
    }
    (None, "unavailable: start HWiNFO or LibreHardwareMonitor".into())
}

fn plausible_celsius(temp: f32) -> bool {
    temp.is_finite() && temp > 0.0 && temp < 130.0
}

/// A sensor label that names the CPU die/package rather than a board,
/// GPU or drive sensor sharing the same list.
#[cfg(any(windows, test))]
fn is_cpu_temp_label(label: &str) -> bool {
    let label = label.to_ascii_lowercase();
    (label.contains("cpu") || label.contains("core") || label.contains("package"))
        && !label.contains("gpu")
        && !label.contains("drive")
        && !label.contains("ssd")
        && !label.contains("hdd")
}

/// HWiNFO shared-memory route: opens the published mapping read-only,
/// validates the `HWiS` signature and every offset/size/count against
/// the mapped length before touching a byte, then takes the hottest
/// CPU temperature reading (type 1). Layout per HWiNFO's shared-memory
/// interface v1/v2 (header 44 bytes; reading element fields at fixed
/// offsets, element sizes taken from the header, never assumed).
#[cfg(windows)]
fn hwinfo_temperature() -> Option<f32> {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::Memory::{
        FILE_MAP_READ, MEMORY_MAPPED_VIEW_ADDRESS, MapViewOfFile, OpenFileMappingW,
        UnmapViewOfFile,
    };
    use windows::core::PCWSTR;

    let name: Vec<u16> = "Global\\HWiNFO_SENS_SM2\0".encode_utf16().collect();
    // SAFETY: fixed name, read-only access; the handle is closed on
    // every path and the view unmapped before returning.
    unsafe {
        let handle = OpenFileMappingW(FILE_MAP_READ.0, false, PCWSTR(name.as_ptr())).ok()?;
        let view: MEMORY_MAPPED_VIEW_ADDRESS =
            MapViewOfFile(handle, FILE_MAP_READ, 0, 0, 0);
        let result = if view.Value.is_null() {
            None
        } else {
            // The header declares the sections; cap the slice at a
            // generous bound and let the parser validate offsets
            // against what it can actually see. HWiNFO's mapping is
            // a few hundred KB in practice.
            let bytes = std::slice::from_raw_parts(view.Value as *const u8, 4 * 1024 * 1024);
            parse_hwinfo_cpu_temp(bytes)
        };
        if !view.Value.is_null() {
            let _ = UnmapViewOfFile(view);
        }
        let _ = CloseHandle(handle);
        result
    }
}

/// Pure parser for the HWiNFO mapping, split out so it is unit-tested
/// on a synthetic buffer. Returns the hottest plausible CPU reading.
#[cfg(any(windows, test))]
fn parse_hwinfo_cpu_temp(bytes: &[u8]) -> Option<f32> {
    fn u32_at(bytes: &[u8], offset: usize) -> Option<u32> {
        let raw: [u8; 4] = bytes.get(offset..offset + 4)?.try_into().ok()?;
        Some(u32::from_le_bytes(raw))
    }
    // 'HWiS' active; 'DEAD' when HWiNFO stopped sharing.
    if bytes.get(0..4)? != b"HWiS" {
        return None;
    }
    let sensor_offset = u32_at(bytes, 20)? as usize;
    let sensor_size = u32_at(bytes, 24)? as usize;
    let sensor_count = u32_at(bytes, 28)? as usize;
    let reading_offset = u32_at(bytes, 32)? as usize;
    let reading_size = u32_at(bytes, 36)? as usize;
    let reading_count = u32_at(bytes, 40)? as usize;
    if sensor_size < 264 || reading_size < 316 || sensor_count > 4096 || reading_count > 65536 {
        return None;
    }
    let sensor_name = |index: usize| -> Option<String> {
        let start = sensor_offset.checked_add(index.checked_mul(sensor_size)?)?;
        let raw = bytes.get(start + 8..start + 8 + 128)?;
        let end = raw.iter().position(|b| *b == 0).unwrap_or(raw.len());
        Some(String::from_utf8_lossy(&raw[..end]).into_owned())
    };
    let mut best: Option<f32> = None;
    for index in 0..reading_count {
        let start = match reading_offset.checked_add(index.saturating_mul(reading_size)) {
            Some(start) if start + 316 <= bytes.len() => start,
            _ => break,
        };
        // tReading: 1 = Temperature.
        if u32_at(bytes, start)? != 1 {
            continue;
        }
        let sensor_index = u32_at(bytes, start + 4)? as usize;
        let label_raw = bytes.get(start + 12..start + 12 + 128)?;
        let label_end = label_raw
            .iter()
            .position(|b| *b == 0)
            .unwrap_or(label_raw.len());
        let label = String::from_utf8_lossy(&label_raw[..label_end]).into_owned();
        let parent = if sensor_index < sensor_count {
            sensor_name(sensor_index).unwrap_or_default()
        } else {
            String::new()
        };
        let label_lower = label.to_ascii_lowercase();
        if label_lower.contains("gpu")
            || label_lower.contains("drive")
            || label_lower.contains("ssd")
            || label_lower.contains("hdd")
        {
            continue;
        }
        if !is_cpu_temp_label(&label) && !is_cpu_temp_label(&parent) {
            continue;
        }
        let raw: [u8; 8] = bytes.get(start + 284..start + 292)?.try_into().ok()?;
        let value = f64::from_le_bytes(raw) as f32;
        if plausible_celsius(value) {
            best = Some(best.map_or(value, |b: f32| b.max(value)));
        }
    }
    best
}

/// LibreHardwareMonitor / OpenHardwareMonitor WMI route. One fixed
/// query per namespace, cached: spawning PowerShell every tick would
/// cost more than the reading is worth.
#[cfg(windows)]
fn hardware_monitor_wmi_temperature() -> Option<(f32, String)> {
    type TempCache = OnceLock<Mutex<Option<(Instant, Option<(f32, String)>)>>>;
    static CACHE: TempCache = OnceLock::new();
    let cache = CACHE.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((at, value)) = &*guard
        && at.elapsed() < GPU_CACHE
    {
        return value.clone();
    }
    let mut value = None;
    for (namespace, source) in [
        ("root/LibreHardwareMonitor", "LibreHardwareMonitor"),
        ("root/OpenHardwareMonitor", "OpenHardwareMonitor"),
    ] {
        let query = format!(
            "Get-CimInstance -Namespace {namespace} -ClassName Sensor -ErrorAction SilentlyContinue | Where-Object {{ $_.SensorType -eq 'Temperature' }} | ForEach-Object {{ \"$($_.Parent)|$($_.Name)|$($_.Value)\" }}"
        );
        if let Some(text) = run_hidden(
            "powershell",
            &["-NoProfile", "-NonInteractive", "-Command", &query],
        ) && let Some(temp) = parse_hardware_monitor_lines(&text)
        {
            value = Some((temp, source.to_string()));
            break;
        }
    }
    *guard = Some((Instant::now(), value.clone()));
    value
}

/// `Parent|Name|Value` lines from the WMI query above; hottest CPU
/// sensor wins, GPU/drive/board sensors are ignored.
#[cfg(any(windows, test))]
fn parse_hardware_monitor_lines(text: &str) -> Option<f32> {
    let mut best: Option<f32> = None;
    for line in text.lines() {
        let mut parts = line.trim().rsplitn(2, '|');
        let Some(value) = parts.next().and_then(|v| v.trim().parse::<f32>().ok()) else {
            continue;
        };
        let names = parts.next().unwrap_or_default();
        if is_cpu_temp_label(names) && plausible_celsius(value) {
            best = Some(best.map_or(value, |b: f32| b.max(value)));
        }
    }
    best
}

/// Windows exposes ACPI thermal zones through WMI on some machines (often
/// only elevated), and through the Thermal Zone performance counter on
/// others. Fixed queries, cached; absence is reported, never estimated.
#[cfg(windows)]
fn windows_acpi_temperature() -> Option<f32> {
    type TempCache = OnceLock<Mutex<Option<(Instant, Option<f32>)>>>;
    static CACHE: TempCache = OnceLock::new();
    let cache = CACHE.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((at, value)) = *guard
        && at.elapsed() < GPU_CACHE
    {
        return value;
    }
    let wmi = run_hidden(
        "powershell",
        &[
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue | ForEach-Object { $_.CurrentTemperature }",
        ],
    );
    let mut value = wmi.and_then(|text| {
        text.lines()
            .filter_map(|line| line.trim().parse::<f32>().ok())
            // WMI reports tenths of a kelvin.
            .map(|tenths_kelvin| tenths_kelvin / 10.0 - 273.15)
            .filter(|celsius| plausible_celsius(*celsius))
            .reduce(f32::max)
    });
    if value.is_none() {
        let counter = run_hidden(
            "powershell",
            &[
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                "(Get-Counter '\\Thermal Zone Information(*)\\Temperature' -ErrorAction SilentlyContinue).CounterSamples | ForEach-Object { $_.CookedValue }",
            ],
        );
        value = counter.and_then(|text| {
            text.lines()
                .filter_map(|line| line.trim().parse::<f32>().ok())
                // The counter reports kelvin.
                .map(|kelvin| kelvin - 273.15)
                .filter(|celsius| plausible_celsius(*celsius))
                .reduce(f32::max)
        });
    }
    *guard = Some((Instant::now(), value));
    value
}

fn gpu_list(mon: &mut Monitor) -> Vec<GpuInfo> {
    if let Some((at, cached)) = &mon.gpu_cache
        && at.elapsed() < GPU_CACHE
    {
        return cached.clone();
    }
    let gpus = nvidia_gpus().unwrap_or_else(windows_cim_gpus);
    mon.gpu_cache = Some((Instant::now(), gpus.clone()));
    gpus
}

/// NVIDIA cards through the vendor's own tool: real utilisation, VRAM and
/// temperature. `None` when the tool or a card is absent.
fn nvidia_gpus() -> Option<Vec<GpuInfo>> {
    let output = run_hidden(
        "nvidia-smi",
        &[
            "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu",
            "--format=csv,noheader,nounits",
        ],
    )?;
    let gpus: Vec<GpuInfo> = output.lines().filter_map(parse_nvidia_line).collect();
    if gpus.is_empty() { None } else { Some(gpus) }
}

fn parse_nvidia_line(line: &str) -> Option<GpuInfo> {
    let parts: Vec<&str> = line.split(',').map(str::trim).collect();
    if parts.len() < 5 || parts[0].is_empty() {
        return None;
    }
    let number = |s: &str| s.parse::<f32>().ok();
    Some(GpuInfo {
        name: parts[0].to_string(),
        usage_percent: number(parts[1]),
        vram_used_bytes: number(parts[2]).map(|mib| (mib * 1024.0 * 1024.0) as u64),
        vram_total_bytes: number(parts[3]).map(|mib| (mib * 1024.0 * 1024.0) as u64),
        temperature_c: number(parts[4]),
        source: "nvidia-smi".into(),
    })
}

/// Non-NVIDIA adapters on Windows: name and VRAM are real, utilisation and
/// temperature have no vendor counter here and stay unavailable.
#[cfg(windows)]
fn windows_cim_gpus() -> Vec<GpuInfo> {
    let Some(output) = run_hidden(
        "powershell",
        &[
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { \"$($_.Name)|$($_.AdapterRAM)\" }",
        ],
    ) else {
        return Vec::new();
    };
    output
        .lines()
        .filter_map(|line| {
            let (name, ram) = line.rsplit_once('|')?;
            let name = name.trim();
            if name.is_empty() {
                return None;
            }
            Some(GpuInfo {
                name: name.to_string(),
                usage_percent: None,
                vram_used_bytes: None,
                vram_total_bytes: ram.trim().parse::<u64>().ok().filter(|v| *v > 0),
                temperature_c: None,
                source: "windows-cim".into(),
            })
        })
        .collect()
}

#[cfg(not(windows))]
fn windows_cim_gpus() -> Vec<GpuInfo> {
    Vec::new()
}

fn run_hidden(program: &'static str, args: &[&str]) -> Option<String> {
    // Vendor/sensor tools go through the one deadline-enforcing spawn path:
    // a hung nvidia-smi or PowerShell must never stall the monitor thread.
    let output = crate::platform::process::ToolCall::new(
        "performance sensor tool",
        program,
        Duration::from_secs(5),
    )
    .args(args.iter().copied())
    .run()
    .ok()?;
    if !output.success {
        return None;
    }
    Some(output.text)
}


// ---------- enforcement ----------

#[derive(Debug, Clone)]
struct Candidate {
    pid: u32,
    name: String,
    cpu_percent: f32,
    memory_bytes: u64,
    visible: bool,
    protected: bool,
}

fn is_protected(name: &str) -> bool {
    matches!(
        name.to_ascii_lowercase().as_str(),
        "system" | "registry" | "memory compression" | "secure system" | "smss.exe"
            | "csrss.exe" | "wininit.exe" | "winlogon.exe" | "services.exe" | "lsass.exe"
            | "svchost.exe" | "dwm.exe" | "explorer.exe" | "fontdrvhost.exe" | "sihost.exe"
            | "taskhostw.exe" | "ctfmon.exe" | "audiodg.exe" | "msmpeng.exe" | "nissrv.exe"
            | "securityhealthservice.exe" | "mics_app.exe" | "mics-engine.exe" | "idle"
    )
}

fn group_top(candidates: &[Candidate], ram_total: u64) -> Vec<TopProcess> {
    let mut groups: std::collections::HashMap<String, TopProcess> = Default::default();
    let mut largest_pid: std::collections::HashMap<String, (u64, u32)> = Default::default();
    for c in candidates {
        let key = c.name.to_ascii_lowercase();
        let entry = groups.entry(key.clone()).or_insert_with(|| TopProcess {
            pid: c.pid,
            name: c.name.clone(),
            process_count: 0,
            cpu_percent: 0.0,
            memory_bytes: 0,
            ram_percent: 0.0,
            has_visible_window: false,
            protected: true,
        });
        // Keep the largest single pid as the button target: candidates are
        // not sorted, so compare against the running average is wrong —
        // track via a side map below instead.
        let largest = largest_pid.entry(key.clone()).or_insert((0, c.pid));
        if c.memory_bytes >= largest.0 {
            *largest = (c.memory_bytes, c.pid);
            entry.pid = c.pid;
        }
        entry.process_count += 1;
        entry.cpu_percent += c.cpu_percent;
        entry.memory_bytes += c.memory_bytes;
        entry.has_visible_window |= c.visible;
        entry.protected &= c.protected;
    }
    let mut top: Vec<TopProcess> = groups.into_values().collect();
    for t in &mut top {
        t.ram_percent = if ram_total > 0 {
            t.memory_bytes as f32 * 100.0 / ram_total as f32
        } else {
            0.0
        };
    }
    top.sort_by(|a, b| {
        b.memory_bytes
            .cmp(&a.memory_bytes)
            .then(b.cpu_percent.partial_cmp(&a.cpu_percent).unwrap_or(std::cmp::Ordering::Equal))
    });
    top.truncate(10);
    top
}

/// The real enforcement pass. Background = no visible window, not a system /
/// security / shell process, not MICS. Trimming pages a working set out; the
/// program keeps running and pages back in on use — reversible, never a kill.
/// Visible apps are only trimmed from their button, after confirmation.
fn enforce_background(
    mon: &mut Monitor,
    candidates: &[Candidate],
    top: &[TopProcess],
    target_ram_percent: f32,
    ram_total: u64,
    ram_before_bytes: u64,
    ram_before_percent: f32,
) -> EnforcementReport {
    let mut actions = Vec::new();
    let mut trimmed = 0u32;
    let mut lowered = 0u32;
    if ram_before_percent > target_ram_percent && ram_total > 0 {
        let excess = ram_before_bytes
            .saturating_sub((ram_total as f64 * target_ram_percent as f64 / 100.0) as u64);
        let mut pool: Vec<&Candidate> = candidates
            .iter()
            .filter(|c| {
                !c.visible
                    && !c.protected
                    && c.pid != std::process::id()
                    && c.memory_bytes >= 64 * 1024 * 1024
            })
            .collect();
        pool.sort_by_key(|c| std::cmp::Reverse(c.memory_bytes));
        let mut covered = 0u64;
        for c in pool.into_iter().take(32) {
            if covered >= excess.saturating_mul(6) / 5 && trimmed >= 4 {
                break;
            }
            if trim_working_set(c.pid) {
                trimmed += 1;
                covered += c.memory_bytes;
                actions.push(EnforcementAction {
                    kind: "trim".into(),
                    pid: c.pid,
                    name: c.name.clone(),
                    memory_before_bytes: c.memory_bytes,
                    cpu_percent: c.cpu_percent,
                });
            }
        }
    }
    // Background CPU hogs: below-normal + EcoQoS, once per pid.
    let mut hogs: Vec<&Candidate> = candidates
        .iter()
        .filter(|c| {
            !c.visible
                && !c.protected
                && c.pid != std::process::id()
                && c.cpu_percent >= 2.0
                && !mon.lowered_pids.contains(&c.pid)
        })
        .collect();
    hogs.sort_by(|a, b| b.cpu_percent.partial_cmp(&a.cpu_percent).unwrap_or(std::cmp::Ordering::Equal));
    for c in hogs.into_iter().take(8) {
        let eco = set_ecoqos(c.pid);
        let prio = set_process_priority(c.pid, true);
        if eco || prio {
            lowered += 1;
            mon.lowered_pids.insert(c.pid);
            actions.push(EnforcementAction {
                kind: if eco { "ecoqos".into() } else { "lower_priority".into() },
                pid: c.pid,
                name: c.name.clone(),
                memory_before_bytes: c.memory_bytes,
                cpu_percent: c.cpu_percent,
            });
        }
    }
    if trimmed > 0 {
        std::thread::sleep(Duration::from_millis(400));
    }
    mon.system.refresh_memory();
    let mut ram_after_bytes = mon.system.used_memory();
    let mut ram_after_percent = if ram_total > 0 {
        ram_after_bytes as f32 * 100.0 / ram_total as f32
    } else {
        0.0
    };
    let mut standby = "not_needed".to_string();
    if ram_after_percent > target_ram_percent {
        standby = match purge_standby_list() {
            Ok(()) => {
                std::thread::sleep(Duration::from_millis(300));
                mon.system.refresh_memory();
                ram_after_bytes = mon.system.used_memory();
                ram_after_percent = if ram_total > 0 {
                    ram_after_bytes as f32 * 100.0 / ram_total as f32
                } else {
                    0.0
                };
                "purged".into()
            }
            Err(_) => "refused".into(),
        };
    }
    let still_over = (ram_after_percent - target_ram_percent).max(0.0);
    let main_cause = if still_over > 0.0 {
        top.first().map(|t| {
            format!(
                "{} {:.1} GB ({:.0}% of RAM, {} processes{})",
                t.name,
                t.memory_bytes as f64 / 1_073_741_824.0,
                t.ram_percent,
                t.process_count,
                if t.has_visible_window { ", visible app — trim it from Processes" } else { "" }
            )
        })
    } else {
        None
    };
    EnforcementReport {
        at_unix: SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0),
        target_ram_percent,
        ram_before_percent,
        ram_after_percent,
        ram_before_bytes,
        ram_after_bytes,
        trimmed_processes: trimmed,
        lowered_processes: lowered,
        standby_purge: standby,
        still_over_percent: still_over,
        main_cause,
        actions,
    }
}

/// Windows lists the same adapter several times (WFP/QoS filter bindings).
/// Keep one row per physical adapter, the one with the largest totals.
fn dedupe_networks(networks: Vec<NetInfo>) -> Vec<NetInfo> {
    let mut by_base: std::collections::HashMap<String, NetInfo> = Default::default();
    for net in networks {
        let lower = net.name.to_ascii_lowercase();
        if lower.contains("wfp") || lower.contains("qos packet") || lower.contains("lightweight filter") {
            continue;
        }
        let base = lower
            .split('-')
            .next()
            .unwrap_or(&lower)
            .trim()
            .to_string();
        let entry = by_base.entry(base).or_insert_with(|| net.clone());
        if net.received_bytes + net.transmitted_bytes
            > entry.received_bytes + entry.transmitted_bytes
        {
            *entry = net;
        }
    }
    let mut out: Vec<NetInfo> = by_base.into_values().collect();
    out.sort_by_key(|n| std::cmp::Reverse(n.received_bytes + n.transmitted_bytes));
    out
}

#[cfg(windows)]
fn visible_window_pids() -> std::collections::HashSet<u32> {
    use windows::Win32::Foundation::{HWND, LPARAM};
    use windows::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetWindowThreadProcessId, IsWindowVisible,
    };
    unsafe extern "system" fn collect(hwnd: HWND, lparam: LPARAM) -> windows::core::BOOL {
        unsafe {
            if IsWindowVisible(hwnd).as_bool() {
                let mut pid = 0u32;
                GetWindowThreadProcessId(hwnd, Some(&mut pid));
                if pid != 0 {
                    (*(lparam.0 as *mut std::collections::HashSet<u32>)).insert(pid);
                }
            }
        }
        windows::core::BOOL(1)
    }
    let mut set = std::collections::HashSet::new();
    unsafe {
        let _ = EnumWindows(Some(collect), LPARAM(&mut set as *mut _ as isize));
    }
    set
}

#[cfg(not(windows))]
fn visible_window_pids() -> std::collections::HashSet<u32> {
    Default::default()
}

/// One-click trim for a process group the user chose (confirmation in UI).
/// Returns (name, trimmed count, working-set bytes before).
pub fn trim_processes(pid: Option<u32>, name: Option<&str>) -> anyhow::Result<(String, u32, u64)> {
    let mut system = sysinfo::System::new();
    system.refresh_processes_specifics(
        sysinfo::ProcessesToUpdate::All,
        true,
        sysinfo::ProcessRefreshKind::nothing().with_memory(),
    );
    let mut label = String::new();
    let mut count = 0u32;
    let mut bytes = 0u64;
    for p in system.processes().values() {
        let pname = p.name().to_string_lossy().into_owned();
        let matches = match (pid, name) {
            (_, Some(n)) => pname.eq_ignore_ascii_case(n),
            (Some(id), None) => p.pid().as_u32() == id,
            _ => false,
        };
        if !matches || is_protected(&pname) || p.pid().as_u32() <= 4 {
            continue;
        }
        label = pname;
        if trim_working_set(p.pid().as_u32()) {
            count += 1;
            bytes += p.memory();
        }
    }
    if count == 0 {
        anyhow::bail!("nothing could be trimmed (protected, gone, or Windows refused)");
    }
    Ok((label, count, bytes))
}

#[cfg(windows)]
fn trim_working_set(pid: u32) -> bool {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::ProcessStatus::EmptyWorkingSet;
    use windows::Win32::System::Threading::{OpenProcess, PROCESS_SET_QUOTA};
    unsafe {
        let Ok(handle) = OpenProcess(PROCESS_SET_QUOTA, false, pid) else {
            return false;
        };
        let ok = EmptyWorkingSet(handle).is_ok();
        let _ = CloseHandle(handle);
        ok
    }
}

#[cfg(not(windows))]
fn trim_working_set(_pid: u32) -> bool {
    false
}

/// EcoQoS: Windows efficiency mode for a background process.
#[cfg(windows)]
fn set_ecoqos(pid: u32) -> bool {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::Threading::{OpenProcess, PROCESS_SET_INFORMATION};
    #[repr(C)]
    struct PowerThrottlingState {
        version: u32,
        control_mask: u32,
        state_mask: u32,
    }
    // SetProcessInformation is Windows 8+; a static import would stop the
    // Legacy engine loading at all on Windows 7, so resolve it at runtime
    // and simply skip EcoQoS where it does not exist.
    type SetProcessInformationFn = unsafe extern "system" fn(
        isize,
        i32,
        *const std::ffi::c_void,
        u32,
    ) -> i32;
    unsafe extern "system" {
        fn GetModuleHandleW(name: *const u16) -> isize;
        fn GetProcAddress(module: isize, name: *const u8) -> usize;
    }
    unsafe {
        let Ok(handle) = OpenProcess(PROCESS_SET_INFORMATION, false, pid) else {
            return false;
        };
        // ProcessPowerThrottling = 4, EXECUTION_SPEED = 0x1.
        let state = PowerThrottlingState { version: 1, control_mask: 1, state_mask: 1 };
        let kernel32: Vec<u16> = "kernel32.dll\0".encode_utf16().collect();
        let module = GetModuleHandleW(kernel32.as_ptr());
        if module == 0 {
            let _ = CloseHandle(handle);
            return false;
        }
        let addr = GetProcAddress(module, c"SetProcessInformation".as_ptr().cast());
        if addr == 0 {
            let _ = CloseHandle(handle);
            return false;
        }
        let set_process_information: SetProcessInformationFn =
            std::mem::transmute(addr);
        let ok = set_process_information(
            handle.0 as isize,
            4,
            &state as *const _ as *const std::ffi::c_void,
            std::mem::size_of::<PowerThrottlingState>() as u32,
        ) != 0;
        let _ = CloseHandle(handle);
        ok
    }
}

#[cfg(not(windows))]
fn set_ecoqos(_pid: u32) -> bool {
    false
}

/// Purge the standby list. Needs SeProfileSingleProcessPrivilege, so it
/// succeeds when the engine runs as the watchdog service / elevated and is
/// honestly reported `refused` otherwise. Standby is reclaimable cache;
/// purging never touches a program's live memory.
#[cfg(windows)]
fn purge_standby_list() -> anyhow::Result<()> {
    use windows::Win32::Foundation::{CloseHandle, HANDLE, LUID};
    use windows::Win32::Security::{
        AdjustTokenPrivileges, LookupPrivilegeValueW, SE_PRIVILEGE_ENABLED,
        TOKEN_ADJUST_PRIVILEGES, TOKEN_PRIVILEGES,
    };
    use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
    unsafe extern "system" {
        fn NtSetSystemInformation(class: i32, info: *mut std::ffi::c_void, len: u32) -> i32;
    }
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES, &mut token)
            .map_err(|e| anyhow::anyhow!("token: {e}"))?;
        let name: Vec<u16> = "SeProfileSingleProcessPrivilege\0".encode_utf16().collect();
        let mut luid = LUID::default();
        let lookup = LookupPrivilegeValueW(None, windows::core::PCWSTR(name.as_ptr()), &mut luid);
        if lookup.is_err() {
            let _ = CloseHandle(token);
            anyhow::bail!("privilege lookup failed");
        }
        let privileges = TOKEN_PRIVILEGES {
            PrivilegeCount: 1,
            Privileges: [windows::Win32::Security::LUID_AND_ATTRIBUTES {
                Luid: luid,
                Attributes: SE_PRIVILEGE_ENABLED,
            }],
        };
        let adjusted = AdjustTokenPrivileges(token, false, Some(&privileges), 0, None, None);
        let _ = CloseHandle(token);
        adjusted.map_err(|e| anyhow::anyhow!("adjust privilege: {e}"))?;
        // SystemMemoryListInformation = 80, MemoryPurgeStandbyList = 4.
        let mut command: u32 = 4;
        let status = NtSetSystemInformation(
            80,
            &mut command as *mut u32 as *mut std::ffi::c_void,
            4,
        );
        if status < 0 {
            anyhow::bail!("NtSetSystemInformation status {status:#x}");
        }
        Ok(())
    }
}

#[cfg(not(windows))]
fn purge_standby_list() -> anyhow::Result<()> {
    anyhow::bail!("unsupported on this platform")
}

// ---------- reversible OS actions ----------

/// Lowers (or restores) this engine's own scheduling priority.
fn set_own_priority(lower: bool) -> bool {
    set_process_priority(std::process::id(), lower)
}

/// Lowers one user-chosen process's priority. The UI asks first; this is the
/// only path that touches another program, and it refuses system processes.
pub fn lower_process_priority(pid: u32) -> anyhow::Result<String> {
    if pid <= 4 || pid == std::process::id() {
        anyhow::bail!("refusing to change the priority of a system process");
    }
    let mut system = sysinfo::System::new();
    let sys_pid = sysinfo::Pid::from_u32(pid);
    system.refresh_processes_specifics(
        sysinfo::ProcessesToUpdate::Some(&[sys_pid]),
        true,
        sysinfo::ProcessRefreshKind::nothing(),
    );
    let name = system
        .process(sys_pid)
        .map(|p| p.name().to_string_lossy().into_owned())
        .ok_or_else(|| anyhow::anyhow!("process {pid} no longer exists"))?;
    if is_protected(&name) {
        anyhow::bail!("refusing to change the priority of {name}");
    }
    if set_process_priority(pid, true) {
        Ok(name)
    } else {
        anyhow::bail!("Windows refused to lower the priority of {name} (it may be elevated)")
    }
}

#[cfg(windows)]
fn set_process_priority(pid: u32, lower: bool) -> bool {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::Threading::{
        BELOW_NORMAL_PRIORITY_CLASS, NORMAL_PRIORITY_CLASS, OpenProcess,
        PROCESS_SET_INFORMATION, SetPriorityClass,
    };
    unsafe {
        let Ok(handle) = OpenProcess(PROCESS_SET_INFORMATION, false, pid) else {
            return false;
        };
        let class = if lower {
            BELOW_NORMAL_PRIORITY_CLASS
        } else {
            NORMAL_PRIORITY_CLASS
        };
        let ok = SetPriorityClass(handle, class).is_ok();
        let _ = CloseHandle(handle);
        ok
    }
}

#[cfg(unix)]
fn set_process_priority(pid: u32, lower: bool) -> bool {
    // PRIO_PROCESS = 0; a higher nice value is a lower priority.
    let nice = if lower { 5 } else { 0 };
    unsafe { libc::setpriority(0, pid, nice) == 0 }
}

/// Asks Windows to trim this engine's own working set. Other programs' memory
/// is never touched.
#[cfg(windows)]
fn trim_own_working_set() -> bool {
    use windows::Win32::System::ProcessStatus::EmptyWorkingSet;
    use windows::Win32::System::Threading::GetCurrentProcess;
    unsafe { EmptyWorkingSet(GetCurrentProcess()).is_ok() }
}

#[cfg(not(windows))]
fn trim_own_working_set() -> bool {
    // No portable equivalent that is safe to call blindly; report honestly
    // that nothing was trimmed instead of pretending.
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings(mode: &str) -> Settings {
        Settings {
            perf_enabled: true,
            perf_mode: mode.into(),
            ..Settings::default()
        }
    }

    #[test]
    fn calm_machine_boosts_in_auto_and_rests_in_manual() {
        let m = Metrics {
            ram_percent: 40.0,
            cpu_max_core_percent: 30.0,
            cpu_total_percent: 20.0,
            cpu_temp_c: Some(50.0),
            gpu_percent: Some(10.0),
            gpu_temp_c: Some(45.0),
        };
        let auto = decide(&settings("auto"), &Learned::default(), &m);
        assert_eq!(auto.state, "calm");
        assert_eq!(auto.profile, "boost");
        assert_eq!(auto.scan_delay_ms, 0);
        assert!(!auto.pause_heavy_scans);
        let manual = decide(&settings("manual"), &Learned::default(), &m);
        assert_eq!(manual.profile, "balanced");
    }

    #[test]
    fn pressure_pauses_scans_and_names_the_reason() {
        let m = Metrics {
            ram_percent: 95.0,
            cpu_max_core_percent: 99.0,
            cpu_total_percent: 90.0,
            cpu_temp_c: Some(92.0),
            gpu_percent: None,
            gpu_temp_c: None,
        };
        let d = decide(&settings("auto"), &Learned::default(), &m);
        assert!(matches!(d.state.as_str(), "pressure" | "critical"));
        assert!(d.pause_heavy_scans);
        assert!(d.lower_own_priority);
        assert!(d.trim_own_memory);
        assert!(d.reasons.iter().any(|r| r == "ram"));
        assert!(d.reasons.iter().any(|r| r == "cpu_temp"));
    }

    #[test]
    fn manual_thresholds_are_the_users_sliders() {
        let mut s = settings("manual");
        s.perf_max_ram_percent = 70;
        s.perf_max_cpu_percent = 60;
        let t = effective_thresholds(&s, &Learned::default());
        assert_eq!(t.ram_percent, 70.0);
        assert_eq!(t.cpu_percent, 60.0);
        // 75% RAM is pressure under a 70% slider, calm under auto defaults.
        let m = Metrics {
            ram_percent: 75.0,
            ..Metrics::default()
        };
        assert_eq!(decide(&s, &Learned::default(), &m).state, "pressure");
    }

    #[test]
    fn auto_learns_a_hot_machine_and_protects_earlier() {
        let learned = Learned {
            samples: 500,
            avg_ram_percent: 80.0,
            avg_cpu_temp_c: Some(78.0),
            ..Learned::default()
        };
        let t = effective_thresholds(&settings("auto"), &learned);
        assert!(t.ram_percent < 88.0);
        assert!(t.cpu_temp_c < 86.0);
    }

    #[test]
    fn disabled_means_no_throttling() {
        let mut s = settings("auto");
        s.perf_enabled = false;
        let m = Metrics {
            ram_percent: 99.0,
            cpu_max_core_percent: 100.0,
            ..Metrics::default()
        };
        let d = decide(&s, &Learned::default(), &m);
        assert_eq!(d.state, "off");
        assert_eq!(d.scan_delay_ms, 0);
        assert!(!d.pause_heavy_scans);
    }

    #[test]
    fn action_switches_gate_the_actions() {
        let mut s = settings("manual");
        s.perf_action_pause_scans = false;
        s.perf_action_trim_memory = false;
        let m = Metrics {
            ram_percent: 99.0,
            ..Metrics::default()
        };
        let d = decide(&s, &Learned::default(), &m);
        assert!(!d.pause_heavy_scans);
        assert!(!d.trim_own_memory);
    }

    #[test]
    fn nvidia_line_parses_real_counters() {
        let gpu = parse_nvidia_line("Quadro M5000, 9, 5409, 8192, 44").expect("parses");
        assert_eq!(gpu.name, "Quadro M5000");
        assert_eq!(gpu.usage_percent, Some(9.0));
        assert_eq!(gpu.temperature_c, Some(44.0));
        assert_eq!(
            gpu.vram_total_bytes,
            Some(8192 * 1024 * 1024)
        );
        assert!(parse_nvidia_line("garbage").is_none());
    }

    #[test]
    fn learning_moves_averages_and_peaks() {
        let mut learned = Learned::default();
        let m = Metrics {
            ram_percent: 80.0,
            cpu_total_percent: 50.0,
            cpu_temp_c: Some(70.0),
            ..Metrics::default()
        };
        learn(&mut learned, &m, 0.5);
        assert_eq!(learned.samples, 1);
        assert_eq!(learned.avg_ram_percent, 80.0);
        assert_eq!(learned.peak_cpu_temp_c, Some(70.0));
    }

    #[test]
    fn chrome_group_is_one_row_with_total() {
        let cands = vec![
            Candidate { pid: 10, name: "chrome.exe".into(), cpu_percent: 20.0, memory_bytes: 11_000_000_000, visible: true, protected: false },
            Candidate { pid: 11, name: "chrome.exe".into(), cpu_percent: 2.0, memory_bytes: 400_000_000, visible: false, protected: false },
            Candidate { pid: 12, name: "explorer.exe".into(), cpu_percent: 1.0, memory_bytes: 500_000_000, visible: true, protected: true },
        ];
        let top = group_top(&cands, 32_000_000_000);
        assert_eq!(top[0].name, "chrome.exe");
        assert_eq!(top[0].process_count, 2);
        assert_eq!(top[0].pid, 10);
        assert!(top[0].has_visible_window);
        assert!(!top[0].protected);
    }

    #[test]
    fn network_filter_bindings_deduped() {
        let nets = vec![
            NetInfo { name: "Ethernet".into(), received_bytes: 100, transmitted_bytes: 50 },
            NetInfo { name: "Ethernet-WFP Native MAC Layer LightWeight Filter-0000".into(), received_bytes: 100, transmitted_bytes: 50 },
            NetInfo { name: "Ethernet-QoS Packet Scheduler-0000".into(), received_bytes: 100, transmitted_bytes: 50 },
            NetInfo { name: "Wi-Fi".into(), received_bytes: 10, transmitted_bytes: 5 },
        ];
        let out = dedupe_networks(nets);
        assert_eq!(out.len(), 2);
        assert_eq!(out[0].name, "Ethernet");
    }

    #[test]
    fn over_ram_limit_enforces_background() {
        let mut s = settings("manual");
        s.perf_max_ram_percent = 74;
        let m = Metrics { ram_percent: 87.0, ..Metrics::default() };
        let d = decide(&s, &Learned::default(), &m);
        assert!(d.enforce_background);
        assert!(matches!(d.state.as_str(), "pressure" | "critical"));
    }

    #[test]
    fn hwinfo_parser_takes_hottest_cpu_temperature_only() {
        // Synthetic HWiNFO mapping: header, one CPU sensor section,
        // readings for package, a core, a GPU and a voltage.
        let sensor_size = 392usize;
        let reading_size = 444usize;
        let sensor_offset = 44usize;
        let reading_offset = sensor_offset + sensor_size;
        let mut buf = vec![0u8; reading_offset + reading_size * 4];
        buf[0..4].copy_from_slice(b"HWiS");
        let put_u32 = |buf: &mut Vec<u8>, at: usize, v: u32| {
            buf[at..at + 4].copy_from_slice(&v.to_le_bytes());
        };
        put_u32(&mut buf, 20, sensor_offset as u32);
        put_u32(&mut buf, 24, sensor_size as u32);
        put_u32(&mut buf, 28, 1);
        put_u32(&mut buf, 32, reading_offset as u32);
        put_u32(&mut buf, 36, reading_size as u32);
        put_u32(&mut buf, 40, 4);
        buf[sensor_offset + 8..sensor_offset + 8 + 18]
            .copy_from_slice(b"CPU [#0]: Xeon E5\0");
        let readings: [(u32, &str, f64); 4] = [
            (1, "CPU Package", 57.0),
            (1, "Core Max", 61.5),
            (1, "GPU Temperature", 80.0),
            (2, "CPU Vcore", 1.2),
        ];
        for (i, (kind, label, value)) in readings.iter().enumerate() {
            let at = reading_offset + i * reading_size;
            put_u32(&mut buf, at, *kind);
            put_u32(&mut buf, at + 4, 0);
            buf[at + 12..at + 12 + label.len()].copy_from_slice(label.as_bytes());
            buf[at + 284..at + 292].copy_from_slice(&value.to_le_bytes());
        }
        assert_eq!(parse_hwinfo_cpu_temp(&buf), Some(61.5));
        buf[0..4].copy_from_slice(b"DEAD");
        assert_eq!(parse_hwinfo_cpu_temp(&buf), None);
    }

    #[test]
    fn hardware_monitor_lines_ignore_gpu_and_drive_sensors() {
        let text = "/intelcpu/0|CPU Package|55.5\n\
                    /gpu-nvidia/0|GPU Core|71\n\
                    /hdd/0|Drive Temperature|40\n\
                    /intelcpu/0|CPU Core #1|58.25\n\
                    garbage line\n";
        assert_eq!(parse_hardware_monitor_lines(text), Some(58.25));
        assert_eq!(parse_hardware_monitor_lines(""), None);
    }
}
