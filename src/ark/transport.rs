//! Ark has a single HTTPS origin. Race only connection establishment, never
//! requests. The connector has no access to the API key, audio or prompt.
use futures_util::{StreamExt, stream::FuturesUnordered};
use http_body_util::{BodyExt, Full};
use hyper::{
    Request, Uri,
    body::Bytes,
    header::{AUTHORIZATION, CONTENT_TYPE, HeaderValue},
};
use hyper_tls::{HttpsConnector, MaybeHttpsStream};
use hyper_util::{
    client::{
        legacy::{
            Client,
            connect::{HttpConnector, proxy::Tunnel},
        },
        proxy::matcher::Matcher,
    },
    rt::{TokioExecutor, TokioIo, TokioTimer},
};
use std::{
    future::Future,
    pin::Pin,
    sync::OnceLock,
    task::{Context, Poll},
    time::Duration,
};
use tokio::{
    net::TcpStream,
    time::{sleep, timeout},
};
use tokio_native_tls::{TlsConnector, native_tls};
use tower_service::Service;

type Error = Box<dyn std::error::Error + Send + Sync>;
type Socket = MaybeHttpsStream<MaybeHttpsStream<TokioIo<TcpStream>>>;
type Pool = Client<Dial, Full<Bytes>>;
const CONNECT_LIMIT: Duration = Duration::from_secs(12);
const RESPONSE_LIMIT: Duration = Duration::from_secs(75);
const DELAYS_MS: [u64; 4] = [0, 650, 1800, 3900];
const MAX_BODY: usize = 1024 * 1024;

#[derive(Clone)]
struct Dial {
    tcp: HttpConnector,
    tls: TlsConnector,
    tunnel: Option<Tunnel<HttpsConnector<HttpConnector>>>,
}

impl Dial {
    fn new(origin: &Uri) -> Result<Self, &'static str> {
        let mut tcp = HttpConnector::new();
        tcp.enforce_http(false);
        tcp.set_nodelay(true);
        let tls: TlsConnector = native_tls::TlsConnector::new()
            .map_err(|_| "无法创建安全连接")?
            .into();
        // Same proxy matching and exclusions as reqwest. Never fall back to a
        // different route when an explicitly configured proxy is unavailable.
        let mut tunnel = None;
        if !fixture(origin)
            && let Some(proxy) = Matcher::from_system().intercept(origin)
        {
            if !matches!(proxy.uri().scheme_str(), Some("http" | "https")) {
                return Err("方舟需要 HTTP 或 HTTPS 代理，请检查代理设置");
            }
            let base = HttpsConnector::from((tcp.clone(), tls.clone()));
            let mut via = Tunnel::new(proxy.uri().clone(), base);
            if let Some(auth) = proxy.basic_auth() {
                via = via.with_auth(auth.clone());
            }
            tunnel = Some(via);
        }
        Ok(Self { tcp, tls, tunnel })
    }

    async fn open(&self, dst: Uri) -> Result<Socket, Error> {
        if let Some(tunnel) = &self.tunnel {
            let mut via = HttpsConnector::from((tunnel.clone(), self.tls.clone()));
            via.https_only(true);
            via.call(dst).await
        } else {
            let mut direct = HttpsConnector::from((self.tcp.clone(), self.tls.clone()));
            direct.https_only(!fixture(&dst));
            // The outer enum is the optional additional TLS layer over CONNECT.
            direct.call(dst).await.map(MaybeHttpsStream::Http)
        }
    }
}

fn fixture(dst: &Uri) -> bool {
    cfg!(any(test, all(debug_assertions, feature = "fixture")))
        && dst.scheme_str() == Some("http")
        && dst.host() == Some("127.0.0.1")
}

// A quick first connection starts no extra handshakes. Slow or broken
// handshakes cannot hold up a later success. All losers are dropped in place.
async fn first_connected<T, F>(
    delays: &[u64],
    limit: Duration,
    open: impl Fn() -> F,
) -> Result<T, Error>
where
    F: Future<Output = Result<T, Error>>,
{
    let mut pending = FuturesUnordered::new();
    for &delay in delays {
        let dial = &open;
        pending.push(async move {
            if delay != 0 {
                sleep(Duration::from_millis(delay)).await;
            }
            dial().await
        });
    }
    timeout(limit, async {
        let mut last = None;
        while let Some(result) = pending.next().await {
            match result {
                Ok(socket) => return Ok(socket),
                Err(err) => last = Some(err),
            }
        }
        Err(last.unwrap_or_else(|| "No connection".into()))
    })
    .await
    .map_err(|_| std::io::Error::from(std::io::ErrorKind::TimedOut))?
}

impl Service<Uri> for Dial {
    type Response = Socket;
    type Error = Error;
    type Future = Pin<Box<dyn Future<Output = Result<Socket, Error>> + Send>>;

    fn poll_ready(&mut self, _: &mut Context<'_>) -> Poll<Result<(), Error>> {
        // HttpConnector has no readiness constraints; each dial uses its own clone.
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, dst: Uri) -> Self::Future {
        let dial = self.clone();
        Box::pin(async move {
            first_connected(&DELAYS_MS, CONNECT_LIMIT, || dial.open(dst.clone())).await
        })
    }
}

fn pool(dial: Dial) -> Pool {
    Client::builder(TokioExecutor::new())
        .pool_timer(TokioTimer::new())
        .pool_idle_timeout(Duration::from_secs(25))
        .pool_max_idle_per_host(1)
        .retry_canceled_requests(false)
        .build(dial)
}

pub(super) async fn post(
    endpoint: &str,
    key: &str,
    data: Vec<u8>,
) -> Result<(u16, Vec<u8>), &'static str> {
    static CLIENT: OnceLock<Result<Pool, &'static str>> = OnceLock::new();
    let uri: Uri = endpoint.parse().map_err(|_| "方舟地址无效")?;
    let client = CLIENT
        .get_or_init(|| Dial::new(&uri).map(pool))
        .as_ref()
        .map_err(|&e| e)?;
    let mut auth = HeaderValue::from_str(&format!("Bearer {}", key.trim()))
        .map_err(|_| "请检查方舟 API Key 格式")?;
    auth.set_sensitive(true);
    let request = Request::post(uri)
        .header(AUTHORIZATION, auth)
        .header(CONTENT_TYPE, "application/json")
        .body(Full::new(Bytes::from(data)))
        .map_err(|_| "无法创建方舟请求")?;
    exchange(client, request, RESPONSE_LIMIT).await
}

async fn exchange(
    client: &Pool,
    request: Request<Full<Bytes>>,
    limit: Duration,
) -> Result<(u16, Vec<u8>), &'static str> {
    // One HTTP request, no redirects and no replay after an ambiguous send.
    timeout(limit, async {
        let response = client.request(request).await.map_err(|e| {
            if e.is_connect() {
                "无法连接方舟，未发送本次内容。请检查网络或代理"
            } else {
                "方舟连接中断，本次内容未自动重发"
            }
        })?;
        let status = response.status().as_u16();
        let mut body = response.into_body();
        let mut bytes = Vec::new();
        while let Some(frame) = body.frame().await {
            if let Ok(data) = frame
                .map_err(|_| "豆包返回中断，本次内容未自动重发")?
                .into_data()
            {
                if bytes.len() + data.len() > MAX_BODY {
                    return Err("豆包返回的数据过大");
                }
                bytes.extend_from_slice(&data);
            }
        }
        Ok((status, bytes))
    })
    .await
    .map_err(|_| "等待豆包响应超时，本次内容未自动重发")?
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{cell::Cell, future::pending};
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };

    #[tokio::test]
    async fn one_fast_connection_and_no_background_work() {
        let calls = Cell::new(0);
        let connect = || {
            calls.set(calls.get() + 1);
            async { Ok::<_, Error>(42) }
        };
        assert_eq!(
            first_connected(&DELAYS_MS, CONNECT_LIMIT, connect)
                .await
                .unwrap(),
            42
        );
        assert_eq!(calls.get(), 1);
    }

    #[tokio::test]
    async fn a_stalled_handshake_and_a_failure_do_not_block_the_third() {
        let calls = Cell::new(0);
        let live = Cell::new(0);
        struct Active<'a>(&'a Cell<u8>);
        impl Drop for Active<'_> {
            fn drop(&mut self) {
                self.0.set(self.0.get() - 1);
            }
        }
        let connect = || async {
            let i = calls.get();
            calls.set(i + 1);
            live.set(live.get() + 1);
            let _guard = Active(&live);
            match i {
                0 => pending().await,
                1 => Err("offline".into()),
                _ => Ok(i),
            }
        };
        assert_eq!(
            first_connected(&[0, 1, 2, 500], Duration::from_secs(1), connect)
                .await
                .unwrap(),
            2
        );
        assert_eq!(calls.get(), 3);
        assert_eq!(live.get(), 0);
        let err = first_connected::<(), _>(&[0, 1], Duration::from_millis(20), pending)
            .await
            .unwrap_err();
        assert_eq!(
            err.downcast_ref::<std::io::Error>().unwrap().kind(),
            std::io::ErrorKind::TimedOut
        );
    }

    #[tokio::test]
    async fn late_response_does_not_replay_post() {
        let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let uri: Uri = format!(
            "http://{}/api/v3/chat/completions",
            server.local_addr().unwrap()
        )
        .parse()
        .unwrap();
        let pool = pool(Dial::new(&uri).unwrap());
        let req = Request::post(uri)
            .body(Full::new(Bytes::from_static(b"sample")))
            .unwrap();
        let recv = async {
            let (mut socket, _) = server.accept().await.unwrap();
            let mut bytes = Vec::new();
            while !bytes.ends_with(b"sample") {
                assert_ne!(socket.read_buf(&mut bytes).await.unwrap(), 0);
                assert!(bytes.len() < 4096);
            }
            assert!(bytes.starts_with(b"POST /api/v3/chat/completions HTTP/1.1"));
            // Simulate the provider accepting the request and responding too late.
            sleep(Duration::from_millis(260)).await;
            let _ = socket
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")
                .await;
            assert!(
                timeout(Duration::from_millis(80), server.accept())
                    .await
                    .is_err()
            );
        };
        let send = exchange(&pool, req, Duration::from_millis(200));
        let (result, ()) = timeout(Duration::from_secs(3), async { tokio::join!(send, recv) })
            .await
            .unwrap();
        assert!(result.unwrap_err().contains("未自动重发"));
    }

    #[cfg(not(all(debug_assertions, feature = "fixture")))]
    #[tokio::test]
    #[ignore = "network diagnostic, TLS only, no HTTP request or credentials"]
    async fn ark_tls_only() {
        let uri = Uri::from_static(super::super::ENDPOINT);
        let mut dial = Dial::new(&uri).unwrap();
        let start = std::time::Instant::now();
        let _conn = dial.call(uri).await.expect("Ark TLS handshake");
        println!("TLS ready in {:?}", start.elapsed());
    }
}
