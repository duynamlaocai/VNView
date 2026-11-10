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
const PAUSE_MS: i64 = 1000;
const MOTION_WINDOW_MS: i64 = 250;
const MOTION_THRESHOLD: i64 = 8;
const IDLE_WAIT_MS: u32 = 500;

static ACTIVE: AtomicBool = AtomicBool::new(false);
static LISTENER: AtomicU32 = AtomicU32::new(0);
static LOCAL_MOUSE_AT: AtomicI64 = AtomicI64::new(0);

lazy_static::lazy_static! {
    static ref BUTTONS: Mutex<PeerButtons> = Default::default();
}

thread_local! {
    static MOTION: Cell<Motion> = const { Cell::new(Motion::new()) };
}

#[derive(Default)]
struct PeerButtons {
    passed: i32,
    dropped: i32,
}

impl PeerButtons {
    fn blocks(&mut self, evt_type: i32, button: i32, local_active: bool) -> bool {
        let paused = local_active && self.passed == 0;
        match evt_type {
            MOUSE_TYPE_DOWN if paused => {
                self.dropped |= button;
                true
            }
            MOUSE_TYPE_DOWN => {
                self.passed |= button;
                false
            }
            MOUSE_TYPE_UP if self.dropped & button != 0 => {
                self.dropped &= !button;
                true
            }
            MOUSE_TYPE_UP => {
                self.passed &= !button;
                false
            }
            _ => paused,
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
    let id = LISTENER.fetch_add(1, Ordering::SeqCst) + 1;
    thread::spawn(move || unsafe { listen(id) });
}

pub fn stop() {
    if ACTIVE.swap(false, Ordering::SeqCst) {
        LISTENER.fetch_add(1, Ordering::SeqCst);
        LOCAL_MOUSE_AT.store(0, Ordering::SeqCst);
        release_buttons();
    }
}

pub fn release_buttons() {
    *BUTTONS.lock().unwrap() = PeerButtons::default();
}

pub fn blocks(evt: &MouseEvent) -> bool {
    if !ACTIVE.load(Ordering::SeqCst) {
        return false;
    }
    BUTTONS
        .lock()
        .unwrap()
        .blocks(evt.mask & 0x7, evt.mask >> 3, local_user_in_control())
}

fn local_user_in_control() -> bool {
    let idle = get_time() - LOCAL_MOUSE_AT.load(Ordering::SeqCst);
    (0..PAUSE_MS).contains(&idle)
        && !crate::platform::windows::is_local_input_blocked()
        && !crate::privacy_mode::is_in_privacy_mode()
}

unsafe fn listen(id: u32) {
    let module = GetModuleHandleW(null());
    let class = crate::platform::windows::wide_string("HopToDeskLocalMouse");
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
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LEFT: i32 = MOUSE_BUTTON_LEFT;
    const RIGHT: i32 = MOUSE_BUTTON_RIGHT;

    #[test]
    fn peer_input_passes_with_no_local_activity() {
        let mut b = PeerButtons::default();
        assert!(!b.blocks(MOUSE_TYPE_MOVE, 0, false));
        assert!(!b.blocks(MOUSE_TYPE_DOWN, LEFT, false));
        assert!(!b.blocks(MOUSE_TYPE_UP, LEFT, false));
        assert!(!b.blocks(MOUSE_TYPE_WHEEL, 0, false));
    }

    #[test]
    fn peer_input_is_dropped_during_local_activity() {
        let mut b = PeerButtons::default();
        assert!(b.blocks(MOUSE_TYPE_MOVE, 0, true));
        assert!(b.blocks(MOUSE_TYPE_MOVE_RELATIVE, 0, true));
        assert!(b.blocks(MOUSE_TYPE_WHEEL, 0, true));
        assert!(b.blocks(MOUSE_TYPE_TRACKPAD, 0, true));
        assert!(b.blocks(MOUSE_TYPE_DOWN, LEFT, true));
        assert!(b.blocks(MOUSE_TYPE_UP, LEFT, true));
    }

    #[test]
    fn a_held_peer_button_finishes_its_drag() {
        let mut b = PeerButtons::default();
        assert!(!b.blocks(MOUSE_TYPE_DOWN, LEFT, false));
        assert!(!b.blocks(MOUSE_TYPE_MOVE, 0, true));
        assert!(!b.blocks(MOUSE_TYPE_UP, LEFT, true));
        assert!(b.blocks(MOUSE_TYPE_MOVE, 0, true));
    }

    #[test]
    fn a_dropped_press_never_releases_after_the_pause() {
        let mut b = PeerButtons::default();
        assert!(b.blocks(MOUSE_TYPE_DOWN, RIGHT, true));
        assert!(b.blocks(MOUSE_TYPE_UP, RIGHT, false));
        assert!(!b.blocks(MOUSE_TYPE_DOWN, RIGHT, false));
        assert!(!b.blocks(MOUSE_TYPE_UP, RIGHT, false));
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
