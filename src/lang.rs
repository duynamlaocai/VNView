use serde_json::{json, value::Value};
use std::ops::Deref;

mod ar;
mod be;
mod bg;
mod ca;
mod cn;
mod cs;
mod da;
mod de;
mod el;
mod en;
mod eo;
mod es;
mod et;
mod eu;
mod fa;
mod fr;
mod he;
mod hr;
mod hu;
mod id;
mod it;
mod ja;
mod ko;
mod kz;
mod lt;
mod lv;
mod nb;
mod nl;
mod pl;
mod ptbr;
mod ro;
mod ru;
mod sk;
mod sl;
mod sq;
mod sr;
mod sv;
mod th;
mod tr;
mod tw;
mod uk;
mod vi;
mod fi;


lazy_static::lazy_static! {
    pub static ref LANGS: Value =
        json!(vec![
            ("en", "English"),
            ("fr", "Français"),
            ("es", "Español"),
            ("it", "Italiano"),
            ("de", "Deutsch"),
            ("nl", "Nederlands"),
            ("pt", "Português (Brazil)"),
            ("ca", "Català"),
            ("eo", "Esperanto"),
            ("eu", "Euskara"),            
            ("cs", "Čeština"),
            ("hu", "Magyar"),
            ("da", "Dansk"),
            ("nb", "Norsk bokmål"),            
            ("sv", "Svenska"),
            ("fi", "Suomi"),            
            ("pl", "Polski"),
            ("lt", "Lietuvių"),
    		("lv", "Latviešu"),            
    		("et", "Eesti keel"),    		
            ("sr", "Srpski"),
            ("hr", "Hrvatski"),
            ("sq", "Shqip"),
            ("sk", "Slovenčina"),
            ("sl", "Slovenščina"),
            ("ro", "Română"),            			
            ("bg", "български"),
            ("be", "Беларуская"),            
            ("el", "Ελληνικά"),
            ("tr", "Türkçe"),
            ("ru", "Русский"),
            ("uk", "Українська"),
            ("kz", "Қазақ"),
            ("ar", "العربية"),
            ("he", "עברית"),
            ("fa", "فارسی"),
            ("id", "Indonesia"),
            ("ko", "한국어"),
            ("ja", "日本語"),
            ("zh-cn", "简体中文"),
            ("zh-tw", "繁體中文"),
            ("vi", "Tiếng Việt"),
            ("th", "ไทย"),			
        ]);
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn translate(name: String) -> String {
    let locale = sys_locale::get_locale().unwrap_or_default().to_lowercase();
    translate_locale(name, &locale)
}

pub fn translate_locale(name: String, locale: &str) -> String {
    let mut lang = hbb_common::config::LocalConfig::get_option("lang").to_lowercase();
    #[cfg(windows)]
    if lang.is_empty() {
        unsafe {
            use winapi::um::winreg::{RegCloseKey, RegOpenKeyExA, RegQueryValueExA, HKEY_CURRENT_USER};
            use winapi::um::winnt::KEY_READ;
            let mut hkey = std::ptr::null_mut();
            let subkey = b"Software\\VNview\0";
            if RegOpenKeyExA(HKEY_CURRENT_USER, subkey.as_ptr() as *const i8, 0, KEY_READ, &mut hkey) == 0 {
                let mut buf = [0u8; 32];
                let mut len: u32 = buf.len() as u32;
                let mut ty: u32 = 0;
                let valname = b"InstallLang\0";
                if RegQueryValueExA(hkey, valname.as_ptr() as *const i8, std::ptr::null_mut(), &mut ty, buf.as_mut_ptr(), &mut len) == 0 && len > 1 {
                    let s = std::ffi::CStr::from_bytes_until_nul(&buf[..len as usize]).ok().and_then(|c| c.to_str().ok()).unwrap_or("");
                    if !s.is_empty() {
                        lang = s.to_lowercase();
                    }
                }
                RegCloseKey(hkey);
            }
        }
    }
    if lang.is_empty() {
        // zh_CN on Linux, zh-Hans-CN on mac, zh_CN_#Hans on Android
        if locale.starts_with("zh") {
            let traditional = locale.contains("tw")
                || (!locale.contains("hans")
                    && ["hk", "mo", "hant"].iter().any(|x| locale.contains(x)));
            lang = (if traditional { "zh-tw" } else { "zh-cn" }).to_owned();
        }
    }
    if lang.is_empty() {
        lang = locale
            .split("-")
            .next()
            .map(|x| x.split("_").next().unwrap_or_default())
            .unwrap_or_default()
            .to_owned();
        if lang == "iw" {
            lang = "he".to_owned();
        } else if lang == "in" {
            lang = "id".to_owned();
        } else if lang == "no" || lang == "nn" {
            lang = "nb".to_owned();
        }
    }
    let lang = lang.to_lowercase();
    translate_lang(name, &lang)
}

fn translate_lang(name: String, lang: &str) -> String {
    if !hbb_common::brand::is_set() {
        return lookup(&name, lang)
            .map(str::to_owned)
            .unwrap_or(name)
            .replace("HopToDesk", "VNview");
    }
    if let Some(key) = branded_key(&name) {
        return lookup(key, lang)
            .map(|found| hbb_common::brand::lang(found.to_owned()))
            .unwrap_or(name);
    }
    if hbb_common::brand::mentions_default_name(&name) {
        return name;
    }
    lookup(&name, lang)
        .map(|found| hbb_common::brand::lang(found.to_owned()))
        .unwrap_or(name)
}

fn branded_key(name: &str) -> Option<&'static str> {
    static KEYS: std::sync::OnceLock<std::collections::HashMap<String, &'static str>> =
        std::sync::OnceLock::new();
    KEYS.get_or_init(|| {
        let mut keys = std::collections::HashMap::new();
        let codes = LANGS.as_array().cloned().unwrap_or_default();
        for code in codes.iter().filter_map(|pair| pair.get(0).and_then(|c| c.as_str())) {
            for key in table(code).keys() {
                let branded = hbb_common::brand::lang(key.to_string());
                if branded != *key {
                    keys.insert(branded, *key);
                }
            }
        }
        keys
    })
    .get(name)
    .copied()
}

fn lookup(name: &str, lang: &str) -> Option<&'static str> {
    match table(lang).get(name) {
        Some(v) if !v.is_empty() => Some(*v),
        _ if lang != "en" => en::T.get(name).copied().filter(|v| !v.is_empty()),
        _ => None,
    }
}

fn table(lang: &str) -> &'static std::collections::HashMap<&'static str, &'static str> {
    match lang {
        "fr" => fr::T.deref(),
        "zh-cn" => cn::T.deref(),
        "it" => it::T.deref(),
        "zh-tw" => tw::T.deref(),
        "de" => de::T.deref(),
        "nb" => nb::T.deref(),
        "nl" => nl::T.deref(),
        "es" => es::T.deref(),
        "et" => et::T.deref(),
        "eu" => eu::T.deref(),
        "hu" => hu::T.deref(),
        "ru" => ru::T.deref(),
        "eo" => eo::T.deref(),
        "id" => id::T.deref(),
        "ptbr" => ptbr::T.deref(),
        "br" => ptbr::T.deref(),
        "pt" => ptbr::T.deref(),
        "tr" => tr::T.deref(),
        "cs" => cs::T.deref(),
        "da" => da::T.deref(),
        "sk" => sk::T.deref(),
        "vi" => vi::T.deref(),
        "pl" => pl::T.deref(),
        "ja" => ja::T.deref(),
        "ko" => ko::T.deref(),
        "kz" | "kk" => kz::T.deref(),
        "uk" => uk::T.deref(),
        "fa" => fa::T.deref(),
        "fi" => fi::T.deref(),
        "ca" => ca::T.deref(),
        "el" => el::T.deref(),		
        "sv" => sv::T.deref(),
        "sq" => sq::T.deref(),
        "sr" => sr::T.deref(),
        "th" => th::T.deref(),		
        "sl" => sl::T.deref(),
        "ro" => ro::T.deref(),
        "lt" => lt::T.deref(),
		"lv" => lv::T.deref(),
        "ar" => ar::T.deref(),
        "bg" => bg::T.deref(),        
        "be" => be::T.deref(),
        "he" => he::T.deref(),
        "hr" => hr::T.deref(),
        _ => en::T.deref(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_language_shows_an_internal_key_name() {
        let codes: Vec<String> = LANGS
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|x| x.get(0).and_then(|c| c.as_str()).map(|c| c.to_owned()))
            .collect();
        assert!(codes.len() > 30);
        for code in &codes {
            for (&key, &english) in en::T.iter() {
                let internal_name = !key.contains(' ')
                    && key.to_lowercase() == key
                    && (key.contains('-') || key.contains('_'));
                if !internal_name || english.is_empty() {
                    continue;
                }
                assert_ne!(translate_lang(key.to_owned(), code), key, "{code} shows {key}");
            }
        }
    }
}
