use hbb_common::{get_time, log};
use std::{
    sync::atomic::{AtomicBool, AtomicI64, AtomicU8, Ordering},
    thread,
    time::Duration,
};

const ACTIVE_FOR_MS: i64 = 5 * 60 * 1000;
const POLL_MS: u64 = 2000;
const REMOTE_INPUT_SLACK_MS: i64 = 500;
const NEW_INPUT_MIN_STEP_MS: i64 = 100;
const REOPEN_EVERY_POLLS: u64 = 30;

const UNKNOWN: u8 = 0;
const IDLE: u8 = 1;
const ACTIVE: u8 = 2;

static REMOTE_INPUT_AT: AtomicI64 = AtomicI64::new(0);
static STATE: AtomicU8 = AtomicU8::new(UNKNOWN);
static WATCHING: AtomicBool = AtomicBool::new(false);

lazy_static::lazy_static! {
    pub static ref CHANGED: hbb_common::tokio::sync::Notify = hbb_common::tokio::sync::Notify::new();
}

pub fn remote_input() {
    REMOTE_INPUT_AT.store(get_time(), Ordering::Relaxed);
}

pub fn state() -> Option<bool> {
    match STATE.load(Ordering::Relaxed) {
        ACTIVE => Some(true),
        IDLE => Some(false),
        _ => None,
    }
}

pub fn watch() {
    if WATCHING.swap(true, Ordering::SeqCst) {
        return;
    }
    thread::spawn(|| {
        let mut idle = IdleClock::open();
        if idle.is_none() {
            log::info!("Local activity: no idle clock yet");
        }
        let mut tracker = Tracker::default();
        let mut polls: u64 = 0;
        loop {
            polls += 1;
            if idle.is_none() && polls % REOPEN_EVERY_POLLS == 0 {
                idle = IdleClock::open();
            }
            if let Some(ms) = idle.as_mut().and_then(|clock| clock.ms()) {
                let now = get_time();
                let active = tracker.update(now, now - ms as i64, REMOTE_INPUT_AT.load(Ordering::Relaxed));
                let next = if active { ACTIVE } else { IDLE };
                if STATE.swap(next, Ordering::Relaxed) != next {
                    CHANGED.notify_one();
                }
            }
            thread::sleep(Duration::from_millis(POLL_MS));
        }
    });
}

#[derive(Default)]
struct Tracker {
    last_input_at: i64,
    local_input_at: i64,
}

impl Tracker {
    fn update(&mut self, now: i64, input_at: i64, remote_input_at: i64) -> bool {
        if input_at - self.last_input_at >= NEW_INPUT_MIN_STEP_MS {
            self.last_input_at = input_at;
            if input_at > remote_input_at + REMOTE_INPUT_SLACK_MS {
                self.local_input_at = input_at;
            }
        }
        self.local_input_at > 0 && now - self.local_input_at < ACTIVE_FOR_MS
    }
}

#[cfg(windows)]
struct IdleClock;

#[cfg(windows)]
impl IdleClock {
    fn open() -> Option<Self> {
        Some(Self)
    }

    fn ms(&mut self) -> Option<u64> {
        use winapi::um::{
            sysinfoapi::GetTickCount,
            winuser::{GetLastInputInfo, LASTINPUTINFO},
        };
        let mut info = LASTINPUTINFO {
            cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32,
            dwTime: 0,
        };
        if unsafe { GetLastInputInfo(&mut info) } == 0 {
            return None;
        }
        Some(unsafe { GetTickCount() }.wrapping_sub(info.dwTime) as u64)
    }
}

#[cfg(target_os = "macos")]
struct IdleClock;

#[cfg(target_os = "macos")]
#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventSourceSecondsSinceLastEventType(state: i32, event_type: u32) -> f64;
}

#[cfg(target_os = "macos")]
impl IdleClock {
    const HID_SYSTEM_STATE: i32 = 1;
    const ANY_INPUT_EVENT: u32 = u32::MAX;

    fn open() -> Option<Self> {
        Some(Self)
    }

    fn ms(&mut self) -> Option<u64> {
        let secs = unsafe {
            CGEventSourceSecondsSinceLastEventType(Self::HID_SYSTEM_STATE, Self::ANY_INPUT_EVENT)
        };
        (secs.is_finite() && secs >= 0.0).then(|| (secs * 1000.0) as u64)
    }
}

#[cfg(target_os = "linux")]
enum IdleClock {
    X11(x11_idle::XssIdle),
    Mutter(dbus::blocking::Connection),
}

#[cfg(target_os = "linux")]
impl IdleClock {
    fn open() -> Option<Self> {
        if !hbb_common::platform::linux::is_desktop_wayland() {
            if let Some(xss) = x11_idle::XssIdle::open() {
                return Some(Self::X11(xss));
            }
        }
        let conn = dbus::blocking::Connection::new_session().ok()?;
        let mut clock = Self::Mutter(conn);
        clock.ms().map(|_| clock)
    }

    fn ms(&mut self) -> Option<u64> {
        match self {
            Self::X11(xss) => xss.ms(),
            Self::Mutter(conn) => {
                let proxy = conn.with_proxy(
                    "org.gnome.Mutter.IdleMonitor",
                    "/org/gnome/Mutter/IdleMonitor/Core",
                    Duration::from_millis(500),
                );
                proxy
                    .method_call::<(u64,), _, _, _>("org.gnome.Mutter.IdleMonitor", "GetIdletime", ())
                    .ok()
                    .map(|(ms,)| ms)
            }
        }
    }
}

#[cfg(target_os = "linux")]
mod x11_idle {
    use hbb_common::libloading::{Library, Symbol};
    use std::os::raw::{c_char, c_int, c_ulong, c_void};

    #[repr(C)]
    struct XScreenSaverInfo {
        window: c_ulong,
        state: c_int,
        kind: c_int,
        til_or_since: c_ulong,
        idle: c_ulong,
        event_mask: c_ulong,
    }

    type QueryInfo = unsafe extern "C" fn(*mut c_void, c_ulong, *mut XScreenSaverInfo) -> c_int;

    #[link(name = "X11")]
    extern "C" {
        fn XOpenDisplay(display_name: *const c_char) -> *mut c_void;
        fn XDefaultRootWindow(dpy: *mut c_void) -> c_ulong;
    }

    pub struct XssIdle {
        _lib: Library,
        query: QueryInfo,
        display: *mut c_void,
        root: c_ulong,
    }

    impl XssIdle {
        pub fn open() -> Option<Self> {
            unsafe {
                let lib = Library::new("libXss.so.1").ok()?;
                let query: Symbol<QueryInfo> = lib.get(b"XScreenSaverQueryInfo\0").ok()?;
                let query = *query;
                let display = XOpenDisplay(std::ptr::null());
                if display.is_null() {
                    return None;
                }
                let mut idle = Self {
                    root: XDefaultRootWindow(display),
                    _lib: lib,
                    query,
                    display,
                };
                idle.ms().map(|_| idle)
            }
        }

        pub fn ms(&mut self) -> Option<u64> {
            let mut info: XScreenSaverInfo = unsafe { std::mem::zeroed() };
            let ok = unsafe { (self.query)(self.display, self.root, &mut info) };
            (ok != 0).then(|| info.idle as u64)
        }
    }
}

#[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
struct IdleClock;

#[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
impl IdleClock {
    fn open() -> Option<Self> {
        None
    }

    fn ms(&mut self) -> Option<u64> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: i64 = 60 * 1000;

    #[test]
    fn no_input_since_start_is_idle() {
        let mut t = Tracker::default();
        assert!(!t.update(100 * MIN, 50 * MIN, 0));
    }

    #[test]
    fn recent_local_input_is_active_until_five_minutes_pass() {
        let mut t = Tracker::default();
        assert!(t.update(10 * MIN, 10 * MIN - 1000, 0));
        assert!(t.update(14 * MIN, 10 * MIN - 1000, 0));
        assert!(!t.update(15 * MIN, 10 * MIN - 1000, 0));
    }

    #[test]
    fn technician_input_does_not_count() {
        let mut t = Tracker::default();
        assert!(!t.update(10 * MIN, 10 * MIN - 200, 10 * MIN - 250));
        assert!(!t.update(10 * MIN + 2000, 10 * MIN + 1900, 10 * MIN + 1850));
    }

    #[test]
    fn local_input_during_a_session_counts_once_the_technician_pauses() {
        let mut t = Tracker::default();
        assert!(!t.update(10 * MIN, 10 * MIN - 100, 10 * MIN - 120));
        assert!(t.update(10 * MIN + 4000, 10 * MIN + 3900, 10 * MIN - 120));
    }

    #[test]
    fn clock_jitter_is_not_new_input() {
        let mut t = Tracker::default();
        assert!(!t.update(10 * MIN, 9 * MIN, 9 * MIN));
        assert!(!t.update(10 * MIN + 2000, 9 * MIN + 30, 9 * MIN));
    }
}
