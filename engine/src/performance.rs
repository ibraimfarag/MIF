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
//! lower MICS's own priority, trim MICS's own working set, warn with the top
//! processes named, and — only when the user presses the button for one
//! process — lower that process's priority. It never kills a process, never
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
const TRIM_COOLDOWN: Duration = Duration::from_secs(60);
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
    pub pid: u32,
    pub name: String,
    /// Share of the whole machine (all logical CPUs), 0..100.
    pub cpu_percent: f32,
    pub memory_bytes: u64,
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
        if mon.learned.samples % 12 == 0 {
            save_learned(&mon.learned);
        }
    }
    let mut decision = decide(settings, &mon.learned, &metrics);
    if apply_actions {
        apply(mon, &mut decision);
    }
    mon.last_decision = Some(decision.clone());

    let logical = cores.len().max(1) as f32;
    let mut top: Vec<TopProcess> = mon
        .system
        .processes()
        .values()
        .map(|p| TopProcess {
            pid: p.pid().as_u32(),
            name: p.name().to_string_lossy().into_owned(),
            cpu_percent: p.cpu_usage() / logical,
            memory_bytes: p.memory(),
        })
        .collect();
    top.sort_by(|a, b| {
        b.cpu_percent
            .partial_cmp(&a.cpu_percent)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(b.memory_bytes.cmp(&a.memory_bytes))
    });
    top.truncate(8);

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
    let networks = sysinfo::Networks::new_with_refreshed_list()
        .iter()
        .map(|(name, data)| NetInfo {
            name: name.clone(),
            received_bytes: data.total_received(),
            transmitted_bytes: data.total_transmitted(),
        })
        .collect();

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
fn apply(mon: &mut Monitor, decision: &mut Decision) {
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
    } else if !decision.lower_own_priority && mon.own_priority_lowered {
        if set_own_priority(false) {
            mon.own_priority_lowered = false;
            decision.actions_taken.push("restore_own_priority".into());
        }
    }
    if decision.trim_own_memory
        && mon
            .last_trim
            .is_none_or(|at| at.elapsed() >= TRIM_COOLDOWN)
    {
        if trim_own_working_set() {
            mon.last_trim = Some(Instant::now());
            decision.actions_taken.push("trim_own_memory".into());
        }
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

fn cpu_temperature() -> (Option<f32>, String) {
    let components = sysinfo::Components::new_with_refreshed_list();
    let mut best: Option<f32> = None;
    for component in components.iter() {
        let label = component.label().to_ascii_lowercase();
        if label.contains("cpu") || label.contains("core") || label.contains("package") {
            if let Some(temp) = component.temperature()
                && temp > 0.0
                && temp < 130.0
            {
                best = Some(best.map_or(temp, |b: f32| b.max(temp)));
            }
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
    (None, "unavailable".into())
}

/// Windows exposes ACPI thermal zones through WMI on some machines (often
/// only elevated). A fixed query, cached by the caller's tick; absence is
/// reported, never estimated.
#[cfg(windows)]
fn windows_acpi_temperature() -> Option<f32> {
    static CACHE: OnceLock<Mutex<Option<(Instant, Option<f32>)>>> = OnceLock::new();
    let cache = CACHE.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((at, value)) = *guard
        && at.elapsed() < GPU_CACHE
    {
        return value;
    }
    let output = run_hidden(
        "powershell",
        &[
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue | ForEach-Object { $_.CurrentTemperature }",
        ],
    );
    let value = output.and_then(|text| {
        text.lines()
            .filter_map(|line| line.trim().parse::<f32>().ok())
            // WMI reports tenths of a kelvin.
            .map(|tenths_kelvin| tenths_kelvin / 10.0 - 273.15)
            .filter(|celsius| *celsius > 0.0 && *celsius < 130.0)
            .reduce(f32::max)
    });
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

fn run_hidden(program: &str, args: &[&str]) -> Option<String> {
    let mut command = std::process::Command::new(program);
    command.args(args);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    let output = command.output().ok()?;
    if !output.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&output.stdout).into_owned())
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
    let lowered_name = name.to_ascii_lowercase();
    if matches!(
        lowered_name.as_str(),
        "system" | "registry" | "smss.exe" | "csrss.exe" | "wininit.exe" | "winlogon.exe"
            | "services.exe" | "lsass.exe" | "svchost.exe" | "dwm.exe" | "mics_app.exe"
            | "mics-engine.exe"
    ) {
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
}
