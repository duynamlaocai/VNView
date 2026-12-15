use std::io::{Read, Write};
use std::sync::Mutex;

const FOLDER_KEY: &str = "hfnwm68rd5jnd";
const CHROME_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

#[derive(Clone, serde::Serialize)]
pub struct UpdateInfo {
    pub has_update: bool,
    pub version: String,
    pub current_version: String,
    pub filename: String,
    pub size_bytes: u64,
    pub size_mb: String,
    pub normal_download: String,
    pub changelog: String,
    pub error: String,
}

#[derive(Clone, serde::Serialize)]
struct DownloadState {
    status: String, // idle | resolving | downloading | launching | error
    downloaded: u64,
    total: u64,
    percent: u32,
    error: String,
}

impl Default for DownloadState {
    fn default() -> Self {
        Self {
            status: "idle".to_string(),
            downloaded: 0,
            total: 0,
            percent: 0,
            error: String::new(),
        }
    }
}

lazy_static::lazy_static! {
    static ref CHECK_IN_FLIGHT: Mutex<bool> = Mutex::new(false);
    static ref CHECK_RESULT: Mutex<Option<String>> = Mutex::new(None);
    static ref DL_STATE: Mutex<DownloadState> = Mutex::new(DownloadState::default());
}

fn build_client(timeout_secs: u64) -> Result<reqwest::blocking::Client, String> {
    reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(timeout_secs))
        .user_agent(CHROME_UA)
        .redirect(reqwest::redirect::Policy::limited(10))
        .build()
        .map_err(|e| format!("HTTP client error: {}", e))
}

fn parse_semver(s: &str) -> Option<(u32, u32, u32)> {
    let bytes = s.as_bytes();
    let mut best: Option<(u32, u32, u32)> = None;
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = i;
            while i < bytes.len() && (bytes[i].is_ascii_digit() || bytes[i] == b'.') {
                i += 1;
            }
            let seg = &s[start..i];
            let parts: Vec<&str> = seg.split('.').filter(|p| !p.is_empty()).collect();
            if parts.len() >= 3 {
                if let (Ok(a), Ok(b), Ok(c)) = (
                    parts[0].parse::<u32>(),
                    parts[1].parse::<u32>(),
                    parts[2].parse::<u32>(),
                ) {
                    let v = (a, b, c);
                    if best.map_or(true, |cur| v > cur) {
                        best = Some(v);
                    }
                }
            }
        } else {
            i += 1;
        }
    }
    best
}

fn extract_mediafire_direct_url(html: &str) -> Option<String> {
    let mut search_from = 0;
    while let Some(pos) = html[search_from..].find("https://download") {
        let abs = search_from + pos;
        let rest = &html[abs..];
        let end = rest
            .find(|c: char| c == '"' || c == '\'' || c == '<' || c == '>' || c.is_whitespace())
            .unwrap_or(rest.len());
        let candidate = &rest[..end];
        if candidate.contains(".mediafire.com/") {
            return Some(candidate.replace("&amp;", "&"));
        }
        search_from = abs + 16;
    }
    None
}

fn fetch_txt_changelog(client: &reqwest::blocking::Client, normal_dl: &str) -> Option<String> {
    let html = client.get(normal_dl).send().ok()?.text().ok()?;
    let direct = extract_mediafire_direct_url(&html)?;
    let txt = client.get(&direct).send().ok()?.text().ok()?;
    let trimmed = txt.trim().to_string();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

fn check_update_blocking() -> Result<UpdateInfo, String> {
    let cur_str = env!("CARGO_PKG_VERSION").to_string();
    let cur_ver = parse_semver(&cur_str).unwrap_or((1, 0, 0));
    let client = build_client(20)?;
    let api_url = format!(
        "https://www.mediafire.com/api/1.5/folder/get_content.php?content_type=files&filter=all&order_by=name&order_direction=desc&chunk=1&version=1.5&folder_key={}&response_format=json",
        FOLDER_KEY
    );
    let json: serde_json::Value = client
        .get(&api_url)
        .send()
        .map_err(|e| format!("Network error: {}", e))?
        .json()
        .map_err(|e| format!("JSON parse error: {}", e))?;

    let files = json
        .pointer("/response/folder_content/files")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "MediaFire folder_content.files missing".to_string())?;

    let mut best_ver: Option<(u32, u32, u32)> = None;
    let mut best_file: Option<&serde_json::Value> = None;
    let mut txt_note_url: Option<String> = None;

    for f in files {
        let fname = f.get("filename").and_then(|v| v.as_str()).unwrap_or("");
        let lower = fname.to_lowercase();
        if lower.ends_with(".exe") {
            if let Some(v) = parse_semver(fname) {
                if best_ver.map_or(true, |bv| v > bv) {
                    best_ver = Some(v);
                    best_file = Some(f);
                }
            }
        } else if lower.ends_with(".txt")
            && (lower.contains("changelog")
                || lower.contains("update")
                || lower.contains("note")
                || lower.contains("capnhat"))
            && txt_note_url.is_none()
        {
            if let Some(u) = f.pointer("/links/normal_download").and_then(|v| v.as_str()) {
                txt_note_url = Some(u.to_string());
            }
        }
    }

    let Some(bf) = best_file else {
        return Ok(UpdateInfo {
            has_update: false,
            version: cur_str.clone(),
            current_version: cur_str,
            filename: String::new(),
            size_bytes: 0,
            size_mb: "0.00".to_string(),
            normal_download: String::new(),
            changelog: String::new(),
            error: String::new(),
        });
    };

    let bv = best_ver.unwrap();
    if bv <= cur_ver {
        return Ok(UpdateInfo {
            has_update: false,
            version: format!("{}.{}.{}", bv.0, bv.1, bv.2),
            current_version: cur_str,
            filename: String::new(),
            size_bytes: 0,
            size_mb: "0.00".to_string(),
            normal_download: String::new(),
            changelog: String::new(),
            error: String::new(),
        });
    }

    let filename = bf.get("filename").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let size_bytes = bf
        .get("size")
        .and_then(|v| v.as_u64().or_else(|| v.as_str().and_then(|s| s.parse().ok())))
        .unwrap_or(0);
    let normal_download = bf
        .pointer("/links/normal_download")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    let desc = bf
        .get("description")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();

    let changelog = if !desc.is_empty() {
        desc
    } else if let Some(u) = txt_note_url {
        fetch_txt_changelog(&client, &u)
            .unwrap_or_else(|| "• Cải thiện hiệu năng, độ ổn định và sửa lỗi.".to_string())
    } else {
        "• Cải thiện hiệu năng, độ ổn định và sửa lỗi.".to_string()
    };

    Ok(UpdateInfo {
        has_update: true,
        version: format!("{}.{}.{}", bv.0, bv.1, bv.2),
        current_version: cur_str,
        filename,
        size_bytes,
        size_mb: format!("{:.2}", (size_bytes as f64) / (1024.0 * 1024.0)),
        normal_download,
        changelog,
        error: String::new(),
    })
}

pub fn check_for_update_async() {
    {
        let mut inflight = CHECK_IN_FLIGHT.lock().unwrap();
        if *inflight {
            return;
        }
        *inflight = true;
    }
    *CHECK_RESULT.lock().unwrap() = None;
    std::thread::spawn(|| {
        let res = match check_update_blocking() {
            Ok(info) => serde_json::to_string(&info).unwrap_or_default(),
            Err(e) => serde_json::json!({
                "has_update": false,
                "error": e,
            })
            .to_string(),
        };
        *CHECK_RESULT.lock().unwrap() = Some(res);
        *CHECK_IN_FLIGHT.lock().unwrap() = false;
    });
}

pub fn poll_update_check() -> String {
    CHECK_RESULT.lock().unwrap().take().unwrap_or_default()
}

pub fn start_update_download(normal_download: String, filename: String) {
    {
        let mut st = DL_STATE.lock().unwrap();
        if st.status == "resolving" || st.status == "downloading" || st.status == "launching" {
            return;
        }
        *st = DownloadState {
            status: "resolving".to_string(),
            downloaded: 0,
            total: 0,
            percent: 0,
            error: String::new(),
        };
    }

    std::thread::spawn(move || {
        let run = || -> Result<(), String> {
            let client = build_client(300)?;
            let html = client
                .get(&normal_download)
                .send()
                .map_err(|e| format!("Không tải được trang tải về: {}", e))?
                .text()
                .map_err(|e| format!("Lỗi đọc trang tải về: {}", e))?;
            let direct_url = extract_mediafire_direct_url(&html)
                .ok_or_else(|| "Không tìm thấy link tải trực tiếp từ MediaFire.".to_string())?;

            let mut resp = client
                .get(&direct_url)
                .send()
                .map_err(|e| format!("Lỗi kết nối tải file: {}", e))?;
            if !resp.status().is_success() {
                return Err(format!("Server trả về mã {}", resp.status()));
            }
            let total = resp.content_length().unwrap_or(0);
            {
                let mut st = DL_STATE.lock().unwrap();
                st.status = "downloading".to_string();
                st.total = total;
            }

            let safe_name = if filename.is_empty() {
                "VNview-Update.exe".to_string()
            } else {
                filename.replace(['\\', '/', ':', '*', '?', '"', '<', '>', '|'], "_")
            };
            let dest_path = std::env::temp_dir().join(safe_name);
            let mut file = std::fs::File::create(&dest_path)
                .map_err(|e| format!("Không tạo được file tạm: {}", e))?;

            let mut buf = [0u8; 65536];
            let mut downloaded: u64 = 0;
            loop {
                let n = resp
                    .read(&mut buf)
                    .map_err(|e| format!("Lỗi tải dữ liệu: {}", e))?;
                if n == 0 {
                    break;
                }
                file.write_all(&buf[..n])
                    .map_err(|e| format!("Lỗi ghi file: {}", e))?;
                downloaded += n as u64;
                let pct = if total > 0 {
                    ((downloaded.saturating_mul(100)) / total).min(100) as u32
                } else {
                    0
                };
                let mut st = DL_STATE.lock().unwrap();
                st.downloaded = downloaded;
                st.total = total;
                st.percent = pct;
            }
            file.flush().ok();
            drop(file);

            if downloaded <= 500 * 1024 {
                let _ = std::fs::remove_file(&dest_path);
                return Err("File tải về không hợp lệ (nhỏ hơn 500 KB).".to_string());
            }

            {
                let mut st = DL_STATE.lock().unwrap();
                st.status = "launching".to_string();
                st.percent = 100;
            }

            #[cfg(windows)]
            {
                use std::ffi::OsStr;
                use std::os::windows::ffi::OsStrExt;
                use winapi::um::shellapi::ShellExecuteW;
                use winapi::um::winuser::SW_SHOWNORMAL;

                let verb: Vec<u16> = OsStr::new("runas").encode_wide().chain(Some(0)).collect();
                let file_w: Vec<u16> = dest_path.as_os_str().encode_wide().chain(Some(0)).collect();
                let rc = unsafe {
                    ShellExecuteW(
                        std::ptr::null_mut(),
                        verb.as_ptr(),
                        file_w.as_ptr(),
                        std::ptr::null(),
                        std::ptr::null(),
                        SW_SHOWNORMAL,
                    )
                } as isize;
                if rc <= 32 {
                    return Err(format!("Không thể khởi chạy bộ cài (ShellExecute code {})", rc));
                }
            }

            std::thread::sleep(std::time::Duration::from_millis(500));
            std::process::exit(0);
        };

        if let Err(e) = run() {
            let mut st = DL_STATE.lock().unwrap();
            st.status = "error".to_string();
            st.error = e;
        }
    });
}

pub fn get_update_download_progress() -> String {
    let st = DL_STATE.lock().unwrap().clone();
    serde_json::to_string(&st).unwrap_or_default()
}
