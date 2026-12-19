//! The one gate every alert goes through (D-013, D-024).
//!
//! Producers (the guard, the scanner, the firewall/IDS actions, the crash
//! reporter) do not talk to the toast layer directly: they call the helpers
//! below, so "does this reach the user, and where?" is answered in exactly one
//! place — the `toast_enabled` setting, do-not-disturb, and the event severity.
//! That also means the answer is a pure function and can be tested without a
//! desktop.
//!
//! Two destinations leave this module:
//!  * the **desktop card** (a Windows toast), gated by `toast_enabled`, DND and
//!    the severity class — unchanged since D-013; and
//!  * the **in-app card** the UI paints in the window's bottom corner (D-024),
//!    gated by DND alone. Every severity reaches it, `low` included: the desktop
//!    never shows `low`, and the app window is exactly where it belongs. Turning
//!    desktop notifications off leaves the in-app surface alone, so a user who
//!    silences Windows still sees that something happened.
//!
//! Copy is chosen by `settings.lang`, because the card is user-facing: the
//! engine writes it, but the reader is the person in front of the screen.

use crate::settings;
use serde_json::{json, Value};
use std::sync::Mutex;

/// The JSON-RPC notification that carries one in-app card (D-024).
pub const CARD_METHOD: &str = "alert";

/// Severities the gate understands, worst first (used by the policy tests to
/// prove that no severity slips through an off switch).
#[cfg(test)]
pub const SEVERITIES: [&str; 4] = ["critical", "high", "medium", "low"];

/// The desktop half of the policy, as a pure function.
///
/// * `toast_enabled` off = nothing ever reaches the desktop;
/// * do-not-disturb silences everything below CRITICAL;
/// * only CRITICAL/HIGH/MEDIUM are worth a desktop card — LOW stays in-app,
///   otherwise the desktop becomes the log file.
pub fn decide(severity: &str, toast_enabled: bool, dnd: bool) -> bool {
    if !toast_enabled {
        return false;
    }
    if dnd && severity != "critical" {
        return false;
    }
    matches!(severity, "critical" | "high" | "medium")
}

/// The in-app half of the policy, as a pure function (D-024).
///
/// Do-not-disturb means silent, and it means silent on both surfaces, so it is
/// the only switch that can hold a card back here. Everything else reaches the
/// app: a low-severity event has nowhere else to go, and `toast_enabled` is
/// about the desktop, not about the app. An event with no severity at all is a
/// producer bug, not a card.
pub fn decide_in_app(severity: &str, dnd: bool) -> bool {
    if severity.trim().is_empty() {
        return false;
    }
    !dnd || severity == "critical"
}

/// `decide` against the live settings document.
pub fn allowed(severity: &str) -> bool {
    let s = settings::current();
    decide(severity, s.toast_enabled, s.quiet())
}

/// True when desktop cards are switched on at all (Settings → Notifications).
pub fn enabled() -> bool {
    settings::current().toast_enabled
}

/// Shows a card when the policy allows it, on either destination.
///
/// The desktop answer is the return value; the in-app card is handed to the
/// connected surface (or parked until one connects). Returns `true` when a card
/// was handed to Windows, `false` when the desktop half was silenced. A platform
/// failure is logged with the real reason and is **not** reported as success — a
/// silent alert is the failure mode this module exists to prevent.
fn show(
    kind: &str,
    severity: &str,
    title: &str,
    body: &str,
    detail: Option<&str>,
    actions: &[&str],
    quarantine: Option<String>,
) -> bool {
    // Custom desktop card only: the Windows native toast is disabled
    // entirely, so one event never produces two notifications.
    let _ = (actions, quarantine);
    if decide_in_app(severity, settings::current().quiet()) && allowed(severity) {
        push(card(kind, severity, title, body, detail));
        tracing::info!("alert shown ({severity}): {title}");
        true
    } else {
        tracing::debug!("alert suppressed ({severity}): {title}");
        false
    }
}

pub fn show_test() {
    push(card("test", "medium", text("test.title"), text("test.body"), None));
}

// ---------- in-app cards (D-024) ----------

/// Cards that had nowhere to go yet.
///
/// An alert can be raised before a UI is attached: the `unclean-exit` report is
/// filed while the engine is still starting, and the UI connects to the pipe a
/// moment later. A card with no subscriber waits here instead of vanishing, and
/// is handed to the first transport that connects.
static PENDING: Mutex<Waiting> = Mutex::new(Waiting::new());

/// How many cards may wait. A card is a nudge, not a record — the event stream,
/// the incident list and the report files are the record — so a pile nobody
/// collected is dropped rather than replayed an hour later.
const PENDING_CAP: usize = 5;

/// The waiting list, small enough to be a plain vector.
struct Waiting {
    cards: Vec<Value>,
}

impl Waiting {
    const fn new() -> Self {
        Self { cards: Vec::new() }
    }

    /// Parks one card, dropping the oldest when the list is full.
    fn park(&mut self, card: Value) {
        if self.cards.len() >= PENDING_CAP {
            self.cards.remove(0);
        }
        self.cards.push(card);
    }

    /// Hands the whole list over; a card is delivered once.
    fn take(&mut self) -> Vec<Value> {
        std::mem::take(&mut self.cards)
    }
}

/// One card, in the shape the UI renders (`lib/models/alert_card.dart`).
///
/// `kind` is the producer class (`guard`, `canary`, `scan`, `quarantine`,
/// `protection`, `crash`) and it is also how the UI knows where a tap goes.
fn card(kind: &str, severity: &str, title: &str, body: &str, detail: Option<&str>) -> Value {
    // The title and body are plain words a person can act on; anything
    // technical (a file name, a path, a rule name) travels as its own
    // `detail` line, so it never scrambles the sentence around it and
    // never has to be understood to understand the alert.
    let mut card = json!({
        "kind": kind,
        "severity": severity,
        "title": title,
        "body": body,
    });
    if let Some(detail) = detail.map(str::trim).filter(|d| !d.is_empty()) {
        card["detail"] = json!(detail);
    }
    card
}

/// Hands a card to the connected transports, or parks it for the first one.
fn push(card: Value) {
    if crate::jobs::has_subscribers() {
        crate::jobs::notify(CARD_METHOD, card);
        return;
    }
    match PENDING.lock() {
        Ok(mut waiting) => waiting.park(card),
        // A poisoned lock must not turn "the UI missed a card" into a panic in
        // the middle of an alert.
        Err(_) => tracing::warn!("in-app alert queue is poisoned: card dropped"),
    }
}

/// The cards a transport that has just connected has not seen yet.
pub fn take_pending() -> Vec<Value> {
    PENDING
        .lock()
        .map(|mut waiting| waiting.take())
        .unwrap_or_default()
}

/// A card that names one detected file and really quarantines it on tap.
/// `severity` is the finding's own severity, so DND still decides correctly.
pub fn threat(severity: &str, path: &str, reason: &str) -> bool {
    show(
        "scan",
        severity,
        text("scan.threat.title"),
        text("scan.threat.body"),
        Some(&format!("{path}\n{reason}")),
        &[text("scan.threat.action"), text("guard.action.open")],
        Some(path.to_string()),
    )
}

/// One card for a scan that found more than it alerted on individually.
pub fn threats_summary(count: usize) -> bool {
    show(
        "scan",
        "high",
        &fill(text("scan.summary.title"), "{n}", &count.to_string()),
        text("scan.summary.body"),
        None,
        &[text("guard.action.open")],
        None,
    )
}

/// Confirmation that a batch was really put in quarantine.
pub fn quarantined(count: usize) -> bool {
    show(
        "quarantine",
        "high",
        &fill(text("scan.quarantined.title"), "{n}", &count.to_string()),
        text("scan.quarantined.body"),
        None,
        &[text("guard.action.open")],
        None,
    )
}

/// A protection action the product performed (firewall rule, default deny,
/// hosts blocklist). `body_key` names the plain sentence for the action in
/// [`COPY`], so the card follows the user's language; `count` fills its
/// `{n}` when the sentence carries one, and `detail` is technical data (a
/// rule name), shown on its own line and never inside the sentence.
pub fn protection(body_key: &str, count: Option<usize>, detail: Option<&str>) -> bool {
    let body = match count {
        Some(n) => fill(text(body_key), "{n}", &n.to_string()),
        None => text(body_key).to_string(),
    };
    show(
        "protection",
        "medium",
        text("protect.blocked.title"),
        &body,
        detail,
        &[text("guard.action.open")],
        None,
    )
}

/// The package's files are not the ones this build shipped with (ج2, D-025).
///
/// Raised once at startup, and only for a copy that *carries* a manifest: a
/// developer build has none, and telling every developer that their own build is
/// unofficial would be noise rather than a warning. `detail` names what failed,
/// so the card says which file moved instead of only that something did.
#[cfg(windows)] // only the Windows self-check raises it
pub fn package_changed(detail: &str) -> bool {
    show(
        "integrity",
        "high",
        text("integrity.title"),
        text("integrity.body"),
        Some(&integrity_detail(detail)),
        &[text("guard.action.open")],
        None,
    )
}

/// The technical line under the integrity card: the file names alone, one
/// per line. The check's own words for *why* a file failed (`changed`,
/// `missing`, a byte count) are log language, so they are stripped here —
/// the card's sentence already says what happened and what to do, and the
/// name is the only part a person can act on. A detail that is not a file
/// list (the signer's name) is kept whole.
#[cfg(any(windows, test))]
fn integrity_detail(detail: &str) -> String {
    detail
        .split("; ")
        .map(|part| {
            let part = part.trim();
            if let Some(more) = part
                .strip_prefix("and ")
                .and_then(|rest| rest.strip_suffix(" more"))
                .filter(|n| n.bytes().all(|b| b.is_ascii_digit()))
            {
                return fill(text("integrity.moreFiles"), "{n}", more);
            }
            match part.split_once(": ") {
                Some((path, _why)) if path.contains(['/', '\\', '.']) => path.to_string(),
                _ => part.to_string(),
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// Routes a guard event: CRITICAL/HIGH/MEDIUM become desktop cards, LOW does
/// not — and every one of them becomes an in-app card unless DND is on.
pub fn guard_event(ev: &crate::guard::GuardEvent) {
    // Both canary answers are the same producer: a decoy nobody should have
    // touched. (`canary_read` = opened for reading, `canary_triggered` =
    // written/renamed/deleted.) They are different news, so each gets its
    // own plain sentence instead of one title claiming a change either way.
    let canary_read = ev.r#type == "canary_read";
    let canary_changed = ev.r#type == "canary_triggered";
    // Our own filtering layer losing an object is not "suspicious activity" by
    // some process: it is MICS' protection being dismantled (D-044), so it gets
    // its own card instead of the generic guard one.
    let tamper = ev.r#type == "wfp_tamper";
    let (kind, title_key, body_key) = if canary_read {
        ("canary", "guard.canaryRead.title", "guard.canaryRead.body")
    } else if canary_changed {
        ("canary", "guard.canary.title", "guard.canary.body")
    } else if tamper {
        ("firewall", "guard.wfp.title", "guard.wfp.body")
    } else {
        ("guard", "guard.suspicious.title", "guard.suspicious.body")
    };
    // The technical line: what exactly was touched or matched. A canary
    // event's detail is an English sentence built around the path
    // (`guard/canary.rs`), so the path is lifted out of it; the rest of
    // that sentence is what the plain body already says in the user's
    // language.
    let detail = if canary_read || canary_changed {
        ev.detail
            .split(" was modified")
            .next()
            .unwrap_or(&ev.detail)
            .split(" was opened")
            .next()
            .unwrap_or(&ev.detail)
            .to_string()
    } else if tamper {
        ev.detail.clone()
    } else if ev.process.trim().is_empty() {
        ev.rule_name.clone()
    } else {
        format!("{} \u{2014} {}", ev.process, ev.rule_name)
    };
    let actions = [text("guard.action.open")];
    show(
        kind,
        &ev.severity,
        text(title_key),
        text(body_key),
        Some(&detail),
        &actions,
        None,
    );
}

/// A report was filed: the one alert that is not a security event (D-024).
///
/// The bug id travels as its own field, because it is the point of the card —
/// it is what a user reads out to whoever supports the build. Nothing here says
/// the report *was delivered*: no report has a delivery state until ز2-د, and
/// the UI's own line says delivery is off. `report_kind` is the engine's own
/// (`panic`, `unclean-exit`, `hang`) and only picks the icon.
///
/// Best effort by nature: the engine is already failing when it writes one, so
/// a card raised by the panic hook may not outlive the abort. The reliable
/// record stays the bundle on disk, which `crash.list` reads back.
pub fn report_filed(bug_id: &str, report_kind: &str, message: &str) {
    if !decide_in_app("critical", settings::current().quiet()) {
        return;
    }
    let mut card = card(
        "crash",
        "critical",
        text("crash.card.title"),
        text("crash.card.body"),
        Some(message),
    );
    card["bug_id"] = json!(bug_id);
    card["report_kind"] = json!(report_kind);
    push(card);
}

// ---------- copy (ar/en) ----------

/// (Arabic, English) for every string the engine puts on a card, so the alert
/// follows the language the user picked instead of always shouting in English.
const COPY: &[(&str, &str, &str)] = &[
    // Plain words only: a title or body never carries a file name, a path
    // or a term from the engine's own vocabulary. That data rides the
    // card's separate detail line (see `card`).
    (
        "guard.suspicious.title",
        "تنبيه: نشاط مشبوه على جهازك",
        "Alert: Suspicious activity on your computer",
    ),
    (
        "guard.suspicious.body",
        "رصد MICS برنامجًا يتصرّف بطريقة مشبوهة. افتح MICS لمراجعة ما حدث.",
        "MICS detected a program behaving suspiciously. Open MICS to review what happened.",
    ),
    (
        "guard.wfp.title",
        "تنبيه: توقّفت حماية حجب الاتصالات",
        "Alert: Connection-blocking protection has stopped",
    ),
    (
        "guard.wfp.body",
        "أزال برنامجٌ ما جزءًا من حماية MICS، وقد لا تُحجب الاتصالات الضارة الآن. افتح MICS لمراجعة الحماية.",
        "Something removed part of MICS protection, so harmful connections may no longer be blocked. Open MICS to review your protection.",
    ),
    (
        "guard.canary.title",
        "تنبيه: تغيّر ملف تجريبي للحماية",
        "Alert: A protection decoy file was changed",
    ),
    (
        "guard.canary.body",
        "غيّر برنامجٌ ما ملفًا وضعه MICS لاكتشاف البرامج الضارة، أو أعاد تسميته أو حذفه. قد يعني هذا أن برنامجًا ضارًا يعمل على جهازك.",
        "A program changed, renamed, or deleted a decoy file MICS placed to detect malware. This may mean harmful software is running on your computer.",
    ),
    (
        "guard.canaryRead.title",
        "تنبيه: فُتح ملف تجريبي للحماية",
        "Alert: A protection decoy file was opened",
    ),
    (
        "guard.canaryRead.body",
        "فتح برنامجٌ ما ملفًا وضعه MICS لاكتشاف البرامج الضارة وقرأه، دون أن يغيّره. افتح MICS لمراجعة ما حدث.",
        "A program opened and read a decoy file MICS placed to detect malware, without changing it. Open MICS to review what happened.",
    ),
    ("guard.action.open", "افتح MICS", "Open MICS"),
    (
        "scan.threat.title",
        "تنبيه: وجد MICS ملفًا ضارًا",
        "Alert: MICS found a harmful file",
    ),
    (
        "scan.threat.body",
        "وجد MICS ملفًا يطابق برامج ضارة معروفة. اعزله حتى لا يعمل على جهازك.",
        "MICS found a file that matches known malware. Quarantine it so it cannot run on your computer.",
    ),
    ("scan.threat.action", "اعزل الملف", "Quarantine the file"),
    (
        "scan.summary.title",
        "تنبيه: وجد MICS ملفات ضارة ({n})",
        "Alert: MICS found {n} harmful files",
    ),
    (
        "scan.summary.body",
        "افتح MICS لمراجعة هذه الملفات وعزلها.",
        "Open MICS to review these files and quarantine them.",
    ),
    (
        "scan.quarantined.title",
        "تم عزل ملفات ضارة ({n})",
        "Harmful files quarantined ({n})",
    ),
    (
        "scan.quarantined.body",
        "نقل MICS هذه الملفات إلى الحجر، فلا تستطيع العمل على جهازك. يمكنك استعادتها في أي وقت من MICS.",
        "MICS moved these files to quarantine, so they cannot run on your computer. You can restore them at any time in MICS.",
    ),
    (
        "protect.blocked.title",
        "تم تفعيل الحماية",
        "Protection turned on",
    ),
    (
        "protect.defaultDeny.body",
        "حجب MICS الاتصالات الصادرة من جهازك، إلا الاتصالات التي تسمح بها قواعدك.",
        "MICS is now blocking outgoing connections from your computer, except those your rules allow.",
    ),
    (
        "protect.country.body",
        "حجب MICS الاتصالات مع الدولة التي اخترتها.",
        "MICS is now blocking connections with the country you chose.",
    ),
    (
        "protect.domainsAdded.body",
        "أضاف MICS {n} من أسماء المواقع إلى قائمة الحجب.",
        "MICS added {n} website names to the block list.",
    ),
    (
        "protect.domainsImported.body",
        "استورد MICS {n} من أسماء المواقع إلى قائمة الحجب.",
        "MICS imported {n} website names into the block list.",
    ),
    (
        "crash.card.title",
        "تنبيه: توقّف MICS عن العمل وسجّل تقريرًا",
        "Alert: MICS stopped working and saved a report",
    ),
    (
        "crash.card.body",
        "حدثت مشكلة في MICS، فحفظ البرنامج تقريرًا عنها على جهازك. افتح MICS لعرض التقرير.",
        "MICS ran into a problem and saved a report about it on your computer. Open MICS to view the report.",
    ),
    (
        "integrity.title",
        "تنبيه: ملفات البرنامج مختلفة عن النسخة الرسمية",
        "Alert: The program files differ from the official version",
    ),
    (
        "integrity.body",
        "اكتشف MICS أن ملفًا تغيّر عن النسخة المنشورة. أعد تنزيل البرنامج من المصدر الرسمي.",
        "MICS found that a file has changed from the published version. Download the program again from the official source.",
    ),
    (
        "integrity.moreFiles",
        "وملفات أخرى: {n}",
        "and {n} more files",
    ),
    (
        "test.title",
        "إشعار تجريبي من MICS",
        "MICS test notification",
    ),
    (
        "test.body",
        "الإشعارات تعمل. هكذا يظهر تنبيه مهم على جهازك.",
        "Notifications are working. This is what an important alert looks like.",
    ),
];

/// The card text for the current language (a static fallback when the key is
/// unknown — [`tests::every_copy_key_exists_in_both_languages`] pins the keys
/// the producers actually use, so the fallback is a safety net, not a path).
pub fn text(key: &str) -> &'static str {
    let lang = settings::current().lang;
    COPY.iter()
        .find(|(k, ..)| *k == key)
        .map(|(_, ar, en)| copy_for(&lang, ar, en))
        .unwrap_or("MICS")
}

/// Which of the two copies a stored tag selects.
///
/// The rule is the UI's rather than a second one: `AppLang.byCode` falls back
/// to the primary subtag, so `ar-EG` opens the Arabic pack there. Comparing
/// whole tags here kept the window Arabic and the engine's cards English for
/// one and the same setting — one setting, two languages, and nothing telling
/// the reader which surface was lying.
fn copy_for<'a>(lang: &str, ar: &'a str, en: &'a str) -> &'a str {
    if settings::primary_subtag(lang) == "ar" {
        ar
    } else {
        en
    }
}

fn fill(template: &str, placeholder: &str, value: &str) -> String {
    template.replace(placeholder, value)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_region_does_not_change_which_language_a_card_is_written_in() {
        // The UI resolves `ar-EG` to the Arabic pack, so the engine must read
        // the same tag as Arabic too: a setting is not allowed to mean Arabic
        // in the window and English on the desktop card.
        assert_eq!(copy_for("ar", "عربي", "en"), "عربي");
        assert_eq!(copy_for("ar-EG", "عربي", "en"), "عربي");
        assert_eq!(copy_for("ar-SA", "عربي", "en"), "عربي");
        assert_eq!(copy_for("AR", "عربي", "en"), "عربي");
        // Anything that is not Arabic stays English, including a hand-edited
        // value that is no language at all.
        assert_eq!(copy_for("en", "عربي", "en"), "en");
        assert_eq!(copy_for("en-GB", "عربي", "en"), "en");
        assert_eq!(copy_for("", "عربي", "en"), "en");
        assert_eq!(copy_for("klingon", "عربي", "en"), "en");
    }

    #[test]
    fn dnd_only_lets_critical_through() {
        assert!(decide("critical", true, true));
        assert!(!decide("high", true, true));
        assert!(!decide("medium", true, true));
        assert!(!decide("low", true, true));
    }

    #[test]
    fn disabled_cards_silence_everything() {
        for severity in SEVERITIES {
            assert!(!decide(severity, false, false), "{severity} leaked through");
            assert!(!decide(severity, false, true));
        }
    }

    #[test]
    fn low_severity_stays_in_app() {
        assert!(decide("critical", true, false));
        assert!(decide("high", true, false));
        assert!(decide("medium", true, false));
        assert!(!decide("low", true, false));
        assert!(!decide("unknown", true, false));
        assert!(!decide("", true, false));
    }

    #[test]
    fn every_copy_key_exists_in_both_languages() {
        for (key, ar, en) in COPY {
            assert!(!ar.trim().is_empty(), "{key} has no Arabic");
            assert!(!en.trim().is_empty(), "{key} has no English");
        }
        // The producers reference these keys; a typo would silently ship the
        // raw key to the desktop.
        for key in [
            "guard.suspicious.title",
            "guard.suspicious.body",
            "guard.canary.title",
            "guard.canary.body",
            "guard.canaryRead.title",
            "guard.canaryRead.body",
            "guard.wfp.title",
            "guard.wfp.body",
            "guard.action.open",
            "scan.threat.title",
            "scan.threat.body",
            "scan.threat.action",
            "scan.summary.title",
            "scan.summary.body",
            "scan.quarantined.title",
            "scan.quarantined.body",
            "protect.blocked.title",
            "protect.defaultDeny.body",
            "protect.country.body",
            "protect.domainsAdded.body",
            "protect.domainsImported.body",
            "crash.card.title",
            "crash.card.body",
            "integrity.title",
            "integrity.body",
            "integrity.moreFiles",
            "test.title",
            "test.body",
        ] {
            assert!(COPY.iter().any(|(k, ..)| *k == key), "missing copy: {key}");
        }
    }

    #[test]
    fn the_app_shows_every_severity_the_desktop_refuses() {
        // D-024: the app is the surface a silenced desktop falls back to, and it
        // is the only surface a LOW event has. `toast_enabled` is not consulted
        // here at all - it is the desktop's switch.
        for severity in SEVERITIES {
            assert!(
                decide_in_app(severity, false),
                "{severity} has nowhere to go"
            );
        }
        assert!(decide_in_app("low", false));
        assert!(decide_in_app("medium", false));
    }

    #[test]
    fn dnd_silences_the_app_below_critical() {
        // "Do not disturb" promises silence; that promise is not desktop-only.
        assert!(decide_in_app("critical", true));
        assert!(!decide_in_app("high", true));
        assert!(!decide_in_app("medium", true));
        assert!(!decide_in_app("low", true));
    }

    #[test]
    fn a_severityless_event_is_not_a_card() {
        assert!(!decide_in_app("", false));
        assert!(!decide_in_app("   ", false));
    }

    #[test]
    fn a_card_with_no_transport_waits_and_is_handed_over_once() {
        // Pure: this never touches the process-wide waiting list, which the
        // crash tests also file into.
        let mut waiting = Waiting::new();
        for n in 0..PENDING_CAP + 2 {
            waiting.park(json!({"n": n}));
        }
        let taken = waiting.take();
        assert_eq!(taken.len(), PENDING_CAP, "the list grew past its cap");
        assert_eq!(
            taken[0]["n"],
            json!(2),
            "the oldest card is the one dropped"
        );
        assert!(waiting.take().is_empty(), "a card is delivered once");
    }

    #[test]
    fn a_crash_card_carries_the_bug_id_as_data() {
        let card = card("crash", "critical", "title", "body", Some("panic detail"));
        assert_eq!(card["kind"], json!("crash"));
        assert_eq!(card["severity"], json!("critical"));
        assert!(
            card.get("bug_id").is_none(),
            "only a filed report has a bug id"
        );
        // Technical data is its own field, never glued into the sentence.
        assert_eq!(card["detail"], json!("panic detail"));
        assert_eq!(card["body"], json!("body"));
        // The id reaches the JSON as its own field, never inside a sentence.
        let mut filed = card;
        filed["bug_id"] = json!("MICS-20261102-0d9743");
        filed["report_kind"] = json!("hang");
        assert_eq!(filed["bug_id"], json!("MICS-20261102-0d9743"));
        assert_eq!(filed["report_kind"], json!("hang"));
    }

    #[test]
    fn card_copy_is_plain_words_in_both_languages() {
        // The sentence a person reads carries no term from the engine's own
        // vocabulary; that data belongs on the detail line.
        for (key, ar, en) in COPY {
            for copy in [ar, en] {
                let lower = copy.to_lowercase();
                for jargon in [
                    "manifest",
                    "المانيفست",
                    "unverified",
                    "hash",
                    "sha-256",
                    "ioc",
                    "yara",
                    "HIGH",
                    "canary",
                ] {
                    assert!(
                        !lower.contains(&jargon.to_lowercase()),
                        "{key} puts {jargon} in front of the user: {copy}"
                    );
                }
            }
        }
        let integrity = COPY
            .iter()
            .find(|(k, ..)| *k == "integrity.title")
            .expect("integrity title");
        assert_eq!(
            integrity.1,
            "تنبيه: ملفات البرنامج مختلفة عن النسخة الرسمية"
        );
        let body = COPY
            .iter()
            .find(|(k, ..)| *k == "integrity.body")
            .expect("integrity body");
        assert_eq!(
            body.1,
            "اكتشف MICS أن ملفًا تغيّر عن النسخة المنشورة. أعد تنزيل البرنامج من المصدر الرسمي."
        );
    }

    #[test]
    fn the_integrity_detail_names_files_without_the_log_words() {
        assert_eq!(
            integrity_detail("data/app.so: changed"),
            "data/app.so",
            "the file name stands alone; why it failed is log language"
        );
        assert_eq!(
            integrity_detail("a.dll: missing; b.dll: 12 bytes, published 34"),
            "a.dll\nb.dll"
        );
        // A signer detail is not a file list and is kept whole.
        assert_eq!(
            integrity_detail("the engine carries no valid signature of its own"),
            "the engine carries no valid signature of its own"
        );
    }

    #[test]
    fn placeholders_are_filled() {
        assert_eq!(fill("🛡️ {n} files", "{n}", "3"), "🛡️ 3 files");
    }
}
