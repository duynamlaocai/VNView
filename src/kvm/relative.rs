use super::*;

pub fn available(session: &Session<RemoteUiHandler>) -> bool {
    platform::SUPPORTED
        && session.is_default()
        && *session.server_keyboard_enabled.read().unwrap()
        && !session.lc.read().unwrap().get_toggle_option("view-only")
}

pub fn start() -> String {
    let Some(session) = CUR_SESSION.lock().unwrap().clone() else {
        return "unavailable".to_owned();
    };
    if !available(&session) {
        return "unavailable".to_owned();
    }
    if !platform::permitted() {
        return "permission".to_owned();
    }
    #[cfg(target_os = "macos")]
    crate::keyboard::client::restart_grab_loop_if_stopped();
    stop();
    let (tx, rx) = mpsc::channel();
    *TX.lock().unwrap() = Some(tx);
    reset_keys();
    HOTKEY_ESC_DOWN.store(false, Ordering::SeqCst);
    ON.store(true, Ordering::SeqCst);
    let thread = std::thread::spawn(move || run(session, rx));
    *RUNNING.lock().unwrap() = Some(Running { thread, _lock: None });
    log::info!("Relative mouse: on");
    String::new()
}

fn run(session: Session<RemoteUiHandler>, rx: mpsc::Receiver<Msg>) {
    let home = cursor_pos();
    let Some(anchor) = primary_center(&platform::local_screens()).or(home) else {
        finish("no local screen");
        return;
    };
    let Some((capture, anchor)) = platform::start_capture(anchor) else {
        log::error!("Relative mouse: could not capture the local mouse");
        finish("capture failed");
        return;
    };
    #[cfg(any(target_os = "windows", target_os = "macos"))]
    rdev::rehook_keyboard();
    reset_keys();
    AWAY.store(true, Ordering::SeqCst);
    let mut pointer = Pointer::new(&session);
    let mut delta = (0.0, 0.0);
    let mut lost = 0;
    let mut checked_at = Instant::now();
    let ended = loop {
        match rx.recv_timeout(TICK) {
            Ok(Msg::Move(dx, dy)) => {
                delta.0 += dx;
                delta.1 += dy;
            }
            Ok(Msg::Button(button, down)) => {
                flush(&session, &mut delta);
                pointer.button(&session, button, down);
            }
            Ok(Msg::Wheel(dx, dy, pixels)) => {
                flush(&session, &mut delta);
                pointer.wheel(&session, dx, dy, pixels);
            }
            Ok(Msg::Hotkey) => break Some("hotkey"),
            Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break None,
        }
        flush(&session, &mut delta);
        if checked_at.elapsed() >= CHECK_EVERY {
            checked_at = Instant::now();
            if platform::input_blocked() {
                break Some("local screen locked or secure desktop");
            }
            if capture_lost(anchor, &mut lost) {
                break Some("local mouse capture lost");
            }
        }
    };
    AWAY.store(false, Ordering::SeqCst);
    platform::stop_capture(capture, home.unwrap_or(anchor));
    pointer.release(&session);
    match ended {
        Some(reason) => finish(reason),
        None => log::info!("Relative mouse: off"),
    }
}

fn flush(session: &Session<RemoteUiHandler>, delta: &mut (f64, f64)) {
    let (x, y) = (delta.0.trunc(), delta.1.trunc());
    if x != 0.0 || y != 0.0 {
        delta.0 -= x;
        delta.1 -= y;
        send_mouse(session, MOUSE_TYPE_MOVE_RELATIVE, x as i32, y as i32);
    }
}

fn finish(reason: &str) {
    *TX.lock().unwrap() = None;
    ON.store(false, Ordering::SeqCst);
    reset_keys();
    log::info!("Relative mouse: off ({})", reason);
    notify("relative-off");
}
