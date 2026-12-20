//! Diagnostic: build the real Explorer context menu for a path through
//! IContextMenu (the same construction Explorer uses) and print every
//! item, expanding submenus one level. Usage: menu_probe <path>
use windows::core::{Interface, PCWSTR};
use windows::Win32::Foundation::HWND;
use windows::Win32::System::Com::{CoInitializeEx, COINIT_APARTMENTTHREADED};
use windows::Win32::UI::Shell::{
    IContextMenu, IContextMenu2, IShellFolder, SHGetDesktopFolder, CMF_NORMAL,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreatePopupMenu, DestroyMenu, GetMenuItemCount, GetMenuStringW, GetSubMenu, HMENU,
    MF_BYPOSITION,
};

fn menu_items(menu: HMENU, depth: usize, ctx: &IContextMenu) {
    let count = unsafe { GetMenuItemCount(Some(menu)) };
    for i in 0..count {
        let mut buf = vec![0u16; 512];
        let len = unsafe { GetMenuStringW(menu, i as u32, Some(&mut buf), MF_BYPOSITION) };
        let text = String::from_utf16_lossy(&buf[..len.max(0) as usize]);
        if !text.trim().is_empty() {
            println!("{}{}", "  ".repeat(depth), text);
        }
        let sub = unsafe { GetSubMenu(menu, i) };
        if !sub.0.is_null() && depth < 2 {
            // Cascading registry submenus populate lazily on
            // WM_INITMENUPOPUP, exactly as Explorer drives them.
            if let Ok(ctx2) = ctx.cast::<IContextMenu2>() {
                unsafe {
                    let _ = ctx2.HandleMenuMsg(
                        0x0117,
                        windows::Win32::Foundation::WPARAM(sub.0 as usize),
                        windows::Win32::Foundation::LPARAM(i as isize),
                    );
                }
            }
            menu_items(sub, depth + 1, ctx);
        }
    }
}

fn main() {
    let path = std::env::args().nth(1).expect("usage: menu_probe <path>");
    unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).unwrap() };
    let desktop: IShellFolder = unsafe { SHGetDesktopFolder().unwrap() };
    let wide: Vec<u16> = path.encode_utf16().chain([0]).collect();
    let mut pidl = std::ptr::null_mut();
    unsafe {
        desktop
            .ParseDisplayName(HWND::default(), None, PCWSTR(wide.as_ptr()), None, &mut pidl, std::ptr::null_mut())
            .unwrap()
    };
    // Parent folder + child pidl.
    let mut child = std::ptr::null_mut();
    let parent: IShellFolder = unsafe {
        windows::Win32::UI::Shell::SHBindToParent(pidl, Some(&mut child)).unwrap()
    };
    let menu: IContextMenu = unsafe {
        parent
            .GetUIObjectOf(HWND::default(), &[child as *const _], None)
            .unwrap()
    };
    let hmenu = unsafe { CreatePopupMenu().unwrap() };
    unsafe {
        menu.QueryContextMenu(hmenu, 0, 1, 0x7FFF, CMF_NORMAL)
            .unwrap()
    };
    menu_items(hmenu, 0, &menu);
    unsafe { DestroyMenu(hmenu).ok() };
}
