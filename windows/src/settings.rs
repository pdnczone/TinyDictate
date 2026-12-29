use super::*;
use serde::{Deserialize, Serialize};
use windows_sys::Win32::{
    Graphics::{Dwm::DwmSetWindowAttribute, Gdi::*},
    System::Registry::*,
    UI::Controls::SetWindowTheme,
};

#[derive(Serialize, Deserialize, Clone)]
#[serde(default)]
pub struct Settings {
    pub lang: usize,
    pub key: usize,
    pub mouse: usize,
    pub gesture: usize,
    pub paste: usize,
    pub device: String,
    pub start: usize,
    pub stop: usize,
    pub volume: u32,
    pub position: usize,
    pub preview: bool,
    pub words: String,
    pub clean: bool,
    pub fast: bool,
    pub threads: u32,
    pub history: bool,
    pub login: bool,
}
impl Default for Settings {
    fn default() -> Self {
        Self {
            lang: 0,
            key: 0,
            mouse: 0,
            gesture: 2,
            paste: 0,
            device: String::new(),
            start: 0,
            stop: 0,
            volume: 45,
            position: 1,
            preview: true,
            words: "تیتریکود -> T3 Code\nتیتری کد -> T3 Code\nگیت‌هاب -> GitHub".into(),
            clean: true,
            fast: false,
            threads: 4,
            history: false,
            login: false,
        }
    }
}
impl Settings {
    pub fn load() -> Self {
        let mut s: Self = read_json("settings.json");
        s.lang = s.lang.min(2);
        s.key = s.key.min(5);
        s.mouse = s.mouse.min(3);
        s.gesture = s.gesture.min(2);
        s.position = s.position.min(3);
        s.paste = s.paste.min(2);
        s.threads = s.threads.clamp(1, 16);
        s.volume = s.volume.min(100);
        s.start = s.start.min(2);
        s.stop = s.stop.min(2);
        s
    }
}
pub fn read_json<T: serde::de::DeserializeOwned + Default>(name: &str) -> T {
    std::fs::read(home().join(name))
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}
pub fn save(name: &str, value: &impl Serialize) -> Result<(), String> {
    let file = home().join(name);
    let tmp = file.with_extension("tmp");
    std::fs::write(
        &tmp,
        serde_json::to_vec_pretty(value).map_err(|e| e.to_string())?,
    )
    .and_then(|_| std::fs::rename(tmp, file))
    .map_err(|e| e.to_string())
}
pub fn login(enabled: bool) -> Result<(), String> {
    let key = wide(r"Software\Microsoft\Windows\CurrentVersion\Run");
    let name = wide("TinyDictate");
    let result = unsafe {
        if enabled {
            let cmd = wide(&format!(
                "\"{}\"",
                std::env::current_exe()
                    .map_err(|e| e.to_string())?
                    .display()
            ));
            RegSetKeyValueW(
                HKEY_CURRENT_USER,
                key.as_ptr(),
                name.as_ptr(),
                REG_SZ,
                cmd.as_ptr().cast(),
                (cmd.len() * 2) as u32,
            )
        } else {
            RegDeleteKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr())
        }
    };
    if result == 0 || (!enabled && result == ERROR_FILE_NOT_FOUND) {
        Ok(())
    } else {
        Err("Could not change launch at login".into())
    }
}
pub fn dark() -> bool {
    let mut value = 1u32;
    unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            wide(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize").as_ptr(),
            wide("AppsUseLightTheme").as_ptr(),
            RRF_RT_REG_DWORD,
            null_mut(),
            (&mut value as *mut u32).cast(),
            &mut 4,
        );
    }
    value == 0
}
pub const TABS: [&str; 6] = [
    "General",
    "Audio & Sounds",
    "Floating Widget",
    "Dictionary",
    "History",
    "Models",
];
pub struct Panel {
    h: HWND,
    pages: Vec<(HWND, usize)>,
    fonts: [HFONT; 2],
    inputs: Vec<String>,
    pub tab: usize,
}
impl Panel {
    pub fn new(h: HWND) -> Self {
        let font = |n, b| unsafe {
            CreateFontW(
                -px(n),
                0,
                0,
                0,
                b,
                0,
                0,
                0,
                1,
                0,
                0,
                5,
                0,
                wide("Segoe UI").as_ptr(),
            )
        };
        Self {
            h,
            pages: vec![],
            fonts: [font(15, 400), font(23, 600)],
            inputs: vec![],
            tab: 0,
        }
    }
    pub fn set(&self, id: i32, text: &str) {
        unsafe {
            SetDlgItemTextW(self.h, id, wide(text).as_ptr());
        }
    }
    pub fn select(&self, id: i32, index: usize) {
        unsafe {
            SendDlgItemMessageW(self.h, id, CB_SETCURSEL, index, 0);
        }
    }
    pub fn open(&mut self, s: &Settings, history: &[String], path: &std::path::Path) {
        unsafe {
            if IsWindowVisible(self.h) != 0 {
                ShowWindow(self.h, SW_RESTORE);
                SetForegroundWindow(self.h);
                return;
            }
            for (child, _) in self.pages.drain(..) {
                DestroyWindow(child);
            }
            self.inputs = sound::devices();
            self.inputs.insert(0, "System default".into());
            let dark = dark();
            DwmSetWindowAttribute(self.h, 20, (&(dark as i32) as *const i32).cast(), 4);
            let mut add = |page: usize, id: i32, kind: &str, text: &str, x, y, w, h, style: u32| {
                let child = CreateWindowExW(
                    0,
                    wide(kind).as_ptr(),
                    wide(text).as_ptr(),
                    WS_CHILD | style | if kind == "STATIC" { 0 } else { WS_TABSTOP },
                    px(x),
                    px(y),
                    px(w),
                    px(h),
                    self.h,
                    id as HMENU,
                    GetModuleHandleW(null()),
                    null(),
                );
                SendMessageW(
                    child,
                    WM_SETFONT,
                    self.fonts[usize::from(id == 9)] as usize,
                    1,
                );
                if dark {
                    SetWindowTheme(child, wide("DarkMode_Explorer").as_ptr(), null());
                }
                self.pages.push((child, page));
                child
            };
            add(6, 9, "STATIC", "General", 196, 26, 392, 40, 0);
            for (i, name) in TABS.iter().enumerate() {
                add(
                    6,
                    10 + i as i32,
                    "BUTTON",
                    name,
                    18,
                    26 + i as i32 * 48,
                    153,
                    38,
                    BS_FLAT as u32,
                );
            }
            add(
                6,
                20,
                "BUTTON",
                "Save settings",
                449,
                423,
                165,
                36,
                BS_DEFPUSHBUTTON as u32,
            );
            add(6, 21, "BUTTON", "Cancel", 331, 423, 105, 36, 0);
            let sounds = ["Soft Chime", "Soft Tap", "Silent"];
            let inputs: Vec<_> = self.inputs.iter().map(String::as_str).collect();
            let threads: Vec<_> = (1..=16).map(|v| v.to_string()).collect();
            let levels: Vec<_> = (0..=20).map(|v| format!("{}%", v * 5)).collect();
            let mut combo = |page, id, row: i32, label, items: &[&str], selected| {
                let y = 86 + row * 45;
                add(page, 0, "STATIC", label, 198, y + 3, 145, 26, 0);
                let control = add(
                    page,
                    id,
                    "COMBOBOX",
                    "",
                    346,
                    y,
                    268,
                    310,
                    CBS_DROPDOWNLIST as u32 | WS_VSCROLL,
                );
                for item in items {
                    SendMessageW(control, CB_ADDSTRING, 0, wide(item).as_ptr() as isize);
                }
                SendMessageW(control, CB_SETCURSEL, selected, 0);
            };
            combo(0, 101, 0, "Language", &LANG, s.lang);
            combo(
                0,
                102,
                1,
                "Keyboard",
                &[
                    "Right Alt",
                    "Left Ctrl",
                    "Right Ctrl",
                    "Left Alt",
                    "Right Win",
                    "F20",
                ],
                s.key,
            );
            combo(
                0,
                103,
                2,
                "Mouse",
                &["Off", "Middle click", "Side back", "Side forward"],
                s.mouse,
            );
            combo(
                0,
                104,
                3,
                "Activation",
                &["Hold to talk", "Double-tap toggle", "Hybrid"],
                s.gesture,
            );
            combo(
                0,
                105,
                4,
                "After dictation",
                &["Paste & restore text", "Paste & keep", "Copy only"],
                s.paste,
            );
            combo(
                1,
                110,
                0,
                "Microphone",
                &inputs,
                self.inputs.iter().position(|v| v == &s.device).unwrap_or(0),
            );
            combo(1, 111, 1, "Start sound", &sounds, s.start);
            combo(1, 112, 2, "Stop sound", &sounds, s.stop);
            combo(
                1,
                113,
                3,
                "Volume",
                &levels.iter().map(String::as_str).collect::<Vec<_>>(),
                s.volume as usize / 5,
            );
            combo(
                2,
                120,
                0,
                "Position",
                &["Top center", "Bottom center", "Near cursor", "Hidden"],
                s.position,
            );
            combo(
                5,
                150,
                0,
                "Decoder",
                &["Accurate · beam 4", "Fast · beam 1"],
                s.fast as usize,
            );
            combo(
                5,
                151,
                1,
                "CPU threads",
                &threads.iter().map(String::as_str).collect::<Vec<_>>(),
                s.threads as usize - 1,
            );
            for (page, id, y, label, checked) in [
                (0, 106, 320, "Launch at login", s.login),
                (0, 107, 355, "Normalize Persian text", s.clean),
                (2, 121, 138, "Show live transcription", s.preview),
                (
                    4,
                    141,
                    80,
                    "Save the last 100 transcripts on this PC",
                    s.history,
                ),
            ] {
                let b = add(
                    page,
                    id,
                    "BUTTON",
                    label,
                    198,
                    y,
                    415,
                    27,
                    BS_AUTOCHECKBOX as u32,
                );
                SendMessageW(b, BM_SETCHECK, checked as usize, 0);
            }
            add(1, 114, "BUTTON", "Test microphone", 198, 285, 175, 35, 0);
            add(1, 115, "STATIC", "", 390, 292, 225, 26, 0);
            add(1, 116, "BUTTON", "Play start sound", 198, 335, 175, 35, 0);
            add(
                2,
                0,
                "STATIC",
                "The widget stays above your apps without taking focus.\nPress Esc to discard a hands-free recording.",
                198,
                195,
                409,
                90,
                0,
            );
            add(
                3,
                0,
                "STATIC",
                "One phrase per line. Use  ->  for replacements.",
                198,
                82,
                415,
                28,
                0,
            );
            let edit =
                WS_BORDER | WS_VSCROLL | (ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN) as u32;
            add(
                3,
                130,
                "EDIT",
                &s.words.replace('\n', "\r\n"),
                198,
                119,
                415,
                276,
                edit,
            );
            add(
                4,
                140,
                "EDIT",
                &history.join("\r\n\r\n"),
                198,
                120,
                415,
                225,
                edit | ES_READONLY as u32,
            );
            add(4, 142, "BUTTON", "Clear history", 198, 360, 144, 36, 0);
            let mut status = format!("{}\n\n", path.display());
            for file in FILES {
                status.push_str(&format!(
                    "{}   {file}\n",
                    if path.join(file).is_file() {
                        "✓"
                    } else {
                        "–"
                    }
                ));
            }
            add(5, 0, "STATIC", &status, 198, 182, 415, 170, 0);
            add(5, 152, "BUTTON", "Open models folder", 198, 360, 195, 36, 0);
            self.switch(self.tab);
            ShowWindow(self.h, SW_SHOW);
            SetForegroundWindow(self.h);
        }
    }
    pub fn switch(&mut self, page: usize) {
        self.tab = page;
        self.set(9, TABS[page]);
        unsafe {
            for &(child, p) in &self.pages {
                ShowWindow(
                    child,
                    if p == 6 || p == page {
                        SW_SHOW
                    } else {
                        SW_HIDE
                    },
                );
            }
            for i in 0..6 {
                SendDlgItemMessageW(
                    self.h,
                    10 + i,
                    BM_SETSTATE,
                    (i as usize == page) as usize,
                    0,
                );
            }
        }
    }
    pub fn read(&self) -> Settings {
        unsafe {
            let sel = |id| SendDlgItemMessageW(self.h, id, CB_GETCURSEL, 0, 0).max(0) as usize;
            let tick = |id| SendDlgItemMessageW(self.h, id, BM_GETCHECK, 0, 0) != 0;
            let edit = GetDlgItem(self.h, 130);
            let mut buf = vec![0; GetWindowTextLengthW(edit) as usize + 1];
            let n = GetWindowTextW(edit, buf.as_mut_ptr(), buf.len() as i32);
            Settings {
                lang: sel(101),
                key: sel(102),
                mouse: sel(103),
                gesture: sel(104),
                paste: sel(105),
                login: tick(106),
                clean: tick(107),
                device: if sel(110) == 0 {
                    String::new()
                } else {
                    self.inputs[sel(110)].clone()
                },
                start: sel(111),
                stop: sel(112),
                volume: sel(113) as u32 * 5,
                position: sel(120),
                preview: tick(121),
                words: String::from_utf16_lossy(&buf[..n as usize]).replace("\r\n", "\n"),
                history: tick(141),
                fast: sel(150) == 1,
                threads: sel(151) as u32 + 1,
            }
        }
    }
}
