use hbb_common::{config::Config, log, tokio, ResultType};
use std::{
    collections::HashMap,
    sync::Mutex,
    time::{Duration, Instant},
};

const CHECK: Duration = Duration::from_secs(2);
const STOP_GRACE: Duration = Duration::from_secs(5);
const HEALTHY: Duration = Duration::from_secs(60);
const FIRST_RETRY: Duration = Duration::from_secs(10);
const LAST_RETRY: Duration = Duration::from_secs(60);
const TOKEN_FRESH: Duration = Duration::from_secs(40);
const REFUSED_RETRY: Duration = Duration::from_secs(300);

lazy_static::lazy_static! {
    static ref SIDE: Mutex<String> = Default::default();
    static ref TOKENS: Mutex<HashMap<String, (String, Instant, u32)>> = Default::default();
}

pub fn set_side(side: &str) {
    *SIDE.lock().unwrap() = side.to_owned();
}

pub fn side() -> String {
    SIDE.lock().unwrap().clone()
}

pub fn still_wanted(options: &HashMap<String, String>, target: &str) -> bool {
    let side = side();
    side.is_empty()
        || crate::desk::side_of(&options.get(crate::desk::OPTION).cloned().unwrap_or_default(), target)
            == Some(side.as_str())
}

pub fn token_for(target: &str, peer_pid: Option<u32>) -> String {
    let mut tokens = TOKENS.lock().unwrap();
    match tokens.get(target) {
        Some((_, at, pid)) if at.elapsed() < TOKEN_FRESH && Some(*pid) == peer_pid => {
            tokens.remove(target).map(|(token, _, _)| token).unwrap_or_default()
        }
        _ => String::new(),
    }
}

#[tokio::main(flavor = "current_thread")]
pub async fn fetch_token(target: &str) -> String {
    let Ok(mut conn) = crate::ipc::connect(1000, "").await else {
        return String::new();
    };
    for _ in 0..5 {
        if conn.send(&crate::ipc::Data::KvmLinkToken(target.to_owned())).await.is_err() {
            return String::new();
        }
        match conn.next_timeout(3_000).await {
            Ok(Some(crate::ipc::Data::KvmLinkToken(token))) if crate::desk::is_token(&token) => return token,
            Ok(Some(_)) => tokio::time::sleep(Duration::from_millis(200)).await,
            _ => return String::new(),
        }
    }
    String::new()
}

#[cfg(windows)]
type Process = crate::platform::windows::UserProcess;

#[cfg(windows)]
fn spawn(args: &[&str]) -> ResultType<Process> {
    crate::platform::windows::spawn_as_user(args)
}

#[cfg(windows)]
fn running(process: &mut Process) -> bool {
    process.running()
}

#[cfg(windows)]
fn kill(process: &mut Process) {
    process.kill();
}

#[cfg(not(windows))]
type Process = std::process::Child;

#[cfg(not(windows))]
fn spawn(args: &[&str]) -> ResultType<Process> {
    Ok(crate::run_me(args.to_vec())?)
}

#[cfg(not(windows))]
fn running(process: &mut Process) -> bool {
    matches!(process.try_wait(), Ok(None))
}

#[cfg(not(windows))]
fn kill(process: &mut Process) {
    process.kill().ok();
    process.wait().ok();
}

struct Link {
    side: &'static str,
    process: Process,
    started: Instant,
    unwanted_since: Option<Instant>,
}

pub fn start_runner() {
    if !super::platform::SUPPORTED {
        return;
    }
    #[cfg(target_os = "macos")]
    if crate::platform::is_root() {
        return;
    }
    std::thread::spawn(run);
}

fn backoff(retry: &mut HashMap<String, (Instant, Duration)>, target: &str, failed: bool) -> Duration {
    let wait = match retry.get(target) {
        Some((_, last)) if failed => (*last * 2).min(LAST_RETRY),
        _ => FIRST_RETRY,
    };
    retry.insert(target.to_owned(), (Instant::now() + wait, wait));
    wait
}

fn run() {
    let Ok(rt) = tokio::runtime::Builder::new_current_thread().enable_all().build() else {
        return;
    };
    let mut links: HashMap<String, Link> = HashMap::new();
    let mut retry: HashMap<String, (Instant, Duration)> = HashMap::new();
    let mut told_permission = false;
    loop {
        std::thread::sleep(CHECK);
        let layout = Config::get_option(crate::desk::OPTION);
        if layout.is_empty() && links.is_empty() {
            retry.clear();
            continue;
        }
        let mut wanted = crate::desk::links(&layout, &Config::get_id());
        if !wanted.is_empty() && (crate::desk::switched_off(&Config::get_options()) || crate::platform::is_prelogin()) {
            wanted.clear();
        }
        if !wanted.is_empty() && !super::platform::permitted() {
            if !told_permission {
                log::info!("Desk: no links until this PC allows Accessibility and Input Monitoring");
                told_permission = true;
            }
            wanted.clear();
        }
        let now = Instant::now();
        links.retain(|target, link| {
            if running(&mut link.process) {
                return true;
            }
            let lived = link.started.elapsed();
            if wanted.iter().any(|(t, _)| t == target) {
                let wait = backoff(&mut retry, target, lived < HEALTHY);
                log::info!("Desk: link to {} ended after {} s, next try in {} s", target, lived.as_secs(), wait.as_secs());
            } else {
                log::info!("Desk: link to {} ended after {} s", target, lived.as_secs());
            }
            false
        });
        links.retain(|target, link| {
            if wanted.iter().any(|(t, side)| t == target && *side == link.side) {
                link.unwanted_since = None;
                return true;
            }
            let since = *link.unwanted_since.get_or_insert(now);
            if now.duration_since(since) < STOP_GRACE {
                return true;
            }
            log::info!("Desk: stopping the link to {}", target);
            kill(&mut link.process);
            false
        });
        retry.retain(|target, _| wanted.iter().any(|(t, _)| t == target));
        for (target, side) in wanted {
            if links.contains_key(&target) || retry.get(&target).map_or(false, |(at, _)| now < *at) {
                continue;
            }
            let token = match rt.block_on(crate::dashboard::desk_link_token(&target)) {
                Ok(token) => token,
                Err(reason) => {
                    if matches!(reason.as_str(), "offline" | "rate" | "network" | "policy") {
                        backoff(&mut retry, &target, true);
                    } else {
                        retry.insert(target.clone(), (Instant::now() + REFUSED_RETRY, LAST_RETRY));
                    }
                    continue;
                }
            };
            match spawn(&["--connect", &target, "--kvm-link", side]) {
                Ok(process) => {
                    TOKENS.lock().unwrap().insert(target.clone(), (token, Instant::now(), process.id()));
                    log::info!("Desk: linking to {} on the {}", target, side);
                    links.insert(target, Link { side, process, started: Instant::now(), unwanted_since: None });
                }
                Err(e) => {
                    log::debug!("Desk: cannot start the link to {}: {}", target, e);
                    backoff(&mut retry, &target, true);
                }
            }
        }
    }
}
