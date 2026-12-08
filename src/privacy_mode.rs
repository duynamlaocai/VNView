#[cfg(windows)]
use crate::platform::is_installed;
use crate::ui_interface::get_option;
#[cfg(windows)]
use crate::{
    display_service,
    ipc::{connect, Data},
};
#[cfg(windows)]
use hbb_common::tokio;
use hbb_common::{
    anyhow::anyhow,
    bail, lazy_static,
    tokio::sync::oneshot,
    ResultType,
};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

#[cfg(windows)]
pub mod win_exclude_from_capture;
#[cfg(windows)]
mod win_input;
#[cfg(windows)]
pub mod win_mag;
#[cfg(windows)]
pub mod win_topmost_window;
#[cfg(windows)]
pub mod win_inline_privacy;

#[cfg(target_os = "macos")]
pub mod macos;

#[cfg(any(target_os = "linux", target_os = "freebsd"))]
pub mod linux;
#[cfg(target_os = "linux")]
pub mod linux_backlight;
#[cfg(target_os = "linux")]
pub mod linux_blackout;

#[cfg(windows)]
mod win_virtual_display;
#[cfg(windows)]
pub use win_virtual_display::{check_privacy_mode, restore_reg_connectivity};

pub const INVALID_PRIVACY_MODE_CONN_ID: i32 = 0;
pub const OCCUPIED: &'static str = "Privacy occupied by another one.";
pub const TURN_OFF_OTHER_ID: &'static str =
    "Failed to turn off privacy mode that belongs to someone else.";
pub const NO_PHYSICAL_DISPLAYS: &'static str = "no_need_privacy_mode_no_physical_displays_tip";

pub const PRIVACY_MODE_IMPL_WIN_MAG: &str = "privacy_mode_impl_mag";
pub const PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE: &str = "privacy_mode_impl_exclude_from_capture";
pub const PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY: &str = "privacy_mode_impl_virtual_display";
pub const PRIVACY_MODE_IMPL_WIN_INLINE: &str = "privacy_mode_impl_inline";

#[derive(Debug, Serialize, Deserialize, Clone)]
#[serde(tag = "t", content = "c")]
pub enum PrivacyModeState {
    OffSucceeded,
    OffByPeer,
    OffUnknown,
}

pub trait PrivacyMode: Sync + Send {
    fn is_async_privacy_mode(&self) -> bool;
    
    fn init(&self) -> ResultType<()>;
    fn clear(&mut self);
    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool>;
    fn turn_off_privacy(&mut self, conn_id: i32, state: Option<PrivacyModeState>)
        -> ResultType<()>;

    fn pre_conn_id(&self) -> i32;

    fn get_impl_key(&self) -> &str;

    #[inline]
    fn check_on_conn_id(&self, conn_id: i32) -> ResultType<bool> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id == conn_id {
            return Ok(true);
        }
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            bail!(OCCUPIED);
        }
        Ok(false)
    }

    #[inline]
    fn check_off_conn_id(&self, conn_id: i32) -> ResultType<()> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && pre_conn_id != conn_id
        {
            bail!(TURN_OFF_OTHER_ID)
        }
        Ok(())
    }
}

lazy_static::lazy_static! {
    pub static ref DEFAULT_PRIVACY_MODE_IMPL: String = {
        #[cfg(windows)]
        {
            if !crate::platform::is_x64() {
                if win_exclude_from_capture::is_supported() {
                    PRIVACY_MODE_IMPL_WIN_INLINE.to_owned()
                } else {
                    "".to_owned()
                }
            } else if win_exclude_from_capture::is_supported() {
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE.to_owned()
            } else if display_service::is_privacy_mode_mag_supported() {
                PRIVACY_MODE_IMPL_WIN_MAG.to_owned()
            } else if is_installed() {
                PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY.to_owned()
            } else {
                "".to_owned()
            }
        }
        #[cfg(not(windows))]
        {
            #[cfg(target_os = "macos")]
            {
                macos::PRIVACY_MODE_IMPL.to_owned()
            }
            #[cfg(any(target_os = "linux", target_os = "freebsd"))]
            {
                if linux::is_supported() {
                    linux::PRIVACY_MODE_IMPL.to_owned()
                } else {
                    "".to_owned()
                }
            }
            #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "freebsd")))]
            {
                "".to_owned()
            }
        }
    };

    static ref PRIVACY_MODE: Arc<Mutex<Option<Box<dyn PrivacyMode>>>> = {
        let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
        if !get_supported_privacy_mode_impl().iter().any(|(k, _)| k == &cur_impl) {
            cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
        }

        let privacy_mode = match PRIVACY_MODE_CREATOR.lock().unwrap().get(&(&cur_impl as &str)) {
            Some(creator) => Some(creator(&cur_impl)),
            None => None,
        };
        Arc::new(Mutex::new(privacy_mode))
    };
}

pub type PrivacyModeCreator = fn(impl_key: &str) -> Box<dyn PrivacyMode>;
lazy_static::lazy_static! {
    static ref PRIVACY_MODE_CREATOR: Arc<Mutex<HashMap<&'static str, PrivacyModeCreator>>> = {
        #[cfg(any(target_os = "macos", target_os = "linux", target_os = "freebsd"))]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(not(any(windows, target_os = "macos", target_os = "linux", target_os = "freebsd")))]
        let map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(target_os = "macos")]
        {
            map.insert(macos::PRIVACY_MODE_IMPL, |impl_key: &str| {
                Box::new(macos::PrivacyModeImpl::new(impl_key))
            });
        }
        #[cfg(any(target_os = "linux", target_os = "freebsd"))]
        {
            if linux::is_supported() {
                map.insert(linux::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(linux::PrivacyModeImpl::new(impl_key))
                });
            }
        }
        #[cfg(windows)]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(windows)]
        {
            if win_exclude_from_capture::is_supported() {
                map.insert(win_exclude_from_capture::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_inline_privacy::PrivacyModeImpl::new(impl_key))
                });
            } else {
                map.insert(win_mag::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_mag::PrivacyModeImpl::new(impl_key))
                });
            }

            map.insert(win_virtual_display::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_virtual_display::PrivacyModeImpl::new(impl_key))
                });

            if !crate::platform::is_x64() && win_exclude_from_capture::is_supported() {
                map.insert(win_inline_privacy::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_inline_privacy::PrivacyModeImpl::new(impl_key))
                });
            }
        }
        Arc::new(Mutex::new(map))
    };
}

#[inline]
pub fn init() -> Option<ResultType<()>> {
    Some(PRIVACY_MODE.lock().unwrap().as_ref()?.init())
}

#[inline]
pub fn clear() -> Option<()> {
    Some(PRIVACY_MODE.lock().unwrap().as_mut()?.clear())
}

#[inline]
pub fn switch(impl_key: &str) {
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        if privacy_mode.get_impl_key() == impl_key {
            return;
        }
    }

    if let Some(creator) = PRIVACY_MODE_CREATOR.lock().unwrap().get(impl_key) {
        *privacy_mode_lock = Some(creator(impl_key));
    }
}

fn get_supported_impl(impl_key: &str) -> String {
    let supported_impls = get_supported_privacy_mode_impl();
    if supported_impls.iter().any(|(k, _)| k == &impl_key) {
        return impl_key.to_owned();
    };
    // TODO: Is it a good idea to use fallback here? Because user do not know the fallback.
    // fallback
    let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
    if !get_supported_privacy_mode_impl()
        .iter()
        .any(|(k, _)| k == &cur_impl)
    {
        // fallback
        cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
    }
    cur_impl
}

pub async fn turn_on_privacy(impl_key: &str, conn_id: i32) -> Option<ResultType<bool>> {
	if is_async_privacy_mode() {
        turn_on_privacy_async(impl_key.to_string(), conn_id).await
    } else {
		turn_on_privacy_sync(impl_key, conn_id)
    }
}

#[inline]
fn is_async_privacy_mode() -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map_or(false, |m| m.is_async_privacy_mode())
}

#[inline]
async fn turn_on_privacy_async(impl_key: String, conn_id: i32) -> Option<ResultType<bool>> {
    let (tx, rx) = oneshot::channel();
    std::thread::spawn(move || {
        let res = turn_on_privacy_sync(&impl_key, conn_id);
        let _ = tx.send(res);
    });
    // Wait at most 7.5 seconds for the result.
    // Some laptops may take time to plug in a virtual display.
    match hbb_common::timeout(7500, rx).await {
        Ok(res) => match res {
            Ok(res) => res,
            Err(e) => Some(Err(anyhow!(e.to_string()))),
        },
        Err(e) => Some(Err(anyhow!(e.to_string()))),
    }
}

fn turn_on_privacy_sync(impl_key: &str, conn_id: i32) -> Option<ResultType<bool>> {
    // Check if privacy mode is already on or occupied by another one
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();

    // Check or switch privacy mode implementation
    let impl_key = get_supported_impl(impl_key);

    let mut cur_impl_key = "".to_string();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        cur_impl_key = privacy_mode.get_impl_key().to_string();
        let check_on_conn_id = privacy_mode.check_on_conn_id(conn_id);
        match check_on_conn_id.as_ref() {
            Ok(true) => {
                if cur_impl_key == impl_key {
                    // Same peer, same implementation.
                    return Some(Ok(true));
                } else {
                    // Same peer, switch to new implementation.
                }
            }
            Err(_) => return Some(check_on_conn_id),
            _ => {}
        }
    }
    if cur_impl_key != impl_key {
        if let Some(creator) = PRIVACY_MODE_CREATOR
            .lock()
            .unwrap()
            .get(&(&impl_key as &str))
        {
            if let Some(privacy_mode) = privacy_mode_lock.as_mut() {
                privacy_mode.clear();
            }

            *privacy_mode_lock = Some(creator(&impl_key));
        } else {
            return Some(Err(anyhow!("Unsupported privacy mode: {}", impl_key)));
        }
    }
    // turn on privacy mode
    Some(privacy_mode_lock.as_mut()?.turn_on_privacy(conn_id))
}

#[inline]
pub fn turn_off_privacy(conn_id: i32, state: Option<PrivacyModeState>) -> Option<ResultType<()>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_mut()?
            .turn_off_privacy(conn_id, state),
    )
}

#[inline]
pub fn check_on_conn_id(conn_id: i32) -> Option<ResultType<bool>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_ref()?
            .check_on_conn_id(conn_id),
    )
}

#[cfg(windows)]
#[tokio::main(flavor = "current_thread")]
async fn set_privacy_mode_state(
    conn_id: i32,
    state: PrivacyModeState,
    impl_key: String,
    ms_timeout: u64,
) -> ResultType<()> {
    let mut c = connect(ms_timeout, "_cm").await?;
    c.send(&Data::PrivacyModeState((conn_id, state, impl_key)))
        .await
}

pub fn get_supported_privacy_mode_impl() -> Vec<(&'static str, &'static str)> {
    #[cfg(target_os = "windows")]
    {
        let mut vec_impls = Vec::new();
        if !crate::platform::is_x64() {
            if win_exclude_from_capture::is_supported() {
                vec_impls.push((
                    PRIVACY_MODE_IMPL_WIN_INLINE,
                    "privacy_mode_impl_mag_tip",
                ));
            }
            return vec_impls;
        }

        if win_exclude_from_capture::is_supported() {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE,
                "privacy_mode_impl_mag_tip",
            ));
        } else {
            if display_service::is_privacy_mode_mag_supported() {
                vec_impls.push((PRIVACY_MODE_IMPL_WIN_MAG, "privacy_mode_impl_mag_tip"));
            }
        }

        if is_installed() && crate::platform::windows::is_self_service_running() {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY,
                "privacy_mode_impl_virtual_display_tip",
            ));
        }

        vec_impls
    }
    #[cfg(target_os = "macos")]
    {
        // No translation is intended for privacy_mode_impl_macos_tip as it is a 
        // placeholder for macOS specific privacy mode implementation which currently
        // doesn't provide multiple modes like Windows does.
        vec![(macos::PRIVACY_MODE_IMPL, "privacy_mode_impl_macos_tip")]
    }
    #[cfg(any(target_os = "linux", target_os = "freebsd"))]
    {
        if linux::is_supported() {
            vec![(linux::PRIVACY_MODE_IMPL, "privacy_mode_impl_linux_tip")]
        } else {
            Vec::new()
        }
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux", target_os = "freebsd")))]
    {
        Vec::new()
    }
}

#[inline]
pub fn get_cur_impl_key() -> Option<String> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key().to_owned())
}

#[inline]
pub fn is_current_privacy_mode_impl(impl_key: &str) -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key() == impl_key)
        .unwrap_or(false)
}

#[inline]
#[cfg(not(windows))]
pub fn check_privacy_mode_err(
    _privacy_mode_id: i32,
    _display_idx: usize,
    _timeout_millis: u64,
) -> String {
    "".to_owned()
}

#[inline]
#[cfg(windows)]
pub fn check_privacy_mode_err(
    privacy_mode_id: i32,
    display_idx: usize,
    timeout_millis: u64,
) -> String {
    // win magnifier implementation requires a test of creating a capturer.
    if is_current_privacy_mode_impl(PRIVACY_MODE_IMPL_WIN_MAG) {
        crate::video_service::test_create_capturer(privacy_mode_id, display_idx, timeout_millis)
    } else {
        "".to_owned()
    }
}

#[inline]
pub fn is_privacy_mode_supported() -> bool {
    !DEFAULT_PRIVACY_MODE_IMPL.is_empty()
}

#[inline]
pub fn is_privacy_mode_available_now() -> bool {
    #[cfg(windows)]
    {
        if crate::platform::is_win7() && crate::platform::is_dwm_composition_enabled() {
            return false;
        }
    }
    is_privacy_mode_supported()
}

#[inline]
pub fn get_privacy_mode_conn_id() -> Option<i32> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id())
}

#[inline]
pub fn is_in_privacy_mode() -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id() != INVALID_PRIVACY_MODE_CONN_ID)
        .unwrap_or(false)
}

#[cfg(windows)]
mod win_privacy_image {
    use hbb_common::config::Config;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Mutex;
    use windows::Win32::Foundation::{COLORREF, RECT};
    use windows::Win32::Graphics::Gdi::{
        CreateCompatibleDC, CreateDIBSection, CreateFontW, CreateSolidBrush, DeleteDC,
        DeleteObject, DrawTextW, FillRect, SelectObject, SetBkMode, SetTextColor, BITMAPINFO,
        BITMAPINFOHEADER, BI_RGB, DEFAULT_CHARSET, DIB_RGB_COLORS, DT_CENTER, DT_NOPREFIX,
        DT_VCENTER, DT_WORDBREAK, FONT_CLIP_PRECISION, FONT_OUTPUT_PRECISION,
        FONT_QUALITY, FW_BOLD, FW_NORMAL, HGDIOBJ, TRANSPARENT,
    };

    const MAX_MAP_BYTES: usize = 2 * 1024 * 1024;
    static MAP_VIEW: AtomicUsize = AtomicUsize::new(0);
    static DEFAULT_PNG: Mutex<Vec<u8>> = Mutex::new(Vec::new());

    fn parse_hex_colorref(hex: &str, default_rgb: (u8, u8, u8)) -> COLORREF {
        let s = hex.trim().trim_start_matches('#');
        let (r, g, b) = if s.len() == 6 {
            let r = u8::from_str_radix(&s[0..2], 16).unwrap_or(default_rgb.0);
            let g = u8::from_str_radix(&s[2..4], 16).unwrap_or(default_rgb.1);
            let b = u8::from_str_radix(&s[4..6], 16).unwrap_or(default_rgb.2);
            (r, g, b)
        } else {
            default_rgb
        };
        COLORREF((r as u32) | ((g as u32) << 8) | ((b as u32) << 16))
    }

    fn draw_bg_image(bits: *mut std::ffi::c_void, dst_w: i32, dst_h: i32, path: &str) -> bool {
        let Ok(bytes) = std::fs::read(path) else {
            return false;
        };
        let Some((src_w, src_h, rgba)) = wireui::engine::paint::decode_image(&bytes) else {
            return false;
        };
        if src_w == 0 || src_h == 0 || rgba.len() < (src_w as usize * src_h as usize * 4) {
            return false;
        }
        let sw = src_w as f64;
        let sh = src_h as f64;
        let dw = dst_w as f64;
        let dh = dst_h as f64;
        let scale = (dw / sw).max(dh / sh);
        let crop_w = dw / scale;
        let crop_h = dh / scale;
        let off_x = (sw - crop_w) * 0.5;
        let off_y = (sh - crop_h) * 0.5;
        unsafe {
            let dst = std::slice::from_raw_parts_mut(bits as *mut u8, (dst_w * dst_h * 4) as usize);
            for y in 0..dst_h {
                let sy = ((off_y + (y as f64 + 0.5) / scale) as usize).min(src_h as usize - 1);
                let row_dst = (y as usize) * (dst_w as usize) * 4;
                let row_src = sy * (src_w as usize) * 4;
                for x in 0..dst_w {
                    let sx = ((off_x + (x as f64 + 0.5) / scale) as usize).min(src_w as usize - 1);
                    let sp = row_src + sx * 4;
                    let dp = row_dst + (x as usize) * 4;
                    dst[dp] = rgba[sp + 2];     // B
                    dst[dp + 1] = rgba[sp + 1]; // G
                    dst[dp + 2] = rgba[sp];     // R
                    dst[dp + 3] = 255;          // A
                }
            }
        }
        true
    }

    fn render_custom_png_sized(
        w: i32,
        h: i32,
        title: &str,
        detail: &str,
        fg_hex: &str,
        bg_hex: &str,
        bg_image: &str,
    ) -> Option<Vec<u8>> {
        let bg = parse_hex_colorref(bg_hex, (0, 0, 0));
        let fg = parse_hex_colorref(fg_hex, (255, 255, 255));
        let s = w as f64 / 3440.0;

        unsafe {
            let hdc = CreateCompatibleDC(None);
            if hdc.is_invalid() {
                return None;
            }
            let bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w,
                    biHeight: -h,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits: *mut std::ffi::c_void = std::ptr::null_mut();
            let hbm = CreateDIBSection(Some(hdc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0).ok()?;
            if bits.is_null() {
                let _ = DeleteObject(HGDIOBJ(hbm.0));
                let _ = DeleteDC(hdc);
                return None;
            }
            let old_bm = SelectObject(hdc, HGDIOBJ(hbm.0));

            let has_img = !bg_image.is_empty() && draw_bg_image(bits, w, h, bg_image);
            if !has_img {
                let brush = CreateSolidBrush(bg);
                let full_rc = RECT { left: 0, top: 0, right: w, bottom: h };
                FillRect(hdc, &full_rc, brush);
                let _ = DeleteObject(HGDIOBJ(brush.0));
            }

            SetBkMode(hdc, TRANSPARENT);
            SetTextColor(hdc, fg);

            let face: Vec<u16> = "Segoe UI\0".encode_utf16().collect();
            let hfont = CreateFontW(
                (72.0 * s) as i32, 0, 0, 0, FW_BOLD.0 as i32, 0, 0, 0,
                DEFAULT_CHARSET, FONT_OUTPUT_PRECISION(0), FONT_CLIP_PRECISION(0), FONT_QUALITY(0), 0,
                windows::core::PCWSTR(face.as_ptr()),
            );
            let old_font = SelectObject(hdc, HGDIOBJ(hfont.0));

            let mut main_u16: Vec<u16> = title.encode_utf16().collect();
            let mut main_rc = RECT {
                left: (160.0 * s) as i32,
                top: (460.0 * s) as i32,
                right: w - (160.0 * s) as i32,
                bottom: (650.0 * s) as i32,
            };
            DrawTextW(hdc, &mut main_u16, &mut main_rc, DT_CENTER | DT_VCENTER | DT_WORDBREAK | DT_NOPREFIX);

            let hsub = CreateFontW(
                (42.0 * s) as i32, 0, 0, 0, FW_NORMAL.0 as i32, 0, 0, 0,
                DEFAULT_CHARSET, FONT_OUTPUT_PRECISION(0), FONT_CLIP_PRECISION(0), FONT_QUALITY(0), 0,
                windows::core::PCWSTR(face.as_ptr()),
            );
            SelectObject(hdc, HGDIOBJ(hsub.0));
            let mut sub_u16: Vec<u16> = detail.encode_utf16().collect();
            let mut sub_rc = RECT {
                left: (200.0 * s) as i32,
                top: (660.0 * s) as i32,
                right: w - (200.0 * s) as i32,
                bottom: (960.0 * s) as i32,
            };
            DrawTextW(hdc, &mut sub_u16, &mut sub_rc, DT_CENTER | DT_WORDBREAK | DT_NOPREFIX);

            SelectObject(hdc, old_font);
            let _ = DeleteObject(HGDIOBJ(hfont.0));
            let _ = DeleteObject(HGDIOBJ(hsub.0));

            let px_count = (w * h) as usize;
            let src = std::slice::from_raw_parts(bits as *const u8, px_count * 4);
            let mut rgba = Vec::with_capacity(px_count * 4);
            for chunk in src.chunks_exact(4) {
                rgba.push(chunk[2]);
                rgba.push(chunk[1]);
                rgba.push(chunk[0]);
                rgba.push(255);
            }

            SelectObject(hdc, old_bm);
            let _ = DeleteObject(HGDIOBJ(hbm.0));
            let _ = DeleteDC(hdc);

            let mut out = Vec::new();
            repng::encode(&mut out, w as u32, h as u32, &rgba).ok()?;
            Some(out)
        }
    }

    fn render_custom_png(
        title: &str,
        detail: &str,
        fg_hex: &str,
        bg_hex: &str,
        bg_image: &str,
    ) -> Option<Vec<u8>> {
        render_custom_png_sized(1920, 804, title, detail, fg_hex, bg_hex, bg_image)
    }

    fn ensure_mapped() -> *mut u8 {
        let cur = MAP_VIEW.load(Ordering::SeqCst);
        if cur != 0 {
            return cur as *mut u8;
        }
        unsafe {
            let name = b"Local\\PrivacyModeImage\0".as_ptr() as *const i8;
            let mut handle = winapi::um::winbase::OpenFileMappingA(0xF001F, 0, name);
            if handle.is_null() {
                handle = winapi::um::winbase::CreateFileMappingA(
                    winapi::um::handleapi::INVALID_HANDLE_VALUE,
                    std::ptr::null_mut(),
                    winapi::um::winnt::PAGE_READWRITE,
                    0,
                    MAX_MAP_BYTES as u32,
                    name,
                );
            }
            if handle.is_null() {
                return std::ptr::null_mut();
            }
            let view = winapi::um::memoryapi::MapViewOfFile(handle, 0xF001F, 0, 0, MAX_MAP_BYTES);
            if view.is_null() {
                return std::ptr::null_mut();
            }
            MAP_VIEW.store(view as usize, Ordering::SeqCst);
            view as *mut u8
        }
    }

    pub fn share(default_png: &[u8]) {
        {
            let mut guard = DEFAULT_PNG.lock().unwrap();
            if guard.is_empty() {
                *guard = default_png.to_vec();
            }
        }
        ensure_mapped();
        update();
    }

    pub fn update() {
        let custom_text = Config::get_option("privacy-mode-text");
        let custom_detail = Config::get_option("privacy-mode-detail");
        let custom_fg = Config::get_option("privacy-mode-fg-color");
        let custom_bg = Config::get_option("privacy-mode-bg-color");
        let custom_bg_img = Config::get_option("privacy-mode-bg-image");
        update_with(custom_text, custom_detail, custom_fg, custom_bg, custom_bg_img);
    }

    pub fn update_with(
        custom_text: String,
        custom_detail: String,
        custom_fg: String,
        custom_bg: String,
        custom_bg_img: String,
    ) {
        let ptr = ensure_mapped();
        if ptr.is_null() {
            return;
        }
        let custom_png = if !custom_text.is_empty()
            || !custom_detail.is_empty()
            || !custom_fg.is_empty()
            || !custom_bg.is_empty()
            || !custom_bg_img.is_empty()
        {
            let txt = if custom_text.is_empty() {
                "HỆ THỐNG ĐANG ĐƯỢC BẢO TRÌ TỪ XA BỞI DUY NAM"
            } else {
                &custom_text
            };
            let detail = if custom_detail.is_empty() {
                "Đã khóa bàn phím & chuột để bảo vệ dữ liệu.\nVui lòng không ngắt kết nối thiết bị khi đang xử lý  0901756639... !"
            } else {
                &custom_detail
            };
            let fg = if custom_fg.is_empty() { "#FFFFFF" } else { &custom_fg };
            let bg = if custom_bg.is_empty() { "#000000" } else { &custom_bg };
            render_custom_png(txt, detail, fg, bg, &custom_bg_img)
        } else {
            None
        };

        let guard = DEFAULT_PNG.lock().unwrap();
        let bytes: &[u8] = match custom_png.as_deref() {
            Some(b) if b.len() <= MAX_MAP_BYTES => b,
            _ => &guard,
        };
        if !bytes.is_empty() && bytes.len() <= MAX_MAP_BYTES {
            unsafe {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
            }
        }
    }
}

#[cfg(windows)]
pub fn share_privacy_mode_image(default_png: &[u8]) {
    win_privacy_image::share(default_png);
}

#[cfg(windows)]
pub fn update_privacy_mode_image() {
    win_privacy_image::update();
}

#[cfg(windows)]
pub fn update_privacy_mode_image_with(
    title: String,
    detail: String,
    fg: String,
    bg: String,
    bg_img: String,
) {
    win_privacy_image::update_with(title, detail, fg, bg, bg_img);
}
