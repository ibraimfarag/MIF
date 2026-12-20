use crate::rpc::{JsonRpcRequest, JsonRpcResponse, JsonRpcError};
use serde_json::json;
use tracing::{info, warn, error};
use crate::platform::traits::PlatformCollectors;
use crate::platform::process::ToolCall;
pub struct Dispatcher;

/// How long one `reg.exe` call for the autostart entry may take. Writing an
/// `HKCU\...\Run` value is instant; a registry filter driver can still stall it,
/// and that used to hold `service.install` / `service.remove` open forever.
const REG_ENTRY_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(15);

/// How long a Defender quick scan may take before the request gives up. The scan
/// really does run for minutes, so the budget is generous — it only exists so an
/// unanswered `-Wait` cannot pin this request for the rest of the session.
const DEFENDER_SCAN_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(1800);

/// The transport carried the request and the process that sent it is not this
/// product, so the one method that acts on the user's behalf is refused. Its own
/// code, so a caller can tell "the engine declined you" apart from "the engine
/// could not do it" (-32000) and "you sent nonsense" (-32602).
const REFUSED_CALLER: i32 = -32003;

/// The autostart entry's registry call, with a deadline. `action` is `add` or
/// `delete`; `what` names the operation in the timeout error.
pub(crate) fn reg_entry(action: &'static str, args: &[&str], what: &'static str) -> ToolCall {
    ToolCall::new(what, "reg", REG_ENTRY_TIMEOUT)
        .arg(action)
        .args(args)
}

fn error_response(req: JsonRpcRequest, message: &str) -> JsonRpcResponse {
    JsonRpcResponse {
        jsonrpc: "2.0".to_string(),
        result: None,
        error: Some(json!(JsonRpcError {
            code: -32602,
            message: message.to_string(),
            data: None,
        })),
        id: req.id,
    }
}

/// A known method that failed: keep the real reason instead of the generic
/// "Method failed internally", so the UI can show something actionable
/// ("requires administrator rights", "the operation timed out", ...).
fn detailed_error(req: JsonRpcRequest, method: &str, e: anyhow::Error) -> JsonRpcResponse {
    let mut message = format!("{method} failed: {e:#}");
    if let Some(hint) = readonly_hint(&e) {
        message.push_str(" — ");
        message.push_str(&hint);
    }
    JsonRpcResponse {
        jsonrpc: "2.0".to_string(),
        result: None,
        error: Some(json!(JsonRpcError {
            code: -32000,
            message,
            data: None,
        })),
        id: req.id,
    }
}

/// The explanation appended when a failure is SQLite's `SQLITE_READONLY`.
///
/// "attempt to write a readonly database" is an access refusal, but nothing in
/// that sentence says so; the user went looking for a corrupt file while the
/// folder's permissions (or the process's integrity level) were the problem.
pub(crate) fn readonly_hint(e: &anyhow::Error) -> Option<String> {
    let readonly = e.chain().any(|cause| {
        cause
            .to_string()
            .to_ascii_lowercase()
            .contains("readonly database")
    });
    readonly.then(crate::storage::sqlite::readonly_hint)
}

/// The filter a `fw.wfp.*` call asks about, read from the request params. A
/// spec with neither an application nor a port is refused here, in front of the
/// privilege split, so the caller gets the same answer either way.
pub(crate) fn filter_spec(req: &JsonRpcRequest) -> Option<crate::firewall::wfp::FilterSpec> {
    let params = req.params.as_ref()?;
    let spec = crate::firewall::wfp::FilterSpec {
        app: params
            .get("app")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|app| !app.is_empty())
            .map(String::from),
        port: params
            .get("port")
            .and_then(|v| v.as_u64())
            .and_then(|p| u16::try_from(p).ok()),
        protocol: params
            .get("protocol")
            .and_then(|v| v.as_u64())
            .and_then(|p| u8::try_from(p).ok()),
        note: params
            .get("note")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|note| !note.is_empty())
            .map(String::from),
    };
    // The same gate the helper applies, so a spec that could never be written
    // is refused before it is put on the wire.
    crate::firewall::wfp::validate(&spec).ok()?;
    Some(spec)
}


/// Methods a caller below Medium integrity may use without proving it is
/// this product: reads and status only. Everything that changes the
/// machine — guard, firewall, quarantine, settings, update, shutdown —
/// needs Medium, or the app's own identity (name, or the certificate this
/// engine is signed with) for the legitimate Low-folder app the Low pipe
/// label exists to serve. `settings.get` is deliberately absent: it can
/// carry feed/update configuration a sandbox has no business reading.
fn low_caller_may(method: &str) -> bool {
    matches!(
        method,
        "ping"
            | "status"
            | "audit.run"
            | "net.connections"
            | "net.interfaces"
            | "fw.rules.list"
            | "fw.default_deny.status"
            | "fw.wfp.status"
            | "canary.list"
            | "canary.status"
            | "crash.list"
            | "guard.status"
            | "guard.rules.list"
            | "hardening.list"
            | "helper.status"
            | "ids.status"
            | "incident.list"
            | "job.list"
            | "job.get"
            | "noise.stats"
            | "quarantine.list"
            | "scan.schedule"
            | "sync.status"
            | "geoip.lookup"
            | "app.activate"
            | "lab.status"
    )
}

impl Dispatcher {
    /// `caller` is the image of the process on the other end of the transport that
    /// carried `req`, when that transport can name it: the pipe asks the kernel for
    /// the client's process id (see `platform::pipe`). `None` means the
    /// transport cannot name its peer (the stdio loop) or the read failed — and the
    /// methods that decide something on the user's behalf treat that as "not this
    /// product", so an unidentifiable caller cannot inherit a permission.
    #[allow(unreachable_code)] // unix arms return above the Windows bodies
    pub async fn handle_request(
        req: JsonRpcRequest,
        caller: Option<&crate::platform::caller::Caller>,
    ) -> JsonRpcResponse {
        info!("Processing request: {}", req.method);
        // Proof of life for the hang detector, plus the method its report names
        // if this runtime stops answering (ز2-ب). A no-op when no session
        // started a watchdog, as in a unit test.
        crate::watchdog::note_request(&req.method);

        // The pipe is Low-labelled so the user's own Low-folder app can reach
        // it, which also admits every sandbox on the machine. Below Medium,
        // a caller that cannot prove it is this product gets reads only:
        // guard.stop, quarantine.delete, settings.set, update.apply and
        // shutdown are not a sandbox's to ask for. An unreadable integrity
        // is treated as below Medium, never as Medium. `None` is the stdio
        // loop, whose peer is the parent that started this engine.
        if let Some(caller) = caller {
            let below_medium = caller
                .integrity
                .is_none_or(|level| level < crate::platform::integrity::MEDIUM);
            if below_medium
                && !low_caller_may(&req.method)
                && !crate::platform::caller::handover_allowed(&caller.image)
            {
                warn!(
                    "refused {} from low-integrity caller {}",
                    req.method,
                    caller.image.display()
                );
                return JsonRpcResponse {
                    jsonrpc: "2.0".to_string(),
                    result: None,
                    error: Some(json!(JsonRpcError {
                        code: REFUSED_CALLER,
                        message: format!(
                            "{}: a low-integrity caller that is not this product may only read",
                            req.method
                        ),
                        data: None,
                    })),
                    id: req.id,
                };
            }
        }

        let mut unknown = false;
        let result = match req.method.as_str() {
            "ping" => {
                info!("Ping received");
                Some(json!("pong"))
            }
            "status" => {
                // The real build, not a literal: the version comes from the crate
                // and the platform names the architecture, which is the first
                // thing to check when someone reports an ARM64 or x64 problem.
                // `integrity` is D-025's third answer: what this copy's own signed
                // manifest says about the files next to the engine — read from a
                // cache, so a heartbeat never re-hashes the package.
                Some(json!({
                    "state": "running",
                    "version": env!("CARGO_PKG_VERSION"),
                    "platform": format!("{}-{}", std::env::consts::OS, std::env::consts::ARCH),
                    "pid": std::process::id(),
                    "integrity": crate::selfcheck::state().state.as_str(),
                }))
            }
            "shutdown" => {
                // The UI's own quit path (D-039): reply first, then end. The
                // pipe server holds the connection open just long enough for
                // this answer to be written, so the app knows its engine is
                // stopping on purpose rather than losing it. Only the app that
                // started this engine sends it (the client checks that before
                // calling), and the parent watch is the second, harsher route
                // to the same place when the app dies without asking.
                crate::lifecycle::request("the app asked the engine to stop (shutdown)");
                Some(json!({ "status": "stopping" }))
            }
            "audit.run" => {
                // `params.sections` runs a subset (re-check one thing after a fix);
                // absent or empty means the full audit the dashboard shows.
                let requested = match crate::platform::traits::requested_sections(req.params.as_ref()) {
                    Ok(sections) => sections,
                    Err(e) => return error_response(req, &format!("audit.run: {e:#}")),
                };
                // `params.merge: true` re-reads those sections on top of the last
                // full audit, so a fix refreshes one section in milliseconds
                // without replacing the report with an uncomparable partial one.
                let merge = match crate::platform::traits::merge_requested(
                    req.params.as_ref(),
                    requested.as_deref(),
                ) {
                    Ok(merge) => merge,
                    Err(e) => return error_response(req, &format!("audit.run: {e:#}")),
                };
                match (&requested, merge) {
                    (Some(list), true) => info!("Re-reading audit sections: {}", list.join(", ")),
                    (Some(list), false) => info!("Running audit for: {}", list.join(", ")),
                    (None, _) => info!("Running full system audit..."),
                }
                let collectors = crate::platform::collectors();
                if merge {
                    let names = requested.unwrap_or_default();
                    // Collected before the cache is locked: the lock is never held
                    // across an await.
                    let fresh = crate::platform::traits::collect_audit(&collectors, Some(&names)).await;
                    match crate::platform::traits::with_audit_cache(|cache| cache.merge(fresh, &names)) {
                        Ok(report) => Some(report),
                        Err(e) => {
                            error!("audit.run merge: {e:#}");
                            return detailed_error(req, "audit.run", e);
                        }
                    }
                } else {
                    let pass = crate::platform::traits::collect_audit(&collectors, requested.as_deref()).await;
                    // Only a full audit is a valid base for a later merge.
                    if requested.is_none() {
                        crate::platform::traits::with_audit_cache(|cache| cache.remember(pass.clone()));
                    }
                    Some(pass.report(requested.is_some(), &[]))
                }
            }
            "net.connections" => {
                info!("Fetching network connections...");
                let collectors = crate::platform::collectors();
                if let Ok(conns) = collectors.get_network_connections().await {
                    Some(json!(conns))
                } else {
                    None
                }
            }
            "net.interfaces" => {
                // Cumulative byte counters; the UI subtracts two reads for a
                // rate. A table that cannot be read is an error (update.check's
                // shape), not a silent empty list.
                info!("Fetching network interfaces...");
                let collectors = crate::platform::collectors();
                match collectors.get_network_interfaces().await {
                    Ok(interfaces) => Some(json!(interfaces)),
                    Err(e) => {
                        error!("net.interfaces: {e:#}");
                        return detailed_error(req, "net.interfaces", e);
                    }
                }
            }
            "fw.default_deny.enable" => {
                info!("Enabling default outbound deny...");
                if let Err(e) = crate::firewall::FirewallManager::set_default_deny_outbound(true).await {
                    error!("Firewall error: {:?}", e);
                    None
                } else {
                    crate::notify::alert::protection(
                        "protect.defaultDeny.body",
                        None,
                        None,
                    );
                    Some(json!({"status": "success", "message": "Outbound traffic blocked"}))
                }
            }
            "fw.default_deny.disable" => {
                info!("Disabling default outbound deny...");
                if let Err(e) = crate::firewall::FirewallManager::set_default_deny_outbound(false).await {
                    error!("Firewall error: {:?}", e);
                    None
                } else {
                    Some(json!({"status": "success", "message": "Outbound traffic allowed"}))
                }
            }
            "vuln.scan.start" => {
                info!("Starting vulnerability scan job of {:?}", req.params);
                let max_apps = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("max_apps"))
                    .and_then(|v| v.as_u64())
                    .unwrap_or(10) as usize;
                // Returns immediately: the scan runs as a durable job (NVD's
                // rate limit makes it minutes long) and reports through
                // `progress` / `job_finished`.
                match crate::vulns::start_scan(max_apps, tokio::runtime::Handle::current()) {
                    Ok(job_id) => Some(json!({
                        "job_id": job_id,
                        "state": "running",
                        "max_apps": max_apps,
                    })),
                    Err(e) => {
                        error!("vuln.scan.start failed: {e:#}");
                        return JsonRpcResponse {
                            jsonrpc: "2.0".to_string(),
                            result: None,
                            error: Some(json!(JsonRpcError {
                                code: -32000,
                                message: format!("vuln.scan.start: {e:#}"),
                                data: None,
                            })),
                            id: req.id,
                        };
                    }
                }
            }
            "fw.rules.list" => {
                match crate::firewall::FirewallManager::list_rules().await {
                    Ok(rules) => Some(json!(rules)),
                    Err(e) => {
                        error!("fw.rules.list failed: {e:#}");
                        None
                    }
                }
            }
            "fw.rules.add" => {
                let Some(params) = req.params.clone() else {
                    return error_response(req, "missing params");
                };
                let parsed: anyhow::Result<crate::firewall::AddRuleRequest> =
                    serde_json::from_value(params)
                        .map_err(|e| anyhow::anyhow!("invalid rule params: {e}"));
                match parsed {
                    Ok(r) => match crate::firewall::FirewallManager::add_rule(&r).await {
                        Ok(name) => Some(json!({"status": "created", "name": name})),
                        Err(e) => {
                            error!("fw.rules.add failed: {e:#}");
                            None
                        }
                    },
                    Err(e) => {
                        error!("fw.rules.add invalid: {e:#}");
                        None
                    }
                }
            }
            "fw.rules.remove" => {
                let Some(name) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("name"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string())
                else {
                    return error_response(req, "missing rule name");
                };
                match crate::firewall::FirewallManager::remove_rule(&name).await {
                    Ok(()) => Some(json!({"status": "removed", "name": name})),
                    Err(e) => {
                        error!("fw.rules.remove failed: {e:#}");
                        None
                    }
                }
            }
            "fw.default_deny.status" => {
                match crate::firewall::FirewallManager::is_default_deny_enabled().await {
                    Ok(on) => Some(json!({"default_deny_outbound": on})),
                    Err(e) => {
                        error!("fw.default_deny.status failed: {e:#}");
                        None
                    }
                }
            }
            "fw.country.block" => {
                let Some(cc) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("country"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string())
                else {
                    return error_response(req, "missing country code");
                };
                match crate::firewall::FirewallManager::block_country(&cc).await {
                    Ok(name) => {
                        crate::notify::alert::protection(
                            "protect.country.body",
                            None,
                            Some(&name),
                        );
                        Some(json!({"status": "blocked", "rule": name}))
                    }
                    Err(e) => {
                        error!("fw.country.block failed: {e:#}");
                        None
                    }
                }
            }
            // MI CS' own WFP objects (register section 0.6 row 17, slice a). The
            // writes need an administrator, so they go through the helper; the
            // status is answered honestly when nothing can read the BFE at all.
            "fw.wfp.status" => match crate::firewall::wfp::WfpManager::status().await {
                Ok(status) => Some(json!(status)),
                Err(e) => {
                    error!("fw.wfp.status failed: {e:#}");
                    return detailed_error(req, "fw.wfp.status", e);
                }
            },
            "fw.wfp.block" => {
                let Some(spec) = filter_spec(&req) else {
                    return error_response(req, "missing app or port to block");
                };
                match crate::firewall::wfp::WfpManager::block(&spec).await {
                    Ok(outcome) => Some(json!({
                        "status": "blocked",
                        "key": outcome.key,
                        "added": outcome.added,
                        "filters": outcome.filters,
                    })),
                    Err(e) => {
                        error!("fw.wfp.block failed: {e:#}");
                        return detailed_error(req, "fw.wfp.block", e);
                    }
                }
            }
            "fw.wfp.unblock" => {
                let Some(spec) = filter_spec(&req) else {
                    return error_response(req, "missing app or port to unblock");
                };
                match crate::firewall::wfp::WfpManager::unblock(&spec).await {
                    Ok(outcome) => Some(json!({
                        "status": "unblocked",
                        "removed": outcome.removed,
                        "filters": outcome.filters,
                    })),
                    Err(e) => {
                        error!("fw.wfp.unblock failed: {e:#}");
                        return detailed_error(req, "fw.wfp.unblock", e);
                    }
                }
            }
            "fw.wfp.reset" => match crate::firewall::wfp::WfpManager::reset().await {
                Ok(removed) => Some(json!({"status": "reset", "removed": removed})),
                Err(e) => {
                    error!("fw.wfp.reset failed: {e:#}");
                    return detailed_error(req, "fw.wfp.reset", e);
                }
            },
            // The tamper watch (D-044), on demand: the guard thread polls it
            // about every 30 s, and this is the same look a caller can ask for —
            // including raising the alert when something recorded is gone.
            "fw.wfp.watch" => match crate::firewall::watch::poll() {
                Ok(report) => Some(
                    serde_json::to_value(report)
                        .unwrap_or_else(|e| json!({"state": "unknown", "detail": e.to_string()})),
                ),
                Err(e) => {
                    error!("fw.wfp.watch failed: {e:#}");
                    return detailed_error(req, "fw.wfp.watch", e);
                }
            },
            // A second launch, and the Explorer verb's `--scan` (D-041): the
            // window that is already open comes forward, scanning the handed
            // over path when there is one. `delivered` is the caller's answer —
            // true means another client took it and this process has nothing to
            // show, false means it is the window and scans the path itself.
            //
            // The transport is not the gate any more. The pipe is Low-labelled so
            // that a release unpacked into a folder Windows calls Low can still
            // drive its own engine, and Low is where the sandboxes live: what may
            // ask for a handover is decided from the caller's image instead
            // (`caller::handover_allowed`), which is the only thing a Low process
            // of a foreign build cannot borrow.
            "app.activate" => {
                let allowed = caller.is_some_and(|c| crate::platform::caller::handover_allowed(&c.image));
                if !allowed {
                    let image = caller
                        .map(|c| c.image.to_string_lossy().into_owned())
                        .unwrap_or_else(|| "an unidentified process".to_string());
                    warn!("app.activate refused: {image} is not this product");
                    return JsonRpcResponse {
                        jsonrpc: "2.0".to_string(),
                        result: None,
                        error: Some(json!(JsonRpcError {
                            code: REFUSED_CALLER,
                            message: format!(
                                "app.activate: {image} may not drive this window — only the \
                                 app itself, or a process signed with the same certificate, \
                                 can hand a path to it"
                            ),
                            data: None,
                        })),
                        id: req.id,
                    };
                }
                let path = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|p| !p.is_empty());
                // Explorer submenu action (D-081); unknown actions are
                // dropped to a plain activation, never executed.
                let action = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("action"))
                    .and_then(|v| v.as_str())
                    .filter(|a| {
                        crate::explorer::ACTIONS.iter().any(|(_, id)| id == a)
                    });
                Some(json!({"delivered": crate::jobs::announce_activation_action(path, action)}))
            }
            "scan.schedule" => Some(json!(crate::scanner::schedule_status())),
            "scan.start" => {
                info!("Starting scan job of {:?}", req.params);
                let root = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .map(std::path::PathBuf::from)
                    .unwrap_or_else(|| {
                        std::path::PathBuf::from(if cfg!(windows) { r"C:\" } else { "/" })
                    });
                let quarantine = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("quarantine"))
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                // Returns immediately: the scan itself runs as a durable job and
                // reports through `progress` / `job_finished` notifications.
                let deep = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("deep"))
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                match crate::scanner::start_scan_deep(
                    root.clone(),
                    quarantine,
                    deep,
                    tokio::runtime::Handle::current(),
                ) {
                    Ok(job_id) => Some(json!({
                        "job_id": job_id,
                        "state": "running",
                        "path": root.to_string_lossy(),
                        "quarantine": quarantine,
                    })),
                    Err(e) => {
                        error!("scan.start failed: {e:#}");
                        return JsonRpcResponse {
                            jsonrpc: "2.0".to_string(),
                            result: None,
                            error: Some(json!(JsonRpcError {
                                code: -32000,
                                message: format!("scan.start: {e:#}"),
                                data: None,
                            })),
                            id: req.id,
                        };
                    }
                }
            }
            "scan.stop" => {
                let stopped = crate::scanner::stop_active_scan();
                Some(json!({"stopped": stopped}))
            }
            "job.list" => {
                let limit = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("limit"))
                    .and_then(|v| v.as_u64())
                    .unwrap_or(20) as u32;
                match crate::storage::sqlite::Storage::open().and_then(|s| s.list_jobs(limit)) {
                    Ok(list) => Some(json!(list)),
                    Err(e) => {
                        error!("job.list: {e:#}");
                        None
                    }
                }
            }
            "job.get" => {
                let Some(job_id) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("job_id"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing job_id");
                };
                match crate::storage::sqlite::Storage::open() {
                    Ok(s) => match s.get_job(&job_id) {
                        Ok(Some(job)) => {
                            let findings = s.job_findings(&job_id).unwrap_or_default();
                            Some(json!({
                                "job": job,
                                "findings": findings
                                    .iter()
                                    .filter_map(|t| serde_json::from_str::<serde_json::Value>(t).ok())
                                    .collect::<Vec<_>>(),
                                "running": crate::jobs::is_running(&job_id),
                            }))
                        }
                        Ok(None) => {
                            return error_response(req, &format!("job not found: {job_id}"));
                        }
                        Err(e) => {
                            error!("job.get: {e:#}");
                            None
                        }
                    },
                    Err(e) => {
                        error!("job.get: {e:#}");
                        None
                    }
                }
            }
            "job.cancel" => {
                let Some(job_id) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("job_id"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing job_id");
                };
                let cancelled = crate::jobs::cancel(&job_id);
                Some(json!({"cancelled": cancelled, "job_id": job_id}))
            }
            "job.resume" => {
                // Resume a job that is not currently running (e.g. interrupted
                // by an engine restart that auto-resume skipped).
                let Some(job_id) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("job_id"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing job_id");
                };
                match crate::scanner::resume_job(&job_id, tokio::runtime::Handle::current()) {
                    Ok(true) => Some(json!({"status": "resumed", "job_id": job_id})),
                    Ok(false) => Some(json!({"status": "not_resumable", "job_id": job_id})),
                    Err(e) => {
                        error!("job.resume: {e:#}");
                        None
                    }
                }
            }
            "crash.list" => {
                let limit = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("limit"))
                    .and_then(|v| v.as_u64())
                    .unwrap_or(50) as usize;
                Some(json!(crate::crash::list(limit)))
            }
            "crash.get" => {
                let Some(bug_id) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("bug_id"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing bug_id");
                };
                match crate::crash::get(&bug_id) {
                    Some(report) => Some(report),
                    None => {
                        return error_response(req, &format!("no such report: {bug_id}"));
                    }
                }
            }
            "crash.delete" => {
                let Some(bug_id) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("bug_id"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing bug_id");
                };
                // A malformed id is a client bug, not "nothing to delete": say so
                // instead of answering `false` to something that was never a
                // report. A well-formed id that is not there stays idempotent.
                if !crate::crash::valid_bug_id(&bug_id) {
                    return error_response(req, &format!("not a bug id: {bug_id}"));
                }
                let deleted = crate::crash::delete(&bug_id);
                Some(json!({"deleted": deleted, "bug_id": bug_id}))
            }
            "quarantine.list" => {
                match crate::scanner::quarantine::QuarantineManager::new() {
                    Ok(m) => match m.list() {
                        Ok(items) => Some(json!(items)),
                        Err(e) => { error!("quarantine.list: {e:#}"); return detailed_error(req, "quarantine.list", e); }
                    },
                    Err(e) => { error!("quarantine.list: {e:#}"); return detailed_error(req, "quarantine.list", e); }
                }
            }
            "quarantine.restore" => {
                let Some(id) = req.params.as_ref().and_then(|p| p.get("blob_id")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing blob_id");
                };
                match crate::scanner::quarantine::QuarantineManager::new() {
                    Ok(m) => match m.restore_file(&id).await {
                        Ok(orig) => Some(json!({"status": "restored", "path": orig})),
                        Err(e) => { error!("quarantine.restore: {e:#}"); return detailed_error(req, "quarantine.restore", e); }
                    },
                    Err(e) => { error!("quarantine.restore: {e:#}"); return detailed_error(req, "quarantine.restore", e); }
                }
            }
            "quarantine.delete" => {
                let Some(id) = req.params.as_ref().and_then(|p| p.get("blob_id")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing blob_id");
                };
                match crate::scanner::quarantine::QuarantineManager::new() {
                    Ok(m) => match m.delete_blob(&id).await {
                        Ok(()) => Some(json!({"status": "deleted"})),
                        Err(e) => { error!("quarantine.delete: {e:#}"); return detailed_error(req, "quarantine.delete", e); }
                    },
                    Err(e) => { error!("quarantine.delete: {e:#}"); return detailed_error(req, "quarantine.delete", e); }
                }
            }
            "defender.scan.quick" => {
                // Defender is a Windows product; on unix the scanner is
                // the product's own (scan.start), and saying so beats
                // spawning a PowerShell that does not exist.
                #[cfg(unix)]
                {
                    return detailed_error(
                        req,
                        "defender.scan.quick",
                        anyhow::anyhow!(
                            "Windows Defender does not exist on this platform;                              use scan.start (the built-in scanner)"
                        ),
                    );
                }
                // Defender orchestration: MpCmdRun quick scan (no console flash).
                let mut command = tokio::process::Command::new("powershell");
                command.args(["-NoProfile", "-Command",
                    r#"Start-Process -FilePath 'C:\Program Files\Windows Defender\MpCmdRun.exe' -ArgumentList '-Scan','-ScanType','1' -Wait"#]);
                #[cfg(windows)]
                command.creation_flags(
                    crate::platform::elevation::CREATE_NO_WINDOW,
                );
                let out = tokio::time::timeout(DEFENDER_SCAN_TIMEOUT, command.output()).await;
                match out {
                    Ok(Ok(o)) if o.status.success() => Some(json!({"status": "done"})),
                    Ok(Ok(o)) => {
                        error!("defender scan failed: {}", String::from_utf8_lossy(&o.stderr));
                        None
                    }
                    Ok(Err(e)) => { error!("defender scan: {e:#}"); None }
                    Err(_) => {
                        error!(
                            "defender scan did not finish within {}s",
                            DEFENDER_SCAN_TIMEOUT.as_secs()
                        );
                        None
                    }
                }
            }
            "quarantine.add" => {
                info!("Quarantining file...");
                let path = req.params.as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|p| p.as_str())
                    .map(std::path::PathBuf::from);
                
                if let Some(p) = path {
                    let qm = crate::scanner::quarantine::QuarantineManager::new().ok();
                    if let Some(mgr) = qm {
                        if let Ok(dest) = mgr.quarantine_file(&p, "manual request").await {
                            Some(json!({"status": "quarantined", "path": dest}))
                        } else {
                            None
                        }
                    } else { None }
                } else { None }
            }
            "sync.now" => {
                info!("Syncing intelligence...");
                match crate::sync::SyncManager::new() {
                    Ok(sm) => match sm.sync_now().await {
                        Ok(res) => Some(json!({"status": "success", "report": res})),
                        Err(e) => { error!("sync.now: {e:#}"); return detailed_error(req, "sync.now", e); }
                    },
                    Err(e) => { error!("sync.now: {e:#}"); return detailed_error(req, "sync.now", e); }
                }
            }
            "sync.status" => {
                info!("Checking sync status...");
                match crate::sync::SyncManager::new() {
                    Ok(sm) => match sm.get_status().await {
                        Ok(state) => Some(state),
                        Err(e) => { error!("sync.status: {e:#}"); return detailed_error(req, "sync.status", e); }
                    },
                    Err(e) => { error!("sync.status: {e:#}"); return detailed_error(req, "sync.status", e); }
                }
            }
            "guard.start" => {
                crate::guard::start_guard();
                Some(json!({"status": "running"}))
            }
            "guard.stop" => {
                crate::guard::stop_guard();
                Some(json!({"status": "stopped"}))
            }
            "guard.status" => Some(crate::guard::status_json()),
            "guard.rules.list" => match crate::guard::load_rules() {
                Ok(r) => Some(json!(r)),
                Err(e) => { error!("guard.rules.list: {e:#}"); return detailed_error(req, "guard.rules.list", e); }
            },
            "guard.rules.add" => {
                // Rules live in JSON files (hot-reloaded every 30 s); add appends
                // to the user rules file so the starter pack stays pristine.
                let Some(rule) = req.params.as_ref().and_then(|p| {
                    serde_json::from_value::<crate::guard::GuardRule>(p.clone()).ok()
                }) else {
                    return error_response(req, "invalid rule params");
                };
                let dir = crate::guard::rules_dir();
                let _ = std::fs::create_dir_all(&dir);
                let path = dir.join("user.json");
                let mut list: Vec<crate::guard::GuardRule> = std::fs::read_to_string(&path)
                    .ok()
                    .and_then(|t| serde_json::from_str(&t).ok())
                    .unwrap_or_default();
                list.push(rule);
                let payload = serde_json::to_string_pretty(&list)
                    .map_err(|e| anyhow::anyhow!("serialize rules: {e}"));
                match payload.and_then(|p| std::fs::write(&path, p).map_err(|e| anyhow::anyhow!("write rules: {e}"))) {
                    Ok(()) => Some(json!({"status": "added", "file": path})),
                    Err(e) => { error!("guard.rules.add: {e:#}"); return detailed_error(req, "guard.rules.add", e); }
                }
            }
            "canary.list" => Some(json!(crate::guard::canary::list_decoys())),
            "canary.status" => Some(crate::guard::canary::status_json()),
            "canary.configure" => {
                let Some(paths) = req.params.as_ref().and_then(|p| p.get("paths")).and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect::<Vec<_>>()) else {
                    return error_response(req, "missing paths array");
                };
                let cfg = crate::guard::canary::CanaryConfig { paths };
                match crate::guard::canary::save_config(&cfg) {
                    Ok(()) => {
                        // Re-arm rather than only deploy: the extra decoy (or the
                        // removed one) has to reach the watcher's baseline, and a
                        // file *this* call creates is the only kind that gets the
                        // settle window.
                        match crate::guard::canary::arm_watchers() {
                            Ok(()) => Some(json!({"status": "saved"})),
                            Err(e) => { error!("canary.configure: {e:#}"); return detailed_error(req, "canary.configure", e); }
                        }
                    }
                    Err(e) => { error!("canary.configure: {e:#}"); return detailed_error(req, "canary.configure", e); }
                }
            }
            "canary.deploy" => match crate::guard::canary::arm_watchers_detailed() {
                Ok(n) => Some(json!({"created": n})),
                Err(e) => { error!("canary.deploy: {e:#}"); return detailed_error(req, "canary.deploy", e); }
            },
            "incident.list" => {
                let limit = req.params.as_ref().and_then(|p| p.get("limit")).and_then(|v| v.as_u64()).unwrap_or(50) as u32;
                match crate::smart::correlator::list_incidents(limit) {
                    Ok(list) => Some(json!(list)),
                    Err(e) => { error!("incident.list: {e:#}"); return detailed_error(req, "incident.list", e); }
                }
            }
            "incident.close" => {
                let Some(id) = req.params.as_ref().and_then(|p| p.get("incident_id")).and_then(|v| v.as_i64()) else {
                    return error_response(req, "missing incident_id");
                };
                match crate::smart::correlator::close_incident(id) {
                    Ok(()) => Some(json!({"status": "closed"})),
                    Err(e) => { error!("incident.close: {e:#}"); return detailed_error(req, "incident.close", e); }
                }
            }
            "noise.stats" => match crate::smart::noise_learner::stats() {
                Ok(s) => Some(json!(s)),
                Err(e) => { error!("noise.stats: {e:#}"); return detailed_error(req, "noise.stats", e); }
            },
            "noise.mute" => {
                let Some(cat) = req.params.as_ref().and_then(|p| p.get("category")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing category");
                };
                match crate::smart::noise_learner::mute_category(&cat) {
                    Ok(()) => Some(json!({"status": "muted"})),
                    Err(e) => { error!("noise.mute: {e:#}"); return detailed_error(req, "noise.mute", e); }
                }
            }
            "noise.unmute" => {
                let Some(cat) = req.params.as_ref().and_then(|p| p.get("category")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing category");
                };
                match crate::smart::noise_learner::unmute_category(&cat) {
                    Ok(()) => Some(json!({"status": "unmuted"})),
                    Err(e) => { error!("noise.unmute: {e:#}"); return detailed_error(req, "noise.unmute", e); }
                }
            }
            "guard.event.dismiss" => {
                let Some(cat) = req.params.as_ref().and_then(|p| p.get("category")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing category");
                };
                match crate::smart::noise_learner::record_dismissal(&cat) {
                    Ok(stat) => Some(json!(stat)),
                    Err(e) => { error!("noise dismissal: {e:#}"); None }
                }
            }
            "ids.status" => match crate::ids::status() {
                Ok(s) => Some(json!(s)),
                Err(e) => { error!("ids.status: {e:#}"); return detailed_error(req, "ids.status", e); }
            },
            "ids.block.add" => {
                let Some(domains) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("domains"))
                    .and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect::<Vec<_>>())
                else {
                    return error_response(req, "missing domains");
                };
                match crate::ids::add_domains(&domains) {
                    Ok(n) => {
                        crate::notify::alert::protection(
                            "protect.domainsAdded.body",
                            Some(n),
                            None,
                        );
                        Some(json!({"added": n}))
                    }
                    Err(e) => { error!("ids.block.add: {e:#}"); return detailed_error(req, "ids.block.add", e); }
                }
            }
            "ids.block.remove" => {
                let Some(d) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("domain"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing domain");
                };
                match crate::ids::remove_domain(&d) {
                    Ok(()) => Some(json!({"status": "removed"})),
                    Err(e) => { error!("ids.block.remove: {e:#}"); return detailed_error(req, "ids.block.remove", e); }
                }
            }
            "ids.blocklist.import" => {
                let Some(p) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing path");
                };
                match crate::ids::import_blocklist(&p) {
                    Ok(n) => {
                        crate::notify::alert::protection(
                            "protect.domainsImported.body",
                            Some(n),
                            None,
                        );
                        Some(json!({"imported": n}))
                    }
                    Err(e) => { error!("ids.blocklist.import: {e:#}"); return detailed_error(req, "ids.blocklist.import", e); }
                }
            }
            "geoip.lookup" => {
                let Some(ip) = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("ip"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                else {
                    return error_response(req, "missing ip");
                };
                Some(json!({"country": crate::ids::geoip::lookup(&ip)}))
            }
            "update.download" => {
                match crate::update::download_and_verify().await {
                    Ok(path) => Some(json!({"status": "staged", "path": path})),
                    Err(e) => { error!("update.download: {e:#}"); return detailed_error(req, "update.download", e); }
                }
            }
            "update.apply" => {
                // No caller-supplied path: apply only ever installs the
                // archive update.download verified and staged.
                match crate::update::apply() {
                    Ok(msg) => Some(json!({"status": "applied", "detail": msg})),
                    Err(e) => { error!("update.apply: {e:#}"); return detailed_error(req, "update.apply", e); }
                }
            }
            "notify.test" => {
                // Settings screen: proves desktop cards (and DND) actually work
                // — the answer has to be the truth, so a disabled setting or a
                // card Windows refused is reported instead of "sent".
                if !crate::notify::alert::enabled() {
                    return error_response(
                        req,
                        "desktop notifications are turned off in Settings",
                    );
                }
                crate::notify::alert::show_test();
                Some(json!({"status": "sent"}))
            }
            "hardening.list" => Some(json!(crate::hardening::list_actions())),
            "hardening.apply" => {
                let Some(id) = req.params.as_ref().and_then(|p| p.get("action")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing action");
                };
                match crate::hardening::apply(&id).await {
                    Ok(_) => Some(json!({"status": "applied", "action": id})),
                    Err(e) => { error!("hardening.apply: {e:#}"); return detailed_error(req, "hardening.apply", e); }
                }
            }
            "hardening.rollback" => {
                let Some(id) = req.params.as_ref().and_then(|p| p.get("action")).and_then(|v| v.as_str()).map(String::from) else {
                    return error_response(req, "missing action");
                };
                match crate::hardening::rollback(&id).await {
                    Ok(()) => Some(json!({"status": "rolled_back", "action": id})),
                    Err(e) => { error!("hardening.rollback: {e:#}"); return detailed_error(req, "hardening.rollback", e); }
                }
            }
            "file.inspect" => {
                let path = req.params.as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                match crate::file_ops::inspect(path) {
                    Ok(v) => Some(v),
                    Err(e) => { error!("file.inspect: {e:#}"); return detailed_error(req, "file.inspect", e); }
                }
            }
            "file.shred" => {
                let path = req.params.as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                match crate::file_ops::shred(path) {
                    Ok(v) => Some(v),
                    Err(e) => { error!("file.shred: {e:#}"); return detailed_error(req, "file.shred", e); }
                }
            }
            "lab.status" => Some(crate::lab::status()),
            "lab.open" => {
                let path = req.params.as_ref()
                    .and_then(|p| p.get("path"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                match crate::lab::open(path) {
                    Ok(v) => Some(v),
                    Err(e) => { error!("lab.open: {e:#}"); return detailed_error(req, "lab.open", e); }
                }
            }
            "report.export" => match crate::reports::export_markdown().await {
                Ok(path) => Some(json!({"status": "exported", "path": path})),
                Err(e) => { error!("report.export: {e:#}"); return detailed_error(req, "report.export", e); }
            },
            "helper.status" => Some(json!(crate::privileged::status())),
            "helper.install" => {
                // The user has to answer one UAC prompt inside this call, so it
                // runs off the runtime: a blocked worker would stop answering
                // the UI's heartbeat while the prompt is on screen.
                match tokio::task::spawn_blocking(crate::privileged::install).await {
                    Ok(Ok(status)) => Some(json!(status)),
                    Ok(Err(e)) => return detailed_error(req, "helper.install", e),
                    Err(e) => return detailed_error(req, "helper.install", anyhow::Error::new(e)),
                }
            }
            "helper.uninstall" => {
                match tokio::task::spawn_blocking(crate::privileged::uninstall).await {
                    Ok(Ok(status)) => Some(json!(status)),
                    Ok(Err(e)) => return detailed_error(req, "helper.uninstall", e),
                    Err(e) => return detailed_error(req, "helper.uninstall", anyhow::Error::new(e)),
                }
            }
            "service.install" => {
                // Unix autostart: a systemd user unit / LaunchAgent
                // running this engine in service mode at login.
                #[cfg(unix)]
                {
                    return match autostart_install() {
                        Ok(path) => JsonRpcResponse {
                            jsonrpc: "2.0".to_string(),
                            result: Some(json!({"status": "installed", "path": path})),
                            error: None,
                            id: req.id,
                        },
                        Err(e) => detailed_error(req, "service.install", e),
                    };
                }
                // Boot-with-windows: scheduled task running the engine --service at logon.
                let exe = match std::env::current_exe() {
                    Ok(p) => p,
                    Err(e) => {
                        error!("service.install: {e:#}");
                        return error_response(req, "cannot resolve engine exe");
                    }
                };
                // Boot-with-windows: HKCU Run entry (no admin needed; the
                // scheduled-task variant requires elevation and is documented).
                let data = format!("\"{}\" --service", exe.display());
                let out = reg_entry(
                    "add",
                    &[
                        r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                        "/v", "MICS-Engine",
                        "/t", "REG_SZ",
                        "/d", data.as_str(),
                        "/f",
                    ],
                    "reg add (service.install: autostart entry)",
                )
                .run();
                match out {
                    Ok(o) if o.success => Some(json!({"status": "installed"})),
                    Ok(o) => { error!("service.install: {}", o.text.trim()); None }
                    Err(e) => { error!("service.install: {e:#}"); return detailed_error(req, "service.install", e); }
                }
            }
            "service.remove" => {
                #[cfg(unix)]
                {
                    return match autostart_remove() {
                        Ok(()) => JsonRpcResponse {
                            jsonrpc: "2.0".to_string(),
                            result: Some(json!({"status": "removed"})),
                            error: None,
                            id: req.id,
                        },
                        Err(e) => detailed_error(req, "service.remove", e),
                    };
                }
                let out = reg_entry(
                    "delete",
                    &[
                        r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                        "/v", "MICS-Engine",
                        "/f",
                    ],
                    "reg delete (service.remove: autostart entry)",
                )
                .run();
                match out {
                    Ok(o) if o.success => Some(json!({"status": "removed"})),
                    Ok(o) => { error!("service.remove: {}", o.text.trim()); None }
                    Err(e) => { error!("service.remove: {e:#}"); return detailed_error(req, "service.remove", e); }
                }
            }
            "performance.snapshot" => {
                // Sampling refreshes process counters; keep it off the
                // async runtime's workers.
                match tokio::task::spawn_blocking(crate::performance::snapshot).await {
                    Ok(snapshot) => Some(json!(snapshot)),
                    Err(e) => {
                        return detailed_error(
                            req,
                            "performance.snapshot",
                            anyhow::anyhow!("snapshot task failed: {e}"),
                        );
                    }
                }
            }
            "performance.lower_priority" => {
                let pid = req
                    .params
                    .as_ref()
                    .and_then(|p| p.get("pid"))
                    .and_then(|v| v.as_u64())
                    .and_then(|v| u32::try_from(v).ok());
                match pid {
                    Some(pid) => match crate::performance::lower_process_priority(pid) {
                        Ok(name) => Some(json!({ "pid": pid, "name": name, "lowered": true })),
                        Err(e) => return detailed_error(req, "performance.lower_priority", e),
                    },
                    None => {
                        return error_response(
                            req,
                            "performance.lower_priority expects {pid}",
                        );
                    }
                }
            }
            "performance.trim_process" => {
                let pid = req.params.as_ref().and_then(|p| p.get("pid")).and_then(|v| v.as_u64()).and_then(|v| u32::try_from(v).ok());
                let name = req.params.as_ref().and_then(|p| p.get("name")).and_then(|v| v.as_str()).map(str::to_string);
                match crate::performance::trim_processes(pid, name.as_deref()) {
                    Ok((label, count, bytes)) => Some(json!({ "name": label, "trimmed": count, "bytes_before": bytes })),
                    Err(e) => return detailed_error(req, "performance.trim_process", e),
                }
            }
            "settings.get" => Some(json!(crate::settings::current())),
            "settings.set" => {
                let Some(patch) = req.params.clone() else {
                    return error_response(req, "missing settings object");
                };
                match crate::settings::patch(&patch) {
                    Ok(next) => {
                        // Settings that change engine behaviour take effect on
                        // the next decision (sync tick, new toast, next scan);
                        // anything requiring a restart is documented in the UI.
                        crate::jobs::notify(
                            "event",
                            json!({ "type": "settings.changed", "data": next }),
                        );
                        Some(json!(next))
                    }
                    Err(e) => {
                        return JsonRpcResponse {
                            jsonrpc: "2.0".to_string(),
                            result: None,
                            error: Some(json!(JsonRpcError {
                                code: -32602,
                                message: format!("settings.set: {e:#}"),
                                data: None,
                            })),
                            id: req.id,
                        };
                    }
                }
            }
            // The opt-in Explorer right-click entry (D-054). The app is the only
            // caller, and it brings the labels: they come from its language pack,
            // so the engine never stores a translation for a language it does not
            // know. Per-user HKCU, no elevation, and `enabled:false` removes
            // exactly the keys `enabled:true` wrote.
            "explorer.menu.set" => {
                let params = req.params.clone().unwrap_or_else(|| json!({}));
                let Some(enabled) = params.get("enabled").and_then(|v| v.as_bool()) else {
                    return error_response(req, "explorer.menu.set requires enabled (true|false)");
                };
                let applied = if enabled {
                    let app_path = params
                        .get("app_path")
                        .and_then(|v| v.as_str())
                        .unwrap_or_default()
                        .trim()
                        .to_string();
                    // Labels from the app's pack; English fallback per
                    // missing key so an older UI still registers a
                    // complete submenu.
                    let mut labels = crate::explorer::ExplorerLabels::english();
                    let label = |key: &str, slot: &mut String| {
                        if let Some(v) = params
                            .get("labels")
                            .and_then(|l| l.get(key))
                            .and_then(|v| v.as_str())
                            .map(str::trim)
                            .filter(|v| !v.is_empty())
                        {
                            *slot = v.to_string();
                        }
                    };
                    label("root", &mut labels.root);
                    label("scan", &mut labels.scan);
                    label("deep_scan", &mut labels.deep_scan);
                    label("quarantine", &mut labels.quarantine);
                    label("sandbox", &mut labels.sandbox);
                    label("hash", &mut labels.hash);
                    label("exclude", &mut labels.exclude);
                    label("shred", &mut labels.shred);
                    label("report", &mut labels.report);
                    label("properties", &mut labels.properties);
                    crate::explorer::enable(
                        &crate::explorer::UserRegistry,
                        &app_path,
                        &labels,
                    )
                } else {
                    crate::explorer::disable(&crate::explorer::UserRegistry)
                };
                if let Err(e) = applied {
                    error!("explorer.menu.set failed: {e:#}");
                    return detailed_error(req, "explorer.menu.set", e);
                }
                // The registry is the thing that happened; the flag is the memory
                // of it (so a moved copy refreshes the stale path at next start).
                // Persisting second means a failed write never claims success.
                match crate::settings::patch(&json!({ "explorer_menu": enabled })) {
                    Ok(next) => {
                        crate::jobs::notify(
                            "event",
                            json!({ "type": "settings.changed", "data": next }),
                        );
                        Some(json!({ "enabled": enabled, "settings": next }))
                    }
                    Err(e) => {
                        error!("explorer.menu.set: {e:#}");
                        return detailed_error(req, "explorer.menu.set", e);
                    }
                }
            }
            "update.check" => {
                // Manifest-based self-update check. The URL is the user's own or
                // the channel's compiled-in default (D-046), and this is the only
                // thing that fetches it — there is no timer behind it.
                match crate::update::check().await {
                    Ok(info) => Some(info),
                    Err(e) => { error!("update.check: {e:#}"); return detailed_error(req, "update.check", e); }
                }
            }
            _ => {
                unknown = true;
                warn!("Unknown method: {}", req.method);
                None
            }
        };
        // Distinguish "unknown method" (-32601) from "known method that
        // failed internally" (-32000) so the UI shows honest errors.
        match result {
            Some(res) => JsonRpcResponse {
                jsonrpc: "2.0".to_string(),
                result: Some(res),
                error: None,
                id: req.id,
            },
            None if unknown => JsonRpcResponse {
                jsonrpc: "2.0".to_string(),
                result: None,
                error: Some(json!(JsonRpcError {
                    code: -32601,
                    message: format!("Method not found: {}", req.method),
                    data: None,
                })),
                id: req.id,
            },
            None => JsonRpcResponse {
                jsonrpc: "2.0".to_string(),
                result: None,
                error: Some(json!(JsonRpcError {
                    code: -32000,
                    message: format!("Method failed internally: {}", req.method),
                    data: None,
                })),
                id: req.id,
            },
        }
    }
}


/// Where the unix autostart entry lives: a systemd user unit on
/// Linux, a LaunchAgent on macOS. Per-user, no elevation — the same
/// contract as the HKCU Run entry on Windows.
#[cfg(unix)]
fn autostart_path() -> anyhow::Result<std::path::PathBuf> {
    let home = std::env::var_os("HOME")
        .map(std::path::PathBuf::from)
        .ok_or_else(|| anyhow::anyhow!("HOME is not set; cannot place the autostart entry"))?;
    Ok(if cfg!(target_os = "macos") {
        home.join("Library/LaunchAgents/com.kullworks.mics.engine.plist")
    } else {
        // XDG spec: a relative XDG_CONFIG_HOME is ignored.
        let config = std::env::var_os("XDG_CONFIG_HOME")
            .map(std::path::PathBuf::from)
            .filter(|path| path.is_absolute())
            .unwrap_or_else(|| home.join(".config"));
        config.join("systemd/user/mics-engine.service")
    })
}

/// Writes the autostart entry for this engine binary and asks the
/// session manager to pick it up (best effort: the file is the fact,
/// `systemctl --user enable` / `launchctl bootstrap` is the nudge).
#[cfg(unix)]
fn autostart_install() -> anyhow::Result<String> {
    let exe = std::env::current_exe()?;
    let path = autostart_path()?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let text = if cfg!(target_os = "macos") {
        format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
             <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \
             \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
             <plist version=\"1.0\">\n<dict>\n\
             <key>Label</key><string>com.kullworks.mics.engine</string>\n\
             <key>ProgramArguments</key><array><string>{}</string><string>service</string></array>\n\
             <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n",
            exe.display()
        )
    } else {
        // systemd ExecStart quoting: quote the path, escape % (the
        // specifier introducer) and embedded quotes/backslashes, or
        // an install path with spaces silently starts nothing.
        let quoted = format!(
            "\"{}\"",
            exe.display()
                .to_string()
                .replace('%', "%%")
                .replace('\\', "\\\\")
                .replace('"', "\\\"")
        );
        format!(
            "[Unit]\nDescription=MICS engine (collectors, guard, UI IPC)\nAfter=network.target\n\n\
             [Service]\nType=simple\nExecStart={quoted} service\nRestart=on-failure\nRestartSec=2\n\
             RuntimeDirectory=mics\nRuntimeDirectoryMode=0700\n\n\
             [Install]\nWantedBy=default.target\n"
        )
    };
    std::fs::write(&path, text)?;
    if !cfg!(target_os = "macos") {
        let _ = crate::platform::process::ToolCall::new(
            "systemctl (service.install: daemon-reload)",
            "systemctl",
            std::time::Duration::from_secs(15),
        )
        .args(["--user".to_string(), "daemon-reload".to_string()])
        .run();
    }
    let _ = crate::platform::process::ToolCall::new(
        "systemctl (service.install: enable user unit)",
        if cfg!(target_os = "macos") { "launchctl" } else { "systemctl" },
        std::time::Duration::from_secs(15),
    )
    .args(if cfg!(target_os = "macos") {
        vec!["load".to_string(), path.to_string_lossy().into_owned()]
    } else {
        vec![
            "--user".to_string(),
            "enable".to_string(),
            "--now".to_string(),
            "mics-engine.service".to_string(),
        ]
    })
    .run();
    Ok(path.to_string_lossy().into_owned())
}

/// Removes the autostart entry. Removing what is not there is success.
#[cfg(unix)]
fn autostart_remove() -> anyhow::Result<()> {
    let path = autostart_path()?;
    let _ = crate::platform::process::ToolCall::new(
        "systemctl (service.remove: disable user unit)",
        if cfg!(target_os = "macos") { "launchctl" } else { "systemctl" },
        std::time::Duration::from_secs(15),
    )
    .args(if cfg!(target_os = "macos") {
        vec!["unload".to_string(), path.to_string_lossy().into_owned()]
    } else {
        vec![
            "--user".to_string(),
            "disable".to_string(),
            "--now".to_string(),
            "mics-engine.service".to_string(),
        ]
    })
    .run();
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.into()),
    }
}


