use crate::input::*;
use hbb_common::{config::Config, get_time, log, message_proto::MouseEvent};
use std::{
    cell::Cell,
    mem,
    ptr::{null, null_mut},
    sync::{
        atomic::{AtomicBool, AtomicI64, AtomicU32, Ordering},
        Mutex,
    },
    thread,
};
use winapi::{
    shared::{
        minwindef::{FALSE, LPARAM, LRESULT, UINT, WPARAM},
        windef::HWND,
    },
    um::{libloaderapi::GetModuleHandleW, winuser::*},
};

const OPTION: &str = "allow-local-mouse-priority";
const CLICK_TO_TAKE_OPTION: &str = "local-mouse-click-to-take";
const PAUSE_MS: i64 = 1000;
const MOTION_WINDOW_MS: i64 = 250;
const MOTION_THRESHOLD: i64 = 8;
const IDLE_WAIT_MS: u32 = 500;

static ACTIVE: AtomicBool = AtomicBool::new(false);
static CLICK_TO_TAKE: AtomicBool = AtomicBool::new(false);
static LOCAL_OWNS_MOUSE: AtomicBool = AtomicBool::new(false);
static LISTENER: AtomicU32 = AtomicU32::new(0);
static LOCAL_MOUSE_AT: AtomicI64 = AtomicI64::new(0);

lazy_static::lazy_static! {
    static ref BUTTONS: Mutex<PeerButtons> = Default::default();
}

thread_local! {
    static MOTION: Cell<Motion> = const { Cell::new(Motion::new()) };
}

#[derive(Debug, PartialEq)]
pub enum LocalMouse {
    Pass,
    Drop,
    Wait,
    Take,
}

#[derive(Default)]
struct PeerButtons {
    passed: i32,
    dropped: i32,
}

impl PeerButtons {
    fn decide(&mut self, evt_type: i32, button: i32, local_active: bool, click_to_take: bool) -> LocalMouse {
        let paused = local_active && self.passed == 0;
        match evt_type {
            MOUSE_TYPE_DOWN if paused && click_to_take => {
                self.passed |= button;
                LocalMouse::Take
            }
            MOUSE_TYPE_DOWN if paused => {
                self.dropped |= button;
                LocalMouse::Drop
            }
            MOUSE_TYPE_DOWN => {
                self.passed |= button;
                LocalMouse::Pass
            }
            MOUSE_TYPE_UP if self.dropped & button != 0 => {
                self.dropped &= !button;
                LocalMouse::Drop
            }
            MOUSE_TYPE_UP => {
                self.passed &= !button;
                LocalMouse::Pass
            }
            _ if paused && click_to_take => LocalMouse::Wait,
            _ if paused => LocalMouse::Drop,
            _ => LocalMouse::Pass,
        }
    }
}

#[derive(Clone, Copy)]
struct Motion {
    window_start: i64,
    distance: i64,
    last_absolute: Option<(i32, i32)>,
}

impl Motion {
    const fn new() -> Self {
        Self {
            window_start: 0,
            distance: 0,
            last_absolute: None,
        }
    }

    fn add_relative(&mut self, now: i64, dx: i32, dy: i32) -> bool {
        if now - self.window_start > MOTION_WINDOW_MS {
            self.window_start = now;
            self.distance = 0;
        }
        self.distance += i64::from(dx).abs() + i64::from(dy).abs();
        self.distance >= MOTION_THRESHOLD
    }

    fn add_absolute(&mut self, now: i64, x: i32, y: i32) -> bool {
        let (last_x, last_y) = self.last_absolute.replace((x, y)).unwrap_or((x, y));
        self.add_relative(now, x - last_x, y - last_y)
    }
}

pub fn start() {
    if Config::get_option(OPTION) != "Y" || ACTIVE.swap(true, Ordering::SeqCst) {
        return;
    }
    CLICK_TO_TAKE.store(
        Config::get_option(CLICK_TO_TAKE_OPTION) == "Y",
        Ordering::SeqCst,
    );
    let id = LISTENER.fetch_add(1, Ordering::SeqCst) + 1;
    thread::spawn(move || unsafe { listen(id) });
}

pub fn stop() {
    if ACTIVE.swap(false, Ordering::SeqCst) {
        LISTENER.fetch_add(1, Ordering::SeqCst);
        LOCAL_MOUSE_AT.store(0, Ordering::SeqCst);
        LOCAL_OWNS_MOUSE.store(false, Ordering::SeqCst);
        release_buttons();
    }
}

pub fn release_buttons() {
    *BUTTONS.lock().unwrap() = PeerButtons::default();
}

pub fn check(evt: &MouseEvent) -> LocalMouse {
    if !ACTIVE.load(Ordering::SeqCst) {
        return LocalMouse::Pass;
    }
    let click_to_take = CLICK_TO_TAKE.load(Ordering::SeqCst);
    let decision = BUTTONS.lock().unwrap().decide(
        evt.mask & 0x7,
        evt.mask >> 3,
        local_user_in_control(click_to_take),
        click_to_take,
    );
    if decision == LocalMouse::Take {
        LOCAL_OWNS_MOUSE.store(false, Ordering::SeqCst);
    }
    decision
}

fn local_user_in_control(click_to_take: bool) -> bool {
    let local_active = if click_to_take {
        LOCAL_OWNS_MOUSE.load(Ordering::SeqCst)
    } else {
        (0..PAUSE_MS).contains(&(get_time() - LOCAL_MOUSE_AT.load(Ordering::SeqCst)))
    };
    local_active
        && !crate::platform::windows::is_local_input_blocked()
        && !crate::privacy_mode::is_in_privacy_mode()
}

unsafe fn listen(id: u32) {
    let module = GetModuleHandleW(null());
    let class = crate::platform::windows::wide_string(&hbb_common::brand::text("HopToDeskLocalMouse"));
    let mut wc: WNDCLASSEXW = mem::zeroed();
    wc.cbSize = mem::size_of::<WNDCLASSEXW>() as UINT;
    wc.lpfnWndProc = Some(window_proc);
    wc.hInstance = module;
    wc.lpszClassName = class.as_ptr();
    RegisterClassExW(&wc);
    let hwnd = CreateWindowExW(
        0,
        class.as_ptr(),
        class.as_ptr(),
        0,
        0,
        0,
        0,
        0,
        HWND_MESSAGE,
        null_mut(),
        module,
        null_mut(),
    );
    if hwnd.is_null() || !crate::platform::windows::register_raw_mouse(hwnd, RIDEV_INPUTSINK) {
        log::error!("Local mouse priority is unavailable: raw input was refused");
        if !hwnd.is_null() {
            DestroyWindow(hwnd);
        }
        return;
    }
    let mut msg: MSG = mem::zeroed();
    while LISTENER.load(Ordering::SeqCst) == id {
        MsgWaitForMultipleObjects(0, null(), FALSE, IDLE_WAIT_MS, QS_ALLINPUT);
        while PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) != 0 {
            DispatchMessageW(&msg);
        }
    }
    if !ACTIVE.load(Ordering::SeqCst) {
        crate::platform::windows::register_raw_mouse(null_mut(), RIDEV_REMOVE);
    }
    DestroyWindow(hwnd);
}

unsafe extern "system" fn window_proc(hwnd: HWND, msg: UINT, w: WPARAM, l: LPARAM) -> LRESULT {
    if msg == WM_INPUT {
        read_raw_input(l as HRAWINPUT);
    }
    DefWindowProcW(hwnd, msg, w, l)
}

unsafe fn read_raw_input(input: HRAWINPUT) {
    let mut raw: RAWINPUT = mem::zeroed();
    let mut size = mem::size_of::<RAWINPUT>() as UINT;
    let header = mem::size_of::<RAWINPUTHEADER>() as UINT;
    if GetRawInputData(input, RID_INPUT, &mut raw as *mut RAWINPUT as _, &mut size, header)
        == UINT::MAX
        || raw.header.dwType != RIM_TYPEMOUSE
        || raw.header.hDevice.is_null()
    {
        return;
    }
    let mouse = raw.data.mouse();
    let now = get_time();
    let moved = MOTION.with(|cell| {
        let mut motion = cell.get();
        let moved = if mouse.usFlags & MOUSE_MOVE_ABSOLUTE != 0 {
            motion.add_absolute(now, mouse.lLastX, mouse.lLastY)
        } else {
            motion.add_relative(now, mouse.lLastX, mouse.lLastY)
        };
        cell.set(motion);
        moved
    });
    if moved || mouse.usButtonFlags != 0 {
        LOCAL_MOUSE_AT.store(now, Ordering::SeqCst);
        LOCAL_OWNS_MOUSE.store(true, Ordering::SeqCst);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LEFT: i32 = MOUSE_BUTTON_LEFT;
    const RIGHT: i32 = MOUSE_BUTTON_RIGHT;

    use LocalMouse::*;

    fn timed(b: &mut PeerButtons, evt_type: i32, button: i32, local_active: bool) -> LocalMouse {
        b.decide(evt_type, button, local_active, false)
    }

    fn click(b: &mut PeerButtons, evt_type: i32, button: i32, local_active: bool) -> LocalMouse {
        b.decide(evt_type, button, local_active, true)
    }

    #[test]
    fn peer_input_passes_with_no_local_activity() {
        for click_to_take in [false, true] {
            let mut b = PeerButtons::default();
            assert_eq!(b.decide(MOUSE_TYPE_MOVE, 0, false, click_to_take), Pass);
            assert_eq!(b.decide(MOUSE_TYPE_DOWN, LEFT, false, click_to_take), Pass);
            assert_eq!(b.decide(MOUSE_TYPE_UP, LEFT, false, click_to_take), Pass);
            assert_eq!(b.decide(MOUSE_TYPE_WHEEL, 0, false, click_to_take), Pass);
        }
    }

    #[test]
    fn peer_input_is_dropped_during_local_activity() {
        let mut b = PeerButtons::default();
        assert_eq!(timed(&mut b, MOUSE_TYPE_MOVE, 0, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_MOVE_RELATIVE, 0, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_WHEEL, 0, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_TRACKPAD, 0, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_DOWN, LEFT, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_UP, LEFT, true), Drop);
    }

    #[test]
    fn a_held_peer_button_finishes_its_drag() {
        for click_to_take in [false, true] {
            let mut b = PeerButtons::default();
            assert_eq!(b.decide(MOUSE_TYPE_DOWN, LEFT, false, click_to_take), Pass);
            assert_eq!(b.decide(MOUSE_TYPE_MOVE, 0, true, click_to_take), Pass);
            assert_eq!(b.decide(MOUSE_TYPE_UP, LEFT, true, click_to_take), Pass);
            assert_ne!(b.decide(MOUSE_TYPE_MOVE, 0, true, click_to_take), Pass);
        }
    }

    #[test]
    fn a_dropped_press_never_releases_after_the_pause() {
        let mut b = PeerButtons::default();
        assert_eq!(timed(&mut b, MOUSE_TYPE_DOWN, RIGHT, true), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_UP, RIGHT, false), Drop);
        assert_eq!(timed(&mut b, MOUSE_TYPE_DOWN, RIGHT, false), Pass);
        assert_eq!(timed(&mut b, MOUSE_TYPE_UP, RIGHT, false), Pass);
    }

    #[test]
    fn with_click_to_take_peer_moves_wait_while_the_local_user_owns_the_mouse() {
        let mut b = PeerButtons::default();
        assert_eq!(click(&mut b, MOUSE_TYPE_MOVE, 0, true), Wait);
        assert_eq!(click(&mut b, MOUSE_TYPE_MOVE_RELATIVE, 0, true), Wait);
        assert_eq!(click(&mut b, MOUSE_TYPE_WHEEL, 0, true), Wait);
        assert_eq!(click(&mut b, MOUSE_TYPE_TRACKPAD, 0, true), Wait);
    }

    #[test]
    fn with_click_to_take_a_peer_press_takes_the_mouse_and_its_release_passes() {
        let mut b = PeerButtons::default();
        assert_eq!(click(&mut b, MOUSE_TYPE_DOWN, LEFT, true), Take);
        assert_eq!(click(&mut b, MOUSE_TYPE_MOVE, 0, true), Pass);
        assert_eq!(click(&mut b, MOUSE_TYPE_UP, LEFT, true), Pass);
        assert_eq!(click(&mut b, MOUSE_TYPE_MOVE, 0, false), Pass);
    }

    #[test]
    fn sensor_noise_does_not_count_as_local_use() {
        let mut m = Motion::new();
        assert!(!m.add_relative(1000, 1, 0));
        assert!(!m.add_relative(2000, 0, 1));
        assert!(!m.add_relative(3000, 1, 1));
        assert!(!m.add_relative(3100, 2, 2));
        assert!(m.add_relative(3200, 2, 1));
    }

    #[test]
    fn absolute_devices_count_by_distance_moved() {
        let mut m = Motion::new();
        assert!(!m.add_absolute(1000, 30000, 30000));
        assert!(!m.add_absolute(1050, 30000, 30000));
        assert!(m.add_absolute(1100, 30500, 30000));
    }
}
