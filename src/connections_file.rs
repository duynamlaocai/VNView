use hbb_common::{
    config::{LocalConfig, PeerConfig, PeerInfoSerde, ENCRYPT_MAX_LEN},
    log,
    serde_json::{self, json, Map, Value},
    sodiumoxide::{
        base64,
        crypto::{pwhash::argon2id13, secretbox},
    },
};
use std::{
    collections::{BTreeMap, HashSet},
    path::{Path, PathBuf},
};

const FORMAT_KEY: &str = "hoptodesk_connections";
const FORMAT_VERSION: u64 = 1;
const MAX_FILE_BYTES: u64 = 16 * 1024 * 1024;
const MAX_CONNECTIONS: usize = 20_000;
const MAX_ID_BYTES: usize = 128;
const MAX_TEXT_BYTES: usize = 256;
const LOGIN_HASH_BYTES: usize = 32;
pub const MIN_PASSPHRASE_CHARS: usize = 8;
const PLAIN_OPTIONS: &[&str] = &["alias", "rdp_username", "rdp_port", "force-always-relay"];
const SECRET_OPTIONS: &[&str] = &["rdp_password", "os-username", "os-password"];
const KDF_NAME: &str = "argon2id13";
const KDF_OPS: usize = argon2id13::OPSLIMIT_MODERATE.0;
const KDF_MEM: usize = argon2id13::MEMLIMIT_INTERACTIVE.0;
const MIN_KDF_MEM: usize = 8 * 1024;

pub const NOT_A_FILE: &str = "This is not a connections file.";
pub const WRONG_PASSPHRASE: &str = "The file password is not correct.";
pub const SHORT_PASSPHRASE: &str = "The file password needs at least 8 characters.";
pub const NOTHING_TO_EXPORT: &str = "There are no saved connections to export.";

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Secrets {
    pub password: Vec<u8>,
    pub options: BTreeMap<String, String>,
}

impl Secrets {
    fn is_empty(&self) -> bool {
        self.password.is_empty() && self.options.is_empty()
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Entry {
    pub id: String,
    pub info: PeerInfoSerde,
    pub options: BTreeMap<String, String>,
    pub favorite: bool,
    pub secrets: Secrets,
}

#[derive(Debug, Default)]
pub struct Parsed {
    pub entries: Vec<Entry>,
    pub skipped: usize,
    sealed: Option<Value>,
}

impl Parsed {
    pub fn has_passwords(&self) -> bool {
        self.sealed.is_some()
    }
}

#[derive(Debug, Default, PartialEq)]
pub struct Report {
    pub added: usize,
    pub updated: usize,
    pub unchanged: usize,
    pub skipped: usize,
    pub passwords: usize,
}

fn plain_text(value: &Value, max: usize) -> Option<String> {
    let s = match value {
        Value::Null => return Some(String::new()),
        Value::String(s) => s.trim(),
        _ => return None,
    };
    (s.len() <= max && !s.chars().any(char::is_control)).then(|| s.to_owned())
}

fn option_text(value: &Value) -> Option<String> {
    plain_text(value, MAX_TEXT_BYTES).filter(|s| !s.chars().any(|c| "'\"<>&".contains(c)))
}

fn secret_text(value: &Value) -> Option<String> {
    let s = value.as_str()?;
    (!s.is_empty() && s.len() <= ENCRYPT_MAX_LEN && !s.contains('\0')).then(|| s.to_owned())
}

const WINDOWS_DEVICE_NAMES: &[&str] = &["con", "prn", "aux", "nul", "com", "lpt"];

fn valid_id(id: &str) -> bool {
    let stem = id.split('.').next().unwrap_or_default().to_ascii_lowercase();
    let device = WINDOWS_DEVICE_NAMES.iter().any(|d| {
        stem == *d || (stem.len() == 4 && stem.starts_with(d) && stem.as_bytes()[3].is_ascii_digit())
    });
    !device
        && !id.starts_with('-')
        && !id.starts_with("base64_")
        && id.len() <= MAX_ID_BYTES
        && id.chars().any(|c| c.is_ascii_alphanumeric())
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || ".-_:[]".contains(c))
}

fn b64(bytes: &[u8]) -> String {
    base64::encode(bytes, base64::Variant::Original)
}

fn unb64(value: &Value) -> Option<Vec<u8>> {
    base64::decode(value.as_str()?, base64::Variant::Original).ok()
}

pub fn entry_from_peer(id: &str, peer: &PeerConfig, favorite: bool) -> Entry {
    let options = PLAIN_OPTIONS
        .iter()
        .filter_map(|k| {
            let v = peer.options.get(*k)?.trim();
            (!v.is_empty() && v.len() <= MAX_TEXT_BYTES).then(|| ((*k).to_owned(), v.to_owned()))
        })
        .collect();
    let secret_options = SECRET_OPTIONS
        .iter()
        .filter_map(|k| {
            let v = secret_text(&Value::String(peer.options.get(*k)?.clone()))?;
            Some(((*k).to_owned(), v))
        })
        .collect();
    let password = if peer.password.len() == LOGIN_HASH_BYTES {
        peer.password.clone()
    } else {
        Vec::new()
    };
    Entry {
        id: id.to_owned(),
        info: peer.info.clone(),
        options,
        favorite,
        secrets: Secrets {
            password,
            options: secret_options,
        },
    }
}

fn derive_key(
    passphrase: &str,
    salt: &argon2id13::Salt,
    ops: usize,
    mem: usize,
) -> Result<secretbox::Key, String> {
    let mut key = secretbox::Key([0; secretbox::KEYBYTES]);
    argon2id13::derive_key(
        &mut key.0,
        passphrase.as_bytes(),
        salt,
        argon2id13::OpsLimit(ops),
        argon2id13::MemLimit(mem),
    )
    .map_err(|_| "Failed".to_owned())?;
    Ok(key)
}

fn seal(payload: &Value, passphrase: &str) -> Result<Value, String> {
    let salt = argon2id13::gen_salt();
    let (ops, mem) = (KDF_OPS, KDF_MEM);
    let key = derive_key(passphrase, &salt, ops, mem)?;
    let nonce = secretbox::gen_nonce();
    let data = secretbox::seal(payload.to_string().as_bytes(), &nonce, &key);
    Ok(json!({
        "kdf": KDF_NAME,
        "ops": ops,
        "mem": mem,
        "salt": b64(&salt.0),
        "nonce": b64(&nonce.0),
        "data": b64(&data),
    }))
}

fn open(sealed: &Value, passphrase: &str) -> Result<Map<String, Value>, String> {
    let bad = || NOT_A_FILE.to_owned();
    if sealed["kdf"].as_str() != Some(KDF_NAME) {
        return Err(bad());
    }
    let ops = sealed["ops"]
        .as_u64()
        .map(|v| v as usize)
        .filter(|v| (1..=KDF_OPS).contains(v))
        .ok_or_else(bad)?;
    let mem = sealed["mem"]
        .as_u64()
        .map(|v| v as usize)
        .filter(|v| (MIN_KDF_MEM..=KDF_MEM).contains(v))
        .ok_or_else(bad)?;
    let salt = unb64(&sealed["salt"])
        .and_then(|b| argon2id13::Salt::from_slice(&b))
        .ok_or_else(bad)?;
    let nonce = unb64(&sealed["nonce"])
        .and_then(|b| secretbox::Nonce::from_slice(&b))
        .ok_or_else(bad)?;
    let data = unb64(&sealed["data"]).ok_or_else(bad)?;
    let key = derive_key(passphrase, &salt, ops, mem)?;
    let plain = secretbox::open(&data, &nonce, &key).map_err(|_| WRONG_PASSPHRASE.to_owned())?;
    match serde_json::from_slice::<Value>(&plain) {
        Ok(Value::Object(map)) => Ok(map),
        _ => Err(bad()),
    }
}

pub fn build(entries: &[Entry], passphrase: Option<&str>) -> Result<(String, usize), String> {
    if let Some(p) = passphrase {
        if p.chars().count() < MIN_PASSPHRASE_CHARS {
            return Err(SHORT_PASSPHRASE.to_owned());
        }
    }
    let mut connections = Vec::with_capacity(entries.len());
    let mut secrets = Map::new();
    for entry in entries {
        let mut item = Map::new();
        item.insert("id".to_owned(), json!(entry.id));
        item.insert("username".to_owned(), json!(entry.info.username));
        item.insert("hostname".to_owned(), json!(entry.info.hostname));
        item.insert("platform".to_owned(), json!(entry.info.platform));
        if entry.favorite {
            item.insert("favorite".to_owned(), json!(true));
        }
        if !entry.options.is_empty() {
            item.insert("options".to_owned(), json!(entry.options));
        }
        connections.push(Value::Object(item));
        if passphrase.is_some() && !entry.secrets.is_empty() {
            let mut secret = Map::new();
            if !entry.secrets.password.is_empty() {
                secret.insert("password".to_owned(), json!(b64(&entry.secrets.password)));
            }
            if !entry.secrets.options.is_empty() {
                secret.insert("options".to_owned(), json!(entry.secrets.options));
            }
            secrets.insert(entry.id.clone(), Value::Object(secret));
        }
    }
    let sealed_count = secrets.len();
    let mut root = Map::new();
    root.insert(FORMAT_KEY.to_owned(), json!(FORMAT_VERSION));
    root.insert("connections".to_owned(), Value::Array(connections));
    if let (Some(p), true) = (passphrase, sealed_count > 0) {
        root.insert("passwords".to_owned(), seal(&Value::Object(secrets), p)?);
    }
    Ok((
        serde_json::to_string_pretty(&Value::Object(root)).unwrap_or_default(),
        sealed_count,
    ))
}

fn entry_from_value(value: &Value) -> Option<Entry> {
    let id = value["id"].as_str()?.trim();
    if !valid_id(id) {
        return None;
    }
    let info = PeerInfoSerde {
        username: plain_text(&value["username"], MAX_TEXT_BYTES)?,
        hostname: plain_text(&value["hostname"], MAX_TEXT_BYTES)?,
        platform: plain_text(&value["platform"], MAX_TEXT_BYTES)?,
    };
    if info.platform.is_empty() {
        return None;
    }
    let mut options = BTreeMap::new();
    if let Some(map) = value["options"].as_object() {
        for key in PLAIN_OPTIONS {
            if let Some(v) = map.get(*key).and_then(option_text) {
                if !v.is_empty() {
                    options.insert((*key).to_owned(), v);
                }
            }
        }
    }
    Some(Entry {
        id: id.to_owned(),
        info,
        options,
        favorite: value["favorite"].as_bool().unwrap_or(false),
        secrets: Secrets::default(),
    })
}

pub fn parse(text: &str) -> Result<Parsed, String> {
    let root: Value = serde_json::from_str(text.trim_start_matches('\u{feff}'))
        .map_err(|_| NOT_A_FILE.to_owned())?;
    let version = root.get(FORMAT_KEY).and_then(Value::as_u64);
    let list = root.get("connections").and_then(Value::as_array);
    let (Some(version), Some(list)) = (version, list) else {
        return Err(NOT_A_FILE.to_owned());
    };
    if version > FORMAT_VERSION || list.len() > MAX_CONNECTIONS {
        return Err(NOT_A_FILE.to_owned());
    }
    let mut parsed = Parsed::default();
    let mut seen = HashSet::new();
    for item in list {
        match entry_from_value(item) {
            Some(entry) if seen.insert(entry.id.clone()) => parsed.entries.push(entry),
            _ => parsed.skipped += 1,
        }
    }
    parsed.sealed = root.get("passwords").filter(|v| v.is_object()).cloned();
    Ok(parsed)
}

pub fn unlock(parsed: &mut Parsed, passphrase: &str) -> Result<usize, String> {
    let Some(sealed) = parsed.sealed.as_ref() else {
        return Ok(0);
    };
    let map = open(sealed, passphrase)?;
    let mut count = 0;
    for entry in parsed.entries.iter_mut() {
        let Some(secret) = map.get(&entry.id) else {
            continue;
        };
        let password = unb64(&secret["password"])
            .filter(|p| p.len() == LOGIN_HASH_BYTES)
            .unwrap_or_default();
        let mut options = BTreeMap::new();
        if let Some(map) = secret["options"].as_object() {
            for key in SECRET_OPTIONS {
                if let Some(v) = map.get(*key).and_then(secret_text) {
                    options.insert((*key).to_owned(), v);
                }
            }
        }
        entry.secrets = Secrets { password, options };
        if !entry.secrets.is_empty() {
            count += 1;
        }
    }
    Ok(count)
}

pub fn merge(peer: &mut PeerConfig, entry: &Entry) -> (bool, bool) {
    let mut changed = false;
    if peer.info.platform.is_empty() {
        peer.info = entry.info.clone();
        changed = true;
    }
    for (key, value) in entry.options.iter().chain(entry.secrets.options.iter()) {
        if peer.options.get(key).map_or(true, |cur| cur.is_empty()) {
            peer.options.insert(key.clone(), value.clone());
            changed = true;
        }
    }
    let password_set =
        peer.password.len() != LOGIN_HASH_BYTES && !entry.secrets.password.is_empty();
    if password_set {
        peer.password = entry.secrets.password.clone();
        changed = true;
    }
    (changed, password_set)
}

pub fn report_json(report: &Report) -> Value {
    json!({
        "added": report.added,
        "updated": report.updated,
        "unchanged": report.unchanged,
        "skipped": report.skipped,
        "passwords": report.passwords,
    })
}

pub fn local_entries() -> Vec<Entry> {
    let favorites: HashSet<String> = LocalConfig::get_fav().into_iter().collect();
    PeerConfig::peers(None)
        .iter()
        .map(|(id, _, peer)| entry_from_peer(id, peer, favorites.contains(id)))
        .collect()
}

pub fn export_text(passphrase: Option<&str>) -> Result<(String, usize, usize), String> {
    let entries = local_entries();
    if entries.is_empty() {
        return Err(NOTHING_TO_EXPORT.to_owned());
    }
    let (text, passwords) = build(&entries, passphrase)?;
    Ok((text, entries.len(), passwords))
}

pub fn write_private(path: &Path, text: &str) -> Result<(), String> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    use std::io::Write;
    options
        .open(path)
        .and_then(|mut f| f.write_all(text.as_bytes()))
        .map_err(|e| format!("Cannot write {}: {}", path.display(), e))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))
            .map_err(|e| format!("Cannot write {}: {}", path.display(), e))?;
    }
    Ok(())
}

pub fn export_to(path: &Path, passphrase: Option<&str>) -> Result<(usize, usize), String> {
    let (text, connections, passwords) = export_text(passphrase)?;
    write_private(path, &text)?;
    log::info!("Connections file saved: {} connections, {} with passwords", connections, passwords);
    Ok((connections, passwords))
}

pub fn export_to_desktop(passphrase: Option<&str>) -> Result<(PathBuf, usize, usize), String> {
    let path = crate::settings_file::desktop_file("connections");
    let (connections, passwords) = export_to(&path, passphrase)?;
    Ok((path, connections, passwords))
}

pub fn read_file(path: &Path) -> Result<String, String> {
    let meta = std::fs::metadata(path).map_err(|e| format!("Cannot read {}: {}", path.display(), e))?;
    if !meta.is_file() || meta.len() > MAX_FILE_BYTES {
        return Err(NOT_A_FILE.to_owned());
    }
    std::fs::read_to_string(path).map_err(|_| NOT_A_FILE.to_owned())
}

fn apply(parsed: &Parsed) -> Report {
    let mut report = Report {
        skipped: parsed.skipped,
        ..Default::default()
    };
    let mut favorites = LocalConfig::get_fav();
    let favorites_before = favorites.len();
    for entry in &parsed.entries {
        let existed = PeerConfig::exists(&entry.id);
        let mut peer = if existed {
            PeerConfig::load(&entry.id)
        } else {
            PeerConfig::default()
        };
        let (changed, password_set) = merge(&mut peer, entry);
        if changed {
            peer.store(&entry.id);
        }
        if password_set {
            report.passwords += 1;
        }
        match (existed, changed) {
            (false, _) => report.added += 1,
            (true, true) => report.updated += 1,
            (true, false) => report.unchanged += 1,
        }
        if entry.favorite && !favorites.contains(&entry.id) {
            favorites.push(entry.id.clone());
        }
    }
    if favorites.len() != favorites_before {
        LocalConfig::set_fav(favorites);
    }
    log::info!(
        "Connections file imported: {} added, {} updated, {} unchanged, {} skipped, {} passwords",
        report.added,
        report.updated,
        report.unchanged,
        report.skipped,
        report.passwords
    );
    report
}

pub fn import_text(text: &str, passphrase: Option<&str>) -> Result<Report, String> {
    let mut parsed = parse(text)?;
    if let Some(p) = passphrase.filter(|p| !p.is_empty()) {
        unlock(&mut parsed, p)?;
    }
    Ok(apply(&parsed))
}

#[cfg(test)]
mod tests {
    use super::*;

    const PASSPHRASE: &str = "example passphrase";

    fn sample() -> Vec<Entry> {
        let mut first = Entry {
            id: "100000001".to_owned(),
            info: PeerInfoSerde {
                username: "user@example".to_owned(),
                hostname: "DESKTOP-EXAMPLE".to_owned(),
                platform: "Windows".to_owned(),
            },
            favorite: true,
            ..Default::default()
        };
        first.options.insert("alias".to_owned(), "Front desk".to_owned());
        first.secrets.password = vec![7; LOGIN_HASH_BYTES];
        first.secrets.options.insert("os-password".to_owned(), "example-os-secret".to_owned());
        let second = Entry {
            id: "100000002".to_owned(),
            info: PeerInfoSerde {
                username: "demo@demo-pc".to_owned(),
                hostname: "DESKTOP-EXAMPLE".to_owned(),
                platform: "Mac OS".to_owned(),
            },
            ..Default::default()
        };
        vec![first, second]
    }

    #[test]
    fn without_passphrase_the_file_holds_no_secret() {
        let (text, sealed) = build(&sample(), None).unwrap();
        assert_eq!(sealed, 0);
        assert!(!text.contains("example-os-secret"));
        assert!(!text.contains(&b64(&[7; LOGIN_HASH_BYTES])));
        assert!(!text.contains("\"passwords\""));
        let parsed = parse(&text).unwrap();
        assert!(!parsed.has_passwords());
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.entries[0].options.get("alias").unwrap(), "Front desk");
        assert!(parsed.entries[0].favorite);
        assert!(parsed.entries[0].secrets.is_empty());
    }

    #[test]
    fn passphrase_round_trip_restores_secrets() {
        let (text, sealed) = build(&sample(), Some(PASSPHRASE)).unwrap();
        assert_eq!(sealed, 1);
        assert!(!text.contains("example-os-secret"));
        let mut parsed = parse(&text).unwrap();
        assert!(parsed.has_passwords());
        assert_eq!(unlock(&mut parsed, PASSPHRASE).unwrap(), 1);
        assert_eq!(parsed.entries[0].secrets, sample()[0].secrets);
        assert!(parsed.entries[1].secrets.is_empty());
    }

    #[test]
    fn wrong_or_short_passphrase_is_refused() {
        let (text, _) = build(&sample(), Some(PASSPHRASE)).unwrap();
        let mut parsed = parse(&text).unwrap();
        assert_eq!(unlock(&mut parsed, "another passphrase").unwrap_err(), WRONG_PASSPHRASE);
        assert!(parsed.entries[0].secrets.is_empty());
        assert_eq!(build(&sample(), Some("short")).unwrap_err(), SHORT_PASSPHRASE);
    }

    #[test]
    fn parse_refuses_other_files_and_skips_bad_entries() {
        assert!(parse("id = '100000001'").is_err());
        assert!(parse(r#"{"hoptodesk_settings":1,"settings":{}}"#).is_err());
        assert!(parse(r#"{"hoptodesk_connections":2,"connections":[]}"#).is_err());
        let parsed = parse(
            r#"{"hoptodesk_connections":1,"connections":[
                {"id":"100000001","platform":"Windows","options":{"alias":"Lab","public_key":"x","os-password":"y"}},
                {"id":"100000001","platform":"Windows"},
                {"id":"100000003","platform":""},
                {"id":"bad id","platform":"Windows"},
                {"id":"..","platform":"Windows"},
                {"id":"CON","platform":"Windows"},
                {"id":"--elevate","platform":"Windows"},
                {"id":"base64_MTAwMDAwMDAx","platform":"Windows"},
                {"id":"100000005","platform":"Windows","options":{"alias":"x' /><div>"}},
                {"id":"100000004","platform":"Linux","hostname":"line\nbreak"}
            ]}"#,
        )
        .unwrap();
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.skipped, 8);
        assert!(parsed.entries[1].options.is_empty());
        let options = &parsed.entries[0].options;
        assert_eq!(options.len(), 1);
        assert_eq!(options.get("alias").unwrap(), "Lab");
    }

    #[test]
    fn tampered_secrets_are_refused() {
        let (text, _) = build(&sample(), Some(PASSPHRASE)).unwrap();
        let mut root: Value = serde_json::from_str(&text).unwrap();
        root["passwords"]["mem"] = json!(KDF_MEM * 4);
        let mut parsed = parse(&root.to_string()).unwrap();
        assert_eq!(unlock(&mut parsed, PASSPHRASE).unwrap_err(), NOT_A_FILE);
        let mut root: Value = serde_json::from_str(&text).unwrap();
        let data = root["passwords"]["data"].as_str().unwrap().to_owned();
        let mut bytes = unb64(&json!(data)).unwrap();
        bytes[0] ^= 1;
        root["passwords"]["data"] = json!(b64(&bytes));
        let mut parsed = parse(&root.to_string()).unwrap();
        assert_eq!(unlock(&mut parsed, PASSPHRASE).unwrap_err(), WRONG_PASSPHRASE);
    }

    #[test]
    fn merge_fills_gaps_and_keeps_what_is_there() {
        let mut entry = sample().remove(0);
        let mut fresh = PeerConfig::default();
        assert_eq!(merge(&mut fresh, &entry), (true, true));
        assert_eq!(fresh.info.platform, "Windows");
        assert_eq!(fresh.password, vec![7; LOGIN_HASH_BYTES]);
        assert_eq!(fresh.options.get("os-password").unwrap(), "example-os-secret");

        let mut existing = PeerConfig::default();
        existing.info.platform = "Linux".to_owned();
        existing.password = vec![9; LOGIN_HASH_BYTES];
        existing.options.insert("alias".to_owned(), "Kept".to_owned());
        assert_eq!(merge(&mut existing, &entry), (true, false));
        assert_eq!(existing.info.platform, "Linux");
        assert_eq!(existing.password, vec![9; LOGIN_HASH_BYTES]);
        assert_eq!(existing.options.get("alias").unwrap(), "Kept");
        assert_eq!(merge(&mut existing, &entry), (false, false));

        let mut stale = PeerConfig::default();
        stale.info.platform = "Windows".to_owned();
        stale.password = b"00c2VhbGVkLW9uLWFub3RoZXItcGM=".to_vec();
        entry.options.clear();
        entry.secrets.options.clear();
        assert_eq!(merge(&mut stale, &entry), (true, true));
        assert_eq!(stale.password, vec![7; LOGIN_HASH_BYTES]);
    }

    #[test]
    fn export_takes_only_a_login_hash_and_known_options() {
        let mut peer = PeerConfig::default();
        peer.info.platform = "Windows".to_owned();
        peer.password = b"00c2VhbGVkLW9uLWFub3RoZXItcGM=".to_vec();
        peer.public_key = vec![1; 32];
        peer.options.insert("alias".to_owned(), "Lab".to_owned());
        peer.options.insert("custom-fps".to_owned(), "30".to_owned());
        peer.options.insert("rdp_password".to_owned(), "x".repeat(ENCRYPT_MAX_LEN + 1));
        let entry = entry_from_peer("100000001", &peer, false);
        assert!(entry.secrets.password.is_empty());
        assert!(entry.secrets.options.is_empty());
        assert_eq!(entry.options.len(), 1);
        let (text, _) = build(&[entry], Some(PASSPHRASE)).unwrap();
        assert!(!text.contains("public_key"));
        assert!(!text.contains("custom-fps"));
    }
}
