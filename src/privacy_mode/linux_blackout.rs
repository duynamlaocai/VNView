use dbus::arg::{prop_cast, PropMap};
use dbus::blocking::Connection;
use drm::control::Device as ControlDevice;
use drm::Device as CardDevice;
use hbb_common::{bail, log, ResultType};
use serde_derive::{Deserialize, Serialize};
use std::collections::HashMap;
use std::os::fd::{AsFd, BorrowedFd};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant};

pub const WATCH_ARG: &str = "--privacy-blackout-watch";

const DISPLAY_CONFIG: &str = "org.gnome.Mutter.DisplayConfig";
const DISPLAY_CONFIG_PATH: &str = "/org/gnome/Mutter/DisplayConfig";
const CALL_TIMEOUT: Duration = Duration::from_millis(1500);
const KEEP_DARK_EVERY: Duration = Duration::from_millis(100);
const START_TIMEOUT: Duration = Duration::from_secs(5);
const WATCH_EVERY: Duration = Duration::from_secs(1);
const DARK_CHECK_EVERY: Duration = Duration::from_millis(50);
const DARK_CHECK_TRIES: u32 = 40;
const KERNEL_CHECK_EVERY_TICKS: u32 = 10;
const SCREEN_CHANGE_CHECK_EVERY_TICKS: u32 = 3;
const LIT_CHECKS_BEFORE_GIVING_UP: u32 = 5;
const GIVE_UP_AFTER: Duration = Duration::from_secs(2);
const RESTORE_TRIES: u32 = 120;
const CARD_ROOT: &str = "/dev/dri";
const CARD_INFO_ROOT: &str = "/sys/class/drm";
const LUT_ENTRY_BYTES: usize = 8;
const LUT_COLOUR_BYTES: usize = 6;

type CrtcRow = (u32, i64, i32, i32, i32, i32, i32, u32, Vec<u32>, PropMap);
type OutputRow = (u32, i64, i32, Vec<u32>, String, Vec<u32>, Vec<u32>, PropMap);
type Ramp = (Vec<u16>, Vec<u16>, Vec<u16>);
type ColourMatrix = (u64, u64, u64, u64, u64, u64, u64, u64, u64);

const FIXED_POINT_ONE: u64 = 1 << 32;
const NO_COLOUR: ColourMatrix = (0, 0, 0, 0, 0, 0, 0, 0, 0);
const TRUE_COLOUR: ColourMatrix = (
    FIXED_POINT_ONE,
    0,
    0,
    0,
    FIXED_POINT_ONE,
    0,
    0,
    0,
    FIXED_POINT_ONE,
);

struct Crtc {
    id: u32,
    kms_id: i64,
    lit: bool,
}

struct Layout {
    serial: u32,
    crtcs: Vec<Crtc>,
    matrix_outputs: Vec<u32>,
}

impl Layout {
    fn lit_crtcs(&self) -> impl Iterator<Item = &Crtc> {
        self.crtcs.iter().filter(|crtc| crtc.lit)
    }

    fn lit_ids(&self) -> Vec<i64> {
        self.lit_crtcs().map(|crtc| crtc.kms_id).collect()
    }
}

struct Card(std::fs::File);

impl AsFd for Card {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.0.as_fd()
    }
}

impl CardDevice for Card {}
impl ControlDevice for Card {}

struct Screen {
    card: PathBuf,
    kms_id: u32,
    awake: bool,
    lut_size: usize,
    dark: bool,
}

fn applies_colour_tables(card: &Path) -> bool {
    let Some(name) = card.file_name() else {
        return false;
    };
    let driver = Path::new(CARD_INFO_ROOT).join(name).join("device/driver");
    match std::fs::read_link(driver) {
        Ok(link) => !link.file_name().map_or(false, |driver| {
            super::linux::VIRTUAL_GPU_DRIVERS.contains(&driver.to_string_lossy().as_ref())
        }),
        Err(_) => true,
    }
}

fn lut_blob_is_dark(card: &Card, blob: u64) -> bool {
    blob != 0
        && card.get_property_blob(blob).map_or(false, |bytes| {
            !bytes.is_empty()
                && bytes
                    .chunks(LUT_ENTRY_BYTES)
                    .all(|entry| entry.iter().take(LUT_COLOUR_BYTES).all(|byte| *byte == 0))
        })
}

fn matrix_blob_is_dark(card: &Card, blob: u64) -> bool {
    blob != 0
        && card.get_property_blob(blob).map_or(false, |bytes| {
            !bytes.is_empty() && bytes.iter().all(|byte| *byte == 0)
        })
}

fn legacy_ramp_is_dark(card: &Card, crtc: drm::control::crtc::Handle, len: usize) -> bool {
    let (mut red, mut green, mut blue) = (vec![1u16; len], vec![1u16; len], vec![1u16; len]);
    len > 0
        && card
            .get_gamma(crtc, &mut red, &mut green, &mut blue)
            .is_ok()
        && [red, green, blue]
            .iter()
            .all(|channel| channel.iter().all(|level| *level == 0))
}

fn read_card(path: &Path, screens: &mut Vec<Screen>) -> ResultType<()> {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(path)?;
    let card = &Card(file);
    let trusted = applies_colour_tables(path);
    let _ = card.set_client_capability(drm::ClientCapability::Atomic, true);
    let Ok(resources) = card.resource_handles() else {
        return Ok(());
    };
    for crtc in resources.crtcs() {
        let Ok(info) = card.get_crtc(*crtc) else {
            continue;
        };
        if info.mode().is_none() {
            continue;
        }
        let mut screen = Screen {
            card: path.to_owned(),
            kms_id: (*crtc).into(),
            awake: true,
            lut_size: 0,
            dark: false,
        };
        let mut has_lut_property = false;
        if let Ok(properties) = card.get_properties(*crtc) {
            for (property, value) in properties.iter() {
                let Ok(property) = card.get_property(*property) else {
                    continue;
                };
                match property.name().to_str() {
                    Ok("ACTIVE") => screen.awake = *value != 0,
                    Ok("GAMMA_LUT_SIZE") => screen.lut_size = *value as usize,
                    Ok("GAMMA_LUT") => {
                        has_lut_property = true;
                        screen.dark |= lut_blob_is_dark(card, *value);
                    }
                    Ok("CTM") => screen.dark |= matrix_blob_is_dark(card, *value),
                    _ => {}
                }
            }
        }
        if !has_lut_property {
            screen.lut_size = info.gamma_length() as usize;
            screen.dark |= legacy_ramp_is_dark(card, *crtc, screen.lut_size);
        }
        if !trusted {
            screen.lut_size = 0;
            screen.dark = false;
        }
        screens.push(screen);
    }
    Ok(())
}

fn all_cards() -> ResultType<Vec<PathBuf>> {
    Ok(std::fs::read_dir(CARD_ROOT)?
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().starts_with("card"))
        .map(|entry| entry.path())
        .collect())
}

fn read_screens_on(cards: &[PathBuf]) -> ResultType<Vec<Screen>> {
    let mut screens = Vec::new();
    for card in cards {
        read_card(card, &mut screens)?;
    }
    Ok(screens)
}

fn read_screens() -> ResultType<Vec<Screen>> {
    read_screens_on(&all_cards()?)
}

fn every_screen_has_a_ramp() -> bool {
    read_screens().map_or(false, |screens| {
        !screens.is_empty() && screens.iter().all(|screen| screen.lut_size > 0)
    })
}

fn every_awake_screen_is_dark(cards: &[PathBuf]) -> bool {
    read_screens_on(cards).map_or(false, |screens| {
        !screens.is_empty()
            && screens
                .iter()
                .filter(|screen| screen.awake)
                .all(|screen| screen.dark)
    })
}

fn cards_with_screens() -> Vec<PathBuf> {
    let Ok(screens) = read_screens() else {
        return all_cards().unwrap_or_default();
    };
    let mut cards: Vec<PathBuf> = screens.into_iter().map(|screen| screen.card).collect();
    cards.dedup();
    cards
}

fn ramp_size_of(kms_id: i64) -> usize {
    read_screens()
        .unwrap_or_default()
        .iter()
        .filter(|screen| i64::from(screen.kms_id) == kms_id)
        .map(|screen| screen.lut_size)
        .max()
        .unwrap_or(0)
}

#[derive(Serialize, Deserialize)]
struct Leftover {
    owner: u32,
    ramps: Vec<(i64, Ramp)>,
    #[serde(default)]
    ended: bool,
}

fn read_layout(conn: &Connection) -> ResultType<Layout> {
    let proxy = conn.with_proxy(DISPLAY_CONFIG, DISPLAY_CONFIG_PATH, CALL_TIMEOUT);
    let (serial, crtcs, outputs): (u32, Vec<CrtcRow>, Vec<OutputRow>) =
        proxy.method_call(DISPLAY_CONFIG, "GetResources", ())?;
    Ok(Layout {
        serial,
        crtcs: crtcs
            .iter()
            .map(|row| Crtc {
                id: row.0,
                kms_id: row.1,
                lit: row.6 >= 0,
            })
            .collect(),
        matrix_outputs: outputs
            .iter()
            .filter(|row| {
                row.2 >= 0
                    && prop_cast::<bool>(&row.7, "supports-color-transform")
                        .copied()
                        .unwrap_or(false)
            })
            .map(|row| row.0)
            .collect(),
    })
}

fn read_ramp(conn: &Connection, serial: u32, crtc: u32) -> ResultType<Ramp> {
    let proxy = conn.with_proxy(DISPLAY_CONFIG, DISPLAY_CONFIG_PATH, CALL_TIMEOUT);
    Ok(proxy.method_call(DISPLAY_CONFIG, "GetCrtcGamma", (serial, crtc))?)
}

fn write_ramp(conn: &Connection, serial: u32, crtc: u32, ramp: &Ramp) -> ResultType<()> {
    let proxy = conn.with_proxy(DISPLAY_CONFIG, DISPLAY_CONFIG_PATH, CALL_TIMEOUT);
    proxy.method_call::<(), _, _, _>(
        DISPLAY_CONFIG,
        "SetCrtcGamma",
        (serial, crtc, &ramp.0[..], &ramp.1[..], &ramp.2[..]),
    )?;
    Ok(())
}

fn write_matrix(conn: &Connection, layout: &Layout, matrix: ColourMatrix) -> bool {
    let proxy = conn.with_proxy(DISPLAY_CONFIG, DISPLAY_CONFIG_PATH, CALL_TIMEOUT);
    let mut written = true;
    for output in &layout.matrix_outputs {
        if let Err(err) = proxy.method_call::<(), _, _, _>(
            DISPLAY_CONFIG,
            "SetOutputCTM",
            (layout.serial, *output, matrix),
        ) {
            log::warn!(
                "privacy: colour matrix on output {} failed: {}",
                output,
                err
            );
            written = false;
        }
    }
    written
}

fn is_dark(ramp: &Ramp) -> bool {
    !ramp.0.is_empty()
        && [&ramp.0, &ramp.1, &ramp.2]
            .iter()
            .all(|channel| channel.iter().all(|level| *level == 0))
}

fn dark_ramp(len: usize) -> Ramp {
    (vec![0; len], vec![0; len], vec![0; len])
}

fn plain_ramp(len: usize) -> Ramp {
    let top = len.saturating_sub(1).max(1);
    let channel: Vec<u16> = (0..len).map(|step| (step * 65535 / top) as u16).collect();
    (channel.clone(), channel.clone(), channel)
}

fn leftover_path() -> Option<PathBuf> {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").filter(|dir| !dir.is_empty())?;
    Some(PathBuf::from(dir).join(format!(
        "{}-privacy-blackout.json",
        crate::get_app_name_lower()
    )))
}

fn read_leftover() -> Option<Leftover> {
    let text = std::fs::read_to_string(leftover_path()?).ok()?;
    serde_json::from_str(&text).ok()
}

fn saved_ramps(leftover: Option<Leftover>) -> HashMap<i64, Ramp> {
    leftover
        .map(|leftover| leftover.ramps.into_iter().collect())
        .unwrap_or_default()
}

fn write_leftover(ramps: &HashMap<i64, Ramp>, ended: bool) -> bool {
    let Some(path) = leftover_path() else {
        return false;
    };
    let leftover = Leftover {
        owner: std::process::id(),
        ramps: ramps.iter().map(|(id, ramp)| (*id, ramp.clone())).collect(),
        ended,
    };
    let Ok(text) = serde_json::to_string(&leftover) else {
        return false;
    };
    let draft = path.with_extension("json.new");
    std::fs::write(&draft, text).is_ok() && std::fs::rename(&draft, &path).is_ok()
}

fn forget_leftover_of(owner: u32) {
    if read_leftover().map(|leftover| leftover.owner) != Some(owner) {
        return;
    }
    if let Some(path) = leftover_path() {
        let _ = std::fs::remove_file(path);
    }
}

fn restore(conn: &Connection, ramps: &HashMap<i64, Ramp>, reset_matrix: bool) -> bool {
    let layout = match read_layout(conn) {
        Ok(layout) => layout,
        Err(err) => {
            log::error!("privacy: cannot read screens to restore them: {}", err);
            return false;
        }
    };
    let mut restored = !reset_matrix || write_matrix(conn, &layout, TRUE_COLOUR);
    for crtc in layout.lit_crtcs() {
        let now = match read_ramp(conn, layout.serial, crtc.id) {
            Ok(now) => now,
            Err(err) => {
                log::error!("privacy: cannot read screen {}: {}", crtc.id, err);
                restored = false;
                continue;
            }
        };
        if !is_dark(&now) {
            continue;
        }
        let back = ramps
            .get(&crtc.kms_id)
            .filter(|ramp| ramp.0.len() == now.0.len())
            .cloned()
            .unwrap_or_else(|| plain_ramp(now.0.len()));
        if let Err(err) = write_ramp(conn, layout.serial, crtc.id, &back) {
            log::error!("privacy: cannot restore screen {}: {}", crtc.id, err);
            restored = false;
        }
    }
    restored
}

fn process_is_alive(pid: u32) -> bool {
    unsafe { hbb_common::libc::kill(pid as _, 0) == 0 }
}

fn display_settings_answer() -> bool {
    Connection::new_session().map_or(false, |conn| read_layout(&conn).is_ok())
}

pub fn is_available() -> bool {
    display_settings_answer()
        && read_screens().map_or(false, |screens| {
            screens.iter().any(|screen| screen.lut_size > 0)
        })
}

pub fn can_darken_every_screen() -> bool {
    display_settings_answer() && every_screen_has_a_ramp()
}

pub fn undo_leftover_at_start() {
    let leftover = read_leftover();
    let owner = leftover.as_ref().map(|leftover| leftover.owner);
    if owner == Some(std::process::id()) {
        return;
    }
    let Ok(conn) = Connection::new_session() else {
        return;
    };
    if read_layout(&conn).is_err() {
        return;
    }
    let had_leftover = leftover.is_some();
    if restore(&conn, &saved_ramps(leftover), had_leftover) {
        if let Some(owner) = owner {
            forget_leftover_of(owner);
        }
    }
}

pub fn watch(owner: u32) {
    let mut tries_left = RESTORE_TRIES;
    loop {
        let Some(leftover) = read_leftover().filter(|leftover| leftover.owner == owner) else {
            return;
        };
        if leftover.ended || !process_is_alive(owner) {
            let restored = Connection::new_session().map_or(false, |conn| {
                restore(&conn, &saved_ramps(Some(leftover)), true)
            });
            if restored {
                forget_leftover_of(owner);
                return;
            }
            tries_left -= 1;
            if tries_left == 0 {
                return;
            }
        }
        std::thread::sleep(WATCH_EVERY);
    }
}

fn start_watcher() -> Option<Child> {
    let exe = std::env::current_exe().ok()?;
    let owner = std::process::id().to_string();
    let outlives_the_service = Command::new("systemd-run")
        .args(["--user", "--collect", "--quiet", "--"])
        .arg(&exe)
        .args([WATCH_ARG, &owner])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|status| status.success())
        .unwrap_or(false);
    if outlives_the_service {
        return None;
    }
    Command::new(exe)
        .args([WATCH_ARG, &owner])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()
}

type OnLost = Box<dyn FnOnce() + Send>;

struct Blackout {
    conn: Connection,
    layout: Layout,
    cards: Vec<PathBuf>,
    ramps: HashMap<i64, Ramp>,
    matrix_in_use: bool,
    watcher: Option<Child>,
    ticks: u32,
    lit_checks: u32,
    cannot_darken_since: Option<Instant>,
    on_lost: Option<OnLost>,
}

impl Blackout {
    fn open(on_lost: OnLost) -> ResultType<Self> {
        let conn = Connection::new_session()?;
        let layout = read_layout(&conn)?;
        Ok(Self {
            conn,
            layout,
            cards: cards_with_screens(),
            ramps: saved_ramps(read_leftover()),
            matrix_in_use: false,
            watcher: None,
            ticks: 0,
            lit_checks: 0,
            cannot_darken_since: None,
            on_lost: Some(on_lost),
        })
    }

    fn darken(&mut self) -> ResultType<()> {
        let mut pending = Vec::new();
        let mut every_screen = true;
        for crtc in self.layout.lit_crtcs() {
            let mut now = read_ramp(&self.conn, self.layout.serial, crtc.id)?;
            if now.0.is_empty() {
                now = plain_ramp(ramp_size_of(crtc.kms_id));
            }
            if now.0.is_empty() {
                every_screen = false;
            } else if !is_dark(&now) {
                pending.push((crtc.id, now.0.len()));
                self.ramps.insert(crtc.kms_id, now);
            }
        }
        if !pending.is_empty() {
            write_leftover(&self.ramps, false);
        }
        for (crtc, len) in pending {
            write_ramp(&self.conn, self.layout.serial, crtc, &dark_ramp(len))?;
        }
        if !every_screen {
            bail!("A screen cannot be darkened");
        }
        Ok(())
    }

    fn begin(&mut self) -> ResultType<()> {
        self.darken()?;
        if write_leftover(&self.ramps, false) {
            self.matrix_in_use = true;
            write_matrix(&self.conn, &self.layout, NO_COLOUR);
            self.watcher = start_watcher();
        }
        for _ in 0..DARK_CHECK_TRIES {
            if every_awake_screen_is_dark(&self.cards) {
                return Ok(());
            }
            std::thread::sleep(DARK_CHECK_EVERY);
        }
        bail!("A screen stayed lit");
    }

    fn follow_screen_changes(&mut self) -> ResultType<()> {
        let layout = read_layout(&self.conn)?;
        let changed = layout.lit_ids() != self.layout.lit_ids();
        self.layout = layout;
        if changed {
            self.cards = cards_with_screens();
            if self.matrix_in_use {
                write_matrix(&self.conn, &self.layout, NO_COLOUR);
            }
        }
        Ok(())
    }

    fn kernel_shows_no_lit_screen(&mut self) -> bool {
        let lit = self.layout.lit_crtcs().count();
        let mut screens = read_screens_on(&self.cards);
        if screens
            .as_ref()
            .map_or(true, |screens| screens.len() != lit)
        {
            self.cards = cards_with_screens();
            screens = read_screens_on(&self.cards);
        }
        screens.map_or(false, |screens| {
            screens
                .iter()
                .filter(|screen| screen.awake)
                .all(|screen| screen.dark)
        })
    }

    fn give_up(&mut self, why: &str) {
        if let Some(on_lost) = self.on_lost.take() {
            log::warn!("privacy: ending privacy mode, {}", why);
            on_lost();
        }
    }

    fn keep_dark(&mut self) {
        self.ticks += 1;
        let checks_kernel = self.ticks % KERNEL_CHECK_EVERY_TICKS == 0;
        let checks_screen_changes = self.ticks % SCREEN_CHANGE_CHECK_EVERY_TICKS == 0;
        let mut kept = self.darken();
        if kept.is_err() || checks_kernel || checks_screen_changes {
            kept = self.follow_screen_changes().and_then(|_| self.darken());
        }
        match kept {
            Ok(()) => self.cannot_darken_since = None,
            Err(_) => {
                let since = *self.cannot_darken_since.get_or_insert_with(Instant::now);
                if since.elapsed() >= GIVE_UP_AFTER {
                    self.give_up("a screen cannot be darkened");
                }
            }
        }
        if !checks_kernel {
            return;
        }
        if self.kernel_shows_no_lit_screen() {
            self.lit_checks = 0;
            return;
        }
        self.lit_checks += 1;
        if self.lit_checks >= LIT_CHECKS_BEFORE_GIVING_UP {
            self.give_up("a screen stayed lit");
        }
    }

    fn end(&mut self) {
        let owner = std::process::id();
        if restore(&self.conn, &self.ramps, self.matrix_in_use) {
            forget_leftover_of(owner);
            if let Some(mut watcher) = self.watcher.take() {
                let _ = watcher.kill();
                let _ = watcher.wait();
            }
            return;
        }
        log::error!("privacy: screens not restored yet, the watcher keeps trying");
        write_leftover(&self.ramps, true);
    }
}

pub struct Session {
    stop_tx: Sender<()>,
    thread: std::thread::JoinHandle<()>,
}

fn run(ready_tx: Sender<bool>, stop_rx: Receiver<()>, on_lost: OnLost) {
    let mut blackout = match Blackout::open(on_lost) {
        Ok(blackout) => blackout,
        Err(err) => {
            log::warn!("privacy: cannot reach the display settings: {}", err);
            let _ = ready_tx.send(false);
            return;
        }
    };
    if let Err(err) = blackout.begin() {
        log::warn!("privacy: blackout failed: {}", err);
        blackout.end();
        let _ = ready_tx.send(false);
        return;
    }
    let _ = ready_tx.send(true);
    while let Err(RecvTimeoutError::Timeout) = stop_rx.recv_timeout(KEEP_DARK_EVERY) {
        blackout.keep_dark();
    }
    blackout.end();
}

pub fn start(on_lost: impl FnOnce() + Send + 'static) -> ResultType<Session> {
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let (stop_tx, stop_rx) = std::sync::mpsc::channel();
    let thread = std::thread::spawn(move || run(ready_tx, stop_rx, Box::new(on_lost)));
    match ready_rx.recv_timeout(START_TIMEOUT) {
        Ok(true) => Ok(Session { stop_tx, thread }),
        _ => {
            let _ = stop_tx.send(());
            let _ = thread.join();
            bail!("Failed to turn on privacy mode");
        }
    }
}

pub fn stop(session: Session) {
    let _ = session.stop_tx.send(());
    let _ = session.thread.join();
}
