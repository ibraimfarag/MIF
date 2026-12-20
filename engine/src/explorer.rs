//! The Explorer right-click submenu ("MICS" -> scan, deep scan, ...).
//!
//! This is the *opt-in* copy of the menu (D-054, submenu D-081). The
//! installer writes the same keys for the user who installed MICS; a
//! portable copy registers nothing until the user turns the entry on in
//! Settings, because a portable app that writes registry keys the moment
//! it first runs is exactly the behaviour people install portable apps
//! to avoid.
//!
//! The whole registration is per-user (`HKEY_CURRENT_USER`), so it needs
//! no elevation and leaves nothing machine-wide behind — an admin
//! install still writes the invoking user's hive, which is the scope
//! Explorer reads for that user:
//!
//! ```text
//! HKCU\Software\Classes\<class>\shell\MICS                 MUIVerb=MICS, Icon, SubCommands=""
//! HKCU\Software\Classes\<class>\shell\MICS\shell\01-scan  MUIVerb=<label>
//! HKCU\Software\Classes\<class>\shell\MICS\shell\01-scan\command
//!     (default) = "<exe>" --explorer-action scan --path "%1"
//! ```
//!
//! Classes are `*` (any file), `Directory`, `Directory\Background`
//! (empty space inside a folder, `%V`) and `Drive`. Explorer invokes a
//! verb once per selected item on a multi-selection; the app coalesces
//! the burst of launches into one batch action (D-081), so selecting
//! ten files and choosing Scan is one scan of ten targets, not ten
//! windows. The numbered subkey names pin the submenu order Explorer
//! shows (it sorts subcommands by key name).

use anyhow::{bail, Context, Result};

/// The verb's key name under every class. Changing it orphans the old tree, so
/// it is part of the persisted shape: `disable` removes exactly this name.
pub const VERB_NAME: &str = "MICS";

/// `*` = any file, `Directory` = a folder, `Directory\Background` = the empty
/// space inside a folder, `Drive` = a drive root.
pub const CLASSES: [&str; 4] = [r"*", r"Directory", r"Directory\Background", r"Drive"];

/// The submenu actions, in display order: (numbered subkey, action id the
/// app parses from `--explorer-action`).
pub const ACTIONS: [(&str, &str); 9] = [
    ("01-scan", "scan"),
    ("02-deep-scan", "deep-scan"),
    ("03-quarantine", "quarantine"),
    ("04-sandbox", "sandbox"),
    ("05-hash", "hash"),
    ("06-exclude", "exclude"),
    ("07-shred", "shred"),
    ("08-report", "report"),
    ("09-properties", "properties"),
];

/// Every label the submenu needs, in the caller's language. The engine
/// keeps no copy of its own except the English fallback the installer
/// also writes, so a language added next month needs no engine change.
#[derive(Debug, Clone)]
pub struct ExplorerLabels {
    pub root: String,
    pub scan: String,
    pub deep_scan: String,
    pub quarantine: String,
    pub sandbox: String,
    pub hash: String,
    pub exclude: String,
    pub shred: String,
    pub report: String,
    pub properties: String,
}

impl ExplorerLabels {
    pub fn english() -> Self {
        Self {
            root: "MICS".into(),
            scan: "Scan with MICS".into(),
            deep_scan: "Deep scan with MICS".into(),
            quarantine: "Quarantine with MICS".into(),
            sandbox: "Test in Developer Lab (Sandbox)".into(),
            hash: "Hash & reputation".into(),
            exclude: "Exclude from MICS scans".into(),
            shred: "Shred securely with MICS".into(),
            report: "MICS report".into(),
            properties: "MICS properties".into(),
        }
    }

    fn for_action(&self, action: &str) -> &str {
        match action {
            "scan" => &self.scan,
            "deep-scan" => &self.deep_scan,
            "quarantine" => &self.quarantine,
            "sandbox" => &self.sandbox,
            "hash" => &self.hash,
            "exclude" => &self.exclude,
            "shred" => &self.shred,
            "report" => &self.report,
            _ => &self.properties,
        }
    }

    fn all(&self) -> [&str; 10] {
        [
            &self.root, &self.scan, &self.deep_scan, &self.quarantine,
            &self.sandbox, &self.hash, &self.exclude, &self.shred,
            &self.report, &self.properties,
        ]
    }
}

/// One registry value to write: the key (relative to `HKEY_CURRENT_USER`), the
/// value name (`""` is the key's default value), and the text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VerbValue {
    pub subkey: String,
    pub name: String,
    pub value: String,
}

/// The three keys that make up the entry, and the exact set `disable` removes.
pub fn verb_keys() -> Vec<String> {
    CLASSES
        .iter()
        .map(|class| format!(r"Software\Classes\{class}\shell\{VERB_NAME}"))
        .collect()
}

/// The command one submenu action runs. The action id is ours (from
/// [`ACTIONS`]), never user input; the selection is Explorer's placeholder.
pub fn action_command(app_path: &str, action: &str, selection: &str) -> String {
    format!("\"{app_path}\" --explorer-action {action} --path \"{selection}\"")
}

/// Every value the submenu needs, for one language.
pub fn verb_entries(app_path: &str, labels: &ExplorerLabels) -> Vec<VerbValue> {
    // Per class: root (MUIVerb, Icon, SubCommands) + per action
    // (MUIVerb, Icon, command).
    let mut values = Vec::with_capacity(CLASSES.len() * (3 + ACTIONS.len() * 3));
    for class in CLASSES {
        let selection = if class == r"Directory\Background" { "%V" } else { "%1" };
        let root = format!(r"Software\Classes\{class}\shell\{VERB_NAME}");
        for (name, value) in [
            ("MUIVerb", labels.root.as_str()),
            ("Icon", app_path),
            // Empty SubCommands + a `shell` subkey tree is Explorer's
            // cascading-menu shape (no COM handler needed).
            ("SubCommands", ""),
        ] {
            values.push(VerbValue {
                subkey: root.clone(),
                name: name.to_string(),
                value: value.to_string(),
            });
        }
        for (subkey_name, action) in ACTIONS {
            let verb = format!(r"{root}\shell\{subkey_name}");
            values.push(VerbValue {
                subkey: verb.clone(),
                name: "MUIVerb".to_string(),
                value: labels.for_action(action).to_string(),
            });
            values.push(VerbValue {
                subkey: verb.clone(),
                name: "Icon".to_string(),
                value: app_path.to_string(),
            });
            values.push(VerbValue {
                subkey: format!(r"{verb}\command"),
                name: String::new(),
                value: action_command(app_path, action, selection),
            });
        }
    }
    values
}

/// The part of a verb command line that names the executable: the first quoted
/// run, or the text up to the first space. Kept next to the writer so the two
/// cannot drift: `is_registered` reads back exactly what registration wrote.
pub fn command_exe(command: &str) -> &str {
    let trimmed = command.trim();
    match trimmed.strip_prefix('"') {
        Some(rest) => rest.split('"').next().unwrap_or(rest),
        None => trimmed.split(' ').next().unwrap_or(trimmed),
    }
}

/// The one seam between this module and the machine: a test's fake registry
/// implements it, and so does [`UserRegistry`].
pub trait VerbRegistry {
    /// Create the key if needed and set one value.
    fn set_value(&self, subkey: &str, name: &str, value: &str) -> Result<()>;
    /// Remove the key and everything below it; a missing key is success.
    fn delete_tree(&self, subkey: &str) -> Result<()>;
    /// Read a key's default value, `None` when the key or value is absent.
    fn read_default(&self, subkey: &str) -> Result<Option<String>>;
}

/// Refuse a path that cannot be a command's executable, before anything is
/// written. A relative path would be resolved against Explorer's own working
/// directory, and a quote in it would break the command line.
#[allow(unreachable_code, unused_variables)]
fn check_app_path(app_path: &str) -> Result<()> {
    // The Explorer verb is a Windows registry entry; there is no
    // Finder/Nautilus counterpart yet, and the switch must say so
    // instead of writing keys nothing reads.
    #[cfg(unix)]
    bail!(
        "the Explorer right-click entry is Windows-only; no Finder/Nautilus          context-menu entry exists on this platform yet"
    );
    #[cfg(windows)]
    {
    let path = std::path::Path::new(app_path);
    if !path.is_absolute() {
        bail!("app_path must be absolute: {app_path}");
    }
    if !app_path.to_ascii_lowercase().ends_with(".exe") {
        bail!("app_path must name an .exe: {app_path}");
    }
    if app_path.contains('"') || app_path.chars().any(char::is_control) {
        bail!("app_path contains a character a command line cannot carry");
    }
    Ok(())
    }
}

fn check_label(label: &str) -> Result<()> {
    if label.trim().is_empty() {
        bail!("the menu label must not be empty");
    }
    if label.chars().any(char::is_control) {
        bail!("the menu label contains a control character");
    }
    Ok(())
}

/// Write the entry (idempotent: the same values are simply set again).
pub fn enable(
    registry: &dyn VerbRegistry,
    app_path: &str,
    labels: &ExplorerLabels,
) -> Result<()> {
    check_app_path(app_path)?;
    for label in labels.all() {
        check_label(label)?;
    }
    // Start from nothing. The pre-submenu registration (one verb with a
    // `command` subkey and a default label) left those behind when the
    // submenu was written over it, and a root that still carries its own
    // command renders the cascading arrow but opens no submenu. Deleting
    // each verb tree first makes enable idempotent over every older shape.
    for key in verb_keys() {
        registry
            .delete_tree(&key)
            .with_context(|| format!("could not clear the old Explorer entry at HKCU\\{key}"))?;
    }
    for value in verb_entries(app_path, labels) {
        registry
            .set_value(&value.subkey, &value.name, &value.value)
            .with_context(|| {
                format!(
                    "could not write the Explorer entry at HKCU\\{}{}",
                    value.subkey,
                    if value.name.is_empty() { "" } else { " / " }
                )
            })?;
    }
    // Explorer caches menu text, but it does not lie about what is in the
    // registry. Reading the scan commands back turns "the write silently did
    // not take" into an error the switch can show instead of a menu item that
    // never appears.
    if !is_registered(registry, app_path)? {
        bail!("the Explorer entry was written but could not be read back");
    }
    Ok(())
}

/// Remove the entry. Removing what is not there is success, so turning the
/// switch off twice is not an error.
pub fn disable(registry: &dyn VerbRegistry) -> Result<()> {
    for key in verb_keys() {
        registry
            .delete_tree(&key)
            .with_context(|| format!("could not remove HKCU\\{key}"))?;
    }
    Ok(())
}

/// Whether the entry at [app_path] is the one currently registered.
///
/// Used at startup so a portable copy whose folder moved refreshes the dead path
/// (and so an installed copy, whose installer wrote the same keys, shows the
/// switch in the state the machine is actually in).
pub fn is_registered(registry: &dyn VerbRegistry, app_path: &str) -> Result<bool> {
    for class in CLASSES {
        let key = format!(r"Software\Classes\{class}\shell\{VERB_NAME}\shell\01-scan\command");
        let Some(command) = registry.read_default(&key)? else {
            return Ok(false);
        };
        if !command_exe(&command).eq_ignore_ascii_case(app_path) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// The real registry, under the signed-in user's own hive.
pub struct UserRegistry;

#[cfg(windows)]
mod win {
    use super::VerbRegistry;
    use anyhow::{bail, Result};
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
    use windows::Win32::System::Registry::{
        RegCloseKey, RegCreateKeyExW, RegDeleteTreeW, RegGetValueW, RegSetValueExW, HKEY,
        HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_OPTION_NON_VOLATILE, REG_SZ, RRF_RT_REG_SZ,
    };

    fn to_wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn sz_bytes(s: &str) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(s.len() * 2 + 2);
        for unit in s.encode_utf16() {
            bytes.extend_from_slice(&unit.to_le_bytes());
        }
        bytes.extend_from_slice(&[0, 0]);
        bytes
    }

    impl VerbRegistry for super::UserRegistry {
        fn set_value(&self, subkey: &str, name: &str, value: &str) -> Result<()> {
            let key_path = to_wide(subkey);
            let mut key = HKEY::default();
            let created = unsafe {
                RegCreateKeyExW(
                    HKEY_CURRENT_USER,
                    PCWSTR(key_path.as_ptr()),
                    None,
                    PCWSTR::null(),
                    REG_OPTION_NON_VOLATILE,
                    KEY_WRITE | KEY_READ,
                    None,
                    &mut key,
                    None,
                )
            };
            if created != ERROR_SUCCESS {
                bail!("RegCreateKeyExW failed ({})", created.0);
            }
            let value_name = to_wide(name);
            let data = sz_bytes(value);
            let written = unsafe {
                RegSetValueExW(
                    key,
                    PCWSTR(value_name.as_ptr()),
                    None,
                    REG_SZ,
                    Some(data.as_slice()),
                )
            };
            unsafe {
                let _ = RegCloseKey(key);
            }
            if written != ERROR_SUCCESS {
                bail!("RegSetValueExW failed ({})", written.0);
            }
            Ok(())
        }

        fn delete_tree(&self, subkey: &str) -> Result<()> {
            let key_path = to_wide(subkey);
            let removed = unsafe { RegDeleteTreeW(HKEY_CURRENT_USER, PCWSTR(key_path.as_ptr())) };
            if removed != ERROR_SUCCESS && removed != ERROR_FILE_NOT_FOUND {
                bail!("RegDeleteTreeW failed ({})", removed.0);
            }
            Ok(())
        }

        fn read_default(&self, subkey: &str) -> Result<Option<String>> {
            let key_path = to_wide(subkey);
            let mut len: u32 = 0;
            let probe = unsafe {
                RegGetValueW(
                    HKEY_CURRENT_USER,
                    PCWSTR(key_path.as_ptr()),
                    PCWSTR::null(),
                    RRF_RT_REG_SZ,
                    None,
                    None,
                    Some(&mut len),
                )
            };
            if probe != ERROR_SUCCESS || len < 2 {
                return Ok(None);
            }
            let mut buffer = vec![0u8; len as usize];
            let read = unsafe {
                RegGetValueW(
                    HKEY_CURRENT_USER,
                    PCWSTR(key_path.as_ptr()),
                    PCWSTR::null(),
                    RRF_RT_REG_SZ,
                    None,
                    Some(buffer.as_mut_ptr() as *mut _),
                    Some(&mut len),
                )
            };
            if read != ERROR_SUCCESS {
                return Ok(None);
            }
            let units: Vec<u16> = buffer
                .as_chunks::<2>()
                .0
                .iter()
                .map(|pair| u16::from_le_bytes(*pair))
                .take_while(|unit| *unit != 0)
                .collect();
            Ok(Some(String::from_utf16_lossy(&units)))
        }
    }
}

#[cfg(not(windows))]
impl VerbRegistry for UserRegistry {
    fn set_value(&self, _subkey: &str, _name: &str, _value: &str) -> Result<()> {
        bail!("the Explorer entry is a Windows feature")
    }
    fn delete_tree(&self, _subkey: &str) -> Result<()> {
        // Turning the switch off when nothing was ever written is
        // success, as on Windows.
        Ok(())
    }
    fn read_default(&self, _subkey: &str) -> Result<Option<String>> {
        Ok(None)
    }
}

