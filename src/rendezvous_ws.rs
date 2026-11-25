
use hbb_common::tokio::net::TcpStream;
use hbb_common::{
    anyhow::anyhow,
    bail,
    config::Config,
    lazy_static, log, ResultType,
};
use sha2::Digest;
use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tokio_tungstenite::Connector::NativeTls;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

pub fn signal_key() -> String {
    let (_, pk) = Config::get_key_pair();
    sha2::Sha256::digest(&pk)[..4]
        .iter()
        .map(|b| format!("{:02x}", b))
        .collect()
}

const DNS_CACHE_TTL: Duration = Duration::from_secs(300);
pub(crate) const NO_SIGNAL_ADDRESS: &str = "Failed to retrieve signal server address";
const DNS_FAILED: &str = "Cannot resolve dns for the host";
const NO_ADDRESS_ANSWERED: &str = "Failed to connect to any resolved address";
const PROXY_FAILED: &str = "Proxy connection failed";

pub(crate) fn signal_failure_code(err: &hbb_common::anyhow::Error) -> &'static str {
    use tokio_tungstenite::tungstenite::Error as WsError;
    if let Some(ws) = err.downcast_ref::<WsError>() {
        return match ws {
            WsError::Tls(_) => "S4",
            WsError::Io(_) => "S5",
            _ => "S6",
        };
    }
    if err.downcast_ref::<native_tls::Error>().is_some() {
        return "S4";
    }
    if err.downcast_ref::<std::io::Error>().is_some() {
        return "S2";
    }
    let text = err.to_string();
    if text.starts_with(NO_SIGNAL_ADDRESS) {
        "S1"
    } else if text.starts_with(DNS_FAILED) {
        "S2"
    } else if text.starts_with(NO_ADDRESS_ANSWERED) {
        "S3"
    } else if text.starts_with(PROXY_FAILED) {
        "S7"
    } else {
        "S9"
    }
}

pub(crate) fn signal_failure_label(err: &hbb_common::anyhow::Error) -> String {
    let code = signal_failure_code(err);
    let fetch_step = (code == "S1").then(hbb_common::api::last_fetch_failure).flatten();
    labelled(code, fetch_step)
}

fn labelled(code: &str, fetch_step: Option<String>) -> String {
    match fetch_step {
        Some(step) => format!("{}-{}", code, step),
        None => code.to_owned(),
    }
}

lazy_static::lazy_static! {
    static ref DNS_CACHE: Mutex<HashMap<String, (Vec<SocketAddr>, Instant)>> = Default::default();
}

async fn resolve_host_cached(host: &str) -> ResultType<(Vec<SocketAddr>, bool)> {
    use hbb_common::tokio;
    if let Some((addrs, resolved_at)) = DNS_CACHE.lock().unwrap().get(host).cloned() {
        if resolved_at.elapsed() < DNS_CACHE_TTL {
            return Ok((addrs, true));
        }
    }
    let addrs: Vec<_> = tokio::net::lookup_host(host).await?.collect();
    if addrs.is_empty() {
        log::info!("Error: {}", DNS_FAILED);
        bail!(DNS_FAILED);
    }
    DNS_CACHE
        .lock()
        .unwrap()
        .insert(host.to_owned(), (addrs.clone(), Instant::now()));
    Ok((addrs, false))
}

async fn connect_first(addrs: &[SocketAddr], attempt: usize) -> Option<TcpStream> {
    use hbb_common::tokio;
    let count = addrs.len();
    for i in 0..count {
        let addr = addrs[(attempt + i) % count];
        match tokio::time::timeout(Duration::from_secs(5), TcpStream::connect(addr)).await {
            Ok(Ok(stream)) => return Some(stream),
            Ok(Err(e)) => log::info!("Signal server {} connect failed: {}", addr, e),
            Err(_) => log::info!("Signal server {} connect timed out", addr),
        }
    }
    None
}

#[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "macos", target_os = "ios", windows))]
const KEEPALIVE_IDLE_SECS: hbb_common::libc::c_int = 30;
#[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "macos", target_os = "ios", windows))]
const KEEPALIVE_INTVL_SECS: hbb_common::libc::c_int = 10;
#[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "macos", target_os = "ios"))]
const KEEPALIVE_PROBES: hbb_common::libc::c_int = 3;

fn set_aggressive_keepalive(socket: &TcpStream) {
    #[cfg(unix)]
    {
        use std::os::unix::io::AsRawFd;
        let fd = socket.as_raw_fd();
        let on: hbb_common::libc::c_int = 1;
        unsafe {
            hbb_common::libc::setsockopt(
                fd,
                hbb_common::libc::SOL_SOCKET,
                hbb_common::libc::SO_KEEPALIVE,
                &on as *const _ as *const hbb_common::libc::c_void,
                std::mem::size_of_val(&on) as hbb_common::libc::socklen_t,
            );
            #[cfg(any(target_os = "linux", target_os = "freebsd"))]
            hbb_common::libc::setsockopt(
                fd,
                hbb_common::libc::IPPROTO_TCP,
                hbb_common::libc::TCP_KEEPIDLE,
                &KEEPALIVE_IDLE_SECS as *const _ as *const hbb_common::libc::c_void,
                std::mem::size_of_val(&KEEPALIVE_IDLE_SECS) as hbb_common::libc::socklen_t,
            );
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            hbb_common::libc::setsockopt(
                fd,
                hbb_common::libc::IPPROTO_TCP,
                hbb_common::libc::TCP_KEEPALIVE,
                &KEEPALIVE_IDLE_SECS as *const _ as *const hbb_common::libc::c_void,
                std::mem::size_of_val(&KEEPALIVE_IDLE_SECS) as hbb_common::libc::socklen_t,
            );
            #[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "macos", target_os = "ios"))]
            {
                hbb_common::libc::setsockopt(
                    fd,
                    hbb_common::libc::IPPROTO_TCP,
                    hbb_common::libc::TCP_KEEPINTVL,
                    &KEEPALIVE_INTVL_SECS as *const _ as *const hbb_common::libc::c_void,
                    std::mem::size_of_val(&KEEPALIVE_INTVL_SECS) as hbb_common::libc::socklen_t,
                );
                hbb_common::libc::setsockopt(
                    fd,
                    hbb_common::libc::IPPROTO_TCP,
                    hbb_common::libc::TCP_KEEPCNT,
                    &KEEPALIVE_PROBES as *const _ as *const hbb_common::libc::c_void,
                    std::mem::size_of_val(&KEEPALIVE_PROBES) as hbb_common::libc::socklen_t,
                );
            }
        }
    }
    #[cfg(windows)]
    {
        use std::mem::size_of;
        use std::os::windows::io::AsRawSocket;
        #[repr(C)]
        struct TcpKeepalive {
            onoff: u32,
            keepalivetime: u32,
            keepaliveinterval: u32,
        }
        const SIO_KEEPALIVE_VALS: u32 = 0x98000004;
        extern "system" {
            fn WSAIoctl(
                s: usize,
                dwIoControlCode: u32,
                lpvInBuffer: *const std::ffi::c_void,
                cbInBuffer: u32,
                lpvOutBuffer: *mut std::ffi::c_void,
                cbOutBuffer: u32,
                lpcbBytesReturned: *mut u32,
                lpOverlapped: *mut std::ffi::c_void,
                lpCompletionRoutine: *mut std::ffi::c_void,
            ) -> i32;
        }
        let vals = TcpKeepalive {
            onoff: 1,
            keepalivetime: (KEEPALIVE_IDLE_SECS as u32) * 1000,
            keepaliveinterval: (KEEPALIVE_INTVL_SECS as u32) * 1000,
        };
        let mut bytes_returned: u32 = 0;
        unsafe {
            WSAIoctl(
                socket.as_raw_socket() as usize,
                SIO_KEEPALIVE_VALS,
                &vals as *const _ as *const std::ffi::c_void,
                size_of::<TcpKeepalive>() as u32,
                std::ptr::null_mut(),
                0,
                &mut bytes_returned,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            );
        }
    }
}

pub(crate) async fn create_websocket_with_peer_id(
    host_list: &str,
    my_peer_id: &str,
    attempt: usize,
) -> ResultType<(
    std::net::IpAddr,
    String,
    WebSocketStream<MaybeTlsStream<TcpStream>>,
)> {
	let hosts = host_list.split(';');
    let mut last_err = None;
    for host in hosts {
        match create_websocket_(host, Some(my_peer_id.to_owned()), attempt).await {
            Ok(ret) => return Ok(ret),
            Err(err) => {
                log::error!("{}", err);
                last_err = Some(err);
            }
        }
    }

    Err(last_err.unwrap_or_else(|| anyhow!("Failed to connect any of the hosts in list")))
}

pub(crate) async fn create_websocket_(
    host: &str,
    my_peer_id: Option<String>,
    attempt: usize,
) -> ResultType<(
    std::net::IpAddr,
    String,
    WebSocketStream<MaybeTlsStream<TcpStream>>,
)> {
	let mut split = host.split("://").collect::<Vec<&str>>();
    if split.len() < 1 {
        bail!("Uri must contain both scheme and host");
    } else if split.len() == 1 {
        // Use ws by default
        split.insert(0, "ws");
    }

    let host = split[1];
    #[cfg(feature = "fips")]
    if split[0] != "wss" {
        bail!("FIPS mode: refusing the plain signal address {}", host);
    }
    let token = hbb_common::api::signal_token().await;
    if !token.is_empty() && !token.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b)) {
        log::warn!("signal_token holds characters outside letters, digits, dash, underscore and dot; the signal URL may be invalid");
    }

    let socket = open_signal_socket(host, attempt).await?;
	let local_ip = socket.local_addr().unwrap().ip();
    let mut peer_id = Config::get_id();
    if let Some(my_peer_id) = my_peer_id {
        peer_id = my_peer_id
    }
    let scheme = split[0];
	let mut uri = format!("{}://{}/?user={}&key={}", scheme, host, peer_id, signal_key());
    if !token.is_empty() {
        uri.push_str("&token=");
        uri.push_str(&token);
    }
    #[cfg(not(feature = "fips"))]
    let allow_invalid_certs = !Config::get_option("custom-rendezvous-server").is_empty();
    #[cfg(feature = "fips")]
    let allow_invalid_certs = false;
    let sni_first = Config::get_option("allow-sni") == "Y" || SNI_RETRY_WORKED.load(Ordering::Relaxed);
	log::info!("Connecting to signal server: {}://{}", scheme, host);
    let first = first_handshake(&uri, socket, scheme, allow_invalid_certs, sni_first).await;
    match first {
        Ok(websocket) => {
            log::info!("Websocket connected succesfully");
            Ok((local_ip, format!("{}://{}", scheme, host), websocket))
        }
        Err(err) if should_retry_with_sni(scheme, sni_first, &err) => {
            log::info!("Signal TLS without a server name failed ({}), retrying once with it", err);
            let socket = open_signal_socket(host, attempt).await?;
            let local_ip = socket.local_addr().unwrap().ip();
            let websocket = signal_handshake(&uri, socket, scheme, allow_invalid_certs, true).await?;
            SNI_RETRY_WORKED.store(true, Ordering::Relaxed);
            log::info!("Websocket connected succesfully with a server name");
            Ok((local_ip, format!("{}://{}", scheme, host), websocket))
        }
        Err(err) => Err(err),
    }
}

static SNI_RETRY_WORKED: AtomicBool = AtomicBool::new(false);
const UNNAMED_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

async fn first_handshake(
    uri: &str,
    socket: TcpStream,
    scheme: &str,
    allow_invalid_certs: bool,
    sni_first: bool,
) -> ResultType<WebSocketStream<MaybeTlsStream<TcpStream>>> {
    if scheme != "wss" || sni_first {
        return signal_handshake(uri, socket, scheme, allow_invalid_certs, sni_first).await;
    }
    match hbb_common::tokio::time::timeout(
        UNNAMED_HANDSHAKE_TIMEOUT,
        signal_handshake(uri, socket, scheme, allow_invalid_certs, false),
    )
    .await
    {
        Ok(result) => result,
        Err(_) => Err(tokio_tungstenite::tungstenite::Error::Io(std::io::Error::new(
            std::io::ErrorKind::TimedOut,
            "TLS handshake without a server name timed out",
        ))
        .into()),
    }
}

fn should_retry_with_sni(scheme: &str, sni_sent: bool, err: &hbb_common::anyhow::Error) -> bool {
    scheme == "wss" && !sni_sent && matches!(signal_failure_code(err), "S4" | "S5")
}

async fn open_signal_socket(host: &str, attempt: usize) -> ResultType<TcpStream> {
    let socket = if let Some(conf) = Config::get_socks() {
        log::info!("Connecting to signal server via proxy: {}", host);
        hbb_common::proxy::connect_via_proxy(&conf, host, 10_000)
            .await
            .map_err(|e| anyhow!("{}: {}", PROXY_FAILED, e))?
    } else {
        log::info!("Resolving Signal server {}", host);
        let (addrs, from_cache) = resolve_host_cached(host).await?;
        let mut connected = connect_first(&addrs, attempt).await;
        if connected.is_none() && from_cache {
            DNS_CACHE.lock().unwrap().remove(host);
            let (addrs, _) = resolve_host_cached(host).await?;
            connected = connect_first(&addrs, attempt).await;
        }
        match connected {
            Some(stream) => stream,
            None => bail!("{} for {}", NO_ADDRESS_ANSWERED, host),
        }
    };
    set_aggressive_keepalive(&socket);
    Ok(socket)
}

async fn signal_handshake(
    uri: &str,
    socket: TcpStream,
    scheme: &str,
    allow_invalid_certs: bool,
    use_sni: bool,
) -> ResultType<WebSocketStream<MaybeTlsStream<TcpStream>>> {
    let tls_opts = if scheme == "ws" {
        None
    } else {
        Some(NativeTls(
            native_tls::TlsConnector::builder()
                .danger_accept_invalid_certs(allow_invalid_certs)
                .danger_accept_invalid_hostnames(allow_invalid_certs)
                .use_sni(use_sni)
                .build()?,
        ))
    };
    let (websocket, _) =
        tokio_tungstenite::client_async_tls_with_config(uri, socket, None, tls_opts).await?;
    Ok(websocket)
}

#[cfg(test)]
mod signal_failure_code_tests {
    use super::*;
    use tokio_tungstenite::tungstenite::Error as WsError;

    #[test]
    fn each_step_has_its_own_code() {
        assert_eq!(signal_failure_code(&anyhow!(NO_SIGNAL_ADDRESS)), "S1");
        assert_eq!(signal_failure_code(&anyhow!(DNS_FAILED)), "S2");
        let lookup: hbb_common::anyhow::Error =
            std::io::Error::new(std::io::ErrorKind::Other, "lookup failed").into();
        assert_eq!(signal_failure_code(&lookup), "S2");
        assert_eq!(signal_failure_code(&anyhow!("{} for signal2.example", NO_ADDRESS_ANSWERED)), "S3");
        let handshake_io: hbb_common::anyhow::Error =
            WsError::Io(std::io::Error::new(std::io::ErrorKind::ConnectionReset, "reset")).into();
        assert_eq!(signal_failure_code(&handshake_io), "S5");
        let closed: hbb_common::anyhow::Error = WsError::ConnectionClosed.into();
        assert_eq!(signal_failure_code(&closed), "S6");
        assert_eq!(signal_failure_code(&anyhow!("{}: refused", PROXY_FAILED)), "S7");
        assert_eq!(signal_failure_code(&anyhow!("something else")), "S9");
    }

    #[test]
    fn the_fetch_step_follows_the_code() {
        assert_eq!(labelled("S1", Some("T".to_owned())), "S1-T");
        assert_eq!(labelled("S1", None), "S1");
        assert_eq!(signal_failure_label(&anyhow!(DNS_FAILED)), "S2");
    }
}

#[cfg(test)]
mod sni_retry_tests {
    use super::*;

    async fn attempt(port: u16, use_sni: bool) -> ResultType<WebSocketStream<MaybeTlsStream<TcpStream>>> {
        let socket = TcpStream::connect(("127.0.0.1", port)).await?;
        let uri = format!("wss://localhost:{}/?user=v-sni-test&key=00000000", port);
        first_handshake(&uri, socket, "wss", true, use_sni).await
    }

    #[test]
    fn only_a_failed_unnamed_tls_attempt_retries() {
        let dropped: hbb_common::anyhow::Error =
            tokio_tungstenite::tungstenite::Error::Io(std::io::Error::new(std::io::ErrorKind::ConnectionReset, "reset")).into();
        assert!(should_retry_with_sni("wss", false, &dropped));
        assert!(!should_retry_with_sni("wss", true, &dropped));
        assert!(!should_retry_with_sni("ws", false, &dropped));
        assert!(!should_retry_with_sni("wss", false, &anyhow!("{} for x", NO_ADDRESS_ANSWERED)));
    }

    #[test]
    #[ignore]
    fn strict_network_needs_the_retry() {
        let port: u16 = std::env::var("SNI_PROXY_PORT").unwrap().parse().unwrap();
        let rt = hbb_common::tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            let unnamed = attempt(port, false).await;
            let mode = std::env::var("SNI_PROXY_MODE").unwrap_or_default();
            if mode == "require" || mode == "blackhole" {
                let err = unnamed.err().expect("unnamed attempt must fail behind a strict proxy");
                assert!(should_retry_with_sni("wss", false, &err), "code {}", signal_failure_code(&err));
                assert!(attempt(port, true).await.is_ok(), "named retry must connect");
            } else {
                assert!(unnamed.is_ok(), "unnamed attempt must still connect on a normal network");
            }
        });
    }
}
