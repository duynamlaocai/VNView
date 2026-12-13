use hbb_common::config::Config;
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::net::ToSocketAddrs;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const OBF_SEED: u8 = 0xA7;

const fn obf<const N: usize>(src: &[u8], key: u8) -> [u8; N] {
    let mut out = [0u8; N];
    let mut i = 0;
    while i < N {
        out[i] = src[i] ^ key.wrapping_add((i as u8).wrapping_mul(37)).rotate_left((i % 5) as u32);
        i += 1;
    }
    out
}

#[inline(never)]
fn deobf(enc: &[u8], key: u8) -> String {
    let mut out = Vec::with_capacity(enc.len());
    for (i, &b) in enc.iter().enumerate() {
        out.push(b ^ key.wrapping_add((i as u8).wrapping_mul(37)).rotate_left((i % 5) as u32));
    }
    String::from_utf8(out).unwrap_or_default()
}

// Compile-time obfuscated URLs, endpoints, and guard strings (no plaintext in .rdata)
const ENC_API_BASE: [u8; 37] = obf(b"https://suncloudvn.store/api/license/", OBF_SEED);
const ENC_API_HOST: [u8; 16] = obf(b"suncloudvn.store", OBF_SEED);
const ENC_EP_ACTIVATE: [u8; 8] = obf(b"activate", OBF_SEED);
const ENC_EP_VALIDATE: [u8; 8] = obf(b"validate", OBF_SEED);
const ENC_EP_HEARTBEAT: [u8; 9] = obf(b"heartbeat", OBF_SEED);
const ENC_LIC_FILE: [u8; 10] = obf(b"vn_lic.dat", OBF_SEED);
const ENC_TRIAL_FILE: [u8; 12] = obf(b"vn_trial.dat", OBF_SEED);
const ENC_TRIAL_DOMAIN: [u8; 24] = obf(b"VNVIEW_TRIAL_GUARD_V1:::", OBF_SEED);
const ENC_REG_SUBKEY: [u8; 15] = obf(b"Software\\VNview", OBF_SEED);
const ENC_REG_VAL: [u8; 10] = obf(b"TrialState", OBF_SEED);
const TRIAL_DURATION_SECS: u64 = 15 * 86400;
const ENC_MAC_DOMAIN: [u8; 24] = obf(b"VNVIEW_DUYNAM_GUARD_V1::", OBF_SEED);
const ENC_PROOF_DOMAIN: [u8; 30] = obf(b"VNVIEW_PEER_LIC_PROOF_V2::2026", OBF_SEED);
const ENC_NTDLL: [u8; 9] = obf(b"ntdll.dll", OBF_SEED);
const ENC_NTQIP: [u8; 25] = obf(b"NtQueryInformationProcess", OBF_SEED);
const ENC_NTSIT: [u8; 22] = obf(b"NtSetInformationThread", OBF_SEED);
const ENC_KERNEL32: [u8; 12] = obf(b"kernel32.dll", OBF_SEED);
const ENC_ISDBG: [u8; 17] = obf(b"IsDebuggerPresent", OBF_SEED);
const ENC_CHKDBG: [u8; 26] = obf(b"CheckRemoteDebuggerPresent", OBF_SEED);
const ENC_APP_TAG: [u8; 6] = obf(b"VNview", OBF_SEED);
const ENC_K_KEY: [u8; 3] = obf(b"key", OBF_SEED);
const ENC_K_DEVID: [u8; 9] = obf(b"device_id", OBF_SEED);
const ENC_K_APP: [u8; 3] = obf(b"app", OBF_SEED);

const ENC_BAD_MODS: [&[u8]; 16] = [
    &obf::<6>(b"x64dbg", 0x5D),
    &obf::<6>(b"x32dbg", 0x5D),
    &obf::<10>(b"scyllahide", 0x5D),
    &obf::<5>(b"frida", 0x5D),
    &obf::<11>(b"cheatengine", 0x5D),
    &obf::<8>(b"vehdebug", 0x5D),
    &obf::<11>(b"titanengine", 0x5D),
    &obf::<7>(b"ollydbg", 0x5D),
    &obf::<6>(b"idapro", 0x5D),
    &obf::<5>(b"ida64", 0x5D),
    &obf::<6>(b"ghidra", 0x5D),
    &obf::<7>(b"fiddler", 0x5D),
    &obf::<12>(b"httpdebugger", 0x5D),
    &obf::<10>(b"apimonitor", 0x5D),
    &obf::<13>(b"processhacker", 0x5D),
    &obf::<9>(b"mitmproxy", 0x5D),
];

#[derive(Default)]
struct GuardBaseline {
    initialized: bool,
    exe_sha256: Option<[u8; 32]>,
    text_sha256: Option<[u8; 32]>,
    dll_hashes: BTreeMap<String, [u8; 32]>,
    last_online_ok_ts: u64,
    last_online_key: String,
    last_cap_token: u64,
    heartbeat_started: bool,
}

lazy_static! {
    static ref GUARD: Mutex<GuardBaseline> = Mutex::new(GuardBaseline::default());
}

#[derive(Serialize, Deserialize, Clone, Default)]
struct StoredLicense {
    key: String,
    hwid: String,
    activated_at: u64,
    last_verified_at: u64,
    expires_at: String,
    plan: String,
    message: String,
    mac: String,
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn sha256_bytes(data: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(data);
    let res = hasher.finalize();
    let mut out = [0u8; 32];
    out.copy_from_slice(&res);
    out
}

fn sha256_file(path: &std::path::Path) -> Option<[u8; 32]> {
    let bytes = std::fs::read(path).ok()?;
    Some(sha256_bytes(&bytes))
}

fn hex_upper(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push_str(&format!("{:02X}", b));
    }
    s
}

fn compute_mac(st: &StoredLicense) -> String {
    let mut h = Sha256::new();
    h.update(deobf(&ENC_MAC_DOMAIN, OBF_SEED).as_bytes());
    h.update(st.key.as_bytes());
    h.update(b"|");
    h.update(st.hwid.as_bytes());
    h.update(b"|");
    h.update(st.activated_at.to_le_bytes());
    h.update(b"|");
    h.update(st.last_verified_at.to_le_bytes());
    h.update(b"|");
    h.update(st.expires_at.as_bytes());
    h.update(b"|");
    h.update(st.plan.as_bytes());
    hex_upper(&h.finalize())
}

#[cfg(windows)]
mod win_guard {
    use super::*;
    use std::ffi::CString;
    use std::ptr::null_mut;
    use winapi::um::fileapi::GetVolumeInformationW;
    use winapi::um::handleapi::CloseHandle;
    use winapi::um::tlhelp32::{
        CreateToolhelp32Snapshot, Module32FirstW, Module32NextW, MODULEENTRY32W,
        TH32CS_SNAPMODULE, TH32CS_SNAPMODULE32,
    };
    use winapi::um::winbase::{GetComputerNameW, LocalFree};
    use winapi::um::wincrypt::CRYPTOAPI_BLOB;

    #[link(name = "crypt32")]
    extern "system" {
        fn CryptProtectData(
            pDataIn: *mut CRYPTOAPI_BLOB,
            szDataDescr: *const u16,
            pOptionalEntropy: *mut CRYPTOAPI_BLOB,
            pvReserved: *mut core::ffi::c_void,
            pPromptStruct: *mut core::ffi::c_void,
            dwFlags: u32,
            pDataOut: *mut CRYPTOAPI_BLOB,
        ) -> i32;
        fn CryptUnprotectData(
            pDataIn: *mut CRYPTOAPI_BLOB,
            ppszDataDescr: *mut *mut u16,
            pOptionalEntropy: *mut CRYPTOAPI_BLOB,
            pvReserved: *mut core::ffi::c_void,
            pPromptStruct: *mut core::ffi::c_void,
            dwFlags: u32,
            pDataOut: *mut CRYPTOAPI_BLOB,
        ) -> i32;
    }

    #[link(name = "advapi32")]
    extern "system" {
        fn RegOpenKeyExW(
            hKey: usize,
            lpSubKey: *const u16,
            ulOptions: u32,
            samDesired: u32,
            phkResult: *mut usize,
        ) -> i32;
        fn RegQueryValueExW(
            hKey: usize,
            lpValueName: *const u16,
            lpReserved: *mut u32,
            lpType: *mut u32,
            lpData: *mut u8,
            lpcbData: *mut u32,
        ) -> i32;
        fn RegCloseKey(hKey: usize) -> i32;
    }

    extern "system" {
        fn IsDebuggerPresent() -> i32;
        fn CheckRemoteDebuggerPresent(
            hProcess: *mut core::ffi::c_void,
            pbDebuggerPresent: *mut i32,
        ) -> i32;
        fn GetCurrentProcess() -> *mut core::ffi::c_void;
        fn GetCurrentProcessId() -> u32;
        fn GetCurrentThread() -> *mut core::ffi::c_void;
        fn GetModuleHandleA(lpModuleName: *const i8) -> *mut core::ffi::c_void;
        fn GetModuleHandleW(lpModuleName: *const u16) -> *mut core::ffi::c_void;
        fn GetProcAddress(
            hModule: *mut core::ffi::c_void,
            lpProcName: *const i8,
        ) -> *mut core::ffi::c_void;
    }

    pub fn dpapi_protect(plain: &[u8]) -> Option<Vec<u8>> {
        if plain.is_empty() {
            return None;
        }
        unsafe {
            let mut in_blob = CRYPTOAPI_BLOB {
                cbData: plain.len() as u32,
                pbData: plain.as_ptr() as *mut u8,
            };
            let mut out_blob = CRYPTOAPI_BLOB {
                cbData: 0,
                pbData: null_mut(),
            };
            let ok = CryptProtectData(
                &mut in_blob,
                null_mut(),
                null_mut(),
                null_mut(),
                null_mut(),
                0x01, // CRYPTPROTECT_UI_FORBIDDEN
                &mut out_blob,
            );
            if ok == 0 || out_blob.pbData.is_null() {
                return None;
            }
            let res = std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize).to_vec();
            LocalFree(out_blob.pbData as *mut _);
            Some(res)
        }
    }

    pub fn dpapi_unprotect(cipher: &[u8]) -> Option<Vec<u8>> {
        if cipher.is_empty() {
            return None;
        }
        unsafe {
            let mut in_blob = CRYPTOAPI_BLOB {
                cbData: cipher.len() as u32,
                pbData: cipher.as_ptr() as *mut u8,
            };
            let mut out_blob = CRYPTOAPI_BLOB {
                cbData: 0,
                pbData: null_mut(),
            };
            let ok = CryptUnprotectData(
                &mut in_blob,
                null_mut(),
                null_mut(),
                null_mut(),
                null_mut(),
                0x01,
                &mut out_blob,
            );
            if ok == 0 || out_blob.pbData.is_null() {
                return None;
            }
            let res = std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize).to_vec();
            LocalFree(out_blob.pbData as *mut _);
            Some(res)
        }
    }

    pub fn machine_fingerprint_seed() -> Vec<u8> {
        let mut seed = Vec::new();
        // Volume serial of system drive
        let root: Vec<u16> = "C:\\\0".encode_utf16().collect();
        let mut serial: u32 = 0;
        let mut max_len: u32 = 0;
        let mut flags: u32 = 0;
        unsafe {
            if GetVolumeInformationW(
                root.as_ptr(),
                null_mut(),
                0,
                &mut serial,
                &mut max_len,
                &mut flags,
                null_mut(),
                0,
            ) != 0
            {
                seed.extend_from_slice(&serial.to_le_bytes());
            }
            let mut buf = [0u16; 128];
            let mut sz = buf.len() as u32;
            if GetComputerNameW(buf.as_mut_ptr(), &mut sz) != 0 && sz > 0 {
                let name = String::from_utf16_lossy(&buf[..sz as usize]);
                seed.extend_from_slice(name.as_bytes());
            }
        }
        // Fallback/extra entropy from MachineGuid via reg.exe-free or env
        if let Ok(guid) = read_machine_guid() {
            seed.extend_from_slice(guid.as_bytes());
        }
        if let Ok(proc_id) = std::env::var("PROCESSOR_IDENTIFIER") {
            seed.extend_from_slice(proc_id.as_bytes());
        }
        seed
    }

    fn read_machine_guid() -> Result<String, ()> {
        const HKEY_LOCAL_MACHINE_VAL: usize = 0x8000_0002;
        const KEY_READ_64: u32 = 0x20019 | 0x0100;
        let subkey: Vec<u16> = "SOFTWARE\\Microsoft\\Cryptography\0".encode_utf16().collect();
        let valname: Vec<u16> = "MachineGuid\0".encode_utf16().collect();
        let mut hkey: usize = 0;
        unsafe {
            if RegOpenKeyExW(
                HKEY_LOCAL_MACHINE_VAL,
                subkey.as_ptr(),
                0,
                KEY_READ_64,
                &mut hkey,
            ) != 0
            {
                return Err(());
            }
            let mut buf = [0u8; 256];
            let mut len = buf.len() as u32;
            let res = RegQueryValueExW(
                hkey,
                valname.as_ptr(),
                null_mut(),
                null_mut(),
                buf.as_mut_ptr(),
                &mut len,
            );
            let _ = RegCloseKey(hkey);
            if res != 0 || len < 2 {
                return Err(());
            }
            let u16_slice =
                std::slice::from_raw_parts(buf.as_ptr() as *const u16, (len as usize) / 2);
            let s = String::from_utf16_lossy(u16_slice)
                .trim_end_matches('\0')
                .to_string();
            Ok(s)
        }
    }

    pub fn hash_text_section() -> Option<[u8; 32]> {
        unsafe {
            let base = GetModuleHandleW(std::ptr::null()) as *const u8;
            if base.is_null() {
                return None;
            }
            let dos_magic = *(base as *const u16);
            if dos_magic != 0x5A4D {
                return None;
            }
            let e_lfanew = *(base.add(0x3C) as *const i32);
            if e_lfanew <= 0 || e_lfanew > 0x4000 {
                return None;
            }
            let nt = base.add(e_lfanew as usize);
            let pe_sig = *(nt as *const u32);
            if pe_sig != 0x0000_4550 {
                return None;
            }
            let num_sections = *(nt.add(6) as *const u16);
            let opt_hdr_size = *(nt.add(20) as *const u16);
            let mut sec = nt.add(24 + opt_hdr_size as usize);
            for _ in 0..num_sections {
                let name = std::slice::from_raw_parts(sec, 8);
                if name.starts_with(b".text") {
                    let vsize = *(sec.add(8) as *const u32) as usize;
                    let vaddr = *(sec.add(12) as *const u32) as usize;
                    if vsize > 0 && vsize < 128 * 1024 * 1024 {
                        let code_slice = std::slice::from_raw_parts(base.add(vaddr), vsize);
                        return Some(sha256_bytes(code_slice));
                    }
                }
                sec = sec.add(40);
            }
            None
        }
    }

    fn is_hooked_prologue(ptr: *const u8) -> bool {
        if ptr.is_null() {
            return false;
        }
        unsafe {
            let b0 = *ptr;
            let b1 = *ptr.add(1);
            // INT3 (0xCC), JMP rel32 (0xE9), JMP rel8 (0xEB), JMP [rip+disp32] (0xFF 0x25)
            b0 == 0xCC || b0 == 0xE9 || b0 == 0xEB || (b0 == 0xFF && b1 == 0x25)
        }
    }

    pub fn hide_thread_from_debugger() {
        unsafe {
            let Some(ntdll_name) = CString::new(deobf(&ENC_NTDLL, OBF_SEED)).ok() else {
                return;
            };
            let h_nt = GetModuleHandleA(ntdll_name.as_ptr());
            if h_nt.is_null() {
                return;
            }
            let Some(fn_name) = CString::new(deobf(&ENC_NTSIT, OBF_SEED)).ok() else {
                return;
            };
            let proc_ptr = GetProcAddress(h_nt, fn_name.as_ptr());
            if !proc_ptr.is_null() {
                type NtSetInfoThreadFn = unsafe extern "system" fn(
                    *mut core::ffi::c_void,
                    u32,
                    *mut core::ffi::c_void,
                    u32,
                ) -> i32;
                let nt_set: NtSetInfoThreadFn = std::mem::transmute(proc_ptr);
                // 0x11 = ThreadHideFromDebugger
                let _ = nt_set(GetCurrentThread(), 0x11, null_mut(), 0);
            }
        }
    }

    fn has_hw_breakpoints() -> bool {
        #[cfg(target_arch = "x86_64")]
        unsafe {
            use winapi::um::processthreadsapi::GetThreadContext;
            use winapi::um::winnt::{CONTEXT, CONTEXT_DEBUG_REGISTERS};
            let mut ctx: CONTEXT = std::mem::zeroed();
            ctx.ContextFlags = CONTEXT_DEBUG_REGISTERS;
            if GetThreadContext(GetCurrentThread() as *mut _, &mut ctx) != 0 {
                if ctx.Dr0 != 0
                    || ctx.Dr1 != 0
                    || ctx.Dr2 != 0
                    || ctx.Dr3 != 0
                    || (ctx.Dr7 & 0xFF) != 0
                {
                    return true;
                }
            }
        }
        false
    }

    pub fn detect_debugger_or_injected_mod() -> Option<String> {
        unsafe {
            if has_hw_breakpoints() {
                return Some("HWBP".into());
            }
            if IsDebuggerPresent() != 0 {
                return Some("DBG_LOCAL".into());
            }
            let mut remote: i32 = 0;
            if CheckRemoteDebuggerPresent(GetCurrentProcess(), &mut remote) != 0 && remote != 0 {
                return Some("DBG_REMOTE".into());
            }
            if let Ok(k32_name) = CString::new(deobf(&ENC_KERNEL32, OBF_SEED)) {
                let h_k32 = GetModuleHandleA(k32_name.as_ptr());
                if !h_k32.is_null() {
                    for enc_fn in [&ENC_ISDBG[..], &ENC_CHKDBG[..]] {
                        if let Ok(c_fn) = CString::new(deobf(enc_fn, OBF_SEED)) {
                            let p = GetProcAddress(h_k32, c_fn.as_ptr()) as *const u8;
                            if is_hooked_prologue(p) {
                                return Some("HOOK_API".into());
                            }
                        }
                    }
                }
            }
            let ntdll_name = CString::new(deobf(&ENC_NTDLL, OBF_SEED)).ok()?;
            let h_nt = GetModuleHandleA(ntdll_name.as_ptr());
            if !h_nt.is_null() {
                let fn_name = CString::new(deobf(&ENC_NTQIP, OBF_SEED)).ok()?;
                let proc_ptr = GetProcAddress(h_nt, fn_name.as_ptr());
                if is_hooked_prologue(proc_ptr as *const u8) {
                    return Some("HOOK_NT".into());
                }
                if !proc_ptr.is_null() {
                    type NtQueryInfoFn = unsafe extern "system" fn(
                        *mut core::ffi::c_void,
                        u32,
                        *mut core::ffi::c_void,
                        u32,
                        *mut u32,
                    ) -> i32;
                    let nt_q: NtQueryInfoFn = std::mem::transmute(proc_ptr);
                    let mut dbg_port: usize = 0;
                    let status = nt_q(
                        GetCurrentProcess(),
                        7, // ProcessDebugPort
                        &mut dbg_port as *mut _ as *mut _,
                        std::mem::size_of::<usize>() as u32,
                        null_mut(),
                    );
                    if status == 0 && dbg_port != 0 {
                        return Some("DBG_PORT".into());
                    }
                    let mut dbg_obj: usize = 0;
                    let status_obj = nt_q(
                        GetCurrentProcess(),
                        30, // ProcessDebugObjectHandle
                        &mut dbg_obj as *mut _ as *mut _,
                        std::mem::size_of::<usize>() as u32,
                        null_mut(),
                    );
                    if status_obj == 0 && dbg_obj != 0 {
                        return Some("DBG_OBJ".into());
                    }
                    let mut dbg_flags: u32 = 1;
                    let status2 = nt_q(
                        GetCurrentProcess(),
                        31, // ProcessDebugFlags
                        &mut dbg_flags as *mut _ as *mut _,
                        std::mem::size_of::<u32>() as u32,
                        null_mut(),
                    );
                    if status2 == 0 && dbg_flags == 0 {
                        return Some("DBG_FLAGS".into());
                    }
                }
            }

            let snap = CreateToolhelp32Snapshot(
                TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32,
                GetCurrentProcessId(),
            );
            if !snap.is_null() && snap != (-1isize as *mut _) {
                let mut me: MODULEENTRY32W = std::mem::zeroed();
                me.dwSize = std::mem::size_of::<MODULEENTRY32W>() as u32;
                if Module32FirstW(snap, &mut me) != 0 {
                    loop {
                        let len = me
                            .szModule
                            .iter()
                            .position(|&c| c == 0)
                            .unwrap_or(me.szModule.len());
                        let mod_name = String::from_utf16_lossy(&me.szModule[..len]).to_lowercase();
                        for enc_bad in ENC_BAD_MODS {
                            let bad = deobf(enc_bad, 0x5D);
                            if !bad.is_empty() && mod_name.contains(&bad) {
                                CloseHandle(snap);
                                return Some(format!("MOD_BLACKLIST:{}", bad));
                            }
                        }
                        if Module32NextW(snap, &mut me) == 0 {
                            break;
                        }
                    }
                }
                CloseHandle(snap);
            }
        }
        None
    }
}

pub fn get_hwid() -> String {
    #[cfg(windows)]
    let seed = win_guard::machine_fingerprint_seed();
    #[cfg(not(windows))]
    let seed = hbb_common::get_uuid().into_bytes();

    let digest = sha256_bytes(&seed);
    format!(
        "PC-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}",
        digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7]
    )
}

fn license_file_path() -> PathBuf {
    let base = Config::path("");
    let mut p = PathBuf::from(base);
    if p.as_os_str().is_empty() {
        if let Ok(appdata) = std::env::var("APPDATA") {
            p = PathBuf::from(appdata).join("VNview");
        }
    }
    let _ = std::fs::create_dir_all(&p);
    p.join(deobf(&ENC_LIC_FILE, OBF_SEED))
}

fn save_stored_license(st: &mut StoredLicense) -> Result<(), String> {
    st.mac = compute_mac(st);
    let json = serde_json::to_vec(st).map_err(|e| e.to_string())?;
    #[cfg(windows)]
    let data = win_guard::dpapi_protect(&json).unwrap_or(json);
    #[cfg(not(windows))]
    let data = json;
    std::fs::write(license_file_path(), data).map_err(|e| e.to_string())
}

fn load_stored_license() -> Option<StoredLicense> {
    let raw = std::fs::read(license_file_path()).ok()?;
    #[cfg(windows)]
    let plain = win_guard::dpapi_unprotect(&raw).unwrap_or(raw);
    #[cfg(not(windows))]
    let plain = raw;
    let st: StoredLicense = serde_json::from_slice(&plain).ok()?;
    if st.key.trim().is_empty() || st.hwid != get_hwid() {
        return None;
    }
    if st.mac != compute_mac(&st) {
        return None;
    }
    let now = now_unix();
    if now > 0 && st.last_verified_at > now + 300 {
        return None; // Clock rollback detected
    }
    Some(st)
}

fn clear_stored_license() {
    let _ = std::fs::remove_file(license_file_path());
    if let Ok(mut g) = GUARD.lock() {
        g.last_online_ok_ts = 0;
        g.last_online_key.clear();
        g.last_cap_token = 0;
    }
}

pub fn init_security_guard() {
    let mut g = match GUARD.lock() {
        Ok(g) => g,
        Err(_) => return,
    };
    if g.initialized {
        return;
    }
    if let Ok(exe) = std::env::current_exe() {
        g.exe_sha256 = sha256_file(&exe);
        if let Some(dir) = exe.parent() {
            if let Ok(entries) = std::fs::read_dir(dir) {
                for entry in entries.flatten() {
                    let path = entry.path();
                    if let Some(ext) = path.extension().and_then(|s| s.to_str()) {
                        if ext.eq_ignore_ascii_case("dll") {
                            if let (Some(name), Some(h)) = (
                                path.file_name().and_then(|s| s.to_str()),
                                sha256_file(&path),
                            ) {
                                g.dll_hashes.insert(name.to_lowercase(), h);
                            }
                        }
                    }
                }
            }
        }
    }
    #[cfg(windows)]
    {
        g.text_sha256 = win_guard::hash_text_section();
    }
    g.initialized = true;
}

pub fn security_guard_check() -> Result<u64, String> {
    init_security_guard();
    #[cfg(windows)]
    if let Some(dbg) = win_guard::detect_debugger_or_injected_mod() {
        return Err(format!("Phát hiện can thiệp môi trường chạy ({})", dbg));
    }

    let g = GUARD.lock().map_err(|_| "GUARD_LOCK".to_string())?;
    let mut token_seed = [0u8; 8];

    #[cfg(windows)]
    if let Some(base_text) = g.text_sha256 {
        let cur_text = win_guard::hash_text_section()
            .ok_or_else(|| "Không thể xác minh vùng nhớ thực thi".to_string())?;
        if cur_text != base_text {
            return Err("Phát hiện chỉnh sửa mã thực thi trong bộ nhớ (.text)".into());
        }
        token_seed.copy_from_slice(&cur_text[..8]);
    }

    if let (Some(base_exe), Ok(exe_path)) = (g.exe_sha256, std::env::current_exe()) {
        if let Some(cur_exe) = sha256_file(&exe_path) {
            if cur_exe != base_exe {
                return Err("Phát hiện tệp chương trình đã bị thay đổi trên đĩa".into());
            }
        }
        if let Some(dir) = exe_path.parent() {
            for (dll_name, expected_hash) in &g.dll_hashes {
                let p = dir.join(dll_name);
                if let Some(cur) = sha256_file(&p) {
                    if cur != *expected_hash {
                        return Err(format!("Phát hiện DLL bị thay đổi: {}", dll_name));
                    }
                }
            }
        }
    }

    let cap = u64::from_le_bytes(token_seed) ^ 0x9E37_79B9_7F4A_7C15;
    Ok(if cap == 0 { 0xA5A5_5A5A_1234_5678 } else { cap })
}

fn verify_api_host_integrity() -> Result<(), String> {
    let host = deobf(&ENC_API_HOST, OBF_SEED);
    let addrs = format!("{}:443", host)
        .to_socket_addrs()
        .map_err(|_| "Không thể phân giải máy chủ bản quyền".to_string())?;
    let mut valid_any = false;
    for sa in addrs {
        match sa.ip() {
            std::net::IpAddr::V4(v4) => {
                if v4.is_loopback()
                    || v4.is_unspecified()
                    || v4.is_private()
                    || v4.is_link_local()
                {
                    return Err("Phát hiện chuyển hướng máy chủ trái phép".into());
                }
                valid_any = true;
            }
            std::net::IpAddr::V6(v6) => {
                if v6.is_loopback() || v6.is_unspecified() {
                    return Err("Phát hiện chuyển hướng máy chủ trái phép".into());
                }
                valid_any = true;
            }
        }
    }
    if !valid_any {
        return Err("Không tìm thấy địa chỉ máy chủ hợp lệ".into());
    }
    Ok(())
}

fn build_http_client() -> Result<reqwest::blocking::Client, String> {
    verify_api_host_integrity()?;
    reqwest::blocking::Client::builder()
        .no_proxy()
        .timeout(Duration::from_secs(12))
        .build()
        .map_err(|e| format!("Lỗi khởi tạo kết nối API: {}", e))
}

fn api_url(ep: &[u8]) -> String {
    format!("{}{}", deobf(&ENC_API_BASE, OBF_SEED), deobf(ep, OBF_SEED))
}

#[derive(Deserialize)]
struct ApiResponse {
    #[serde(default)]
    success: bool,
    #[serde(default)]
    valid: Option<bool>,
    #[serde(default)]
    error: Option<String>,
    #[serde(default)]
    message: Option<String>,
    #[serde(default)]
    expires_at: Option<String>,
    #[serde(default)]
    plan: Option<String>,
    #[serde(default)]
    data: Option<serde_json::Value>,
}

fn format_expiry_vn(raw: &str) -> String {
    let s = raw.trim();
    if s.is_empty() {
        return String::new();
    }
    // Handle ISO-8601 like "2126-10-07T23:55:00+07:00" or "2126-10-07 23:55:00"
    if s.len() >= 10 && s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-' {
        let yyyy = &s[0..4];
        let mm = &s[5..7];
        let dd = &s[8..10];
        if s.len() >= 16 && (s.as_bytes()[10] == b'T' || s.as_bytes()[10] == b' ') && s.as_bytes()[13] == b':' {
            let hh = &s[11..13];
            let min = &s[14..16];
            return format!("{}:{} - {}/{}/{}", hh, min, dd, mm, yyyy);
        }
        return format!("{}/{}/{}", dd, mm, yyyy);
    }
    s.to_string()
}

fn extract_str(v: &Option<serde_json::Value>, keys: &[&str]) -> Option<String> {
    let obj = v.as_ref()?.as_object()?;
    for k in keys {
        if let Some(val) = obj.get(*k) {
            if let Some(s) = val.as_str() {
                if !s.is_empty() {
                    return Some(s.to_string());
                }
            }
        }
    }
    None
}

pub fn activate_key(raw_key: &str) -> String {
    let key = raw_key.trim().to_string();
    if key.is_empty() {
        return serde_json::json!({
            "ok": false,
            "message": "Vui lòng nhập Khóa Bản Quyền."
        })
        .to_string();
    }
    let cap = match security_guard_check() {
        Ok(c) => c,
        Err(e) => {
            return serde_json::json!({ "ok": false, "message": e }).to_string();
        }
    };

    let hwid = get_hwid();
    let client = match build_http_client() {
        Ok(c) => c,
        Err(e) => {
            return serde_json::json!({ "ok": false, "message": e }).to_string();
        }
    };
    let url = api_url(&ENC_EP_ACTIVATE);
    let body = serde_json::json!({
        deobf(&ENC_K_KEY, OBF_SEED): key,
        deobf(&ENC_K_DEVID, OBF_SEED): hwid,
        deobf(&ENC_K_APP, OBF_SEED): deobf(&ENC_APP_TAG, OBF_SEED),
    });

    let resp = match client.post(&url).json(&body).send() {
        Ok(r) => r,
        Err(e) => {
            return serde_json::json!({
                "ok": false,
                "message": format!("Không thể kết nối máy chủ bản quyền: {}", e)
            })
            .to_string();
        }
    };

    let parsed: ApiResponse = match resp.json() {
        Ok(j) => j,
        Err(e) => {
            return serde_json::json!({
                "ok": false,
                "message": format!("Phản hồi máy chủ không hợp lệ: {}", e)
            })
            .to_string();
        }
    };

    if parsed.success {
        let now = now_unix();
        let expires_at = parsed
            .expires_at
            .or_else(|| extract_str(&parsed.data, &["expires_at", "expired_at", "expire_at"]))
            .unwrap_or_default();
        let plan = parsed
            .plan
            .or_else(|| extract_str(&parsed.data, &["plan", "package", "tier"]))
            .unwrap_or_default();
        let msg = parsed
            .message
            .unwrap_or_else(|| "Kích hoạt bản quyền thành công!".to_string());
        let mut st = StoredLicense {
            key: key.clone(),
            hwid: hwid.clone(),
            activated_at: now,
            last_verified_at: now,
            expires_at: expires_at.clone(),
            plan: plan.clone(),
            message: msg.clone(),
            mac: String::new(),
        };
        if let Err(e) = save_stored_license(&mut st) {
            return serde_json::json!({
                "ok": false,
                "message": format!("Kích hoạt xong nhưng không lưu được chứng chỉ cục bộ: {}", e)
            })
            .to_string();
        }
        if let Ok(mut g) = GUARD.lock() {
            g.last_online_ok_ts = now;
            g.last_online_key = key;
            g.last_cap_token = cap;
        }
        start_heartbeat_thread();
        serde_json::json!({
            "ok": true,
            "message": msg,
            "expires_at": format_expiry_vn(&expires_at),
            "plan": plan,
        })
        .to_string()
    } else {
        let msg = parsed
            .message
            .or(parsed.error)
            .unwrap_or_else(|| "Kích hoạt key thất bại.".to_string());
        serde_json::json!({
            "ok": false,
            "message": msg,
        })
        .to_string()
    }
}

pub fn verify_before_connect() -> Result<u64, String> {
    let cap = security_guard_check()?;
    let mut st = load_stored_license()
        .ok_or_else(|| "Chưa kích hoạt bản quyền. Vui lòng nhập Key trước khi kết nối.".to_string())?;

    let now = now_unix();
    if st.last_verified_at > 0 && now + 300 < st.last_verified_at {
        return Err("Phát hiện thời gian hệ thống không hợp lệ (bị chỉnh lùi).".to_string());
    }
    let need_online = {
        let g = GUARD.lock().map_err(|_| "GUARD_LOCK".to_string())?;
        g.last_online_key != st.key || now.saturating_sub(g.last_online_ok_ts) > 300
    };

    if need_online {
        let client = build_http_client()?;
        let url = api_url(&ENC_EP_VALIDATE);
        let body = serde_json::json!({
            deobf(&ENC_K_KEY, OBF_SEED): st.key,
            deobf(&ENC_K_DEVID, OBF_SEED): st.hwid,
            deobf(&ENC_K_APP, OBF_SEED): deobf(&ENC_APP_TAG, OBF_SEED),
        });
        match client.post(&url).json(&body).send() {
            Ok(resp) => {
                let parsed: ApiResponse = resp
                    .json()
                    .map_err(|_| "Phản hồi xác thực bản quyền không hợp lệ.".to_string())?;
                let is_ok = parsed.success && parsed.valid.unwrap_or(true);
                if !is_ok {
                    clear_stored_license();
                    let msg = parsed
                        .message
                        .unwrap_or_else(|| "Key bản quyền không hợp lệ hoặc đã bị thu hồi.".to_string());
                    return Err(msg);
                }
                st.last_verified_at = now;
                if let Some(exp) = parsed
                    .expires_at
                    .or_else(|| extract_str(&parsed.data, &["expires_at", "expired_at", "expire_at"]))
                {
                    if !exp.is_empty() {
                        st.expires_at = exp;
                    }
                }
                let _ = save_stored_license(&mut st);
                if let Ok(mut g) = GUARD.lock() {
                    g.last_online_ok_ts = now;
                    g.last_online_key = st.key.clone();
                    g.last_cap_token = cap;
                }
            }
            Err(e) => {
                // Allow brief offline grace only if already verified on this machine within 24h
                if now.saturating_sub(st.last_verified_at) > 86400 {
                    return Err(format!("Không thể xác thực bản quyền trực tuyến: {}", e));
                }
            }
        }
    }

    start_heartbeat_thread();
    Ok(cap)
}

fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

pub fn split_privacy_impl_and_proof(raw: &str) -> (String, Option<String>) {
    if let Some((impl_k, proof)) = raw.split_once("#LIC:") {
        (impl_k.to_string(), Some(proof.to_string()))
    } else {
        (raw.to_string(), None)
    }
}

pub fn create_session_license_proof() -> Option<String> {
    let cap = verify_before_connect().ok()?;
    if cap == 0 {
        return None;
    }
    let ts = now_unix();
    let nonce = (ts ^ cap ^ 0x9E3779B97F4A7C15).wrapping_mul(0xBF58476D1CE4E5B9);
    let payload = format!("{}|{}|{}", deobf(&ENC_PROOF_DOMAIN, OBF_SEED), ts, nonce);
    let digest = hex_upper(&sha256_bytes(payload.as_bytes()));
    Some(format!("{}:{}:{}", ts, nonce, &digest[..32]))
}

pub fn verify_peer_license_proof(proof: &str) -> Result<u64, String> {
    let cap = security_guard_check()?;
    let parts: Vec<&str> = proof.split(':').collect();
    if parts.len() != 3 {
        return Err("Mã xác thực bản quyền không hợp lệ.".to_string());
    }
    let ts: u64 = parts[0]
        .parse()
        .map_err(|_| "Mã xác thực bản quyền lỗi thời gian.".to_string())?;
    let nonce: u64 = parts[1]
        .parse()
        .map_err(|_| "Mã xác thực bản quyền lỗi nonce.".to_string())?;
    let now = now_unix();
    if now.abs_diff(ts) > 300 {
        return Err("Mã xác thực bản quyền đã hết hạn.".to_string());
    }
    let payload = format!("{}|{}|{}", deobf(&ENC_PROOF_DOMAIN, OBF_SEED), ts, nonce);
    let expected = hex_upper(&sha256_bytes(payload.as_bytes()));
    if !ct_eq(parts[2].as_bytes(), expected[..32].as_bytes()) {
        return Err("Chữ ký xác thực bản quyền không khớp.".to_string());
    }
    Ok(cap)
}

#[derive(Serialize, Deserialize, Clone, Default)]
struct StoredTrial {
    hwid: String,
    started_at: u64,
    last_seen_at: u64,
    mac: String,
}

fn compute_trial_mac(tr: &StoredTrial) -> String {
    let mut h = Sha256::new();
    h.update(deobf(&ENC_TRIAL_DOMAIN, OBF_SEED).as_bytes());
    h.update(tr.hwid.as_bytes());
    h.update(b"|");
    h.update(tr.started_at.to_le_bytes());
    h.update(b"|");
    h.update(tr.last_seen_at.to_le_bytes());
    hex_upper(&h.finalize())
}

fn trial_file_path() -> PathBuf {
    let base = Config::path("");
    let mut p = PathBuf::from(base);
    if p.as_os_str().is_empty() {
        if let Ok(appdata) = std::env::var("APPDATA") {
            p = PathBuf::from(appdata).join("VNview");
        }
    }
    let _ = std::fs::create_dir_all(&p);
    p.join(deobf(&ENC_TRIAL_FILE, OBF_SEED))
}

#[cfg(windows)]
fn reg_write_trial_bytes(data: &[u8]) {
    use winapi::um::winnt::{KEY_WRITE, REG_BINARY};
    use winapi::um::winreg::{RegCloseKey, RegCreateKeyExW, RegSetValueExW, HKEY_CURRENT_USER};
    let sub: Vec<u16> = deobf(&ENC_REG_SUBKEY, OBF_SEED)
        .encode_utf16()
        .chain(Some(0))
        .collect();
    let val: Vec<u16> = deobf(&ENC_REG_VAL, OBF_SEED)
        .encode_utf16()
        .chain(Some(0))
        .collect();
    unsafe {
        let mut hkey = std::ptr::null_mut();
        if RegCreateKeyExW(
            HKEY_CURRENT_USER,
            sub.as_ptr(),
            0,
            std::ptr::null_mut(),
            0,
            KEY_WRITE,
            std::ptr::null_mut(),
            &mut hkey,
            std::ptr::null_mut(),
        ) == 0
        {
            let _ = RegSetValueExW(
                hkey,
                val.as_ptr(),
                0,
                REG_BINARY,
                data.as_ptr(),
                data.len() as u32,
            );
            RegCloseKey(hkey);
        }
    }
}

#[cfg(windows)]
fn reg_read_trial_bytes() -> Option<Vec<u8>> {
    use winapi::um::winnt::KEY_READ;
    use winapi::um::winreg::{RegCloseKey, RegOpenKeyExW, RegQueryValueExW, HKEY_CURRENT_USER};
    let sub: Vec<u16> = deobf(&ENC_REG_SUBKEY, OBF_SEED)
        .encode_utf16()
        .chain(Some(0))
        .collect();
    let val: Vec<u16> = deobf(&ENC_REG_VAL, OBF_SEED)
        .encode_utf16()
        .chain(Some(0))
        .collect();
    unsafe {
        let mut hkey = std::ptr::null_mut();
        if RegOpenKeyExW(HKEY_CURRENT_USER, sub.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut sz: u32 = 0;
        let mut ty: u32 = 0;
        if RegQueryValueExW(
            hkey,
            val.as_ptr(),
            std::ptr::null_mut(),
            &mut ty,
            std::ptr::null_mut(),
            &mut sz,
        ) != 0
            || sz == 0
            || sz > 8192
        {
            RegCloseKey(hkey);
            return None;
        }
        let mut buf = vec![0u8; sz as usize];
        let ok = RegQueryValueExW(
            hkey,
            val.as_ptr(),
            std::ptr::null_mut(),
            &mut ty,
            buf.as_mut_ptr(),
            &mut sz,
        ) == 0;
        RegCloseKey(hkey);
        if ok {
            buf.truncate(sz as usize);
            Some(buf)
        } else {
            None
        }
    }
}

fn decode_trial_blob(raw: &[u8]) -> Option<StoredTrial> {
    #[cfg(windows)]
    let plain = win_guard::dpapi_unprotect(raw).unwrap_or_else(|| raw.to_vec());
    #[cfg(not(windows))]
    let plain = raw.to_vec();
    let tr: StoredTrial = serde_json::from_slice(&plain).ok()?;
    if tr.hwid != get_hwid() || tr.started_at == 0 {
        return None;
    }
    if tr.mac != compute_trial_mac(&tr) {
        return None;
    }
    Some(tr)
}

fn save_trial_record(tr: &mut StoredTrial) {
    tr.mac = compute_trial_mac(tr);
    if let Ok(json) = serde_json::to_vec(tr) {
        #[cfg(windows)]
        let data = win_guard::dpapi_protect(&json).unwrap_or(json);
        #[cfg(not(windows))]
        let data = json;
        let _ = std::fs::write(trial_file_path(), &data);
        #[cfg(windows)]
        reg_write_trial_bytes(&data);
    }
}

pub fn check_trial_status() -> (bool, u64, u64) {
    let now = now_unix();
    let hwid = get_hwid();
    let from_file = std::fs::read(trial_file_path())
        .ok()
        .and_then(|b| decode_trial_blob(&b));
    #[cfg(windows)]
    let from_reg = reg_read_trial_bytes().and_then(|b| decode_trial_blob(&b));
    #[cfg(not(windows))]
    let from_reg: Option<StoredTrial> = None;

    let mut tr = match (from_file.clone(), from_reg.clone()) {
        (Some(f), Some(r)) => {
            if f.started_at <= r.started_at {
                f
            } else {
                r
            }
        }
        (Some(f), None) => f,
        (None, Some(r)) => r,
        (None, None) => {
            let mut fresh = StoredTrial {
                hwid,
                started_at: now,
                last_seen_at: now,
                mac: String::new(),
            };
            save_trial_record(&mut fresh);
            return (true, 15, TRIAL_DURATION_SECS);
        }
    };

    if now > 0 && tr.last_seen_at > now + 300 {
        // Clock rollback detected: lock trial
        return (false, 0, 0);
    }
    if now > tr.last_seen_at + 60 || from_file.is_none() || from_reg.is_none() {
        if now > tr.last_seen_at {
            tr.last_seen_at = now;
        }
        save_trial_record(&mut tr);
    }
    let expires_at = tr.started_at.saturating_add(TRIAL_DURATION_SECS);
    let remaining = expires_at.saturating_sub(now);
    if remaining == 0 {
        (false, 0, 0)
    } else {
        let days = (remaining + 86399) / 86400;
        (true, days, remaining)
    }
}

pub fn verify_privacy_gate(peer_proof: Option<&str>) -> Result<u64, String> {
    let cap = security_guard_check()?;
    if cap == 0 {
        return Err("Integrity guard failed".to_string());
    }
    if let Ok(local_cap) = verify_before_connect() {
        if local_cap != 0 {
            return Ok(local_cap);
        }
    }
    if let Some(p) = peer_proof {
        if let Ok(peer_cap) = verify_peer_license_proof(p) {
            if peer_cap != 0 {
                return Ok(peer_cap);
            }
        }
    }
    let (trial_active, _days_left, _rem) = check_trial_status();
    if trial_active {
        return Ok(cap);
    }
    Err("Đã hết 15 ngày dùng thử! Vui lòng mua & kích hoạt Key bản quyền để tiếp tục dùng màn hình riêng tư.".to_string())
}

pub fn get_license_status_json() -> String {
    let hwid = get_hwid();
    let guard_res = security_guard_check();
    let (tamper, tamper_reason) = match guard_res {
        Ok(_) => (false, String::new()),
        Err(e) => (true, e),
    };
    let (trial_active, trial_days_left, trial_rem_secs) = check_trial_status();
    if let Some(st) = load_stored_license() {
        serde_json::json!({
            "active": !tamper,
            "hwid": hwid,
            "key": st.key,
            "expires_at": format_expiry_vn(&st.expires_at),
            "plan": st.plan,
            "trial_active": false,
            "trial_days_left": 0,
            "trial_remaining_secs": 0,
            "trial_expired": false,
            "message": if tamper { tamper_reason.clone() } else { "ĐÃ KÍCH HOẠT BẢN QUYỀN".to_string() },
            "tamper": tamper,
            "tamper_reason": tamper_reason,
        })
        .to_string()
    } else {
        let trial_msg = if tamper {
            tamper_reason.clone()
        } else if trial_active {
            format!("DÙNG THỬ MIỄN PHÍ: CÒN {} NGÀY (Màn hình riêng tư)", trial_days_left)
        } else {
            "HẾT 15 NGÀY DÙNG THỬ — VUI LÒNG MUA KEY BẢN QUYỀN".to_string()
        };
        serde_json::json!({
            "active": false,
            "hwid": hwid,
            "key": "",
            "expires_at": "",
            "plan": "",
            "trial_active": trial_active,
            "trial_days_left": trial_days_left,
            "trial_remaining_secs": trial_rem_secs,
            "trial_expired": !trial_active,
            "message": trial_msg,
            "tamper": tamper,
            "tamper_reason": tamper_reason,
        })
        .to_string()
    }
}

pub fn start_heartbeat_thread() {
    if let Ok(mut g) = GUARD.lock() {
        if g.heartbeat_started {
            return;
        }
        g.heartbeat_started = true;
    } else {
        return;
    }
    std::thread::spawn(|| {
        #[cfg(windows)]
        win_guard::hide_thread_from_debugger();
        loop {
            std::thread::sleep(Duration::from_secs(180));
            if security_guard_check().is_err() {
                clear_stored_license();
                continue;
            }
            if let Some(st) = load_stored_license() {
                if let Ok(client) = build_http_client() {
                    let url = api_url(&ENC_EP_HEARTBEAT);
                    let body = serde_json::json!({
                        deobf(&ENC_K_KEY, OBF_SEED): st.key,
                        deobf(&ENC_K_DEVID, OBF_SEED): st.hwid,
                        deobf(&ENC_K_APP, OBF_SEED): deobf(&ENC_APP_TAG, OBF_SEED),
                    });
                    if let Ok(resp) = client.post(&url).json(&body).send() {
                        if let Ok(parsed) = resp.json::<ApiResponse>() {
                            if !parsed.success || parsed.valid == Some(false) {
                                clear_stored_license();
                            }
                        }
                    }
                }
            }
        }
    });
}
