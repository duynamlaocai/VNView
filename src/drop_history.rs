use hbb_common::{config::Config, log};
use serde::{Deserialize, Serialize};
use std::{
    io::{BufRead, Write},
    path::{Path, PathBuf},
    sync::Mutex,
    time::Instant,
};

pub const FILE_NAME: &str = "connection_history.jsonl";
const KEEP_DAYS: i64 = 31;
const MAX_FILE_BYTES: u64 = 512 * 1024;
const DETAIL_CHARS: usize = 200;

const LOCAL_NETWORK_SIGNS: [&str; 12] = [
    "(os error 10050)",
    "(os error 10051)",
    "(os error 11001)",
    "(os error 11002)",
    "(os error 11004)",
    "network is unreachable",
    "network is down",
    "failed to lookup address",
    "name or service not known",
    "nodename nor servname",
    "no such host is known",
    "temporary failure in name resolution",
];

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Side {
    ThisComputer,
    RemoteComputer,
}

impl Side {
    pub fn key(self) -> &'static str {
        match self {
            Side::ThisComputer => "this_computer",
            Side::RemoteComputer => "remote_computer",
        }
    }

    pub fn reconnecting_text(side: Option<Side>) -> &'static str {
        match side {
            Some(Side::ThisComputer) => "This computer lost its internet connection. Reconnecting...",
            Some(Side::RemoteComputer) => "The remote computer is offline or lost its internet connection. Reconnecting...",
            None => "Reconnecting...",
        }
    }

    pub fn reconnected_text(side: Option<Side>) -> &'static str {
        match side {
            Some(Side::ThisComputer) => "Reconnected after {} s. This computer lost its internet connection.",
            Some(Side::RemoteComputer) => "Reconnected after {} s. The remote computer was offline.",
            None => "Reconnected after {} s.",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Lookup {
    SignalUnreachable,
    PeerSilent,
    PeerFound,
}

static LAST_LOOKUP: Mutex<Option<(String, Lookup)>> = Mutex::new(None);

pub fn note_lookup(peer: &str, outcome: Option<Lookup>) {
    *LAST_LOOKUP.lock().unwrap() = outcome.map(|o| (peer.to_owned(), o));
}

pub fn lookup_side(peer: &str) -> Option<Side> {
    match LAST_LOOKUP.lock().unwrap().as_ref() {
        Some((p, Lookup::SignalUnreachable)) if p == peer => Some(Side::ThisComputer),
        Some((p, Lookup::PeerSilent)) if p == peer => Some(Side::RemoteComputer),
        _ => None,
    }
}

pub fn side_from_text(text: &str) -> Option<Side> {
    let lower = text.to_lowercase();
    LOCAL_NETWORK_SIGNS
        .iter()
        .any(|sign| lower.contains(sign))
        .then_some(Side::ThisComputer)
}

#[derive(Debug)]
pub struct Watch {
    started: Instant,
    started_at: i64,
    first_text: String,
    pub side: Option<Side>,
}

impl Watch {
    pub fn new(text: &str) -> Self {
        Self {
            started: Instant::now(),
            started_at: chrono::Utc::now().timestamp(),
            first_text: text.to_owned(),
            side: side_from_text(text),
        }
    }

    pub fn learn(&mut self, side: Option<Side>) {
        if side.is_some() {
            self.side = side;
        }
    }

    pub fn finish(self, peer: &str, restored: bool) -> Record {
        let record = Record {
            at: self.started_at,
            peer: peer.to_owned(),
            direction: "outgoing".to_owned(),
            side: self.side.map_or("unknown", Side::key).to_owned(),
            seconds: self.started.elapsed().as_secs(),
            restored,
            detail: self.first_text.chars().take(DETAIL_CHARS).collect(),
        };
        append(&record);
        record
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct Record {
    pub at: i64,
    pub peer: String,
    pub direction: String,
    pub side: String,
    pub seconds: u64,
    pub restored: bool,
    pub detail: String,
}

pub fn record_incoming_drop(peer: &str, detail: &str) {
    append(&Record {
        at: chrono::Utc::now().timestamp(),
        peer: peer.to_owned(),
        direction: "incoming".to_owned(),
        side: "unknown".to_owned(),
        seconds: 0,
        restored: false,
        detail: detail.chars().take(DETAIL_CHARS).collect(),
    });
}

pub fn incoming_end_reason(reason: &str) -> Option<(&'static str, bool)> {
    let lower = reason.to_lowercase();
    let lost = reason == "Timeout"
        || reason == "Connection lost"
        || ["os error", "reset", "broken pipe", "eof", "timed out"]
            .iter()
            .any(|sign| lower.contains(sign));
    match reason {
        "Peer close" => Some(("the viewer ended the session", false)),
        "Close requested from connection manager" => Some(("ended on this device", false)),
        "auto disconnect" => Some(("ended after inactivity", false)),
        _ if lost => Some(("the connection was lost", true)),
        _ => None,
    }
}

pub fn history_path() -> PathBuf {
    Config::log_path().join(FILE_NAME)
}

fn append(record: &Record) {
    let path = history_path();
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).ok();
    }
    if std::fs::metadata(&path).map_or(false, |m| m.len() > MAX_FILE_BYTES) {
        let kept = read_file(&path, KEEP_DAYS);
        let start = kept.len().saturating_sub(kept.len() / 2);
        let body: String = kept[start..]
            .iter()
            .filter_map(|r| serde_json::to_string(r).ok())
            .map(|line| line + "\n")
            .collect();
        std::fs::write(&path, body).ok();
    }
    let Ok(line) = serde_json::to_string(record) else {
        return;
    };
    match std::fs::OpenOptions::new().create(true).append(true).open(&path) {
        Ok(mut file) => {
            file.write_all(format!("{}\n", line).as_bytes()).ok();
        }
        Err(err) => log::warn!("connection history not saved: {}", err),
    }
}

pub fn read_file(path: &Path, days: i64) -> Vec<Record> {
    let since = chrono::Utc::now().timestamp() - days.clamp(1, KEEP_DAYS) * 86_400;
    let Ok(file) = std::fs::File::open(path) else {
        return Vec::new();
    };
    std::io::BufReader::new(file)
        .lines()
        .filter_map(|line| line.ok())
        .filter_map(|line| serde_json::from_str::<Record>(&line).ok())
        .filter(|r| r.at >= since)
        .collect()
}

pub fn read(days: i64, peer: Option<&str>) -> Vec<Record> {
    let mut records: Vec<Record> = read_file(&history_path(), days)
        .into_iter()
        .filter(|r| peer.map_or(true, |p| r.peer == p))
        .collect();
    records.sort_by_key(|r| std::cmp::Reverse(r.at));
    records
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_network_down_texts_blame_this_computer() {
        assert_eq!(
            side_from_text("A socket operation was attempted to an unreachable network. (os error 10051)"),
            Some(Side::ThisComputer)
        );
        assert_eq!(
            side_from_text("failed to lookup address information: nodename nor servname provided, or not known"),
            Some(Side::ThisComputer)
        );
        assert_eq!(
            side_from_text("An existing connection was forcibly closed by the remote host. (os error 10054)"),
            None
        );
        assert_eq!(side_from_text("Timeout"), None);
        assert_eq!(side_from_text("Connection lost"), None);
        assert_eq!(side_from_text("No route to host (os error 65)"), None);
    }

    #[test]
    fn incoming_ends_map_to_plain_reasons() {
        assert_eq!(incoming_end_reason("Peer close"), Some(("the viewer ended the session", false)));
        assert_eq!(incoming_end_reason("Timeout"), Some(("the connection was lost", true)));
        assert_eq!(
            incoming_end_reason("An existing connection was forcibly closed by the remote host. (os error 10054)"),
            Some(("the connection was lost", true))
        );
        assert_eq!(incoming_end_reason("switch sides"), None);
    }

    #[test]
    fn lookup_side_is_for_the_same_peer_only() {
        note_lookup("100000001", Some(Lookup::SignalUnreachable));
        assert_eq!(lookup_side("100000001"), Some(Side::ThisComputer));
        assert_eq!(lookup_side("100000002"), None);
        note_lookup("100000001", Some(Lookup::PeerSilent));
        assert_eq!(lookup_side("100000001"), Some(Side::RemoteComputer));
        note_lookup("100000001", Some(Lookup::PeerFound));
        assert_eq!(lookup_side("100000001"), None);
        note_lookup("100000001", None);
        assert_eq!(lookup_side("100000001"), None);
    }

    #[test]
    fn later_evidence_wins_and_none_keeps_the_old_side() {
        let mut watch = Watch::new("(os error 10054)");
        assert_eq!(watch.side, None);
        watch.learn(Some(Side::ThisComputer));
        watch.learn(None);
        assert_eq!(watch.side, Some(Side::ThisComputer));
        watch.learn(Some(Side::RemoteComputer));
        assert_eq!(watch.side, Some(Side::RemoteComputer));
    }
}
