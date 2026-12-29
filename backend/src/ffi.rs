//! # Safety
//! All exports require live handles, NUL-terminated inputs and disjoint, aligned
//! buffers valid for the declared lengths for the duration of a call. Free each
//! owned pointer exactly once, with no concurrent use. Nulls are accepted.
#![allow(clippy::missing_safety_doc)]
pub use crate::engine::TdEngine;
use crate::{
    engine::{Command, Config, Mode, Reply},
    text::Rules,
};
use std::{
    ffi::{CStr, CString, c_char},
    ptr, slice,
};

unsafe fn string<'a>(p: *const c_char) -> Result<&'a str, String> {
    if p.is_null() {
        return Err("Missing string".into());
    }
    unsafe { CStr::from_ptr(p) }
        .to_str()
        .map_err(|_| "Invalid UTF-8".into())
}
unsafe fn rules(p: *const c_char) -> Result<String, String> {
    if p.is_null() {
        Ok(String::new())
    } else {
        unsafe { string(p) }.map(str::to_owned)
    }
}
unsafe fn pcm<'a>(p: *const f32, n: usize) -> Result<&'a [f32], String> {
    if p.is_null() || !p.is_aligned() || n == 0 || n > isize::MAX as usize / 4 {
        return Err("Invalid or empty audio".into());
    }
    Ok(unsafe { slice::from_raw_parts(p, n) })
}
unsafe fn write(p: *mut c_char, n: usize, s: &str) {
    if !p.is_null() && n > 0 {
        let len = s.floor_char_boundary((n - 1).min(s.len()));
        unsafe {
            ptr::copy_nonoverlapping(s.as_ptr(), p.cast(), len);
            p.add(len).write(0)
        }
    }
}
unsafe fn call(e: *const TdEngine, cmd: Command) -> Result<Reply, String> {
    unsafe { e.as_ref() }.ok_or("Missing engine")?.call(cmd)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_new(
    dir: *const c_char,
    t: u32,
    b: u32,
    ttl: u32,
) -> *mut TdEngine {
    unsafe { string(dir) }
        .ok()
        .filter(|s| !s.is_empty())
        .and_then(|s| TdEngine::new(s.into(), Config::new(t, b, ttl)))
        .map_or(ptr::null_mut(), |e| Box::into_raw(Box::new(e)))
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_free(e: *mut TdEngine) {
    if !e.is_null() {
        drop(unsafe { Box::from_raw(e) })
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_string_free(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) })
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_configure(e: *mut TdEngine, t: u32, b: u32, ttl: u32) -> i32 {
    unsafe { call(e, Command::Configure(Config::new(t, b, ttl))) }.is_ok() as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_check_models(
    e: *mut TdEngine,
    err: *mut c_char,
    n: usize,
) -> i32 {
    let result = unsafe { e.as_ref() }
        .ok_or_else(|| "Missing engine".to_string())
        .and_then(TdEngine::check);
    unsafe { write(err, n, result.as_ref().err().map_or("", String::as_str)) };
    result.is_ok() as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_is_loaded(e: *const TdEngine) -> i32 {
    unsafe { e.as_ref() }.is_some_and(TdEngine::loaded) as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_warm(e: *mut TdEngine, m: *const c_char) -> i32 {
    unsafe {
        string(m)
            .and_then(Mode::parse)
            .and_then(|m| call(e, Command::Warm(m)))
    }
    .is_ok() as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_unload(e: *mut TdEngine) {
    let _ = unsafe { call(e, Command::Unload) };
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_unload_if_idle(e: *mut TdEngine) -> i32 {
    matches!(unsafe { call(e, Command::Expire) }, Ok(Reply::Ok)) as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_stream_start(
    e: *mut TdEngine,
    m: *const c_char,
    r: *const c_char,
) -> i32 {
    unsafe {
        string(m)
            .and_then(Mode::parse)
            .and_then(|m| call(e, Command::Start(m, rules(r)?)))
    }
    .is_ok() as i32
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_stream_end(e: *mut TdEngine) {
    let _ = unsafe { call(e, Command::End) };
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_stream_push(
    e: *mut TdEngine,
    p: *const f32,
    n: usize,
    clean: i32,
    out: *mut *mut c_char,
) -> i32 {
    let Some(out) = (unsafe { out.as_mut() }) else {
        return -1;
    };
    *out = ptr::null_mut();
    match unsafe { pcm(p, n).and_then(|a| call(e, Command::Push(a.to_vec(), clean != 0))) } {
        Ok(Reply::Text(s, ..)) => {
            if let Ok(s) = CString::new(s) {
                *out = s.into_raw();
                1
            } else {
                -1
            }
        }
        Ok(Reply::Unchanged) => 0,
        _ => -1,
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_engine_transcribe(
    e: *mut TdEngine,
    p: *const f32,
    n: usize,
    m: *const c_char,
    b: u32,
    r: *const c_char,
    clean: i32,
    out: *mut *mut c_char,
    lang: *mut c_char,
    len: usize,
    ms: *mut i32,
    err: *mut c_char,
    cap: usize,
) -> i32 {
    unsafe {
        write(lang, len, "");
        write(err, cap, "");
        if let Some(v) = ms.as_mut() {
            *v = 0
        }
        let result = (|| -> Result<(), String> {
            let out = out.as_mut().ok_or("Missing text output")?;
            *out = ptr::null_mut();
            let mode = Mode::parse(string(m)?)?;
            let reply = call(
                e,
                Command::Decode(mode, pcm(p, n)?.to_vec(), b, rules(r)?, clean != 0),
            )?;
            let Reply::Text(text, code, time) = reply else {
                return Err("No transcript".into());
            };
            *out = CString::new(text).map_err(|_| "Invalid text")?.into_raw();
            write(lang, len, code);
            if let Some(v) = ms.as_mut() {
                *v = time
            }
            Ok(())
        })();
        if let Err(message) = result {
            write(err, cap, &message);
            0
        } else {
            1
        }
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_post_process(
    input: *const c_char,
    r: *const c_char,
    clean: i32,
) -> *mut c_char {
    unsafe {
        string(input).and_then(|s| Ok(Rules::parse(&rules(r)?, clean != 0).apply(s, clean != 0)))
    }
    .ok()
    .and_then(|s| CString::new(s).ok())
    .map_or(ptr::null_mut(), CString::into_raw)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn td_audio_analyze_bands(
    p: *const f32,
    n: usize,
    level: *mut f32,
    bands: *mut f32,
) {
    let (rms, power) = crate::audio::analyze(unsafe { pcm(p, n) }.unwrap_or_default());
    unsafe {
        if let Some(v) = level.as_mut() {
            *v = rms
        }
        if !bands.is_null() {
            ptr::copy_nonoverlapping(power.as_ptr(), bands, 12)
        }
    }
}
