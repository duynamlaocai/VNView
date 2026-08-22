use hbb_common::libc;
use hbb_common::{anyhow, bail, log, ResultType};
use std::fs;
use std::os::unix::io::RawFd;
use std::path::{Path, PathBuf};

#[inline]
pub(crate) fn is_allowed_service_peer_uid(peer_uid: u32, active_uid: Option<u32>) -> bool {
    peer_uid == 0 || active_uid.is_some_and(|uid| uid == peer_uid)
}

#[inline]
fn active_uid_strict() -> Option<u32> {
    let reported_uid_raw = crate::platform::linux::get_active_userid();
    let trimmed = reported_uid_raw.trim();
    if let Ok(uid) = trimmed.parse::<u32>() {
        return Some(uid);
    }
    if trimmed.is_empty() {
        log::debug!("Failed to resolve active user uid on linux: active uid is empty");
    } else {
        log::warn!("Failed to parse active user uid on linux: '{}'", trimmed);
    }
    None
}

#[inline]
pub(crate) fn active_uid() -> Option<u32> {
    active_uid_strict()
}

#[inline]
pub(crate) fn active_uid_cached() -> Option<u32> {
    crate::platform::linux::get_active_userid_cached()
}

#[inline]
pub(crate) fn peer_uid_from_fd(fd: RawFd) -> Option<u32> {
    peer_cred_from_fd(fd).map(|cred| cred.uid as u32)
}

#[inline]
fn peer_pid_from_fd(fd: RawFd) -> Option<u32> {
    peer_cred_from_fd(fd).and_then(|cred| (cred.pid > 0).then_some(cred.pid as u32))
}

#[inline]
fn peer_cred_from_fd(fd: RawFd) -> Option<libc::ucred> {
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    let mut len = std::mem::size_of::<libc::ucred>() as _;
    let rc = unsafe {
        libc::getsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            &mut cred as *mut _ as *mut libc::c_void,
            &mut len,
        )
    };
    if rc == 0 {
        Some(cred)
    } else {
        None
    }
}

#[inline]
fn current_exe_canonical_path() -> ResultType<PathBuf> {
    let current = std::env::current_exe()
        .map_err(|err| anyhow::anyhow!("Failed to resolve current executable path: {}", err))?;
    fs::canonicalize(&current).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize current executable path '{}': {}",
            current.display(),
            err
        )
        .into()
    })
}

#[inline]
fn peer_exe_canonical_path_by_pid(peer_pid: u32) -> ResultType<PathBuf> {
    let proc_exe = PathBuf::from(format!("/proc/{peer_pid}/exe"));
    let peer_exe = fs::read_link(&proc_exe).map_err(|err| {
        anyhow::anyhow!(
            "Failed to read peer executable link '{}': {}",
            proc_exe.display(),
            err
        )
    })?;
    fs::canonicalize(&peer_exe).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize peer executable path '{}': {}",
            peer_exe.display(),
            err
        )
        .into()
    })
}

#[inline]
pub(crate) fn executable_paths_match(left: &Path, right: &Path) -> bool {
    left == right
}

#[inline]
fn ensure_peer_executable_matches_current_by_pid(peer_pid: u32, postfix: &str) -> ResultType<()> {
    let peer_exe = peer_exe_canonical_path_by_pid(peer_pid)?;
    let current_exe = current_exe_canonical_path()?;
    if executable_paths_match(&peer_exe, &current_exe) {
        return Ok(());
    }
    bail!(
        "Peer executable path mismatch on ipc channel '{}': peer_pid={}, peer_exe='{}', current_exe='{}'",
        postfix,
        peer_pid,
        peer_exe.display(),
        current_exe.display()
    );
}

#[inline]
pub(crate) fn ensure_peer_executable_matches_current_by_pid_opt(
    peer_pid: Option<u32>,
    postfix: &str,
) -> ResultType<()> {
    let peer_pid = peer_pid.ok_or_else(|| {
        anyhow::anyhow!("Failed to resolve peer pid on ipc channel '{}'", postfix)
    })?;
    ensure_peer_executable_matches_current_by_pid(peer_pid, postfix)
}

pub(crate) fn authorize_service_scoped_ipc_connection(fd: RawFd, postfix: &str) -> bool {
    let peer_uid = peer_uid_from_fd(fd);
    let active_uid = active_uid();
    if !peer_uid.is_some_and(|uid| is_allowed_service_peer_uid(uid, active_uid)) {
        log::debug!(
            "Rejected unauthorized connection on service-scoped IPC channel '{}': peer_uid={:?}, active_uid={:?}",
            postfix,
            peer_uid,
            active_uid
        );
        return false;
    }
    let peer_pid = peer_pid_from_fd(fd);
    if let Err(err) = ensure_peer_executable_matches_current_by_pid_opt(peer_pid, postfix) {
        log::warn!(
            "Rejected unauthorized connection on protected service-scoped IPC channel due to executable mismatch: postfix={}, peer_pid={:?}, err={}",
            postfix,
            peer_pid,
            err
        );
        return false;
    }
    true
}
