use hbb_common::{
    api::ApiError,
    config::{Config2, LocalConfig},
    get_version_number, log,
    sodiumoxide::base64,
    tokio,
};
use serde::Deserialize;
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const LATEST_KEY: &str = "update-latest";
const CHECKED_AT_KEY: &str = "update-checked-at";
const NOTICES_OFF_KEY: &str = "dontshowagain";
const RECHECK_AT_OPEN_SECS: u64 = 3600;
const RECHECK_WHILE_OPEN_SECS: u64 = 6 * 3600;
const RETRY_AFTER_FAILURE: Duration = Duration::from_secs(600);

static FETCHING: AtomicBool = AtomicBool::new(false);

lazy_static::lazy_static! {
    static ref LAST_ATTEMPT: Mutex<Option<Instant>> = Mutex::new(None);
}

#[derive(Deserialize)]
struct Version {
    winversion: String,
    linuxversion: String,
    macversion: String,
    none: String,
}

pub(super) fn platform_version(v: &serde_json::Value) -> Option<String> {
    let body = serde_json::from_value::<Version>(v.clone()).ok()?;
    Some(if cfg!(windows) {
        body.winversion
    } else if cfg!(target_os = "macos") {
        body.macversion
    } else if cfg!(target_os = "linux") {
        body.linuxversion
    } else {
        body.none
    })
}

pub(super) enum Latest {
    Known(String),
    NotPublished,
    Failed,
}

pub(super) fn is_standard_app() -> bool {
    env!("CARGO_PKG_NAME") == ["hop", "todesk"].concat()
        && crate::get_app_name() == ["Hop", "To", "Desk"].concat()
        && !std::env::var("ProgramFiles").map_or(false, |pf| pf.contains("WindowsApps"))
}

pub(super) fn is_newer(version: &str) -> bool {
    get_version_number(crate::VERSION) < get_version_number(version)
}

fn is_version(v: &str) -> bool {
    !v.is_empty()
        && v
            .split('.')
            .all(|part| !part.is_empty() && part.chars().all(|c| c.is_ascii_digit()))
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub(super) fn fetch_latest() -> Latest {
    *LAST_ATTEMPT.lock().unwrap() = Some(Instant::now());
    let rt = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(err) => {
            log::error!("Update check could not start: {}", err);
            return Latest::Failed;
        }
    };
    let found: Result<String, ApiError> = rt.block_on(async {
        let api = hbb_common::api::fetch_fresh().await?;
        if let Some(version) = platform_version(&api) {
            return Ok(version);
        }
        let public = hbb_common::api::call_public_api().await?;
        platform_version(&public)
            .ok_or_else(|| ApiError("no version in the API response".to_owned()))
    });
    match found {
        Ok(version) if is_version(&version) => {
            LocalConfig::set_option(LATEST_KEY.to_owned(), version.clone());
            LocalConfig::set_option(CHECKED_AT_KEY.to_owned(), now_secs().to_string());
            Latest::Known(version)
        }
        Ok(version) => {
            LocalConfig::set_option(CHECKED_AT_KEY.to_owned(), now_secs().to_string());
            log::info!("Update check: no version published for this platform ({})", version);
            Latest::NotPublished
        }
        Err(err) => {
            log::warn!("Update check failed: {}", err.0);
            Latest::Failed
        }
    }
}

fn cached_version() -> Option<String> {
    let cache = Config2::get().options.get("api-cache").cloned()?;
    let decoded = base64::decode(&cache, base64::Variant::Original).ok()?;
    let json = serde_json::from_slice::<serde_json::Value>(&decoded).ok()?;
    platform_version(&json).filter(|v| is_version(v))
}

pub(super) fn latest_known() -> String {
    let latest = LocalConfig::get_option(LATEST_KEY);
    if !latest.is_empty() {
        return latest;
    }
    cached_version().unwrap_or_default()
}

fn refresh_if_stale(max_age_secs: u64) {
    let checked = LocalConfig::get_option(CHECKED_AT_KEY)
        .parse::<u64>()
        .unwrap_or(0);
    let now = now_secs();
    if checked <= now && now - checked < max_age_secs {
        return;
    }
    if let Some(at) = *LAST_ATTEMPT.lock().unwrap() {
        if at.elapsed() < RETRY_AFTER_FAILURE {
            return;
        }
    }
    if FETCHING.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(|| {
        fetch_latest();
        FETCHING.store(false, Ordering::SeqCst);
    });
}

pub(super) fn notice_version(at_open: bool) -> String {
    if !is_standard_app() || LocalConfig::get_option(NOTICES_OFF_KEY) == "1" {
        return String::new();
    }
    refresh_if_stale(if at_open {
        RECHECK_AT_OPEN_SECS
    } else {
        RECHECK_WHILE_OPEN_SECS
    });
    let latest = latest_known();
    if is_newer(&latest) {
        latest
    } else {
        String::new()
    }
}

pub(super) fn check_now() -> &'static str {
    if !is_standard_app() {
        return "latest";
    }
    match fetch_latest() {
        Latest::Known(version) if is_newer(&version) => "newer",
        Latest::Failed => "failed",
        _ => "latest",
    }
}

pub(super) fn remote_update_due() -> bool {
    if !is_standard_app() {
        log::info!("Remote update: this app does not update from the public download");
        return false;
    }
    match fetch_latest() {
        Latest::Known(version) if is_newer(&version) => {
            log::info!(
                "Remote update: {} is available, this app is {}",
                version,
                crate::VERSION
            );
            true
        }
        Latest::Known(version) => {
            log::info!(
                "Remote update: this app is {}, the latest is {}",
                crate::VERSION,
                version
            );
            false
        }
        Latest::NotPublished => {
            log::info!("Remote update: no version is published for this platform");
            false
        }
        Latest::Failed => {
            log::error!("Remote update: could not check for the latest version");
            false
        }
    }
}
