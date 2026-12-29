fn main() {
    #[cfg(windows)]
    {
        let path = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap()).join("mic.ico");
        std::fs::write(&path, microphone()).unwrap();
        tauri_winres::WindowsResource::new()
            .set_icon_with_id(path.to_str().unwrap(), "1")
            .set("ProductName", "TinyDictate")
            .set("FileDescription", "TinyDictate offline dictation")
            .compile()
            .expect("Windows SDK resource compiler");
    }
}

// Multi-resolution BGRA DIBs with four-by-four subpixel coverage.
#[cfg(windows)]
fn microphone() -> Vec<u8> {
    let sizes = [16u32, 24, 32, 48, 64, 128];
    let mut out = vec![0, 0, 1, 0, sizes.len() as u8, 0];
    let mut data = vec![];
    for n in sizes {
        let start = data.len();
        for v in [40, n, 2 * n, 0x00200001, 0, 4 * n * n, 0, 0, 0, 0] {
            data.extend(v.to_le_bytes());
        }
        for y in (0..n).rev() {
            for x in 0..n {
                let mut rgba = [0u32; 4];
                for i in 0..16 {
                    let coord = |v, sub| ((v * 4 + sub) as f32 + 0.5) / (4 * n) as f32 - 0.5;
                    let a = coord(x, i % 4u32).abs();
                    let b = coord(y, i / 4u32);
                    let ring = a.hypot((b - 0.01).max(0.));
                    let mic = a.hypot((b + 0.11).abs().max(0.11) - 0.11) < 0.123
                        || (b > -0.035 && (0.184..0.254).contains(&ring))
                        || (b > 0.22 && b < 0.35 && a < 0.04);
                    if (a - 0.27).max(0.).hypot((b.abs() - 0.27).max(0.)) < 0.215 {
                        let color = if mic {
                            [255, 255, 255, 255]
                        } else {
                            [220, 95, 52, 255]
                        };
                        for k in 0..4 {
                            rgba[k] += color[k];
                        }
                    }
                }
                data.extend(rgba.map(|v| (v / 16) as u8));
            }
        }
        data.resize(data.len() + (n.div_ceil(32) * 4 * n) as usize, 0);
        out.extend([n as u8, n as u8, 0, 0, 1, 0, 32, 0]);
        out.extend(((data.len() - start) as u32).to_le_bytes());
        out.extend(((6 + 16 * sizes.len() + start) as u32).to_le_bytes());
    }
    out.extend(data);
    out
}
