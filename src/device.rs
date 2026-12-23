use crate::{
    App, Engine, Settings, ark,
    audio::Audio,
    speech,
    wire::{self, Frame},
};
use serde_json::json;
use serialport::{SerialPort, SerialPortType};
use std::{
    io::ErrorKind,
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};
use tokio::{sync::mpsc as queue, task::JoinHandle, time::timeout};

pub enum Control {
    Start(String),
    Stop,
    Cancel,
    Exit,
}
const PING: &[u8] = b"SJ1 PING\n";
const STOP: &[u8] = b"SJ1 STOP\n";
const CANCEL: &[u8] = b"SJ1 CANCEL\n";

struct Online {
    tx: queue::Sender<Vec<u8>>,
    job: JoinHandle<Result<String, String>>,
}
struct Take {
    id: u64,
    session: u32,
    frames: u32,
    audio: Audio,
    online: Option<Online>,
    settings: Settings,
}

impl Take {
    fn begin(app: &App, frame: &Frame, ticket: &str) -> Option<Self> {
        let mut work = app.work.lock().ok()?;
        if work.id.is_some() || work.manual_edit {
            return None;
        }
        let settings = app.settings();
        if !settings.configured() {
            return None;
        }
        let id = app.next_id();
        work.id = Some(id);
        app.emit(json!({"type":"begin","id":id,"button":frame.flags==2,"ticket":ticket}));
        let online = if settings.engine == Engine::Speech {
            let key = settings.key.clone();
            let keywords = settings.keywords.clone();
            // Bounded queue permits a short TLS handshake without blocking USB.
            let (tx, rx) = queue::channel(500);
            let events = app.clone();
            let job = app.rt.spawn(async move {
                speech::transcribe(&key, &keywords, rx, move |text| {
                    events.emit(json!({"type":"partial","id":id,"text":text}));
                })
                .await
            });
            work.remote = Some(job.abort_handle());
            Some(Online { tx, job })
        } else {
            None
        };
        Some(Self {
            id,
            session: frame.session,
            frames: 0,
            audio: Audio::default(),
            online,
            settings,
        })
    }

    fn audio(&mut self, app: &App, frame: &Frame) -> bool {
        if frame.session != self.session
            || frame.seq != self.frames
            || frame.payload.len() != wire::PCM_BYTES
            || self.frames >= wire::MAX_FRAMES
        {
            return false;
        }
        let level = self.audio.append(&frame.payload);
        self.frames += 1;
        if self.frames % 3 == 1 {
            app.emit(json!({"type":"meter","id":self.id,"level":level,"ms":self.frames*20}));
        }
        if let Some(online) = &self.online
            && let Err(queue::error::TrySendError::Full(_)) =
                online.tx.try_send(self.audio.last_chunk())
        {
            online.job.abort();
            self.online = None;
        }
        true
    }

    fn cancel(self, app: &App, why: &str) {
        if let Ok(mut work) = app.work.lock() {
            work.release(self.id);
        }
        app.emit(json!({"type":"cancelled","id":self.id,"message":why}));
    }

    fn finish(self, app: &App) {
        if !self.audio.has_speech() {
            self.cancel(app, "声音太短或太轻，剪贴板保持原样");
            return;
        }
        let Ok(mut work) = app.work.lock() else {
            return;
        };
        if work.id != Some(self.id) {
            return;
        }
        app.emit(json!({"type":"decoding","id":self.id,"ms":self.frames*20}));
        let events = app.clone();
        let decode = app.rt.spawn(async move {
            let id = self.id;
            let (result, source) = match self.settings.engine {
                Engine::Ark => (
                    ark::transcribe(&self.settings, &self.audio.pcm).await,
                    "豆包大模型",
                ),
                Engine::Speech => {
                    let result = match self.online {
                        Some(Online { tx, mut job }) => {
                            drop(tx);
                            match timeout(Duration::from_secs(12), &mut job).await {
                                Ok(Ok(result)) => result,
                                _ => {
                                    job.abort();
                                    Err("豆包实时识别超时或中断".to_string())
                                }
                            }
                        }
                        None => Err("网络过慢，未能发送完整录音".to_string()),
                    };
                    (result, "豆包实时 ASR")
                }
            };
            if !events.work.lock().is_ok_and(|w| w.id == Some(id)) {
                return;
            }
            match result {
                Ok(text) => events.raw(id, &text, source, "", self.frames),
                Err(reason) => events.fail(id, reason),
            }
        });
        work.decoder = Some(decode.abort_handle());
    }
}

fn find_port(pin: &str) -> Result<String, &'static str> {
    let mut choices = serialport::available_ports()
        .map_err(|_| "无法读取 USB 设备")?
        .into_iter()
        .filter_map(|p| {
            let SerialPortType::UsbPort(usb) = p.port_type else {
                return None;
            };
            if usb.vid != 0x303a || usb.pid != 0x1001 || !p.port_name.starts_with("/dev/cu.") {
                return None;
            }
            if !pin.is_empty()
                && !usb
                    .serial_number
                    .as_deref()
                    .is_some_and(|s| s.eq_ignore_ascii_case(pin))
            {
                return None;
            }
            Some(p.port_name)
        });
    let only = choices.next().ok_or("等待 ESP32-S3 接入 USB")?;
    if choices.next().is_some() {
        return Err("检测到多块 ESP32，请绑定目标开发板");
    }
    Ok(only)
}

fn write(port: &mut dyn SerialPort, msg: &[u8]) -> Result<(), &'static str> {
    port.write_all(msg)
        .map_err(|_| "无法发送 USB 指令，请重新连接")
}

struct Link {
    app: App,
    take: Option<Take>,
    ready: bool,
    touch_state: u8,
    last_data: Instant,
    started: Option<(Instant, String)>,
    cancelling: bool,
}
impl Link {
    fn new(app: App) -> Self {
        Self {
            app,
            take: None,
            ready: false,
            touch_state: 0,
            last_data: Instant::now(),
            started: None,
            cancelling: false,
        }
    }
    fn discard(&mut self, why: &str) {
        if let Some(t) = self.take.take() {
            t.cancel(&self.app, why);
        }
    }

    fn handle(
        &mut self,
        port: &mut dyn SerialPort,
        frame: Result<Frame, ()>,
    ) -> Result<(), &'static str> {
        let Ok(frame) = frame else {
            if self.take.is_some() {
                self.discard("USB 音频校验失败，本段已取消");
                write(port, CANCEL)?;
            }
            return Ok(());
        };
        if frame.kind == 1 && frame.payload == wire::HELLO {
            self.last_data = Instant::now();
            if self.take.is_some() {
                self.discard("开发板已重置，本段已取消");
            }
            // Ignore the live contact bits. Only relay changes in capability,
            // calibration and lockout so idle beacons never steal UI focus.
            let touch_state = frame.flags & 0x8c;
            if !self.ready || self.touch_state != touch_state {
                if !self.ready && self.app.configured() {
                    write(port, PING)?;
                }
                self.ready = true;
                self.touch_state = touch_state;
                let touch = match touch_state {
                    0x84 => "ready",
                    0x88 | 0x8c => "blocked",
                    0x80 => "starting",
                    _ => "none",
                };
                self.app.emit(json!({"type":"connection", "connected":true, "message":"已连接","touch":touch}));
            }
            return Ok(());
        }
        if frame.kind == 6 && (self.ready || frame.payload == wire::HELLO) {
            return Err("板载麦克风初始化失败");
        }
        if !self.ready {
            return Ok(());
        }
        self.last_data = Instant::now();
        match frame.kind {
            2 if frame.seq == 0 && frame.payload.is_empty() => {
                let ticket = self.started.take().map(|(_, t)| t).unwrap_or_default();
                if !self.app.configured() {
                    write(port, CANCEL)?;
                    self.app.fail(0, "请先在语音设置中保存 API Key");
                } else if self.cancelling || (frame.flags == 1 && ticket.is_empty()) {
                    write(port, CANCEL)?;
                } else if self.take.is_some() {
                    self.discard("开发板重复开始，本段已取消");
                    write(port, CANCEL)?;
                } else {
                    self.take = Take::begin(&self.app, &frame, &ticket);
                    if self.take.is_none() {
                        write(port, CANCEL)?;
                        self.app.emit(
                            json!({"type":"occupied","message":"上一段还在处理，请稍后再试"}),
                        );
                    }
                }
            }
            3 => {
                if let Some(t) = &mut self.take
                    && !t.audio(&self.app, &frame)
                {
                    self.discard("USB 音频不连续，本段已取消");
                    write(port, CANCEL)?;
                }
            }
            4 | 5 => {
                self.cancelling = false;
                if let Some(t) = self.take.take() {
                    if frame.kind == 4
                        && frame.session == t.session
                        && frame.seq == t.frames
                        && frame.payload.is_empty()
                    {
                        t.finish(&self.app);
                    } else {
                        t.cancel(
                            &self.app,
                            if frame.kind == 5 && frame.flags == 6 {
                                "已取消听写"
                            } else {
                                "录音中断，剪贴板保持原样"
                            },
                        );
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn run(
        &mut self,
        port: &mut dyn SerialPort,
        rx: &mpsc::Receiver<Control>,
    ) -> Result<(), &'static str> {
        let mut parser = wire::Decoder::default();
        let mut block = [0u8; 4096];
        let mut ping = Instant::now();
        loop {
            if self.ready && self.app.configured() && ping.elapsed() >= Duration::from_millis(550) {
                write(port, PING)?;
                ping = Instant::now();
            }
            while let Ok(cmd) = rx.try_recv() {
                match cmd {
                    Control::Exit => {
                        if self.ready {
                            let _ = write(port, CANCEL);
                        }
                        return Ok(());
                    }
                    Control::Start(_) if !self.ready => self.app.fail(0, "请等待开发板连接"),
                    Control::Start(_) if !self.app.configured() => {
                        self.app.fail(0, "请先在语音设置中保存 API Key")
                    }
                    Control::Start(ticket) if self.take.is_none() && self.started.is_none() => {
                        self.cancelling = false;
                        write(port, b"SJ1 PING\nSJ1 START\n")?;
                        self.started = Some((Instant::now(), ticket));
                    }
                    Control::Stop if self.ready => write(port, STOP)?,
                    Control::Cancel if self.ready => {
                        self.cancelling = self.started.take().is_some();
                        self.discard("已取消听写");
                        write(port, CANCEL)?;
                    }
                    _ => {}
                }
            }
            match port.read(&mut block) {
                Ok(n) if n > 0 => {
                    parser.push(&block[..n]);
                    while let Some(frame) = parser.next() {
                        self.handle(port, frame)?;
                    }
                }
                Err(e)
                    if matches!(
                        e.kind(),
                        ErrorKind::TimedOut | ErrorKind::Interrupted | ErrorKind::WouldBlock
                    ) => {}
                _ => return Err("开发板 USB 已断开"),
            }
            if self.last_data.elapsed() > Duration::from_secs(3) {
                return Err(if self.ready {
                    "开发板响应超时"
                } else {
                    "未收到声笺固件标识，请检查开发板"
                });
            }
            if self
                .started
                .as_ref()
                .is_some_and(|(t, _)| t.elapsed() > Duration::from_secs(1))
            {
                self.started = None;
                self.cancelling = false;
                write(port, CANCEL)?;
                self.app.fail(0, "开发板未开始录音，请再试一次");
            }
        }
    }
}

pub fn launch(app: App, rx: mpsc::Receiver<Control>, pin: String) {
    thread::spawn(move || {
        let mut last = "";
        loop {
            let result = find_port(&pin).and_then(|name| {
                let mut port = serialport::new(name, 115200)
                    .timeout(Duration::from_millis(22))
                    .open()
                    .map_err(|_| "串口正忙，请关闭监视器或其他声笺窗口")?;
                let mut link = Link::new(app.clone());
                let status = link.run(port.as_mut(), &rx);
                if link.ready {
                    last = "";
                }
                link.discard("开发板已断开，本段已取消");
                status
            });
            let Err(reason) = result else {
                return;
            };
            if reason != last {
                app.connection(false, reason);
                last = reason;
            }
            match rx.recv_timeout(Duration::from_millis(950)) {
                Ok(Control::Exit) | Err(mpsc::RecvTimeoutError::Disconnected) => return,
                Ok(Control::Start(_)) => app.fail(0, "开发板未连接"),
                _ => {}
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Bridge, Command};
    use std::sync::{Arc, Mutex, atomic::AtomicU64};

    fn fixture() -> Bridge {
        let (events, output) = mpsc::channel();
        let (input, _) = mpsc::channel();
        let app = App {
            rt: Arc::new(
                tokio::runtime::Builder::new_multi_thread()
                    .worker_threads(1)
                    .enable_all()
                    .build()
                    .unwrap(),
            ),
            prefs: Arc::new(Mutex::new(Settings {
                ark_key: "test-only".into(),
                model: "test-model".into(),
                ..Default::default()
            })),
            work: Arc::default(),
            events,

            counter: Arc::new(AtomicU64::new(1)),
        };
        Bridge {
            app,
            input,
            output: Mutex::new(output),
            edit: Mutex::default(),
            tts: Mutex::default(),
        }
    }

    fn frame(kind: u8, seq: u32, payload: Vec<u8>) -> Frame {
        Frame {
            kind,
            session: 45,
            seq,
            flags: 2,
            payload,
        }
    }

    #[test]
    fn touch_status_tracks_calibration_without_repeating_on_each_contact() {
        let b = fixture();
        let mut l = Link::new(b.app.clone());
        let (mut port, _peer) = serialport::TTYPort::pair().unwrap();
        for flags in [0, 0x80, 0x84, 0x87, 0x84, 0x8b] {
            let mut beacon = frame(1, 0, wire::HELLO.to_owned());
            beacon.flags = flags;
            l.handle(&mut port, Ok(beacon)).unwrap();
        }
        let events: Vec<_> = b.output.lock().unwrap().try_iter().collect();
        let states: Vec<_> = events
            .iter()
            .map(|e| e["touch"].as_str().unwrap())
            .collect();
        assert_eq!(states, ["none", "starting", "ready", "blocked"]);
        assert!(l.take.is_none());
    }

    #[test]
    fn physical_press_needs_hello_and_missing_frame_cancels() {
        let b = fixture();
        let mut l = Link::new(b.app.clone());
        let (mut port, _peer) = serialport::TTYPort::pair().unwrap();
        let mut inject = |f| l.handle(&mut port, Ok(f)).unwrap();
        inject(frame(2, 0, vec![]));
        assert!(b.output.lock().unwrap().try_recv().is_err());
        inject(frame(1, 0, wire::HELLO.to_owned()));
        inject(frame(2, 0, vec![]));
        inject(frame(3, 0, vec![7; 640]));
        inject(frame(3, 2, vec![7; 640]));
        inject(frame(4, 3, vec![]));
        let events: Vec<_> = b.output.lock().unwrap().try_iter().collect();
        let kinds: Vec<_> = events.iter().map(|e| e["type"].as_str().unwrap()).collect();
        assert_eq!(kinds, ["connection", "begin", "meter", "cancelled"]);
        assert_eq!(events[1]["button"], true);
        assert!(b.app.work.lock().unwrap().id.is_none());
    }

    #[test]
    fn a_second_begin_cannot_steal_a_take() {
        let b = fixture();
        let one = Take::begin(&b.app, &frame(2, 0, vec![]), "").unwrap();
        let another = || Take::begin(&b.app, &frame(2, 0, vec![]), "");
        assert!(another().is_none());
        b.issue(Command::Done { id: one.id + 1 });
        assert!(another().is_none());
        b.issue(Command::Done { id: one.id });
        assert!(another().is_some());
    }

    #[test]
    fn removing_a_key_aborts_any_cloud_work() {
        let b = fixture();
        let upload = b.app.rt.spawn(std::future::pending::<()>());
        let decode = b.app.rt.spawn(std::future::pending::<()>());
        {
            let mut w = b.app.work.lock().unwrap();
            w.id = Some(11);
            w.remote = Some(upload.abort_handle());
            w.decoder = Some(decode.abort_handle());
        }
        b.issue(Command::Settings {
            values: Settings::default(),
        });
        assert!(b.app.rt.block_on(upload).unwrap_err().is_cancelled());
        assert!(b.app.rt.block_on(decode).unwrap_err().is_cancelled());
        assert!(b.app.work.lock().unwrap().id.is_none());
    }

    #[test]
    fn no_recording_without_the_selected_key() {
        let b = fixture();
        for cfg in [
            Settings::default(),
            Settings {
                key: "test-only".into(),
                ..Default::default()
            },
            Settings {
                engine: Engine::Speech,
                ark_key: "test-only".into(),
                ..Default::default()
            },
            Settings {
                engine: Engine::Speech,
                key: "test-only".into(),
                require_ark: true,
                ..Default::default()
            },
        ] {
            b.issue(Command::Settings { values: cfg });
            assert!(!b.app.configured());
            assert!(Take::begin(&b.app, &frame(2, 0, vec![]), "").is_none());
            assert!(b.app.work.lock().unwrap().id.is_none());
        }
        assert!(Settings::default().engine == Engine::Ark);
    }
}
