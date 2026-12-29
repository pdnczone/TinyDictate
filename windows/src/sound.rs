use super::{Bus, Event, Settings};
use cpal::{
    Device, SampleFormat, Stream, StreamConfig,
    traits::{DeviceTrait, HostTrait, StreamTrait},
};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Sender},
    },
    thread,
};
use tinydictate_core::{Command, Config, Mode, Reply, TdEngine, audio};
use windows_sys::Win32::Media::Audio::{PlaySoundW, SND_MEMORY, SND_NODEFAULT, SND_SYNC};

pub fn devices() -> Vec<String> {
    cpal::default_host()
        .input_devices()
        .into_iter()
        .flatten()
        .filter_map(|d| d.name().ok())
        .collect()
}
pub enum Input {
    Audio(Vec<f32>),
    Error(String),
    Stop,
}
pub struct Session {
    tx: Sender<Input>,
    cancelled: Arc<AtomicBool>,
}
impl Session {
    pub fn stop(&self, cancel: bool) {
        if cancel {
            self.cancelled.store(true, Ordering::Release);
        }
        let _ = self.tx.send(Input::Stop);
    }
}

fn stream<T: cpal::SizedSample + Copy>(
    d: &Device,
    c: &StreamConfig,
    tx: Sender<Input>,
) -> Result<Stream, String>
where
    f32: cpal::FromSample<T>,
{
    let channels = c.channels as usize;
    let err = tx.clone();
    d.build_input_stream(
        c,
        move |data: &[T], _| {
            let mono = data
                .chunks_exact(channels)
                .map(|frame| {
                    frame.iter().map(|&s| s.to_sample::<f32>()).sum::<f32>() / channels as f32
                })
                .collect();
            let _ = tx.send(Input::Audio(mono));
        },
        move |e| {
            let _ = err.send(Input::Error(e.to_string()));
        },
        None,
    )
    .map_err(|e| e.to_string())
}

fn capture(name: &str, tx: Sender<Input>) -> Result<(Stream, u32), String> {
    let host = cpal::default_host();
    let device = if name.is_empty() {
        host.default_input_device()
    } else {
        host.input_devices()
            .map_err(|e| e.to_string())?
            .find(|d| d.name().as_deref() == Ok(name))
    }
    .ok_or("Microphone unavailable. Select another input in Audio & Sounds.")?;
    let format = device.default_input_config().map_err(|e| e.to_string())?;
    let config = format.config();
    let result = match format.sample_format() {
        SampleFormat::F32 => stream::<f32>(&device, &config, tx),
        SampleFormat::I16 => stream::<i16>(&device, &config, tx),
        SampleFormat::U16 => stream::<u16>(&device, &config, tx),
        SampleFormat::I32 => stream::<i32>(&device, &config, tx),
        _ => Err("Unsupported microphone format".into()),
    }?;
    result.play().map_err(|e| e.to_string())?;
    Ok((result, config.sample_rate.0))
}

pub fn start(bus: Bus, engine: Arc<TdEngine>, s: Settings, test: bool) -> Session {
    let (tx, rx) = mpsc::channel();
    let cancelled = Arc::new(AtomicBool::new(false));
    let handle = Session {
        tx: tx.clone(),
        cancelled: cancelled.clone(),
    };
    thread::spawn(move || {
        let run = || -> Result<(), String> {
            // A cancelled recognition pass must end before a new stream can start.
            static CAPTURE: std::sync::Mutex<()> = std::sync::Mutex::new(());
            let _guard = CAPTURE.lock().map_err(|_| "Capture worker unavailable")?;
            if cancelled.load(Ordering::Acquire) {
                return Ok(());
            }
            if !test {
                engine.check()?;
            }
            let (mic, rate) = capture(&s.device, tx)?;
            let mode = [Mode::Fa, Mode::Auto, Mode::En][s.lang];
            let dict = s.words.replace("->", "\t");
            let beam = if s.fast { 1 } else { 4 };
            let preview = s.preview && !test;
            let (send, recv) = mpsc::sync_channel::<Vec<f32>>(12);
            let ending = Arc::new(AtomicBool::new(false));
            // Recognition never blocks capture, metering or microphone shutdown.
            let worker = if test {
                None
            } else {
                cue(s.start, s.volume, true);
                let (e, b, end, rules) =
                    (engine.clone(), bus.clone(), ending.clone(), dict.clone());
                Some(thread::spawn(move || -> Result<(), String> {
                    e.call(Command::Configure(Config::new(s.threads, beam, 90)))?;
                    if !preview {
                        e.call(Command::Warm(mode))?;
                        return Ok(());
                    }
                    e.call(Command::Start(mode, rules))?;
                    for samples in recv {
                        if end.load(Ordering::Acquire) {
                            break;
                        }
                        if let Reply::Text(text, ..) = e.call(Command::Push(samples, s.clean))? {
                            b.send(Event::Preview(text));
                        }
                    }
                    e.call(Command::End)?;
                    Ok(())
                }))
            };
            let mut pcm = Vec::new();
            let mut pending = Vec::new();
            let mut failure = None;
            let block = rate as usize / 20;
            let mut streaming = preview;
            while let Ok(input) = rx.recv() {
                match input {
                    Input::Stop => break,
                    Input::Error(e) => {
                        failure = Some(e);
                        break;
                    }
                    Input::Audio(chunk) => {
                        pending.extend(chunk);
                        while pending.len() >= block {
                            let samples = audio::resample_16k(&pending[..block], rate);
                            pending.drain(..block);
                            let (level, bands) = audio::analyze(&samples);
                            bus.send(Event::Meter(level, bands));
                            if !test {
                                pcm.extend_from_slice(&samples);
                                // Skip further previews if inference falls behind. Final decode always gets all PCM.
                                if streaming && send.try_send(samples).is_err() {
                                    streaming = false;
                                }
                            }
                        }
                        if pcm.len() >= 16000 * 60 * 30 {
                            bus.send(Event::Limit);
                            break;
                        }
                    }
                }
            }
            drop(mic);
            ending.store(true, Ordering::Release);
            drop(send);
            if let Some(worker) = worker {
                if !cancelled.load(Ordering::Acquire) {
                    cue(s.stop, s.volume, false);
                }
                worker.join().map_err(|_| "Recognition failed")??;
            }
            if let Some(e) = failure {
                return Err(e);
            }
            if test || cancelled.load(Ordering::Acquire) {
                return Ok(());
            }
            if !pending.is_empty() {
                pcm.extend(audio::resample_16k(&pending, rate));
            }
            if pcm.len() < 3200 {
                bus.send(Event::Empty);
                return Ok(());
            }
            if let Reply::Text(text, lang, ms) =
                engine.call(Command::Decode(mode, pcm, beam, dict, s.clean))?
            {
                if text.is_empty() {
                    bus.send(Event::Empty)
                } else {
                    bus.send(Event::Done(text, lang, ms))
                }
            }
            Ok(())
        };
        if let Err(e) = run() {
            bus.send(Event::Error(e))
        }
    });
    handle
}

pub fn cue(kind: usize, volume: u32, start: bool) {
    if kind == 2 || volume == 0 {
        return;
    }
    thread::spawn(move || {
        let n = if kind == 0 { 7850u32 } else { 1852 };
        let mut wav = Vec::with_capacity(44 + 2 * n as usize);
        wav.extend(b"RIFF");
        wav.extend((36 + 2 * n).to_le_bytes());
        wav.extend(b"WAVEfmt ");
        for v in [16, 0x00010001, 44100, 88200, 0x00100002u32] {
            wav.extend(v.to_le_bytes());
        }
        wav.extend(b"data");
        wav.extend((2 * n).to_le_bytes());
        for i in 0..n {
            let time = i as f32 / 44100.;
            let wave = |f: f32, t: f32| std::f32::consts::TAU * f * t;
            let sample = if kind == 0 {
                let note = |f, t: f32| {
                    if !(0.0..0.135).contains(&t) {
                        return 0.;
                    }
                    let w = wave(f, t);
                    (w.sin() * 0.78 + (2. * w).sin() * 0.14)
                        * (t / 0.006).min(1.)
                        * (-16. * t).exp()
                        * 0.55
                };
                let (a, b) = if start {
                    (523.25, 659.25)
                } else {
                    (659.25, 523.25)
                };
                note(a, time) + note(b, time - 0.043)
            } else {
                wave(if start { 440. } else { 340. }, time).sin()
                    * (time / 0.002).min(1.)
                    * (-65. * time).exp()
                    * 0.6
            };
            wav.extend(((sample * 32767. * volume as f32 / 100.) as i16).to_le_bytes());
        }
        // Synchronous on a dedicated thread keeps the WAV allocation alive until playback finishes.
        unsafe {
            PlaySoundW(
                wav.as_ptr().cast(),
                std::ptr::null_mut(),
                SND_MEMORY | SND_SYNC | SND_NODEFAULT,
            );
        }
    });
}
