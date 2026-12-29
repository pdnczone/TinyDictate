use std::{ptr, thread, time::Duration};
use tinydictate_core::ffi::*;

#[test]
fn lazy_and_idle() {
    unsafe {
        let e = td_engine_new(c"../models".as_ptr(), 4, 4, 1);
        assert!(!e.is_null());
        assert_eq!(td_engine_check_models(e, ptr::null_mut(), 0), 1);
        assert_eq!(td_engine_is_loaded(e), 0);
        assert_eq!(td_engine_warm(e, c"fa".as_ptr()), 1);
        assert_eq!(td_engine_is_loaded(e), 1);
        assert_eq!(td_engine_unload_if_idle(e), 0);
        thread::sleep(Duration::from_millis(1300));
        assert_eq!(td_engine_is_loaded(e), 0);
        td_engine_free(e);
    }
}

#[test]
fn mode_changes_and_active_stream() {
    unsafe {
        let e = td_engine_new(c"../models".as_ptr(), 2, 1, 1);
        assert_eq!(td_engine_warm(e, c"en".as_ptr()), 1);
        assert_eq!(td_engine_warm(e, c"auto".as_ptr()), 1);
        assert_eq!(td_engine_stream_start(e, c"fa".as_ptr(), ptr::null()), 1);
        assert_eq!(td_engine_warm(e, c"fa".as_ptr()), 1);
        thread::sleep(Duration::from_millis(1100));
        assert_eq!(td_engine_is_loaded(e), 1);
        assert_eq!(td_engine_unload_if_idle(e), 0);
        let mut out = ptr::null_mut();
        assert_eq!(
            td_engine_stream_push(e, [0.; 320].as_ptr(), 320, 1, &mut out),
            0
        );
        td_engine_stream_end(e);
        td_engine_unload(e);
        assert_eq!(td_engine_is_loaded(e), 0);
        td_engine_free(e);
    }
}

#[test]
fn errors_and_nulls() {
    unsafe {
        let mut err = [1; 4];
        let e = td_engine_new(c"./missing".as_ptr(), 4, 4, 0);
        assert_eq!(td_engine_check_models(e, err.as_mut_ptr(), 4), 0);
        assert_eq!(err[3], 0);
        assert_eq!(td_engine_warm(e, ptr::null()), 0);
        assert_eq!(td_engine_warm(e, c"fa".as_ptr()), 0);
        td_engine_free(e);
        td_engine_free(ptr::null_mut());
        td_string_free(ptr::null_mut());
        let mut bands = [1.; 12];
        td_audio_analyze_bands(ptr::null(), 5, ptr::null_mut(), bands.as_mut_ptr());
        assert_eq!(bands, [0.; 12]);
    }
}
