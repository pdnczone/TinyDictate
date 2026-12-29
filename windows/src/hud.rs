use super::*;
use std::time::Instant;
use windows_sys::Win32::Graphics::Gdi::*;

#[derive(Default, PartialEq)]
pub enum Phase {
    #[default]
    Idle,
    Listening,
    Thinking,
    Done(i32),
    Empty,
}

pub struct Hud {
    pub window: HWND,
    pub phase: Phase,
    pub start: Instant,
    pub text: String,
    pub bands: [f32; 12],
    energy: [f32; 12],
    anchor: POINT,
}

fn silk(y: f32, paths: &[(f32, f32); 5], envelope: f32) -> u32 {
    let mut rgb = [6., 6., 9.];
    for ((edge, width), color) in paths.iter().zip([
        [0.12, 0.29, 1.0],
        [0.46, 0.18, 1.],
        [0.96, 0.28, 0.88],
        [0.14, 0.88, 1.],
        [0.93, 0.98, 1.],
    ]) {
        let d = y - edge;
        let core = 1. / (1. + d * d * 3.);
        let glow = 1. / (1. + d * d * 0.095);
        let film = (1. - (d / width - 0.5).abs() * 2.).max(0.);
        let a = envelope * (0.78 * core + 0.29 * glow + 0.38 * film);
        for i in 0..3 {
            rgb[i] += a * (color[i] + core * 0.47) * 255.;
        }
    }
    ((rgb[0] as u8 as u32) << 16) | ((rgb[1] as u8 as u32) << 8) | rgb[2] as u8 as u32
}

impl Hud {
    pub fn new(window: HWND) -> Self {
        Self {
            window,
            phase: Phase::Idle,
            start: Instant::now(),
            text: String::new(),
            bands: [0.; 12],
            energy: [0.; 12],
            anchor: POINT::default(),
        }
    }
    pub fn reset(&mut self) {
        *self = Self::new(self.window);
        unsafe {
            GetCursorPos(&mut self.anchor);
        }
    }
    pub fn paint(&mut self, s: &Settings, locked: bool) {
        use Phase::*;
        unsafe {
            if s.position == 3 || self.phase == Idle {
                ShowWindow(self.window, SW_HIDE);
                return;
            }
            let t = self.start.elapsed().as_secs_f32();
            let extra = !self.text.is_empty() && matches!(self.phase, Listening | Thinking);
            let width = match self.phase {
                Empty => 200,
                Thinking if !extra => 200,
                Done(_) => 468,
                _ => 440,
            };
            let height = if extra { 98 } else { 54 };
            let w = px(width);
            let h = px(height);
            let scale = w as f32 / width as f32;
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w,
                    biHeight: -h,
                    biPlanes: 1,
                    biBitCount: 32,
                    ..Default::default()
                },
                ..Default::default()
            };
            let dc = CreateCompatibleDC(null_mut());
            let mut raw = null_mut();
            let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut raw, null_mut(), 0);
            if raw.is_null() {
                DeleteDC(dc);
                return;
            }
            let old = SelectObject(dc, bitmap);
            let pixels = std::slice::from_raw_parts_mut(raw.cast::<u32>(), (w * h) as usize);
            for (e, v) in self.energy.iter_mut().zip(self.bands) {
                *e += (v - *e) * if v > *e { 0.38 } else { 0.12 };
            }
            let mut alpha = vec![0u8; pixels.len()];
            for col in 0..w {
                let x = (col as f32 + 0.5) / scale;
                let u = ((x - 78.) / if locked { 250. } else { 288. }).clamp(0., 1.);
                let envelope = (u * std::f32::consts::PI).sin().max(0.).powf(1.65);
                let mut paths = [(0., 0.); 5];
                for (i, p) in paths.iter_mut().enumerate() {
                    let power = self.energy[i * 2]
                        + self.energy[i * 2 + 1]
                        + self.energy[(u * 11.) as usize];
                    let phase =
                        u * (7.5 + i as f32 * 0.8) + t * (2.5 + i as f32 * 0.32) + i as f32 * 1.25;
                    let amp = (1.5 + power * 12.).min(16.) * envelope;
                    *p = (
                        amp * phase.sin(),
                        (amp * 0.8 + 1.) * if i % 2 == 0 { 1. } else { -1. },
                    );
                }
                for row in 0..h {
                    let y = (row as f32 + 0.5) / scale;
                    let dy = y - 27.;
                    let idx = (row * w + col) as usize;
                    let dx = x - x.clamp(27., width as f32 - 27.);
                    let r = 27. - dx.hypot(y - y.clamp(27., height as f32 - 27.));
                    alpha[idx] = ((r * scale + 0.5) * 255.) as u8;
                    let mut color = if r < 1. { 0x29292c } else { 0x060609 };
                    if extra && (y - 54.).abs() < 0.5 && x > 18. && x < 422. {
                        color = 0x202023
                    }
                    if self.phase == Listening {
                        if envelope > 0. && dy.abs() < 24. {
                            color = silk(dy, &paths, envelope);
                        }
                        let d = (x - 21.).hypot(dy);
                        if d < 12. {
                            color = if d < 2.8 {
                                0xf6fbff
                            } else {
                                0x060609 + 0x010205 * ((12. - d) * 4.) as u32
                            };
                        }
                    }
                    if self.phase == Thinking && (x - 29.).abs() < 17. && dy.abs() < 17. {
                        for i in 0..3 {
                            let (sin, cos) = (3. * t + i as f32 * 1.05).sin_cos();
                            let d = (((x - 29.) * cos - dy * sin)
                                .hypot(1.7 * ((x - 29.) * sin + dy * cos))
                                - 11.)
                                .abs();
                            if d < 1. {
                                color = [0x92dfff, 0xc0a1ff, 0xffffff][i];
                            }
                        }
                    }
                    let right = width as f32 - x;
                    let badge = match self.phase {
                        Listening => right - 35.,
                        Done(_) => right - 47.,
                        _ => -100.,
                    };
                    if (badge.abs()
                        - if matches!(self.phase, Done(_)) {
                            23.
                        } else {
                            10.
                        })
                    .max(0.)
                    .hypot(dy)
                        < 11.
                    {
                        color = 0x202127;
                    }
                    pixels[idx] = color;
                }
            }
            SetBkMode(dc, TRANSPARENT as i32);
            let label = |text: &str, left, top, right, size, flags, color| {
                let font = CreateFontW(
                    -px(size),
                    0,
                    0,
                    0,
                    600,
                    0,
                    0,
                    0,
                    1,
                    0,
                    0,
                    4,
                    0,
                    wide(if text.contains(':') {
                        "Consolas"
                    } else {
                        "Segoe UI"
                    })
                    .as_ptr(),
                );
                let prev = SelectObject(dc, font);
                SetTextColor(dc, color);
                let mut rect = RECT {
                    left: px(left),
                    right: px(right),
                    top: px(top),
                    bottom: px(top + 42),
                };
                let rtl = if text
                    .chars()
                    .find(|c| c.is_alphabetic())
                    .is_some_and(|c| matches!(c, '\u{0600}'..='\u{06ff}'))
                {
                    DT_RTLREADING | DT_RIGHT
                } else {
                    0
                };
                DrawTextW(
                    dc,
                    wide(text).as_ptr(),
                    -1,
                    &mut rect,
                    DT_SINGLELINE | DT_NOPREFIX | DT_VCENTER | DT_END_ELLIPSIS | flags | rtl,
                );
                SelectObject(dc, prev);
                DeleteObject(font);
            };
            match self.phase {
                Listening => {
                    let sec = t as usize;
                    label(
                        &format!("{}:{:02}", sec / 60, sec % 60),
                        32,
                        6,
                        79,
                        14,
                        0,
                        0xfffafa,
                    );
                    label(
                        ["FA", "Auto", "EN"][s.lang],
                        width - 55,
                        6,
                        width - 15,
                        12,
                        DT_CENTER,
                        0xe5e1df,
                    );
                    if locked {
                        label("Esc", 338, 6, 377, 12, DT_CENTER, 0xb7afae)
                    }
                }
                Thinking => label("Transcribing…", 54, 6, width - 15, 15, 0, 0xffffff),
                Done(ms) => {
                    label("✓", 16, 6, 40, 19, 0, 0xe3ffc3);
                    label(&self.text, 43, 6, width - 92, 14, 0, 0xfafafa);
                    label(
                        &format!("{ms} ms"),
                        width - 82,
                        6,
                        width - 12,
                        12,
                        DT_CENTER,
                        0xffde81,
                    );
                }
                Empty => label(
                    "No speech heard",
                    10,
                    6,
                    width - 10,
                    15,
                    DT_CENTER,
                    0xd7e9ff,
                ),
                Idle => {}
            }
            if extra {
                let tail = self.text.char_indices().rev().nth(50).map_or(0, |(i, _)| i);
                label(&self.text[tail..], 22, 55, width - 22, 16, 0, 0xf8f5f2);
            }
            GdiFlush();
            // GDI text clears alpha. Restore it and premultiply the antialiased edge.
            for (p, a) in pixels.iter_mut().zip(alpha) {
                let a = a as u32;
                *p = if a == 255 {
                    *p | 0xff000000
                } else {
                    (a << 24)
                        | ((((*p & 0xff00ff) * a) >> 8) & 0xff00ff)
                        | ((((*p & 0xff00) * a) >> 8) & 0xff00)
                };
            }
            let mut monitor = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            GetMonitorInfoW(
                MonitorFromPoint(self.anchor, MONITOR_DEFAULTTONEAREST),
                &mut monitor,
            );
            let r = monitor.rcWork;
            let mut dest = POINT {
                x: (r.left + r.right - w) / 2,
                y: if s.position == 0 {
                    r.top + px(28)
                } else {
                    r.bottom - h - px(28)
                },
            };
            if s.position == 2 {
                dest.x = (self.anchor.x - w / 2).min(r.right - w).max(r.left);
                dest.y = (self.anchor.y + px(22)).min(r.bottom - h).max(r.top);
            }
            let blend = BLENDFUNCTION {
                BlendOp: 0,
                BlendFlags: 0,
                SourceConstantAlpha: 255,
                AlphaFormat: 1,
            };
            UpdateLayeredWindow(
                self.window,
                null_mut(),
                &dest,
                &SIZE { cx: w, cy: h },
                dc,
                &POINT::default(),
                0,
                &blend,
                ULW_ALPHA,
            );
            ShowWindow(self.window, SW_SHOWNOACTIVATE);
            SelectObject(dc, old);
            DeleteObject(bitmap);
            DeleteDC(dc);
        }
    }
}
