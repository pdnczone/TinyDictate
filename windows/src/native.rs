use super::*;
use std::sync::atomic::{AtomicUsize, Ordering::*};
use windows_sys::Win32::Graphics::Gdi::*;

static OWNER: AtomicUsize = AtomicUsize::new(0);
static KEY: AtomicUsize = AtomicUsize::new(0);
static MOUSE: AtomicUsize = AtomicUsize::new(0);
static TASKBAR: AtomicUsize = AtomicUsize::new(0);
static DARK: AtomicUsize = AtomicUsize::new(0);
pub const TRAY: u32 = WM_APP + 1;
pub const EDGE: u32 = WM_APP + 2;
pub const BUTTON: u32 = WM_APP + 3;
pub const READY: u32 = WM_APP + 4;
pub const TIMER: u32 = WM_APP + 6;
pub const READD: u32 = WM_APP + 7;
pub const KEYS: [u16; 6] = [
    VK_RMENU,
    VK_LCONTROL,
    VK_RCONTROL,
    VK_LMENU,
    VK_RWIN,
    VK_F20,
];

pub fn configure(s: &Settings) {
    KEY.store(KEYS[s.key] as usize, Relaxed);
    MOUSE.store(s.mouse, Relaxed);
}
fn edge(source: usize, down: bool) {
    unsafe {
        PostMessageW(OWNER.load(Relaxed) as HWND, EDGE, source, down as isize);
    }
}
unsafe extern "system" fn keyboard(code: i32, w: usize, l: isize) -> isize {
    unsafe {
        if code == HC_ACTION as i32 {
            let k = &*(l as *const KBDLLHOOKSTRUCT);
            if k.flags & LLKHF_INJECTED == 0 {
                let down = matches!(w as u32, WM_KEYDOWN | WM_SYSKEYDOWN);
                if k.vkCode as usize == KEY.load(Relaxed) {
                    edge(1, down);
                    if k.vkCode == VK_F20 as u32 {
                        return 1;
                    }
                } else if down {
                    // Forward only cancellation, never the character or virtual key.
                    edge(if k.vkCode == VK_ESCAPE as u32 { 4 } else { 0 }, true);
                }
            }
        }
        CallNextHookEx(null_mut(), code, w, l)
    }
}
unsafe extern "system" fn mouse(code: i32, w: usize, l: isize) -> isize {
    unsafe {
        let binding = MOUSE.load(Relaxed);
        if code == HC_ACTION as i32 && binding != 0 {
            let m = &*(l as *const MSLLHOOKSTRUCT);
            let button = match w as u32 {
                WM_MBUTTONDOWN | WM_MBUTTONUP => 1,
                WM_XBUTTONDOWN | WM_XBUTTONUP => 1 + (m.mouseData >> 16) as usize,
                _ => 0,
            };
            if m.flags & LLMHF_INJECTED == 0 && button == binding {
                edge(2, matches!(w as u32, WM_MBUTTONDOWN | WM_XBUTTONDOWN));
                return 1;
            }
        }
        CallNextHookEx(null_mut(), code, w, l)
    }
}

thread_local! {static QUEUE:std::cell::RefCell<std::collections::VecDeque<(u32,usize,isize)>>=const{std::cell::RefCell::new(std::collections::VecDeque::new())};}
pub fn next() -> Option<(u32, usize, isize)> {
    QUEUE.with_borrow_mut(|q| q.pop_front())
}
fn queue(m: u32, w: usize, l: isize) {
    QUEUE.with_borrow_mut(|q| q.push_back((m, w, l)))
}

// Never borrow App across a call to user32. Modal menus and controls reenter this callback.
unsafe extern "system" fn proc(h: HWND, m: u32, w: usize, l: isize) -> isize {
    unsafe {
        match m {
            WM_CLOSE => queue(BUTTON, 21, 0),
            WM_COMMAND if w >> 16 == 0 => queue(BUTTON, w & 0xffff, 0),
            WM_TIMER => queue(TIMER, w, l),
            EDGE | READY => queue(m, w, l),
            TRAY if l as u32 == WM_LBUTTONUP => queue(BUTTON, 31, 0),
            TRAY if l as u32 == WM_RBUTTONUP => queue(TRAY, 0, 0),
            WM_SETTINGCHANGE => {
                DARK.store(settings::dark() as usize, Relaxed);
                InvalidateRect(h, null(), 1);
            }
            WM_ERASEBKGND if DARK.load(Relaxed) != 0 => {
                let mut r = RECT::default();
                GetClientRect(h, &mut r);
                SetDCBrushColor(w as HDC, 0x211e1d);
                FillRect(w as HDC, &r, GetStockObject(DC_BRUSH));
                return 1;
            }
            WM_CTLCOLORSTATIC | WM_CTLCOLORBTN | WM_CTLCOLOREDIT | WM_CTLCOLORLISTBOX
                if DARK.load(Relaxed) != 0 =>
            {
                let dc = w as HDC;
                let bg = if matches!(m, WM_CTLCOLOREDIT | WM_CTLCOLORLISTBOX) {
                    0x302c2a
                } else {
                    0x211e1d
                };
                SetTextColor(dc, 0xfaf8f6);
                SetBkColor(dc, bg);
                SetDCBrushColor(dc, bg);
                return GetStockObject(DC_BRUSH) as isize;
            }
            _ if m as usize == TASKBAR.load(Relaxed) => queue(READD, 0, 0),
            _ => return DefWindowProcW(h, m, w, l),
        }
        0
    }
}
pub fn tray(h: HWND, action: u32, tip: &str) -> bool {
    unsafe {
        let mut data = NOTIFYICONDATAW {
            cbSize: size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: h,
            uID: 1,
            uFlags: NIF_ICON | NIF_TIP | NIF_MESSAGE,
            uCallbackMessage: TRAY,
            hIcon: LoadIconW(GetModuleHandleW(null()), 1usize as _),
            ..Default::default()
        };
        for (d, c) in data.szTip.iter_mut().take(127).zip(tip.encode_utf16()) {
            *d = c;
        }
        Shell_NotifyIconW(action, &data) != 0
    }
}
pub fn menu(h: HWND, lang: usize, recording: bool) -> usize {
    unsafe {
        let m = CreatePopupMenu();
        let item = |id, text: &str, flags| {
            AppendMenuW(m, flags, id, wide(text).as_ptr());
        };
        item(
            30,
            if recording {
                "Stop dictation"
            } else {
                "Start dictation"
            },
            0,
        );
        item(0, "", MF_SEPARATOR);
        for (i, name) in LANG.iter().enumerate() {
            item(40 + i, name, if i == lang { MF_CHECKED } else { 0 });
        }
        item(0, "", MF_SEPARATOR);
        item(31, "Settings…", 0);
        item(152, "Open models folder", 0);
        item(32, "Quit", 0);
        let mut pt = POINT::default();
        GetCursorPos(&mut pt);
        let prev = GetForegroundWindow();
        SetForegroundWindow(h);
        let cmd = TrackPopupMenu(m, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, h, null());
        PostMessageW(h, WM_NULL, 0, 0);
        DestroyMenu(m);
        if !prev.is_null() {
            SetForegroundWindow(prev);
        }
        cmd as usize
    }
}
pub struct Windows {
    pub h: HWND,
    pub hud: HWND,
    keys: HHOOK,
    buttons: HHOOK,
}
impl Windows {
    pub fn create() -> Result<Self, String> {
        unsafe {
            SetProcessDPIAware();
            let module = GetModuleHandleW(null());
            let name = wide("TinyDictate.Main");
            let existing = FindWindowW(name.as_ptr(), null());
            if !existing.is_null() {
                PostMessageW(existing, WM_COMMAND, 31, 0);
                return Err(String::new());
            }
            TASKBAR.store(
                RegisterWindowMessageW(wide("TaskbarCreated").as_ptr()) as usize,
                Relaxed,
            );
            DARK.store(settings::dark() as usize, Relaxed);
            let cls = WNDCLASSW {
                lpfnWndProc: Some(proc),
                hInstance: module,
                hIcon: LoadIconW(module, 1usize as _),
                hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                hbrBackground: GetSysColorBrush(COLOR_WINDOW),
                lpszClassName: name.as_ptr(),
                ..Default::default()
            };
            if RegisterClassW(&cls) == 0 {
                return Err("Could not register the app window".into());
            }
            let style = WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
            let mut r = RECT {
                right: px(644),
                bottom: px(482),
                ..Default::default()
            };
            AdjustWindowRect(&mut r, style, 0);
            let h = CreateWindowExW(
                0,
                name.as_ptr(),
                wide("TinyDictate  ·  Settings").as_ptr(),
                style,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                r.right - r.left,
                r.bottom - r.top,
                null_mut(),
                null_mut(),
                module,
                null(),
            );
            let hud = CreateWindowExW(
                WS_EX_LAYERED
                    | WS_EX_TOPMOST
                    | WS_EX_TOOLWINDOW
                    | WS_EX_NOACTIVATE
                    | WS_EX_TRANSPARENT,
                name.as_ptr(),
                wide("TinyDictate HUD").as_ptr(),
                WS_POPUP,
                0,
                0,
                0,
                0,
                null_mut(),
                null_mut(),
                module,
                null(),
            );
            if h.is_null() || hud.is_null() {
                return Err("Could not create windows".into());
            }
            OWNER.store(h as usize, Relaxed);
            let keys = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard), module, 0);
            let buttons = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse), module, 0);
            let windows = Self {
                h,
                hud,
                keys,
                buttons,
            };
            if keys.is_null() || buttons.is_null() {
                return Err("Could not register global input shortcuts".into());
            }
            if !tray(h, NIM_ADD, "TinyDictate · Click for settings") {
                return Err("Could not add tray icon".into());
            }
            Ok(windows)
        }
    }
}
impl Drop for Windows {
    fn drop(&mut self) {
        unsafe {
            UnhookWindowsHookEx(self.keys);
            UnhookWindowsHookEx(self.buttons);
            tray(self.h, NIM_DELETE, "");
            DestroyWindow(self.hud);
            DestroyWindow(self.h);
        }
    }
}
