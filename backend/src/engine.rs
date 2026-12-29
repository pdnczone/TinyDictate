use crate::text::{Rules, append};
use std::{
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread,
    time::{Duration, Instant},
};
use tinyasr::{Event, Models, Options, Session, Transcription, lid};

#[derive(Clone, Copy, PartialEq)]
pub enum Mode {
    Fa,
    En,
    Auto,
}
impl Mode {
    pub fn parse(s: &str) -> Result<Self, String> {
        match s {
            "fa" => Ok(Self::Fa),
            "en" => Ok(Self::En),
            "auto" => Ok(Self::Auto),
            _ => Err("Expected fa, en or auto".into()),
        }
    }
}
pub struct Config {
    threads: usize,
    beam: usize,
    ttl: Duration,
}
impl Config {
    pub fn new(threads: u32, beam: u32, ttl: u32) -> Self {
        Self {
            threads: (threads as usize)
                .clamp(1, thread::available_parallelism().map_or(4, usize::from)),
            beam: if beam == 1 { 1 } else { 4 },
            ttl: Duration::from_secs(if ttl == 0 { 90 } else { ttl.into() }),
        }
    }
}
pub enum Command {
    Configure(Config),
    Warm(Mode),
    Unload,
    Expire,
    Start(Mode, String),
    Push(Vec<f32>, bool),
    End,
    Decode(Mode, Vec<f32>, u32, String, bool),
}
pub enum Reply {
    Ok,
    Text(String, &'static str, i32),
    Unchanged,
}
type Response = Result<Reply, String>;
type Request = (Command, SyncSender<Response>);
pub struct TdEngine {
    dir: PathBuf,
    tx: Option<SyncSender<Request>>,
    loaded: Arc<AtomicBool>,
    worker: Option<thread::JoinHandle<()>>,
}
impl TdEngine {
    pub fn new(dir: PathBuf, config: Config) -> Option<Self> {
        let (tx, rx) = mpsc::sync_channel(0);
        let loaded = Arc::new(AtomicBool::new(false));
        let flag = loaded.clone();
        let path = dir.clone();
        let worker = thread::Builder::new()
            .name("TinyDictate".into())
            .stack_size(4 << 20)
            .spawn(move || run(&path, config, rx, &flag))
            .ok()?;
        Some(Self {
            dir,
            tx: Some(tx),
            loaded,
            worker: Some(worker),
        })
    }
    pub fn check(&self) -> Result<(), String> {
        for name in [
            "fa.tzf",
            "en-fa.tzf",
            "silero_vad.onnx",
            "tinypar.tpar",
            "tinylid.bin",
        ] {
            let path = self.dir.join(name);
            let meta = path.metadata().map_err(|e| format!("{name}: {e}"))?;
            if !meta.is_file() || meta.len() == 0 {
                return Err(format!("{name}: empty or not a file"));
            }
            std::fs::File::open(path).map_err(|e| format!("{name}: {e}"))?;
        }
        Ok(())
    }
    pub fn loaded(&self) -> bool {
        self.loaded.load(Ordering::Acquire)
    }
    pub fn call(&self, cmd: Command) -> Response {
        let (tx, rx) = mpsc::sync_channel(1);
        let err = "Recognition worker unavailable";
        self.tx
            .as_ref()
            .ok_or(err)?
            .send((cmd, tx))
            .map_err(|_| err)?;
        rx.recv().map_err(|_| err)?
    }
}
impl Drop for TdEngine {
    fn drop(&mut self) {
        drop(self.tx.take());
        if let Some(h) = self.worker.take() {
            let _ = h.join();
        }
    }
}
struct Cache {
    asr: Models,
    fa: bool,
    lid: Option<lid::Model>,
}
impl Cache {
    fn prepare(slot: &mut Option<Self>, dir: &Path, c: &Config, mode: Mode) -> Result<(), String> {
        let fa = mode == Mode::Fa;
        let vad = dir.join("silero_vad.onnx");
        if slot.as_ref().is_none_or(|m| m.fa != fa) {
            *slot = None;
            let name = if fa { "fa.tzf" } else { "en-fa.tzf" };
            let mut asr =
                Models::load_file(dir.join(name), &vad).map_err(|e| format!("{name}: {e}"))?;
            asr.set_para_file(Some(&dir.join("tinypar.tpar")))?;
            asr.set_threads(c.threads);
            *slot = Some(Self { asr, fa, lid: None });
        }
        if let Some(m) = slot {
            if mode != Mode::Auto {
                m.lid = None
            } else if m.lid.is_none() {
                let mut model = lid::Model::from_file(dir.join("tinylid.bin"))?;
                model.set_vad(&std::fs::read(vad).map_err(|e| e.to_string())?)?;
                model.set_threads(c.threads);
                m.lid = Some(model);
            }
        }
        Ok(())
    }
    fn language(&self, pcm: &[f32]) -> &'static str {
        if self.fa {
            return "fa";
        }
        let Some(lid) = &self.lid else { return "en" };
        if lid
            .detect(&pcm[..pcm.len().min(960000)], &["fa", "en"])
            .is_some_and(|(s, _)| s == "en")
        {
            "en"
        } else {
            "fa"
        }
    }
    fn decode(
        &self,
        pcm: &[f32],
        beam: usize,
        rules: Rules,
        cleanup: bool,
        start: Instant,
    ) -> Response {
        let lang = self.language(pcm);
        let mut file = Transcription::new(&self.asr, lang, beam)?;
        file.set_context_phrases(&rules.phrases(), 1.5);
        let mut out = String::new();
        for chunk in pcm.chunks(16000) {
            file.push(chunk);
            for words in file.by_ref() {
                append(&mut out, words)
            }
        }
        file.finish();
        for words in file {
            append(&mut out, words)
        }
        let text = rules.apply(&out, cleanup);
        Ok(Reply::Text(
            text,
            lang,
            start.elapsed().as_millis().min(i32::MAX as u128) as i32,
        ))
    }
}

// Session borrows the cache and never crosses a thread or outlives that borrow.
// A control request exits this scope before it can replace the cache.
fn stream(
    m: &Cache,
    c: &Config,
    tsv: &str,
    rx: &Receiver<Request>,
    ready: SyncSender<Response>,
) -> Option<Request> {
    let rules = Rules::parse(tsv, true);
    let make = |lang: &str| {
        let mut s = Session::new(
            &m.asr,
            lang,
            Options {
                beam: c.beam,
                low_cpu: true,
                ..Default::default()
            },
        )?;
        s.set_context_phrases(&rules.phrases(), 1.5);
        Ok::<_, String>(s)
    };
    let mut session = if m.lid.is_some() {
        None
    } else {
        match make(m.language(&[])) {
            Ok(s) => Some(s),
            Err(e) => {
                let _ = ready.send(Err(e));
                return None;
            }
        }
    };
    let _ = ready.send(Ok(Reply::Ok));
    let mut prefix = Vec::new();
    let mut committed = String::new();
    while let Ok((cmd, tx)) = rx.recv() {
        let Command::Push(pcm, cleanup) = cmd else {
            if let Command::Warm(mode) = cmd {
                let same = (mode == Mode::Fa) == m.fa && (mode == Mode::Auto) == m.lid.is_some();
                let _ = tx.send(if same {
                    Ok(Reply::Ok)
                } else {
                    Err("Stream active".into())
                });
                continue;
            }
            if matches!(cmd, Command::Expire) {
                let _ = tx.send(Ok(Reply::Unchanged));
                continue;
            }
            return Some((cmd, tx));
        };
        let audio = if session.is_none() {
            prefix.extend(pcm);
            if prefix.len() < 24000 {
                let _ = tx.send(Ok(Reply::Unchanged));
                continue;
            }
            match make(m.language(&prefix)) {
                Ok(s) => session = Some(s),
                Err(e) => {
                    let _ = tx.send(Err(e));
                    return None;
                }
            }
            std::mem::take(&mut prefix)
        } else {
            pcm
        };
        let mut preview = None;
        if let Some(s) = session.as_mut() {
            for event in s.push(&audio) {
                match event {
                    Event::Commit(words) => {
                        append(&mut committed, words);
                        preview = Some(committed.clone())
                    }
                    Event::Replace(words) => {
                        committed.clear();
                        append(&mut committed, words);
                        preview = Some(committed.clone())
                    }
                    Event::Partial { open, tail } => {
                        let mut p = committed.clone();
                        append(&mut p, open);
                        append(&mut p, tail);
                        preview = Some(p)
                    }
                    Event::Eou { .. } => {}
                }
            }
        }
        let _ = tx.send(Ok(preview.map_or(Reply::Unchanged, |s| {
            Reply::Text(rules.apply(&s, cleanup), "", 0)
        })));
    }
    None
}

fn run(dir: &Path, mut c: Config, rx: Receiver<Request>, loaded: &AtomicBool) {
    use Command::*;
    let mut cache = None;
    let mut last = Instant::now();
    let mut pending = None;
    loop {
        let (cmd, tx) = if let Some(req) = pending.take() {
            req
        } else if cache.is_some() {
            match rx.recv_timeout(c.ttl.saturating_sub(last.elapsed())) {
                Ok(req) => req,
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    cache = None;
                    loaded.store(false, Ordering::Release);
                    continue;
                }
            }
        } else if let Ok(req) = rx.recv() {
            req
        } else {
            break;
        };
        let start = Instant::now();
        if let Warm(mode) | Start(mode, _) | Decode(mode, ..) = &cmd {
            if let Err(e) = Cache::prepare(&mut cache, dir, &c, *mode) {
                cache = None;
                loaded.store(false, Ordering::Release);
                let _ = tx.send(Err(e));
                continue;
            }
            loaded.store(true, Ordering::Release);
        }
        let refresh = !matches!(cmd, Expire);
        let result = match cmd {
            Configure(next) => {
                if next.threads != c.threads {
                    cache = None;
                }
                c = next;
                Ok(Reply::Ok)
            }
            Unload => {
                cache = None;
                Ok(Reply::Ok)
            }
            Expire => {
                if cache.is_some() && last.elapsed() >= c.ttl {
                    cache = None;
                    Ok(Reply::Ok)
                } else {
                    Ok(Reply::Unchanged)
                }
            }
            Start(_, tsv) => {
                if let Some(m) = &cache {
                    pending = stream(m, &c, &tsv, &rx, tx);
                    last = Instant::now();
                    continue;
                } else {
                    Err("Model unavailable".into())
                }
            }
            Decode(_, pcm, beam, tsv, cleanup) => cache
                .as_ref()
                .ok_or_else(|| "Model unavailable".to_string())
                .and_then(|m| {
                    m.decode(
                        &pcm,
                        match beam {
                            1 => 1,
                            4 => 4,
                            _ => c.beam,
                        },
                        Rules::parse(&tsv, cleanup),
                        cleanup,
                        start,
                    )
                }),
            Push(..) => Err("No stream".into()),
            End | Warm(_) => Ok(Reply::Ok),
        };
        if refresh {
            last = Instant::now()
        }
        loaded.store(cache.is_some(), Ordering::Release);
        let _ = tx.send(result);
    }
}
