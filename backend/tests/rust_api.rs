use tinydictate_core::{Command, Config, Mode, Reply, TdEngine};

#[test]
fn rust_frontend_can_preview_cancel_and_decode() {
    let engine = TdEngine::new("../models".into(), Config::new(2, 1, 90)).unwrap();
    engine.check().unwrap();
    assert!(!engine.loaded());
    engine
        .call(Command::Start(Mode::Auto, String::new()))
        .unwrap();
    assert!(matches!(
        engine.call(Command::Push(vec![0.; 800], true)),
        Ok(Reply::Unchanged)
    ));
    engine.call(Command::End).unwrap();
    let result = engine.call(Command::Decode(
        Mode::Fa,
        vec![0.; 16000],
        4,
        String::new(),
        true,
    ));
    assert!(matches!(result, Ok(Reply::Text(t, "fa", _)) if t.is_empty()));
    engine.call(Command::Unload).unwrap();
    assert!(!engine.loaded());
}
