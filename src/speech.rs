//! Doubao Speech 2.0. Transcription events only. No chat or assistant session.
use base64::{Engine, engine::general_purpose::STANDARD};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use std::{collections::HashMap, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::mpsc,
    time::timeout,
};
use tokio_tungstenite::{
    WebSocketStream, connect_async,
    tungstenite::{Message, client::IntoClientRequest, http::HeaderValue},
};
use uuid::Uuid;

const ASR: &str = "wss://openspeech.bytedance.com/api/v3/speech-to-text/realtime";
const TTS: &str = "https://openspeech.bytedance.com/api/v3/tts/unidirectional";
const DELAY: Duration = Duration::from_secs(8);
const MAX_TTS: usize = 16 * 1024 * 1024;

pub fn terms(keywords: &str) -> Vec<&str> {
    keywords
        .split(['\n', ',', '，', '、'])
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.chars().count() <= 40)
        .take(50)
        .collect()
}

fn session(keywords: &str) -> Value {
    let mut input = json!({"format":{"type":"pcm","rate":16000},
        "transcription":{"model":"seed-asr-realtime-2.0","delay":"high"},"turn_detection":null});
    let hot = terms(keywords);
    if !hot.is_empty() {
        input["transcription"]["keywords"] = json!(hot);
    }
    json!({"type":"session.create","session":{"type":"transcription","audio":{"input":input}}})
}

async fn send<S: AsyncRead + AsyncWrite + Unpin>(
    ws: &mut WebSocketStream<S>,
    mut event: Value,
) -> Result<(), String> {
    event["event_id"] = json!(Uuid::new_v4().to_string());
    timeout(DELAY, ws.send(Message::text(event.to_string())))
        .await
        .map_err(|_| "豆包发送超时")?
        .map_err(|_| "豆包语音连接已断开".into())
}

#[derive(Default)]
struct Transcript {
    order: Vec<String>,
    items: HashMap<String, (String, bool)>,
}

impl Transcript {
    fn update(&mut self, event: &Value) -> Result<bool, String> {
        let ty = event["type"].as_str().unwrap_or_default();
        let field = match ty {
            "conversation.item.input_audio_transcription.partial" => "partial_transcript",
            "conversation.item.input_audio_transcription.completed" => "transcript",
            "input_audio_buffer.committed" => "",
            "session.failed" | "error" | "conversation.item.input_audio_transcription.failed" => {
                return Err("豆包识别请求失败，请检查语音权限和参数".into());
            }
            _ => return Ok(false),
        };
        let id = event["item_id"]
            .as_str()
            .ok_or("豆包缺少分句标识")?
            .to_string();
        if !self.items.contains_key(&id) {
            if self.order.len() >= 500 {
                return Err("豆包返回的分句过多".into());
            }
            self.order.push(id.clone());
        }
        let pair = self.items.entry(id.clone()).or_default();
        if field.is_empty() {
            if let Some(prev) = event["previous_item_id"].as_str().filter(|p| *p != id)
                && self.order.iter().any(|x| x == prev)
            {
                self.order.retain(|x| x != &id);
                if let Some(i) = self.order.iter().position(|x| x == prev) {
                    self.order.insert(i + 1, id);
                }
            }
            return Ok(false);
        }
        if pair.1 {
            return Ok(false);
        }
        *pair = (
            event[field].as_str().ok_or("豆包缺少转写内容")?.to_owned(),
            field == "transcript",
        );
        Ok(true)
    }

    fn text(&self, final_only: bool) -> Result<String, String> {
        let mut out = String::new();
        for k in &self.order {
            let (s, done) = &self.items[k];
            if final_only && !done {
                return Err("豆包尚有未定稿的分句".into());
            }
            if out.ends_with(|c: char| c.is_ascii_alphanumeric())
                && s.starts_with(|c: char| c.is_ascii_alphanumeric())
            {
                out.push(' ');
            }
            out.push_str(s);
            if out.len() > 65536 {
                return Err("识别结果过长".into());
            }
        }
        let out = out.trim();
        if final_only && !out.chars().any(char::is_alphanumeric) {
            return Err("豆包未识别出有效文字".into());
        }
        Ok(out.to_owned())
    }
}

pub type AudioRx = mpsc::Receiver<Vec<u8>>;

pub async fn transcribe(
    key: &str,
    keywords: &str,
    rx: AudioRx,
    partial: impl Fn(String),
) -> Result<String, String> {
    let mut req = ASR.into_client_request().map_err(|_| "无法创建豆包连接")?;
    let mut credential = HeaderValue::from_str(key.trim()).map_err(|_| "API Key 格式有误")?;
    credential.set_sensitive(true);
    req.headers_mut().insert("X-Api-Key", credential);
    req.headers_mut().insert(
        "X-Api-Request-Id",
        HeaderValue::from_str(&Uuid::new_v4().to_string()).map_err(|_| "请求初始化失败")?,
    );
    let (ws, _) = timeout(DELAY, connect_async(req))
        .await
        .map_err(|_| "豆包连接超时")?
        .map_err(|e| match e {
            tokio_tungstenite::tungstenite::Error::Http(resp) => format!(
                "豆包连接被拒绝（HTTP {}），请检查 API Key 和流式识别 2.0 权限",
                resp.status().as_u16()
            ),
            _ => "无法连接豆包，请检查网络".to_owned(),
        })?;
    protocol(ws, keywords, rx, partial).await
}

async fn protocol<S: AsyncRead + AsyncWrite + Unpin>(
    mut ws: WebSocketStream<S>,
    keywords: &str,
    mut rx: AudioRx,
    partial: impl Fn(String),
) -> Result<String, String> {
    send(&mut ws, session(keywords)).await?;
    let mut ready = false;
    let mut closing = false;
    let mut state = Transcript::default();
    let mut buf = Vec::with_capacity(2560);
    let mut until = tokio::time::Instant::now() + DELAY;
    loop {
        tokio::select! {
            _=tokio::time::sleep_until(until)=>return Err("等待豆包识别超时".into()),
            msg=ws.next()=>{
                let frame=msg.ok_or("豆包提前断开")?.map_err(|_|"豆包接收失败")?;
                match frame {
                    Message::Text(text)=>{
                        if text.len()>512*1024 {return Err("豆包返回的数据过大".into());}
                        let event:Value=serde_json::from_str(&text).map_err(|_|"豆包返回格式有误")?;
                        match event["type"].as_str(){
                            Some("session.created") if !ready=>{ready=true;until=tokio::time::Instant::now()+Duration::from_secs(135);},
                            Some("session.closed") if closing=>{let _=timeout(Duration::from_secs(1),ws.close(None)).await;return state.text(true);},
                            Some("session.closed")=>return Err("豆包会话意外结束".into()),
                            _=>if state.update(&event)? {partial(state.text(false)?);}
                        }
                    },
                    Message::Close(_)=>return Err("豆包未返回完整结果".into()),
                    Message::Ping(_)=>{timeout(DELAY,ws.flush()).await.map_err(|_|"豆包连接超时")?.map_err(|_|"豆包连接异常")?;},
                    _=>{}
                }
            },
            packet=rx.recv(),if ready && !closing=>{
                let end=packet.is_none();
                if let Some(bytes)=packet{buf.extend(bytes);}
                if (end || buf.len()>=2560) && !buf.is_empty(){
                    send(&mut ws,json!({"type":"input_audio_buffer.append","audio":STANDARD.encode(&buf)})).await?;
                    buf.clear();
                }
                // session.close commits the last valid audio, including a <300 ms tail.
                if end{
                    send(&mut ws,json!({"type":"session.close"})).await?;
                    closing=true;
                    until=tokio::time::Instant::now()+DELAY;
                }
            }
        }
    }
}

fn audio_from_response(body: &[u8]) -> Result<Vec<u8>, String> {
    let mut audio = Vec::new();
    for item in serde_json::Deserializer::from_slice(body).into_iter::<Value>() {
        let item = item.map_err(|_| "豆包朗读返回格式有误")?;
        let code = item["code"].as_i64().ok_or("豆包朗读缺少状态码")?;
        if code != 0 && code != 20000000 {
            return Err(format!("合成失败（{code}），请检查语音合成 2.0 和音色权限"));
        }
        if let Some(data) = item["data"].as_str() {
            STANDARD
                .decode_vec(data, &mut audio)
                .map_err(|_| "音频数据损坏")?;
        }
    }
    if audio.is_empty() {
        return Err("豆包没有返回音频".into());
    }
    Ok(audio)
}

pub async fn synthesize(key: &str, speaker: &str, text: &str) -> Result<String, String> {
    if key.trim().is_empty() {
        return Err("请先保存豆包语音 API Key".into());
    }
    if text.trim().is_empty() || text.chars().count() > 2000 {
        return Err("朗读内容需在 1 至 2000 字之间".into());
    }
    let body = json!({"req_params":{"text":text,"speaker":speaker,"audio_params":{"format":"mp3","sample_rate":24000}}});
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(30))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|_| "无法创建语音请求")?;
    let mut resp = client
        .post(TTS)
        .header("X-Api-Key", key.trim())
        .header("X-Api-Resource-Id", "seed-tts-2.0")
        .header("X-Api-Request-Id", Uuid::new_v4().to_string())
        .json(&body)
        .send()
        .await
        .map_err(|_| "无法连接豆包语音合成")?;
    if !resp.status().is_success() {
        return Err(format!(
            "豆包语音合成失败（HTTP {}）",
            resp.status().as_u16()
        ));
    }
    let mut data = vec![];
    while let Some(block) = resp.chunk().await.map_err(|_| "音频下载中断")? {
        if data.len() + block.len() > MAX_TTS {
            return Err("音频过长，请分段朗读".into());
        }
        data.extend(block);
    }
    audio_from_response(&data).map(|b| STANDARD.encode(&b))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio_tungstenite::tungstenite::protocol::Role;

    #[test]
    fn interim_replaces_and_never_becomes_a_final() {
        let mut t = Transcript::default();
        for s in ["开", "开会"] {
            t.update(&json!({"type":"conversation.item.input_audio_transcription.partial","item_id":"a","partial_transcript":s})).unwrap();
        }
        assert_eq!(t.text(false).unwrap(), "开会");
        assert!(t.text(true).is_err());
        t.update(&json!({"type":"conversation.item.input_audio_transcription.completed","item_id":"a","transcript":"开会。"})).unwrap();
        t.update(&json!({"type":"conversation.item.input_audio_transcription.partial","item_id":"a","partial_transcript":"旧稿"})).unwrap();
        assert_eq!(t.text(true).unwrap(), "开会。");
        assert!(
            t.update(&json!({"type":"error","message":"invalid credential"}))
                .is_err()
        );
    }

    #[test]
    fn utterances_follow_commit_order() {
        let mut t = Transcript::default();
        for id in ["a", "b"] {
            t.update(&json!({"type":"input_audio_buffer.committed","item_id":id}))
                .unwrap();
        }
        for (id, text) in [("b", "world"), ("a", "hello"), ("b", "world")] {
            t.update(&json!({"type":"conversation.item.input_audio_transcription.completed","item_id":id,"transcript":text})).unwrap();
        }
        assert_eq!(t.text(true).unwrap(), "hello world");
    }

    #[test]
    fn tts_chunks_and_errors() {
        assert_eq!(audio_from_response(b"{\"code\":0,\"data\":\"YWJj\"}\n{\"code\":0,\"data\":\"ZA==\"}{\"code\":20000000}").unwrap(),b"abcd");
        for msg in [
            "{}",
            "{\"code\":0}",
            "{\"code\":3}",
            "{\"code\":0,\"data\":\":::\"}",
            "truncated",
        ] {
            assert!(audio_from_response(msg.as_bytes()).is_err());
        }
    }

    #[tokio::test]
    async fn mock_stream_waits_for_final_after_close_and_preserves_tail() {
        let (a, b) = tokio::io::duplex(32768);
        let ws = WebSocketStream::from_raw_socket(a, Role::Client, None).await;
        let mut server = WebSocketStream::from_raw_socket(b, Role::Server, None).await;
        let (tx, rx) = mpsc::channel(20);
        for n in 0..7 {
            tx.send(vec![n; 640]).await.unwrap();
        }
        drop(tx);
        let responder = async move {
            let mut all = vec![];
            let mut ids = std::collections::HashSet::new();
            while let Some(Ok(Message::Text(req))) = server.next().await {
                let req: Value = serde_json::from_str(&req).unwrap();
                assert!(ids.insert(req["event_id"].as_str().unwrap().to_owned()));
                match req["type"].as_str().unwrap() {
                    "session.create" => {
                        let input = &req["session"]["audio"]["input"];
                        assert_eq!(req["session"]["type"], "transcription");
                        assert_eq!(input["format"]["rate"], 16000);
                        assert_eq!(input["transcription"]["keywords"], json!(["ESP32", "Rust"]));
                        assert!(input["turn_detection"].is_null());
                        send(&mut server, json!({"type":"session.created"}))
                            .await
                            .unwrap();
                    }
                    "input_audio_buffer.append" => {
                        all.extend(STANDARD.decode(req["audio"].as_str().unwrap()).unwrap());
                        send(&mut server,json!({"type":"conversation.item.input_audio_transcription.partial","item_id":"1","partial_transcript":"你好"})).await.unwrap();
                    }
                    "session.close" => {
                        assert_eq!(all, (0..7).flat_map(|i| vec![i; 640]).collect::<Vec<_>>());
                        send(&mut server,json!({"type":"conversation.item.input_audio_transcription.completed","item_id":"1","transcript":"你好，世界！"})).await.unwrap();
                        send(&mut server, json!({"type":"session.closed"}))
                            .await
                            .unwrap();
                        let _ = server.next().await;
                        return;
                    }
                    _ => panic!("unexpected request"),
                }
            }
            panic!("session.close missing");
        };
        let (result, ()) = tokio::join!(
            protocol(ws, "ESP32，Rust", rx, |s| assert!(s.starts_with("你好"))),
            responder
        );
        assert_eq!(result.unwrap(), "你好，世界！");
    }
}
