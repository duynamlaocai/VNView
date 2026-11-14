use hbb_common::{bail, libc, log, ResultType};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::Duration;

const BACKLIGHT_ROOT: &str = "/sys/class/backlight";
const CONNECTOR_ROOT: &str = "/sys/class/drm";
const BUILT_IN_PANELS: &[&str] = &["eDP", "LVDS", "DSI"];
const OWN_INPUT_DEVICES: &[&str] = &["HopToDesk", "mouce-library-fake-mouse"];
const NEW_INPUT_SCAN: Duration = Duration::from_secs(1);

struct Session {
    id: u64,
    backlights: Vec<(PathBuf, String)>,
    grabbed: HashMap<PathBuf, evdev::Device>,
    skipped: HashSet<PathBuf>,
}

lazy_static::lazy_static! {
    static ref SESSION: Mutex<Option<Session>> = Mutex::new(None);
}

static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

pub fn backlight_devices() -> Vec<PathBuf> {
    let mut devices = Vec::new();
    let entries = match std::fs::read_dir(BACKLIGHT_ROOT) {
        Ok(entries) => entries,
        Err(_) => return devices,
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.join("brightness").exists() && path.join("max_brightness").exists() {
            devices.push(path);
        }
    }
    devices
}

pub fn outside_screen_connected() -> bool {
    let entries = match std::fs::read_dir(CONNECTOR_ROOT) {
        Ok(entries) => entries,
        Err(_) => return false,
    };
    entries.flatten().any(|entry| {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        let Some((_, connector)) = name.split_once('-') else {
            return false;
        };
        !BUILT_IN_PANELS
            .iter()
            .any(|panel| connector.starts_with(panel))
            && read_trimmed(&entry.path().join("status"))
                .map_or(false, |status| status == "connected")
    })
}

fn read_trimmed(path: &Path) -> ResultType<String> {
    Ok(std::fs::read_to_string(path)?.trim().to_owned())
}

fn physical_input_devices() -> Vec<(PathBuf, evdev::Device)> {
    let mut devices = Vec::new();
    let entries = match std::fs::read_dir("/dev/input") {
        Ok(entries) => entries,
        Err(_) => return devices,
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !path
            .file_name()
            .map(|n| n.to_string_lossy().starts_with("event"))
            .unwrap_or(false)
        {
            continue;
        }
        let device = match evdev::Device::open(&path) {
            Ok(device) => device,
            Err(_) => continue,
        };
        let name = device.name().unwrap_or_default().to_owned();
        if OWN_INPUT_DEVICES.iter().any(|own| name.starts_with(own)) {
            continue;
        }
        let keys = device
            .supported_keys()
            .map(|k| k.contains(evdev::Key::KEY_A) || k.contains(evdev::Key::BTN_LEFT))
            .unwrap_or(false);
        let pointer = device
            .supported_relative_axes()
            .map(|a| a.contains(evdev::RelativeAxisType::REL_X))
            .unwrap_or(false)
            || device
                .supported_absolute_axes()
                .map(|a| a.contains(evdev::AbsoluteAxisType::ABS_X))
                .unwrap_or(false);
        if keys || pointer {
            devices.push((path, device));
        }
    }
    devices
}

fn release_held_keys(device: &mut evdev::Device) {
    let held: Vec<u16> = match device.get_key_state() {
        Ok(keys) => keys.iter().map(|key| key.code()).collect(),
        Err(_) => return,
    };
    if held.is_empty() {
        return;
    }
    let mut events: Vec<evdev::InputEvent> = held
        .iter()
        .map(|code| evdev::InputEvent::new(evdev::EventType::KEY, *code, 0))
        .collect();
    events.push(evdev::InputEvent::new(
        evdev::EventType::SYNCHRONIZATION,
        0,
        0,
    ));
    if let Err(err) = device.send_events(&events) {
        log::warn!("privacy: cannot release held keys: {}", err);
    }
}

fn grab_new_inputs(session: &mut Session) -> ResultType<()> {
    session
        .grabbed
        .retain(|_, device| device.get_key_state().is_ok());
    for (path, mut device) in physical_input_devices() {
        if session.grabbed.contains_key(&path) {
            continue;
        }
        release_held_keys(&mut device);
        match device.grab() {
            Ok(()) => {
                session.skipped.remove(&path);
                session.grabbed.insert(path, device);
            }
            Err(err) if matches!(err.raw_os_error(), Some(libc::EBUSY) | Some(libc::ENODEV)) => {
                if session.skipped.insert(path.clone()) {
                    log::warn!("privacy: skipped {}: {}", path.display(), err);
                }
            }
            Err(err) => bail!("cannot grab {}: {}", path.display(), err),
        }
    }
    Ok(())
}

fn blank_backlights() -> Vec<(PathBuf, String)> {
    let mut applied = Vec::new();
    for device in backlight_devices() {
        let brightness = device.join("brightness");
        let previous = match read_trimmed(&brightness) {
            Ok(previous) => previous,
            Err(err) => {
                log::warn!("privacy: cannot read {}: {}", brightness.display(), err);
                continue;
            }
        };
        if let Err(err) = std::fs::write(&brightness, b"0") {
            log::warn!("privacy: cannot blank {}: {}", brightness.display(), err);
            continue;
        }
        applied.push((brightness, previous));
    }
    applied
}

fn end(session: Session) {
    for (_, mut device) in session.grabbed {
        let _ = device.ungrab();
    }
    for (path, previous) in session.backlights {
        if let Err(err) = std::fs::write(&path, previous.as_bytes()) {
            log::error!("privacy: failed to restore {}: {}", path.display(), err);
        }
    }
}

fn keep_new_inputs_blocked(id: u64) {
    std::thread::spawn(move || loop {
        std::thread::sleep(NEW_INPUT_SCAN);
        let mut current = SESSION.lock().unwrap();
        let Some(session) = current.as_mut().filter(|session| session.id == id) else {
            return;
        };
        if let Err(err) = grab_new_inputs(session) {
            log::warn!("privacy: {}", err);
        }
    });
}

pub fn blank(block_input: bool, with_backlight: bool) -> ResultType<()> {
    let mut current = SESSION.lock().unwrap();
    if current.is_some() {
        return Ok(());
    }
    let mut session = Session {
        id: NEXT_SESSION_ID.fetch_add(1, Ordering::SeqCst),
        backlights: Vec::new(),
        grabbed: HashMap::new(),
        skipped: HashSet::new(),
    };
    if with_backlight {
        session.backlights = blank_backlights();
        if session.backlights.is_empty() {
            bail!("Failed to blank any display");
        }
    }
    if block_input {
        if let Err(err) = grab_new_inputs(&mut session) {
            end(session);
            return Err(err);
        }
        keep_new_inputs_blocked(session.id);
    }
    *current = Some(session);
    Ok(())
}

pub fn restore() {
    if let Some(session) = SESSION.lock().unwrap().take() {
        end(session);
    }
}

pub fn is_active() -> bool {
    SESSION.lock().unwrap().is_some()
}
