#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod hud;
mod native;
mod paste;
mod settings;
mod sound;
mod trigger;

use hud::{Hud, Phase};
use native::*;
use settings::{Panel, Settings, save};
use std::{
    path::PathBuf,
    ptr::{null, null_mut},
    sync::{Arc, mpsc},
    time::Instant,
};
use tinydictate_core::{Config, TdEngine};
use trigger::{Action, Gesture};
use windows_sys::Win32::{
    Foundation::*,
    System::LibraryLoader::GetModuleHandleW,
    UI::{HiDpi::GetDpiForSystem, Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*},
};

const LANG: [&str; 3] = ["Persian", "Auto (Persian / English)", "English"];
const FILES: [&str; 5] = [
    "fa.tzf",
    "en-fa.tzf",
    "silero_vad.onnx",
    "tinypar.tpar",
    "tinylid.bin",
];
const HOLD: usize = 1;
const FRAME: usize = 2;
const DISMISS: usize = 3;
fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}
fn px(v: i32) -> i32 {
    (v * unsafe { GetDpiForSystem() } as i32 + 48) / 96
}
fn home() -> PathBuf {
    PathBuf::from(std::env::var_os("APPDATA").unwrap_or_default()).join("TinyDictate")
}
fn models() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        let path = exe.with_file_name("models");
        if FILES.iter().all(|f| {
            path.join(f)
                .metadata()
                .is_ok_and(|m| m.is_file() && m.len() > 0)
        }) {
            return path;
        }
    }
    home().join("models")
}
fn alert(msg: &str) {
    if !msg.is_empty() {
        unsafe {
            MessageBoxW(
                null_mut(),
                wide(msg).as_ptr(),
                wide("TinyDictate").as_ptr(),
                MB_OK | MB_ICONWARNING,
            );
        }
    }
}

enum Event {
    Meter(f32, [f32; 12]),
    Preview(String),
    Done(String, &'static str, i32),
    Limit,
    Empty,
    Error(String),
    PasteError(String),
}
#[derive(Clone)]
struct Bus {
    tx: mpsc::Sender<(u64, Event)>,
    h: usize,
    id: u64,
}
impl Bus {
    fn send(&self, event: Event) {
        if self.tx.send((self.id, event)).is_ok() {
            unsafe {
                PostMessageW(self.h as HWND, READY, 0, 0);
            }
        }
    }
}
struct App {
    win: Windows,
    settings: Settings,
    active: Settings,
    panel: Panel,
    hud: Hud,
    path: PathBuf,
    engine: Arc<TdEngine>,
    bus: Bus,
    rx: mpsc::Receiver<(u64, Event)>,
    gesture: Gesture,
    epoch: Instant,
    session: Option<sound::Session>,
    testing: bool,
    history: Vec<String>,
    target: usize,
}
impl App {
    fn timer(&self, id: usize, ms: u32) {
        unsafe {
            KillTimer(self.win.h, id);
            if ms > 0 {
                SetTimer(self.win.h, id, ms, None);
            }
        }
    }
    fn paint(&mut self) {
        self.hud.paint(&self.active, self.gesture.locked);
    }
    fn clear(&mut self) {
        self.timer(FRAME, 0);
        self.timer(DISMISS, 0);
        self.timer(HOLD, 0);
        self.gesture = Gesture::default();
        self.bus.id += 1;
        if let Some(session) = self.session.take() {
            session.stop(true);
        }
        self.testing = false;
        self.panel.set(114, "Test microphone");
        self.panel.set(115, "");
        self.hud.phase = Phase::Idle;
        self.paint();
        tray(self.win.h, NIM_MODIFY, "TinyDictate · Click for settings");
    }
    fn start(&mut self, test: bool) {
        if self.session.is_some() || self.hud.phase == Phase::Thinking {
            return;
        }
        self.bus.id += 1;
        self.testing = test;
        self.active = if test {
            self.panel.read()
        } else {
            self.settings.clone()
        };
        self.timer(DISMISS, 0);
        self.hud.reset();
        if test {
            self.panel.set(114, "Stop test");
        } else {
            self.target = unsafe { GetForegroundWindow() } as usize;
            self.hud.phase = Phase::Listening;
            tray(self.win.h, NIM_MODIFY, "TinyDictate · Listening");
            if self.active.position != 3 {
                self.timer(FRAME, 16);
                self.paint();
            }
        }
        self.session = Some(sound::start(
            self.bus.clone(),
            self.engine.clone(),
            self.active.clone(),
            test,
        ));
    }
    fn action(&mut self, a: Action) {
        match a {
            Action::Hold | Action::Lock => self.start(false),
            Action::Stop => {
                if let Some(session) = self.session.take() {
                    self.hud.phase = Phase::Thinking;
                    tray(self.win.h, NIM_MODIFY, "TinyDictate · Transcribing");
                    session.stop(false);
                    self.paint();
                }
            }
            Action::Cancel => self.clear(),
            Action::Wait(ms) => self.timer(HOLD, ms),
            Action::None => {}
        }
    }
    fn event(&mut self, id: u64, event: Event) -> Result<(), String> {
        if let Event::PasteError(e) = event {
            return Err(e);
        }
        if self.bus.id != id {
            return Ok(());
        }
        match event {
            Event::Meter(level, bands) => {
                if self.testing {
                    self.panel.set(
                        115,
                        &format!(
                            "{}  {}%",
                            "▰".repeat((level * 10.) as usize),
                            (level * 100.) as u32
                        ),
                    );
                }
                self.hud.bands = bands;
            }
            Event::Limit => {
                self.gesture = Gesture::default();
                self.action(Action::Stop);
            }
            Event::Preview(text) => self.hud.text = text,
            Event::Error(e) => {
                self.clear();
                return Err(e);
            }
            Event::Done(..) | Event::Empty => {
                self.timer(FRAME, 0);
                self.timer(DISMISS, 1400);
                tray(self.win.h, NIM_MODIFY, "TinyDictate · Click for settings");
                self.hud.phase = Phase::Empty;
                if let Event::Done(text, lang, ms) = event {
                    self.hud.phase = Phase::Done(ms);
                    self.hud.text = text.clone();
                    let (target, mode, bus) = (self.target, self.active.paste, self.bus.clone());
                    let result = text.clone();
                    std::thread::spawn(move || {
                        if let Err(e) = paste::deliver(bus.h, target, &result, mode) {
                            bus.send(Event::PasteError(e))
                        }
                    });
                    if self.active.history {
                        self.history
                            .insert(0, format!("{} · {ms} ms\r\n{text}", lang.to_uppercase()));
                        self.history.truncate(100);
                        self.panel.set(140, &self.history.join("\r\n\r\n"));
                        save("history.json", &self.history)?;
                    }
                }
                self.paint();
            }
            Event::PasteError(_) => unreachable!(),
        }
        Ok(())
    }
    fn command(&mut self, id: usize) -> Result<(), String> {
        match id {
            10..=15 => {
                if self.testing {
                    self.clear()
                }
                self.panel.switch(id - 10)
            }
            20 | 21 | 2 => {
                if self.testing {
                    self.clear()
                }
                if id == 20 {
                    let s = self.panel.read();
                    if self.settings.login != s.login {
                        settings::login(s.login)?;
                    }
                    save("settings.json", &s)?;
                    self.settings = s;
                    configure(&self.settings);
                }
                unsafe {
                    ShowWindow(self.win.h, SW_HIDE);
                }
            }
            30 if !self.testing => {
                if self.session.is_some() {
                    self.gesture = Gesture::default();
                    self.action(Action::Stop);
                } else if self.hud.phase != Phase::Thinking {
                    self.gesture = Gesture::default();
                    self.gesture.locked = true;
                    self.start(false);
                }
            }
            31 => self.panel.open(&self.settings, &self.history, &self.path),
            32 => unsafe {
                self.clear();
                PostQuitMessage(0);
            },
            40..=42 => {
                self.settings.lang = id - 40;
                self.panel.select(101, id - 40);
                save("settings.json", &self.settings)?;
            }
            114 => {
                if self.testing {
                    self.clear()
                } else {
                    self.start(true)
                }
            }
            116 => {
                let s = self.panel.read();
                sound::cue(s.start, s.volume, true);
            }
            142 => {
                self.history.clear();
                save("history.json", &self.history)?;
                self.panel.set(140, "");
            }
            152 => unsafe {
                ShellExecuteW(
                    self.win.h,
                    wide("open").as_ptr(),
                    wide(&self.path.to_string_lossy()).as_ptr(),
                    null(),
                    null(),
                    SW_SHOW,
                );
            },
            _ => {}
        }
        Ok(())
    }
    fn handle(&mut self, m: u32, w: usize, l: isize) -> Result<(), String> {
        match m {
            EDGE if !self.testing && self.hud.phase != Phase::Thinking => {
                let action = if w == 0 || w == 4 {
                    self.timer(HOLD, 0);
                    self.gesture.interrupt(w == 4)
                } else {
                    let a = self.gesture.hit(
                        w,
                        l != 0,
                        self.epoch.elapsed().as_millis() as u64,
                        self.settings.gesture,
                    );
                    if l == 0 && !self.gesture.pending() {
                        self.timer(HOLD, 0)
                    }
                    a
                };
                self.action(action);
            }
            TIMER if w == HOLD => {
                self.timer(HOLD, 0);
                let a = self.gesture.timer();
                self.action(a);
            }
            TIMER if w == FRAME => self.paint(),
            TIMER if w == DISMISS && matches!(self.hud.phase, Phase::Empty | Phase::Done(_)) => {
                self.timer(DISMISS, 0);
                self.hud.phase = Phase::Idle;
                self.paint();
            }
            BUTTON => self.command(w)?,
            TRAY => {
                let cmd = menu(self.win.h, self.settings.lang, self.session.is_some());
                self.command(cmd)?;
            }
            READD => {
                tray(self.win.h, NIM_ADD, "TinyDictate · Click for settings");
            }
            READY => {
                while let Ok((id, e)) = self.rx.try_recv() {
                    self.event(id, e)?;
                }
            }
            _ => {}
        }
        Ok(())
    }
}

fn run() -> Result<(), String> {
    let path = models();
    std::fs::create_dir_all(home()).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(&path).map_err(|e| e.to_string())?;
    let settings = Settings::load();
    configure(&settings);
    let engine = Arc::new(
        TdEngine::new(path.clone(), Config::new(settings.threads, 4, 90))
            .ok_or("Could not start recognition worker")?,
    );
    let win = Windows::create()?;
    let (tx, rx) = mpsc::channel();
    let mut app = App {
        panel: Panel::new(win.h),
        hud: Hud::new(win.hud),
        bus: Bus {
            tx,
            h: win.h as usize,
            id: 0,
        },
        active: settings.clone(),
        win,
        settings,
        path,
        engine,
        rx,
        gesture: Gesture::default(),
        epoch: Instant::now(),
        session: None,
        testing: false,
        history: settings::read_json("history.json"),
        target: 0,
    };
    if let Err(reason) = app.engine.check() {
        alert(&format!(
            "TinyDictate needs five models.\n{reason}\n\nExtract the complete Windows ZIP including its models folder, or run scripts\\download-models.ps1 -Destination \"$env:APPDATA\\TinyDictate\\models\" from the source checkout. Restart TinyDictate after adding the files."
        ));
        app.panel.tab = 5;
        app.command(31)?;
    }
    unsafe {
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if IsWindowVisible(app.win.h) == 0 || IsDialogMessageW(app.win.h, &msg) == 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            while let Some((m, w, l)) = next() {
                if let Err(e) = app.handle(m, w, l) {
                    alert(&e)
                }
            }
        }
    }
    Ok(())
}
fn main() {
    if let Err(e) = run() {
        alert(&e)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn settings_round_trip_and_dictionary() {
        let defaults = Settings::default();
        let data = serde_json::to_string(&defaults).unwrap();
        let s: Settings = serde_json::from_str(&data).unwrap();
        let rules = tinydictate_core::Rules::parse(&s.words.replace("->", "\t"), s.clean);
        assert_eq!(rules.apply("گیت‌هاب و تیتریکود", true), "GitHub و T3 Code");
    }
    #[test]
    fn layered_hud_renders_all_states() {
        unsafe {
            let hwnd = CreateWindowExW(
                WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                wide("STATIC").as_ptr(),
                null(),
                WS_POPUP,
                0,
                0,
                0,
                0,
                null_mut(),
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            );
            assert!(!hwnd.is_null());
            let mut hud = Hud::new(hwnd);
            hud.bands = [0.6; 12];
            hud.text = "سلام GitHub".into();
            for state in [
                Phase::Listening,
                Phase::Thinking,
                Phase::Done(123),
                Phase::Empty,
            ] {
                hud.phase = state;
                hud.paint(&Settings::default(), true);
                let mut rect = RECT::default();
                assert_ne!(GetWindowRect(hwnd, &mut rect), 0);
                assert!(rect.right > rect.left && rect.bottom > rect.top);
            }
            hud.phase = Phase::Idle;
            hud.paint(&Settings::default(), false);
            assert_eq!(IsWindowVisible(hwnd), 0);
            DestroyWindow(hwnd);
        }
    }
}
