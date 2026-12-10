use hbb_common::{
    anyhow::{anyhow, bail, Context},
    tcp::FramedStream,
    tokio::{self, net::UnixStream},
    ResultType, Stream,
};
use jni::{
    objects::{JObject, JString},
    sys::{jboolean, jstring},
    JNIEnv,
};
use serde_json::{json, Value};
use std::{
    ffi::{CStr, CString},
    net::{IpAddr, SocketAddr},
    os::{
        raw::{c_char, c_void},
        unix::{io::FromRawFd, net::UnixStream as StdStream},
    },
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};

static ENABLED: AtomicBool = AtomicBool::new(false);
static SERVICE_READY: AtomicBool = AtomicBool::new(false);

#[link(name = "tailnet")]
extern "C" {
    fn TailnetRequest(request: *const c_char) -> *mut c_char;
    fn free(ptr: *mut c_void);
}

fn exchange(text: &str) -> ResultType<String> {
    let input = CString::new(text)?;
    let raw = unsafe { TailnetRequest(input.as_ptr()) };
    if raw.is_null() {
        bail!("Tailnet bridge returned no result");
    }
    let result = unsafe { CStr::from_ptr(raw).to_string_lossy().into_owned() };
    unsafe { free(raw.cast()) };
    Ok(result)
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_setTailnetEnabled(_: JNIEnv, _: JObject, enabled: jboolean) {
    ENABLED.store(enabled != 0, Ordering::Release);
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_setTailnetServiceReady(_: JNIEnv, _: JObject, ready: jboolean) {
    SERVICE_READY.store(ready != 0, Ordering::Release);
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_tailnetCommand(
    mut env: JNIEnv,
    _: JObject,
    input: JString,
) -> jstring {
    let result = (|| -> ResultType<String> {
        let text: String = env.get_string(&input)?.into();
        exchange(&text)
    })()
    .unwrap_or_else(|err| json!({"error": err.to_string()}).to_string());
    env.new_string(result)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

async fn socket(q: Value) -> ResultType<Option<(Stream, SocketAddr)>> {
    let pair = tokio::task::spawn_blocking(move || -> ResultType<_> {
        let r: Value = serde_json::from_str(&exchange(&q.to_string())?)?;
        if let Some(err) = r["error"].as_str() {
            bail!("{}", err);
        }
        let fd = match r["fd"].as_i64() {
            Some(fd) => i32::try_from(fd)?,
            None => return Ok(None),
        };
        // The Go side transfers sole ownership of this socketpair endpoint.
        let sock = unsafe { StdStream::from_raw_fd(fd) };
        sock.set_nonblocking(true)?;
        let local: SocketAddr = r["Local"]
            .as_str()
            .context("Missing tailnet address")?
            .parse()?;
        let peer: SocketAddr = r["Peer"]
            .as_str()
            .context("Missing peer address")?
            .parse()?;
        Ok(Some((sock, local, peer)))
    })
    .await??;
    match pair {
        Some((sock, local, peer)) => Ok(Some((
            Stream::Tcp(FramedStream::from(UnixStream::from_std(sock)?, local)),
            peer,
        ))),
        None => Ok(None),
    }
}

fn target(peer: &str) -> Option<(String, u16)> {
    let parsed = peer.parse::<SocketAddr>().ok();
    let ip = parsed
        .map(|s| s.ip())
        .or_else(|| peer.parse::<IpAddr>().ok());
    if let Some(ip) = ip {
        let admitted = match ip {
            IpAddr::V4(ip) => u32::from(ip) >> 22 == u32::from_be_bytes([100, 64, 0, 0]) >> 22,
            IpAddr::V6(ip) => ip.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0],
        };
        return admitted.then(|| (ip.to_string(), parsed.map_or(21118, |s| s.port())));
    }
    let (host, port) = peer.rsplit_once(':').unwrap_or((peer, "21118"));
    host.to_ascii_lowercase()
        .ends_with(".ts.net")
        .then(|| (host.to_owned(), port.parse::<u16>().ok()))
        .and_then(|(s, p)| p.map(|p| (s, p)))
}

pub async fn dial(peer: &str) -> ResultType<Option<Stream>> {
    if !ENABLED.load(Ordering::Acquire) {
        return Ok(None);
    }
    if let Some((host, port)) = target(peer) {
        let (stream, _) = socket(json!({"op":"dial","host":host,"port":port}))
            .await?
            .ok_or_else(|| anyhow!("Tailscale is starting or disconnected"))?;
        return Ok(Some(stream));
    }
    Ok(None)
}

pub async fn incoming(server: crate::server::ServerPtr) {
    let available = || {
        ENABLED.load(Ordering::Acquire)
            && SERVICE_READY.load(Ordering::Acquire)
            && !hbb_common::config::option2bool(
                "stop-service",
                &hbb_common::config::Config::get_option("stop-service"),
            )
    };
    let mut listening = false;
    loop {
        let active = available();
        if active || listening {
            let port = if active {
                crate::rendezvous_mediator::get_direct_port()
            } else {
                0
            };
            match socket(json!({"op":"accept","port":port})).await {
                Ok(Some((stream, addr))) if available() => {
                    let server = server.clone();
                    tokio::spawn(async move {
                        hbb_common::allow_err!(
                            crate::server::create_tcp_connection(
                                server,
                                stream,
                                addr,
                                false,
                                crate::server::ConnectionMeta::default()
                            )
                            .await
                        );
                    });
                }
                Err(err) => hbb_common::throttled_log!(
                    Duration::from_secs(60),
                    warn,
                    "Tailnet listener: {}",
                    err
                ),
                _ => {}
            }
        }
        listening = active;
        tokio::time::sleep(Duration::from_millis(if active { 100 } else { 500 })).await;
    }
}
