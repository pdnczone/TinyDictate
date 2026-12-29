use std::{
    ffi::CStr,
    ptr,
    time::{Duration, Instant},
};
use tinydictate_core::ffi::*;
#[cfg(not(target_os = "macos"))]
fn rss() -> f64 {
    f64::NAN
}
#[cfg(target_os = "macos")]
fn rss() -> f64 {
    // Darwin rusage_info_v2 (UUID + 18 uint64_t fields).
    unsafe extern "C" {
        fn proc_pid_rusage(pid: i32, flavor: i32, buf: *mut u64) -> i32;
    }
    let mut usage = [0u64; 20];
    assert_eq!(
        unsafe { proc_pid_rusage(std::process::id() as i32, 2, usage.as_mut_ptr()) },
        0
    );
    print!("footprint {:.2} MiB | ", usage[9] as f64 / 1048576.);
    usage[8] as f64 / 1048576.
}
fn main() {
    let raw = std::fs::read(
        std::env::args_os()
            .nth(1)
            .expect("path to mono f32le at 16 kHz"),
    )
    .unwrap();
    let pcm: Vec<_> = raw
        .as_chunks::<4>()
        .0
        .iter()
        .map(|v| f32::from_le_bytes(*v))
        .collect();
    drop(raw);
    let secs = pcm.len() as f64 / 16000.;
    let mode = if std::env::args().nth(2).as_deref() == Some("auto") {
        c"auto"
    } else {
        c"fa"
    };
    let rules = c"تیتری کد\tT3 Code\nتیتریکود\tT3 Code\nگیت‌هاب\tGitHub\nترنسکایپ\tترنسکرایب";
    unsafe {
        let e = td_engine_new(c"../models".as_ptr(), 4, 4, 2);
        let mut err = [0; 512];
        let t = Instant::now();
        assert_eq!(td_engine_check_models(e, err.as_mut_ptr(), 512), 1);
        let check = t.elapsed();
        assert_eq!(td_engine_is_loaded(e), 0);
        println!("audio {secs:.4}s check {check:?} baseline {:.2} MiB", rss());
        let t = Instant::now();
        assert_eq!(td_engine_warm(e, mode.as_ptr()), 1);
        println!("warm {:?} RSS {:.2} MiB", t.elapsed(), rss());
        let (mut text, mut lang, mut ms) = (ptr::null_mut(), [0; 16], 0);
        let t = Instant::now();
        assert_eq!(
            td_engine_transcribe(
                e,
                pcm.as_ptr(),
                pcm.len(),
                mode.as_ptr(),
                4,
                rules.as_ptr(),
                1,
                &mut text,
                lang.as_mut_ptr(),
                16,
                &mut ms,
                err.as_mut_ptr(),
                512
            ),
            1,
            "{:?}",
            CStr::from_ptr(err.as_ptr())
        );
        let elapsed = t.elapsed();
        println!(
            "{} {ms} ms wall {elapsed:?} {:.2}x RSS {:.2} MiB\n{}",
            CStr::from_ptr(lang.as_ptr()).to_str().unwrap(),
            secs / elapsed.as_secs_f64(),
            rss(),
            CStr::from_ptr(text).to_str().unwrap()
        );
        td_string_free(text);
        std::thread::sleep(Duration::from_millis(2300));
        assert_eq!(td_engine_is_loaded(e), 0);
        println!("after idle {:.2} MiB", rss());
        assert_eq!(td_engine_stream_start(e, mode.as_ptr(), rules.as_ptr()), 1);
        let mut count = 0;
        for chunk in pcm.chunks(1600) {
            let rc = td_engine_stream_push(e, chunk.as_ptr(), chunk.len(), 1, &mut text);
            assert!(rc >= 0);
            if rc == 1 {
                CStr::from_ptr(text).to_str().unwrap();
                td_string_free(text);
                count += 1;
            }
        }
        td_engine_stream_end(e);
        assert!(count > 0);
        println!("{count} partials");
        td_engine_free(e);
    }
}
