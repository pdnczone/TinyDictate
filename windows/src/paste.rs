use super::*;
use std::{mem::size_of, thread::sleep, time::Duration};
use windows_sys::Win32::System::{DataExchange::*, Memory::*};
const UNICODE: u32 = 13;
struct Clipboard;
impl Drop for Clipboard {
    fn drop(&mut self) {
        unsafe {
            CloseClipboard();
        }
    }
}
impl Clipboard {
    fn open(owner: HWND) -> Result<Self, String> {
        for _ in 0..15 {
            if unsafe { OpenClipboard(owner) } != 0 {
                return Ok(Self);
            }
            sleep(Duration::from_millis(10));
        }
        Err("Clipboard is busy".into())
    }
    fn text(&self) -> Result<Option<Vec<u16>>, String> {
        unsafe {
            if CountClipboardFormats() == 0 {
                return Ok(None);
            }
            let h = GetClipboardData(UNICODE);
            if h.is_null() {
                return Err("Clipboard contains non-text data. Select Paste & Keep or Copy Only to replace it.".into());
            }
            let n = GlobalSize(h) / 2;
            let ptr = GlobalLock(h).cast::<u16>();
            if ptr.is_null() {
                return Err("Cannot read the clipboard".into());
            }
            let data = std::slice::from_raw_parts(ptr, n);
            let mut out = data[..data.iter().position(|&x| x == 0).unwrap_or(n)].to_vec();
            GlobalUnlock(h);
            out.push(0);
            Ok(Some(out))
        }
    }
    fn write(&self, data: &[u16]) -> Result<(), String> {
        unsafe {
            let h = GlobalAlloc(GMEM_MOVEABLE, std::mem::size_of_val(data));
            let p = GlobalLock(h).cast::<u16>();
            if p.is_null() {
                GlobalFree(h);
                return Err("Cannot allocate clipboard memory".into());
            }
            p.copy_from_nonoverlapping(data.as_ptr(), data.len());
            GlobalUnlock(h);
            if EmptyClipboard() == 0 || SetClipboardData(UNICODE, h).is_null() {
                GlobalFree(h);
                return Err("Cannot write the clipboard".into());
            }
            Ok(())
        }
    }
}

fn send_paste() -> bool {
    let mods = [
        VK_LCONTROL,
        VK_RCONTROL,
        VK_LMENU,
        VK_RMENU,
        VK_LSHIFT,
        VK_RSHIFT,
        VK_LWIN,
        VK_RWIN,
    ];
    let held: Vec<_> = mods
        .into_iter()
        .filter(|&k| unsafe { GetAsyncKeyState(k as i32) } < 0)
        .collect();
    let mut keys = Vec::new();
    let mut key = |code, up| {
        let mut input = INPUT {
            r#type: INPUT_KEYBOARD,
            ..Default::default()
        };
        let extended = matches!(code, VK_RMENU | VK_RCONTROL | VK_RWIN | VK_LWIN);
        input.Anonymous.ki = KEYBDINPUT {
            wVk: code,
            dwFlags: if up { KEYEVENTF_KEYUP } else { 0 }
                | if extended { KEYEVENTF_EXTENDEDKEY } else { 0 },
            ..Default::default()
        };
        keys.push(input);
    };
    for &k in &held {
        key(k, true)
    }
    key(VK_CONTROL, false);
    key(VK_V, false);
    key(VK_V, true);
    key(VK_CONTROL, true);
    for &k in &held {
        key(k, false)
    }
    unsafe {
        SendInput(keys.len() as u32, keys.as_ptr(), size_of::<INPUT>() as i32) == keys.len() as u32
    }
}

pub fn deliver(owner: usize, target: usize, text: &str, mode: usize) -> Result<(), String> {
    let owner = owner as HWND;
    let clip = Clipboard::open(owner)?;
    let old = if mode == 0 { clip.text()? } else { None };
    clip.write(&wide(text))?;
    let serial = unsafe { GetClipboardSequenceNumber() };
    drop(clip);
    if mode == 2 {
        return Ok(());
    }
    sleep(Duration::from_millis(40));
    if unsafe { GetClipboardSequenceNumber() } != serial {
        return Err("Clipboard changed. Paste was cancelled.".into());
    }
    if target == 0 || unsafe { GetForegroundWindow() } as usize != target || !send_paste() {
        return Err(
            "Focus changed or paste was blocked. Your transcript is on the clipboard.".into(),
        );
    }
    if mode == 0 {
        sleep(Duration::from_millis(600));
        let clip = Clipboard::open(owner)?;
        if unsafe { GetClipboardSequenceNumber() } == serial {
            if let Some(data) = old {
                clip.write(&data)?
            } else {
                unsafe {
                    EmptyClipboard();
                }
            }
        }
    }
    Ok(())
}
