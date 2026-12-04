use lazy_static::lazy_static;
use log::{info, warn};
use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use tokio::sync::Mutex;
use tokio::time::{Duration as TokioDuration};
use sodiumoxide::base64;
use std::fs;
use std::io::Read;
use crate::config::{Config, Config2};

const CACHE_MAX_AGE: Duration = Duration::from_secs(39600);
const FORCED_CALL_INTERVAL: Duration = Duration::from_secs(60);
const FAILED_CALL_RETRY: Duration = Duration::from_secs(10);

const API_URI: &'static str = "https://api.hoptodesk.com/                                                                                                                                                                              ";

#[derive(Debug, Clone)]
pub struct ApiError(pub String);

impl<E: std::error::Error> From<E> for ApiError {
    fn from(e: E) -> Self {
        Self(e.to_string())
    }
}

/// Build an HTTP client that routes through the proxy when configured.
pub fn make_http_client() -> reqwest::Client {
    let mut builder = reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(10))
        .timeout(std::time::Duration::from_secs(30));
    if let Some(conf) = Config::get_socks() {
        let proxy_url = crate::proxy::proxy_url(&conf);
        if let Ok(proxy) = reqwest::Proxy::all(&proxy_url) {
            builder = builder.proxy(proxy);
        }
    }
    builder.build().unwrap_or_else(|_| reqwest::Client::new())
}

lazy_static! {
    static ref LAST_FETCH_FAILURE: std::sync::Mutex<Option<String>> = Default::default();
}

pub fn last_fetch_failure() -> Option<String> {
    LAST_FETCH_FAILURE.lock().unwrap().clone()
}

fn cause_chain_text(err: &(dyn std::error::Error + 'static)) -> String {
    let mut text = String::new();
    let mut source = err.source();
    while let Some(cause) = source {
        text.push_str(&cause.to_string());
        text.push_str(": ");
        source = cause.source();
    }
    text.to_lowercase()
}

fn connect_failure_code(chain: &str, timed_out: bool) -> &'static str {
    if chain.contains("dns error") {
        "D"
    } else if chain.contains("proxy") || chain.contains("socks") || chain.contains("tunnel error") {
        "P"
    } else if timed_out {
        "O"
    } else if chain.contains("tcp ") {
        "C"
    } else {
        "T"
    }
}

fn request_failure_code(err: &reqwest::Error) -> &'static str {
    if err.is_connect() {
        connect_failure_code(&cause_chain_text(err), err.is_timeout())
    } else if err.is_timeout() {
        "R"
    } else {
        "X"
    }
}

fn body_failure_code(status: u16) -> String {
    if (200..300).contains(&status) {
        "B".to_owned()
    } else {
        format!("H{}", status)
    }
}

async fn fetch_api_json_coded(api_uri: &str) -> Result<serde_json::Value, (String, ApiError)> {
    let response = make_http_client()
        .get(api_uri)
        .send()
        .await
        .map_err(|err| (request_failure_code(&err).to_owned(), err.into()))?;
    let status = response.status().as_u16();
    let body = response
        .text()
        .await
        .map_err(|err| ((if err.is_timeout() { "R" } else { "X" }).to_owned(), err.into()))?;
    serde_json::from_str(&body).map_err(|err| (body_failure_code(status), err.into()))
}

async fn fetch_api_json(api_uri: &str) -> Result<serde_json::Value, ApiError> {
    fetch_api_json_coded(api_uri).await.map_err(|(_, err)| err)
}

const STAGE_PROBE_STEP: Duration = Duration::from_secs(3);

async fn timed_out_stage(api_uri: &str) -> &'static str {
    if Config::get_socks().is_some() {
        return "O";
    }
    let Ok(url) = reqwest::Url::parse(api_uri) else {
        return "O";
    };
    let (Some(host), Some(port)) = (url.host_str(), url.port_or_known_default()) else {
        return "O";
    };
    let host = host.trim_start_matches('[').trim_end_matches(']');
    let addrs: Vec<std::net::SocketAddr> =
        match tokio::time::timeout(STAGE_PROBE_STEP, tokio::net::lookup_host((host, port))).await {
            Ok(Ok(addrs)) => addrs.collect(),
            _ => return "OD",
        };
    let one_per_family = addrs
        .iter()
        .find(|addr| addr.is_ipv6())
        .into_iter()
        .chain(addrs.iter().find(|addr| addr.is_ipv4()));
    for addr in one_per_family {
        if let Ok(Ok(_)) =
            tokio::time::timeout(STAGE_PROBE_STEP, tokio::net::TcpStream::connect(addr)).await
        {
            return "OT";
        }
    }
    "OC"
}

async fn fetch_server_list(api_uri: &str) -> Result<serde_json::Value, ApiError> {
    let result = fetch_api_json_coded(api_uri).await;
    let code = match &result {
        Ok(_) => None,
        Err((code, _)) if code == "O" => Some(timed_out_stage(api_uri).await.to_owned()),
        Err((code, _)) => Some(code.clone()),
    };
    *LAST_FETCH_FAILURE.lock().unwrap() = code.clone();
    result.map_err(|(_, err)| {
        warn!("Server list fetch failed at step {}: {}", code.unwrap_or_default(), err.0);
        err
    })
}

pub async fn call_public_api() -> Result<serde_json::Value, ApiError> {
    crate::proxy::resolve_configured_proxy().await;
    fetch_api_json(API_URI.trim()).await
}

pub async fn call_public_network_api(network: &str) -> Result<serde_json::Value, ApiError> {
    crate::proxy::resolve_configured_proxy().await;
    fetch_api_json(&format!("{}?net={}", API_URI.trim(), network)).await
}

pub async fn fetch_fresh() -> Result<serde_json::Value, ApiError> {
    if let Some((_, local)) = read_local_api_json() {
        return Ok(local);
    }
    let api_uri = Config2::get()
        .options
        .get("custom-api-url")
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| API_URI.trim().to_owned());
    crate::proxy::resolve_configured_proxy().await;
    fetch_api_json(&api_uri).await
}

#[derive(Default)]
struct OnceAPI {
    response: Arc<Mutex<Option<serde_json::Value>>>,
    last_calls: Arc<Mutex<HashMap<String, Instant>>>,
    failed_calls: Arc<Mutex<HashMap<String, Instant>>>,
    refresh_started: AtomicBool,
    force_refresh: AtomicBool,
    from_local: AtomicBool,
    last_forced_refresh: Arc<Mutex<Option<Instant>>>,
    relay_check_refresh: Arc<Mutex<Option<(Instant, Duration)>>>,
}

const RELAY_CHECK_REFRESH_AFTER_SUCCESS: Duration = Duration::from_secs(3600);
const RELAY_CHECK_REFRESH_AFTER_FAILURE: Duration = Duration::from_secs(300);

fn claim_relay_check_refresh(slot: &mut Option<(Instant, Duration)>, now: Instant) -> bool {
    if let Some((since, wait)) = *slot {
        if now.saturating_duration_since(since) < wait {
            return false;
        }
    }
    *slot = Some((now, RELAY_CHECK_REFRESH_AFTER_FAILURE));
    true
}

fn store_persistent_cache(json: &serde_json::Value) {
    if !json.is_object() {
        return;
    }
    let cache_value = base64::encode(serde_json::to_string(json).unwrap_or_default(), base64::Variant::Original);
    if cache_value.is_empty() {
        return;
    }
    Config::set_option("api-cache".to_owned(), cache_value);
    let now_secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    Config::set_option("api-cache-time".to_owned(), now_secs.to_string());
}

fn current_api_uri() -> String {
    Config2::get().options.get("custom-api-url")
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| API_URI.trim().to_owned())
}

fn run_on_own_thread<F>(name: &str, task: F) -> bool
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
        Ok(runtime) => runtime,
        Err(e) => {
            warn!("Background task could not start its runtime: {}", e);
            return false;
        }
    };
    match std::thread::Builder::new().name(name.to_owned()).spawn(move || runtime.block_on(task)) {
        Ok(_) => true,
        Err(e) => {
            warn!("Background task thread could not start: {}", e);
            false
        }
    }
}

impl OnceAPI {
    async fn call(&self) -> Result<serde_json::Value, ApiError> {
        let force = self.force_refresh.swap(false, Ordering::SeqCst);

        if self.from_local.load(Ordering::SeqCst) {
            let r = self.response.lock().await;
            if let Some(cached) = &*r {
                return Ok(cached.clone());
            }
        }

        if !force {
            let r = self.response.lock().await;
            if let Some(cached) = &*r {
                return Ok(cached.clone());
            }
        }

        let api_uri_trim = API_URI.trim();

        if let Some((candidate, ret)) = read_local_api_json() {
            {
                let mut r = self.response.lock().await;
                *r = Some(ret.clone());
            }
            self.from_local.store(true, Ordering::SeqCst);
            info!("Loaded local api.json from {:?}", candidate);
            return Ok(ret);
        }

        if !force {
            if let Ok(cached) = self.load_from_persistent_cache().await {
                self.start_background_refresh(api_uri_trim);
                return Ok(cached);
            }
        }

        let api_uri = Config2::get().options.get("custom-api-url")
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| api_uri_trim.to_owned());

        match self.try_api_call(&api_uri, force).await {
            Ok(json_data) => {
                {
                    let mut r = self.response.lock().await;
                    *r = Some(json_data.clone());
                    if self.from_local.load(Ordering::SeqCst) || read_local_api_json().is_some() || current_api_uri() != api_uri {
                        info!("Server list from {} not saved: the network setting changed during the fetch", api_uri);
                    } else {
                        store_persistent_cache(&json_data);
                    }
                }
                self.start_background_refresh(api_uri_trim);

                Ok(json_data)
            }
            Err(_e) => {
                self.load_from_persistent_cache().await
            }
        }
    }

    async fn force_refresh_on_connect_failure(&self) -> bool {
        if self.from_local.load(Ordering::SeqCst) {
            return false;
        }

        {
            let mut last = self.last_forced_refresh.lock().await;
            if let Some(at) = *last {
                if at.elapsed() < Duration::from_secs(3600) {
                    return false;
                }
            }
            *last = Some(Instant::now());
        }

        self.fetch_and_store_forced("connect failure").await
    }

    async fn refresh_after_relay_check_failed(&self) -> bool {
        if self.from_local.load(Ordering::SeqCst) {
            return false;
        }

        if !claim_relay_check_refresh(&mut *self.relay_check_refresh.lock().await, Instant::now()) {
            return false;
        }

        let refreshed = self.fetch_and_store_forced("failed relay check").await;
        if refreshed {
            *self.relay_check_refresh.lock().await = Some((Instant::now(), RELAY_CHECK_REFRESH_AFTER_SUCCESS));
        }
        refreshed
    }

    async fn fetch_and_store_forced(&self, reason: &str) -> bool {
        let api_uri = Config2::get().options.get("custom-api-url")
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| API_URI.trim().to_owned());

        let json_data = match self.fetch_no_ratelimit(&api_uri).await {
            Ok(json) => json,
            Err(e) => {
                warn!("Forced API refresh on {} failed: {:?}", reason, e);
                return false;
            }
        };

        {
            let mut r = self.response.lock().await;
            if self.from_local.load(Ordering::SeqCst) || read_local_api_json().is_some() {
                info!("Forced API refresh on {} dropped: a local api.json now sets the network", reason);
                return false;
            }
            if current_api_uri() != api_uri {
                info!("Forced API refresh on {} dropped: the network setting changed during the fetch", reason);
                return false;
            }
            *r = Some(json_data.clone());
            store_persistent_cache(&json_data);
        }
        {
            let mut last_calls = self.last_calls.lock().await;
            last_calls.insert(api_uri, Instant::now());
        }

        true
    }

    async fn fetch_no_ratelimit(&self, api_uri: &str) -> Result<serde_json::Value, ApiError> {
        info!("Loading API (forced refresh) {}", api_uri);
        fetch_server_list(api_uri).await
    }

    async fn try_api_call(&self, api_uri: &str, force: bool) -> Result<serde_json::Value, ApiError> {
        let min_interval = if force { FORCED_CALL_INTERVAL } else { CACHE_MAX_AGE };
        let mut last_calls = self.last_calls.lock().await;
        let now = Instant::now();

        if let Some(&last_call_time) = last_calls.get(api_uri) {
            if now.duration_since(last_call_time) < min_interval {
				return Err(ApiError("Rate limited - API called too recently".to_string()));
            }
        }
        if let Some(&failed_at) = self.failed_calls.lock().await.get(api_uri) {
            if now.duration_since(failed_at) < FAILED_CALL_RETRY {
                return Err(ApiError("Rate limited - API call failed too recently".to_string()));
            }
        }

        last_calls.insert(api_uri.to_string(), now);
        drop(last_calls);

        info!("Loading API {}", api_uri);
        crate::proxy::resolve_configured_proxy().await;
        let result = fetch_server_list(api_uri).await;
        if result.is_ok() {
            self.failed_calls.lock().await.remove(api_uri);
        } else {
            let mut last_calls = self.last_calls.lock().await;
            if last_calls.get(api_uri) == Some(&now) {
                last_calls.remove(api_uri);
            }
            drop(last_calls);
            self.failed_calls.lock().await.insert(api_uri.to_string(), Instant::now());
        }
        result
    }

    async fn load_from_persistent_cache(&self) -> Result<serde_json::Value, ApiError> {
        let cache_str = Config2::get().options.get("api-cache").cloned();
        if let Some(cache_value) = cache_str {
            if !cache_value.is_empty() {
                if let Ok(decoded) = base64::decode(&cache_value, base64::Variant::Original) {
                    if let Ok(json_str) = String::from_utf8(decoded) {
                        if let Ok(cached_json) = serde_json::from_str::<serde_json::Value>(&json_str) {
                            {
                                let mut r = self.response.lock().await;
                                *r = Some(cached_json.clone());
								//info!("Loaded API from cache");
                            }

                            return Ok(cached_json);
                        }
                    }
                }
            }
        }

        Err(ApiError("No valid cache available".to_string()))
    }

    fn start_background_refresh(&self, _api_uri_trim: &str) {
        if self.refresh_started.swap(true, Ordering::SeqCst) {
            return;
        }

        let started = run_on_own_thread("server-list-refresh", async move {
            loop {
                if !ONCE.persistent_cache_is_fresh() {
                    ONCE.fetch_and_store_forced("scheduled refresh").await;
                }
                tokio::time::sleep(TokioDuration::from_secs(43200)).await;
            }
        });
        if !started {
            self.refresh_started.store(false, Ordering::SeqCst);
        }
    }

    fn persistent_cache_is_fresh(&self) -> bool {
        Config2::get().options.get("api-cache-time")
            .and_then(|s| s.parse::<u64>().ok())
            .map(|ts| {
                let now_secs = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                now_secs.saturating_sub(ts) < CACHE_MAX_AGE.as_secs()
            })
            .unwrap_or(false)
    }

    async fn erase(&self) {
		{
            let mut r = self.response.lock().await;
            *r = None;
        }
        self.force_refresh.store(true, Ordering::SeqCst);
    }

    fn reset_local_pin(&self) {
        self.from_local.store(false, Ordering::SeqCst);
    }
}

lazy_static! {
    static ref ONCE: OnceAPI = OnceAPI::default();
}

fn read_local_api_json() -> Option<(std::path::PathBuf, serde_json::Value)> {
    let mut candidates = vec![Config::shared_path("api.json")];
    let local_api_json = Config::path("api.json");
    if local_api_json != candidates[0] {
        candidates.push(local_api_json);
    }
    for candidate in candidates {
        if let Ok(mut file) = fs::File::open(&candidate) {
            let mut body = String::new();
            file.read_to_string(&mut body).ok();
            match serde_json::from_str::<serde_json::Value>(&body) {
                Ok(ret) => return Some((candidate, ret)),
                Err(_e) => {
                    warn!("Found api.json at {:?} but invalid format.", candidate);
                }
            }
        }
    }
    None
}

pub fn local_api_json() -> Option<serde_json::Value> {
    read_local_api_json().map(|(_, api_json)| api_json)
}

pub fn local_network_host() -> String {
    let Some((_, api_json)) = read_local_api_json() else {
        return String::new();
    };
    ["rendezvous", "rendezvousssl"]
        .iter()
        .find_map(|key| api_json[*key]["host"].as_str())
        .unwrap_or("api.json")
        .to_owned()
}

pub async fn call_api() -> Result<serde_json::Value, ApiError> {
    (*ONCE).call().await
}

pub async fn signal_token() -> String {
    match call_api().await {
        Ok(map) => map["signal_token"].as_str().unwrap_or("").trim().to_owned(),
        Err(_) => String::new(),
    }
}

pub async fn erase_api() {
    (*ONCE).erase().await
}

pub async fn reset_local_pin() {
    (*ONCE).reset_local_pin()
}

pub async fn force_refresh_on_connect_failure() -> bool {
    (*ONCE).force_refresh_on_connect_failure().await
}

pub async fn refresh_after_relay_check_failed() -> bool {
    (*ONCE).refresh_after_relay_check_failed().await
}

#[cfg(test)]
mod relay_check_refresh_tests {
    use super::*;

    #[test]
    fn the_first_failed_check_may_refresh() {
        let mut slot = None;
        let now = Instant::now();
        assert!(claim_relay_check_refresh(&mut slot, now));
        assert_eq!(slot, Some((now, RELAY_CHECK_REFRESH_AFTER_FAILURE)));
    }

    #[test]
    fn a_refresh_in_flight_or_failed_waits_five_minutes() {
        let mut slot = None;
        let start = Instant::now();
        assert!(claim_relay_check_refresh(&mut slot, start));
        assert!(!claim_relay_check_refresh(&mut slot, start + Duration::from_secs(18)));
        assert!(!claim_relay_check_refresh(&mut slot, start + Duration::from_secs(299)));
        assert!(claim_relay_check_refresh(&mut slot, start + Duration::from_secs(300)));
    }

    #[test]
    fn a_successful_refresh_waits_an_hour() {
        let start = Instant::now();
        let mut slot = Some((start, RELAY_CHECK_REFRESH_AFTER_SUCCESS));
        assert!(!claim_relay_check_refresh(&mut slot, start + Duration::from_secs(300)));
        assert!(!claim_relay_check_refresh(&mut slot, start + Duration::from_secs(3599)));
        assert!(claim_relay_check_refresh(&mut slot, start + Duration::from_secs(3600)));
    }
}

#[cfg(test)]
mod fetch_failure_code_tests {
    use super::*;

    #[test]
    fn connect_failures_name_their_step() {
        assert_eq!(connect_failure_code("client error (connect): dns error: failed to lookup address information: ", false), "D");
        assert_eq!(connect_failure_code("client error (connect): tcp connect error: connection refused: ", false), "C");
        assert_eq!(connect_failure_code("client error (connect): operation timed out: ", true), "O");
        assert_eq!(connect_failure_code("client error (connect): invalid peer certificate: unknownissuer: ", false), "T");
        assert_eq!(connect_failure_code("client error (connect): connection reset by peer: ", false), "T");
        assert_eq!(connect_failure_code("client error (connect): socks connect error: ", false), "P");
        assert_eq!(connect_failure_code("client error (connect): tunnel error: unsuccessful: ", false), "P");
    }

    #[tokio::test]
    async fn a_timeout_names_the_stage_that_stalled() {
        let open = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let open_port = open.local_addr().unwrap().port();
        assert_eq!(timed_out_stage(&format!("https://127.0.0.1:{}/", open_port)).await, "OT");
        drop(open);
        assert_eq!(timed_out_stage(&format!("https://127.0.0.1:{}/", open_port)).await, "OC");
        assert_eq!(timed_out_stage("https://no-such-host.invalid/").await, "OD");
        assert_eq!(timed_out_stage("not a url").await, "O");
    }

    #[test]
    fn body_failures_show_the_status() {
        assert_eq!(body_failure_code(200), "B");
        assert_eq!(body_failure_code(403), "H403");
        assert_eq!(body_failure_code(503), "H503");
    }

    async fn code_for(url: &str) -> Option<String> {
        let _ = fetch_server_list(url).await;
        last_fetch_failure()
    }

    #[tokio::test]
    async fn real_failures_are_recorded_and_cleared() {
        let refused = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = refused.local_addr().unwrap().port();
        drop(refused);
        assert_eq!(code_for(&format!("https://127.0.0.1:{}/", port)).await.as_deref(), Some("C"));
        assert_eq!(code_for("https://no-such-host.invalid/").await.as_deref(), Some("D"));

        let plain = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let plain_port = plain.local_addr().unwrap().port();
        tokio::spawn(async move {
            use tokio::io::AsyncWriteExt;
            while let Ok((mut socket, _)) = plain.accept().await {
                let _ = socket.write_all(b"not tls").await;
            }
        });
        assert_eq!(code_for(&format!("https://127.0.0.1:{}/", plain_port)).await.as_deref(), Some("T"));

        let web = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let web_port = web.local_addr().unwrap().port();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            let replies: [&[u8]; 3] = [
                b"HTTP/1.1 403 Forbidden\r\ncontent-length: 7\r\nconnection: close\r\n\r\nblocked",
                b"HTTP/1.1 200 OK\r\ncontent-length: 6\r\nconnection: close\r\n\r\n<html>",
                b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}",
            ];
            for reply in replies {
                let Ok((mut socket, _)) = web.accept().await else { return };
                let mut request = [0u8; 1024];
                let _ = socket.read(&mut request).await;
                let _ = socket.write_all(reply).await;
            }
        });
        let url = format!("http://127.0.0.1:{}/", web_port);
        assert_eq!(code_for(&url).await.as_deref(), Some("H403"));
        assert_eq!(code_for(&url).await.as_deref(), Some("B"));
        assert_eq!(code_for(&url).await, None);

        let silent = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let silent_port = silent.local_addr().unwrap().port();
        tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((socket, _)) = silent.accept().await {
                held.push(socket);
            }
        });
        assert_eq!(code_for(&format!("https://127.0.0.1:{}/", silent_port)).await.as_deref(), Some("OT"));

        assert_eq!(code_for("https://no-such-host.invalid/").await.as_deref(), Some("D"));
        let _ = fetch_api_json(&url).await;
        assert_eq!(last_fetch_failure().as_deref(), Some("D"));
    }
}

#[cfg(test)]
mod background_task_tests {
    use super::*;

    #[test]
    fn a_task_started_from_a_short_lived_runtime_keeps_running() {
        let (done, finished) = std::sync::mpsc::channel();
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async move {
                run_on_own_thread("test-task", async move {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    let _ = done.send(());
                });
            });
        assert!(finished.recv_timeout(Duration::from_secs(5)).is_ok());
    }
}
