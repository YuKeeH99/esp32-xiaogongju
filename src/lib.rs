//! Rust engine for the native macOS app. All calls across the C bridge are
//! nonblocking. The UI owns Keychain, playback, clipboard and history.
mod ark;
mod audio;
mod device;
mod edit;
mod speech;
mod wire;

use device::Control;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    ffi::{CStr, CString, c_char},
    ptr,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU64, Ordering},
        mpsc,
    },
};
use tokio::runtime::{Builder, Runtime};

#[derive(Default, Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Engine {
    #[default]
    Ark,
    Speech,
}

#[derive(Clone, Default, Deserialize)]
#[serde(default)]
struct Settings {
    engine: Engine,
    require_ark: bool,
    ark_key: String,
    model: String,
    key: String,
    keywords: String,
    speaker: String,
}

impl Settings {
    fn configured(&self) -> bool {
        if self.require_ark && self.ark_key.trim().is_empty() {
            return false;
        }
        match self.engine {
            Engine::Ark => !self.ark_key.trim().is_empty() && !self.model.trim().is_empty(),
            Engine::Speech => !self.key.trim().is_empty(),
        }
    }
}

// Held through editing until the UI accepts or discards the result.
// It is also the revocation point for an in-flight cloud upload.
#[derive(Default)]
struct Work {
    id: Option<u64>,
    remote: Option<tokio::task::AbortHandle>,
    decoder: Option<tokio::task::AbortHandle>,
    manual_edit: bool,
}
impl Work {
    fn revoke(&mut self) {
        if let Some(h) = self.remote.take() {
            h.abort();
        }
    }
    fn release(&mut self, id: u64) {
        if self.id == Some(id) {
            self.id = None;
            self.revoke();
            if let Some(h) = self.decoder.take() {
                h.abort();
            }
        }
    }
}
#[derive(Clone)]
struct App {
    rt: Arc<Runtime>,
    prefs: Arc<Mutex<Settings>>,
    work: Arc<Mutex<Work>>,
    events: mpsc::Sender<Value>,
    counter: Arc<AtomicU64>,
}
impl App {
    fn emit(&self, event: Value) {
        let _ = self.events.send(event);
    }
    fn connection(&self, connected: bool, message: &str) {
        self.emit(json!({"type":"connection","connected":connected,"message":message}));
    }
    fn raw(&self, id: u64, text: &str, source: &str, message: &str, frames: u32) {
        self.emit(json!({"type":"raw","id":id,"text":text,"source":source,"message":message,"ms":frames*20}));
    }
    fn fail(&self, id: u64, message: impl Into<String>) {
        self.emit(json!({"type":"failed","id":id,"message":message.into()}));
    }
    fn next_id(&self) -> u64 {
        self.counter.fetch_add(1, Ordering::Relaxed)
    }
    fn configured(&self) -> bool {
        self.prefs.lock().is_ok_and(|p| p.configured())
    }
    fn settings(&self) -> Settings {
        self.prefs.lock().map(|s| s.clone()).unwrap_or_default()
    }
}

struct Bridge {
    app: App,
    input: mpsc::Sender<Control>,
    output: Mutex<mpsc::Receiver<Value>>,
    edit: Mutex<Option<tokio::task::JoinHandle<()>>>,
    tts: Mutex<Option<tokio::task::JoinHandle<()>>>,
}
static BRIDGE: OnceLock<Bridge> = OnceLock::new();

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Command {
    Start {
        ticket: String,
    },
    Done {
        id: u64,
    },
    Stop,
    Cancel,
    Exit,
    Settings {
        values: Settings,
    },
    Edit {
        ticket: String,
        mode: String,
        text: String,
        prompt: String,
    },
    Check {
        ticket: String,
        provider: Engine,
        sample: String,
    },
    StopEdit,
    Read {
        ticket: String,
        text: String,
    },
    StopRead,
}

async fn check_sample(
    settings: &Settings,
    provider: Engine,
    encoded: &str,
) -> Result<(String, String), String> {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    let data = STANDARD.decode(encoded).map_err(|_| "内置音频解析失败")?;
    if !(16000..=128000).contains(&data.len()) || !data.len().is_multiple_of(2) {
        return Err("内置音频长度异常".into());
    }
    match provider {
        Engine::Ark => {
            let pcm = data
                .as_chunks::<2>()
                .0
                .iter()
                .copied()
                .map(i16::from_le_bytes)
                .collect::<Vec<_>>();
            ark::check_models(settings, &pcm).await
        }
        Engine::Speech => {
            if settings.key.is_empty() {
                return Err("请先保存豆包语音密钥".into());
            }
            let (tx, rx) = tokio::sync::mpsc::channel(100);
            let feed = async move {
                for frame in data.chunks(wire::PCM_BYTES) {
                    if tx.send(frame.to_vec()).await.is_err() {
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
                }
            };
            let (_, result) = tokio::join!(feed, speech::transcribe(&settings.key, "", rx, |_| {}));
            let text = result?;
            if !text.contains("开会") || !text.contains("下午") {
                return Err("已连接实时 ASR，测试语音未正确转写".into());
            }
            Ok((String::new(), text))
        }
    }
}

impl Bridge {
    fn issue(&self, cmd: Command) {
        let app = self.app.clone();
        match cmd {
            Command::Settings { values } => {
                // Lock order: work -> prefs, also used when opening an ASR job.
                if let Ok(mut work) = app.work.lock()
                    && let Ok(mut prefs) = app.prefs.lock()
                {
                    if (prefs.key != values.key
                        || prefs.ark_key != values.ark_key
                        || prefs.engine != values.engine
                        || prefs.model != values.model)
                        && let Some(id) = work.id
                    {
                        work.release(id);
                        let _ = self.input.send(Control::Cancel);
                        app.fail(id, "语音设置已更改，本次听写已取消");
                    }
                    *prefs = values;
                }
            }
            Command::Done { id } => {
                if let Ok(mut w) = app.work.lock() {
                    w.release(id);
                }
            }
            Command::Edit {
                ticket,
                mode,
                text,
                prompt,
            } => {
                if let Ok(mut w) = app.work.lock() {
                    w.manual_edit = true;
                }
                if let Ok(mut current) = self.edit.lock() {
                    if let Some(task) = current.take() {
                        task.abort();
                    }
                    *current = Some(self.app.rt.spawn(async move {
                        let result = edit::apply(&mode, &text, &prompt, &app.settings()).await;
                        let event = match result {
                            Ok(s) => json!({"type":"edited","ticket":ticket,"text":s}),
                            Err(e) => {
                                json!({"type":"edited","ticket":ticket,"message":e,"text":text})
                            }
                        };
                        app.emit(event);
                    }));
                }
            }
            Command::Check {
                ticket,
                provider,
                sample,
            } => {
                if let Ok(mut w) = app.work.lock() {
                    if w.id.is_some() || w.manual_edit {
                        app.emit(
                            json!({"type":"checked","ticket":ticket,"message":"请先完成当前任务"}),
                        );
                        return;
                    }
                    w.manual_edit = true;
                }
                if let Ok(mut edit) = self.edit.lock() {
                    let settings = app.settings();
                    *edit = Some(self.app.rt.spawn(async move {
                        let result = tokio::time::timeout(
                            std::time::Duration::from_secs(55),
                            check_sample(&settings, provider, &sample),
                        )
                        .await
                        .unwrap_or_else(|_| Err("检测超时，请稍后再试".into()));
                        let event = match result {
                            Ok((model, text)) => {
                                json!({"type":"checked","ticket":ticket,"model":model,"text":text})
                            }
                            Err(e) => json!({"type":"checked","ticket":ticket,"message":e}),
                        };
                        app.emit(event);
                    }));
                }
            }
            Command::Read { ticket, text } => {
                if let Ok(mut current) = self.tts.lock() {
                    if let Some(task) = current.take() {
                        task.abort();
                    }
                    let prefs = app.settings();
                    *current = Some(self.app.rt.spawn(async move {
                        let result = speech::synthesize(&prefs.key, &prefs.speaker, &text).await;
                        let event = match result {
                            Ok(data) => json!({"type":"audio","ticket":ticket,"data":data}),
                            Err(e) => json!({"type":"audio","ticket":ticket,"message":e}),
                        };
                        app.emit(event);
                    }));
                }
            }
            Command::StopRead | Command::StopEdit => {
                let slot = if matches!(cmd, Command::StopRead) {
                    &self.tts
                } else {
                    if let Ok(mut w) = app.work.lock() {
                        w.manual_edit = false;
                    }
                    &self.edit
                };
                if let Ok(mut current) = slot.lock()
                    && let Some(task) = current.take()
                {
                    task.abort();
                }
            }
            _ => {
                let action = match cmd {
                    Command::Start { ticket } => Control::Start(ticket),
                    Command::Stop => Control::Stop,
                    Command::Exit => {
                        if let Ok(mut w) = app.work.lock()
                            && let Some(id) = w.id
                        {
                            w.release(id);
                        }
                        Control::Exit
                    }
                    _ => Control::Cancel,
                };
                let _ = self.input.send(action);
            }
        }
    }
}

/// # Safety
/// Supply a valid NUL-terminated USB serial number or an empty C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sj_start(pin: *const c_char) -> bool {
    if pin.is_null() || BRIDGE.get().is_some() {
        return false;
    }
    // SAFETY: the caller guarantees lifetime and termination. Copy before returning.
    let pin = unsafe { CStr::from_ptr(pin) }
        .to_string_lossy()
        .into_owned();
    let Ok(rt) = Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
    else {
        return false;
    };
    let (events, out) = mpsc::channel();
    let (input, rx) = mpsc::channel();
    let app = App {
        rt: Arc::new(rt),
        prefs: Arc::default(),
        work: Arc::default(),
        events,
        counter: Arc::new(AtomicU64::new(1)),
    };
    if BRIDGE
        .set(Bridge {
            app: app.clone(),
            input,
            output: Mutex::new(out),
            edit: Mutex::default(),
            tts: Mutex::default(),
        })
        .is_err()
    {
        return false;
    }
    device::launch(app, rx, pin);
    true
}

/// # Safety
/// The argument must point to a valid NUL-terminated UTF-8 command.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sj_command(json: *const c_char) -> bool {
    let Some(bridge) = BRIDGE.get() else {
        return false;
    };
    if json.is_null() {
        return false;
    }
    // SAFETY: the command is borrowed only for synchronous JSON decoding.
    let bytes = unsafe { CStr::from_ptr(json) }.to_bytes();
    let Ok(cmd) = serde_json::from_slice(bytes) else {
        return false;
    };
    bridge.issue(cmd);
    true
}

#[unsafe(no_mangle)]
pub extern "C" fn sj_next() -> *mut c_char {
    BRIDGE
        .get()
        .and_then(|b| b.output.lock().ok()?.try_recv().ok())
        .and_then(|v| CString::new(v.to_string()).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// Pass a pointer returned by sj_next exactly once, or null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sj_free(p: *mut c_char) {
    if !p.is_null() {
        // SAFETY: ownership was transferred by CString::into_raw in sj_next.
        drop(unsafe { CString::from_raw(p) });
    }
}
