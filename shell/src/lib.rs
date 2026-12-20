//! MICS in the Windows 11 modern (first) Explorer context menu (D-082).
//!
//! The classic registry submenu (D-081) only appears under "Show more
//! options" on Windows 11. The modern menu lists commands registered
//! through `IExplorerCommand` plus package identity, which the sparse
//! package in `installer/msix/SparseAppxManifest.xml` grants to the
//! unpackaged app folder (external location). This DLL is the handler:
//! one root command "MICS" with the same nine subcommands as the classic
//! submenu, each launching `mics_app.exe --explorer-action <id> --path
//! <item>` once per selected item, exactly like the classic verbs, so
//! the app's existing coalescing turns a multi-selection into one batch.
//!
//! The DLL must sit next to `mics_app.exe`; it finds the app from its own
//! module path, never from the registry or the working directory.

#![cfg(windows)]

use std::cell::Cell;
use std::path::PathBuf;
use std::sync::atomic::{AtomicIsize, AtomicU32, Ordering};

use windows::core::{implement, Interface, Ref, Result, BOOL, GUID, HRESULT, IUnknown, PWSTR};
use windows::Win32::Foundation::{CLASS_E_CLASSNOTAVAILABLE, CLASS_E_NOAGGREGATION, E_POINTER, HINSTANCE, S_FALSE, S_OK};
use windows::Win32::System::Com::{CoTaskMemAlloc, IBindCtx, IClassFactory, IClassFactory_Impl};
use windows::Win32::System::LibraryLoader::GetModuleFileNameW;
use windows::Win32::UI::Shell::{
    IEnumExplorerCommand, IEnumExplorerCommand_Impl, IExplorerCommand, IExplorerCommand_Impl,
    IShellItemArray, ECF_HASSUBCOMMANDS, ECS_ENABLED, SIGDN_FILESYSPATH,
};

/// The handler class. The sparse manifest's `com:Class Id` and every
/// `desktop10:Verb Clsid` must carry this exact value.
pub const CLSID_MICS_COMMAND: GUID = GUID::from_u128(0x823a8ab0_40da_4b06_8b2a_a46db1acda9e);

/// (action id the app parses, label) — same order and wording as the
/// classic submenu's English labels (engine `ExplorerLabels::english`).
const ACTIONS: [(&str, &str); 9] = [
    ("scan", "Scan with MICS"),
    ("deep-scan", "Deep scan with MICS"),
    ("quarantine", "Quarantine with MICS"),
    ("sandbox", "Test in Developer Lab (Sandbox)"),
    ("hash", "Hash & reputation"),
    ("exclude", "Exclude from MICS scans"),
    ("shred", "Shred securely with MICS"),
    ("report", "MICS report"),
    ("properties", "MICS properties"),
];

static MODULE: AtomicIsize = AtomicIsize::new(0);
static LOCKS: AtomicU32 = AtomicU32::new(0);

fn module_dir() -> Option<PathBuf> {
    let mut buf = vec![0u16; 32768];
    let len = unsafe {
        GetModuleFileNameW(
            Some(HINSTANCE(MODULE.load(Ordering::SeqCst) as *mut _).into()),
            &mut buf,
        )
    } as usize;
    if len == 0 || len >= buf.len() {
        return None;
    }
    let path = PathBuf::from(String::from_utf16_lossy(&buf[..len]));
    path.parent().map(|p| p.to_path_buf())
}

fn app_exe() -> Option<PathBuf> {
    let exe = module_dir()?.join("mics_app.exe");
    exe.exists().then_some(exe)
}

/// Explorer frees the strings GetTitle/GetIcon return with CoTaskMemFree,
/// so they are allocated with CoTaskMemAlloc, never Rust's allocator.
fn pwstr(text: &str) -> Result<PWSTR> {
    let wide: Vec<u16> = text.encode_utf16().chain([0]).collect();
    let bytes = wide.len() * 2;
    let ptr = unsafe { CoTaskMemAlloc(bytes) } as *mut u16;
    if ptr.is_null() {
        return Err(windows::core::Error::from_hresult(HRESULT(
            0x8007000Eu32 as i32,
        )));
    }
    unsafe { std::ptr::copy_nonoverlapping(wide.as_ptr(), ptr, wide.len()) };
    Ok(PWSTR(ptr))
}

#[implement(IExplorerCommand)]
struct Command {
    /// None = the root "MICS" command; Some(i) = ACTIONS[i].
    action: Option<usize>,
}

impl IExplorerCommand_Impl for Command_Impl {
    fn GetTitle(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        match self.action {
            None => pwstr("MICS"),
            Some(i) => pwstr(ACTIONS[i].1),
        }
    }

    fn GetIcon(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        match app_exe() {
            Some(exe) => pwstr(&exe.to_string_lossy()),
            None => pwstr(""),
        }
    }

    fn GetToolTip(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        pwstr("Machine Intel Cyber Security")
    }

    fn GetCanonicalName(&self) -> Result<GUID> {
        Ok(CLSID_MICS_COMMAND)
    }

    fn GetState(&self, _items: Ref<IShellItemArray>, _slow: BOOL) -> Result<u32> {
        Ok(ECS_ENABLED.0 as u32)
    }

    fn Invoke(&self, items: Ref<IShellItemArray>, _ctx: Ref<IBindCtx>) -> Result<()> {
        let Some(i) = self.action else {
            return Ok(()); // root only opens the submenu
        };
        let Some(exe) = app_exe() else {
            return Ok(());
        };
        let Some(items) = items.as_ref() else {
            return Ok(());
        };
        let count = unsafe { items.GetCount() }.unwrap_or(0);
        for index in 0..count {
            let Ok(item) = (unsafe { items.GetItemAt(index) }) else {
                continue;
            };
            let Ok(name) = (unsafe { item.GetDisplayName(SIGDN_FILESYSPATH) }) else {
                continue;
            };
            let path = unsafe { name.to_string() }.unwrap_or_default();
            unsafe { windows::Win32::System::Com::CoTaskMemFree(Some(name.0 as *const _)) };
            if path.is_empty() {
                continue;
            }
            // One launch per item, same contract as the classic verbs:
            // the app coalesces the burst into one batch action.
            let _ = std::process::Command::new(&exe)
                .args(["--explorer-action", ACTIONS[i].0, "--path", &path])
                .spawn();
        }
        Ok(())
    }

    fn GetFlags(&self) -> Result<u32> {
        Ok(if self.action.is_none() {
            ECF_HASSUBCOMMANDS.0 as u32
        } else {
            0
        })
    }

    fn EnumSubCommands(&self) -> Result<IEnumExplorerCommand> {
        let enumerator: IEnumExplorerCommand = SubCommands {
            next: Cell::new(0),
        }
        .into();
        Ok(enumerator)
    }
}

#[implement(IEnumExplorerCommand)]
struct SubCommands {
    next: Cell<usize>,
}

impl IEnumExplorerCommand_Impl for SubCommands_Impl {
    fn Next(
        &self,
        celt: u32,
        commands: *mut Option<IExplorerCommand>,
        fetched: *mut u32,
    ) -> HRESULT {
        if commands.is_null() {
            return E_POINTER;
        }
        let mut done = 0u32;
        while done < celt && self.next.get() < ACTIONS.len() {
            let command: IExplorerCommand = Command {
                action: Some(self.next.get()),
            }
            .into();
            unsafe { *commands.add(done as usize) = Some(command) };
            self.next.set(self.next.get() + 1);
            done += 1;
        }
        if !fetched.is_null() {
            unsafe { *fetched = done };
        }
        if done == celt {
            S_OK
        } else {
            S_FALSE
        }
    }

    fn Skip(&self, celt: u32) -> Result<()> {
        let next = (self.next.get() + celt as usize).min(ACTIONS.len());
        self.next.set(next);
        Ok(())
    }

    fn Reset(&self) -> Result<()> {
        self.next.set(0);
        Ok(())
    }

    fn Clone(&self) -> Result<IEnumExplorerCommand> {
        Ok(SubCommands {
            next: Cell::new(self.next.get()),
        }
        .into())
    }
}

#[implement(IClassFactory)]
struct Factory;

impl IClassFactory_Impl for Factory_Impl {
    fn CreateInstance(
        &self,
        outer: Ref<IUnknown>,
        riid: *const GUID,
        object: *mut *mut std::ffi::c_void,
    ) -> Result<()> {
        if outer.is_some() {
            return Err(CLASS_E_NOAGGREGATION.into());
        }
        if object.is_null() || riid.is_null() {
            return Err(E_POINTER.into());
        }
        let command: IExplorerCommand = Command { action: None }.into();
        unsafe { command.query(&*riid, object).ok() }
    }

    fn LockServer(&self, lock: BOOL) -> Result<()> {
        if lock.as_bool() {
            LOCKS.fetch_add(1, Ordering::SeqCst);
        } else {
            LOCKS.fetch_sub(1, Ordering::SeqCst);
        }
        Ok(())
    }
}

#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "system" fn DllGetClassObject(
    clsid: *const GUID,
    riid: *const GUID,
    object: *mut *mut std::ffi::c_void,
) -> HRESULT {
    if clsid.is_null() || riid.is_null() || object.is_null() {
        return E_POINTER;
    }
    if unsafe { *clsid } != CLSID_MICS_COMMAND {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    let factory: IClassFactory = Factory.into();
    unsafe { factory.query(&*riid, object) }
}

#[no_mangle]
pub extern "system" fn DllCanUnloadNow() -> HRESULT {
    if LOCKS.load(Ordering::SeqCst) == 0 {
        S_OK
    } else {
        S_FALSE
    }
}

#[no_mangle]
pub extern "system" fn DllMain(
    instance: HINSTANCE,
    reason: u32,
    _reserved: *mut std::ffi::c_void,
) -> BOOL {
    const DLL_PROCESS_ATTACH: u32 = 1;
    if reason == DLL_PROCESS_ATTACH {
        MODULE.store(instance.0 as isize, Ordering::SeqCst);
    }
    BOOL(1)
}
