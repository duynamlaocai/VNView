use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine},
    sodiumoxide::crypto::sign,
};
use serde_json::Value;

const BUILD_SEAL_PUBLIC_KEY: &str = "xDb1HyepQ8mgdw4Kyf_w2cUQXUeL1WsXmwtoKVGnAOs";
const UPDATE_HOSTS: [&str; 2] = ["dashboard.hoptodesk.com", "eu.dashboard.hoptodesk.com"];
const DOWNLOAD_PREFIX: &str = "/downloads/custom-builds/";

#[derive(Clone, Debug, PartialEq)]
pub struct Package {
    pub host: String,
    pub path: String,
    pub sha256: String,
    pub build_id: u64,
    pub seal: String,
}

impl Package {
    pub fn parse(v: &Value) -> Result<Self, String> {
        let host = v["host"].as_str().unwrap_or_default().to_ascii_lowercase();
        let path = v["path"].as_str().unwrap_or_default().to_string();
        let sha256 = v["sha256"].as_str().unwrap_or_default().to_ascii_lowercase();
        let build_id = v["build_id"].as_u64().unwrap_or(0);
        let seal = v["seal"].as_str().unwrap_or_default().to_string();
        if !UPDATE_HOSTS.contains(&host.as_str()) {
            return Err(hbb_common::brand::text("The download host is not a HopToDesk dashboard").into_owned());
        }
        if !download_path_ok(&path) {
            return Err("The download path is not a custom build package".to_string());
        }
        if sha256.len() != 64 || !sha256.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err("The package sha256 is invalid".to_string());
        }
        if build_id == 0 || seal.is_empty() {
            return Err("The package build_id and seal are required".to_string());
        }
        Ok(Self { host, path, sha256, build_id, seal })
    }

    pub fn url(&self) -> String {
        format!("https://{}{}", self.host, self.path)
    }

    fn sealed_for(&self, owner: &str) -> bool {
        seal_valid(
            &["custom-update", &self.host, &self.build_id.to_string(), owner],
            &self.sha256,
            &self.seal,
        )
    }
}

fn download_path_ok(path: &str) -> bool {
    let (file, query) = path.split_once('?').unwrap_or((path, ""));
    let file_ok = file.starts_with(DOWNLOAD_PREFIX)
        && file.ends_with(".deb")
        && !file.contains("..")
        && file.chars().all(|c| c.is_ascii_alphanumeric() || "/._-".contains(c));
    let query_ok = query.is_empty()
        || query.split('&').all(|part| match part.split_once('=') {
            Some(("exp", v)) => !v.is_empty() && v.chars().all(|c| c.is_ascii_digit()),
            Some(("sig", v)) => !v.is_empty() && v.chars().all(|c| c.is_ascii_hexdigit()),
            _ => false,
        });
    file_ok && query_ok
}

pub fn seal_valid(fields: &[&str], sha256: &str, seal: &str) -> bool {
    let Ok(key) = URL_SAFE_NO_PAD.decode(BUILD_SEAL_PUBLIC_KEY) else {
        return false;
    };
    let Some(key) = sign::PublicKey::from_slice(&key) else {
        return false;
    };
    let Ok(signature) = URL_SAFE_NO_PAD.decode(seal) else {
        return false;
    };
    let Ok(signature) = sign::Signature::from_bytes(&signature) else {
        return false;
    };
    let mut lines = vec!["hoptodesk-seal-v1"];
    lines.extend_from_slice(fields);
    lines.push(sha256);
    sign::verify_detached(&signature, lines.join("\n").as_bytes(), &key)
}

#[derive(Debug)]
pub struct UpdatePlan {
    pub new: Package,
    pub rollback: Package,
}

pub fn check_request(request: &Value, owner: &str, current_build: u64) -> Result<UpdatePlan, String> {
    if owner.is_empty() || current_build == 0 {
        return Err("This app is not a branded build that can update itself".to_string());
    }
    let new = Package::parse(&request["package"])?;
    let rollback = Package::parse(&request["rollback"])?;
    if new.host != rollback.host {
        return Err("The new and rollback packages come from different dashboards".to_string());
    }
    if new.build_id <= current_build {
        return Err(format!(
            "Build {} is not newer than this device's build {}",
            new.build_id, current_build
        ));
    }
    if rollback.build_id != current_build {
        return Err("The rollback package is not this device's current build".to_string());
    }
    if !new.sealed_for(owner) {
        return Err("The new package is not sealed for this company's app".to_string());
    }
    if !rollback.sealed_for(owner) {
        return Err("The rollback package is not sealed for this company's app".to_string());
    }
    Ok(UpdatePlan { new, rollback })
}

pub fn update_script(
    new_path: &std::path::Path,
    rollback_path: &std::path::Path,
    new_build: u64,
    old_build: u64,
    app: &str,
) -> Result<String, String> {
    if app.is_empty() || !app.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit()) {
        return Err(format!("The app name '{}' cannot name a Linux service", app));
    }
    Ok(format!(
        r#"#!/bin/sh
set -u
NEW='{new}'
OLD='{old}'
log() {{ logger -t hoptodesk-update "$*" 2>/dev/null; echo "$*"; }}
install_pkg() {{
  dpkg -i --force-confold --force-downgrade "$1" || {{
    DEBIAN_FRONTEND=noninteractive apt-get -f install -y && dpkg -i --force-confold --force-downgrade "$1"
  }}
}}
running() {{
  systemctl is-active --quiet {app} && /usr/bin/{app} --version >/dev/null 2>&1
}}
healthy() {{
  i=0
  while [ "$i" -lt 18 ]; do
    sleep 5
    if running; then
      pid=$(systemctl show -p MainPID --value {app})
      sleep 30
      if [ "$pid" != "0" ] && running && [ "$(systemctl show -p MainPID --value {app})" = "$pid" ]; then
        return 0
      fi
    fi
    i=$((i + 1))
  done
  return 1
}}
log "installing build {new_build}"
if install_pkg "$NEW" && healthy; then
  log "build {new_build} installed"
  rm -f "$NEW" "$OLD"
  exit 0
fi
log "build {new_build} failed, rolling back to build {old_build}"
install_pkg "$OLD"
systemctl restart {app}
log "rolled back to build {old_build}"
rm -f "$NEW"
exit 1
"#,
        new = new_path.display(),
        old = rollback_path.display(),
        new_build = new_build,
        old_build = old_build,
        app = app,
    ))
}

#[cfg(target_os = "linux")]
pub mod linux {
    use super::{check_request, Package};
    use hbb_common::{log, tokio};
    use serde_json::Value;
    use std::io::Write;
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    use std::path::{Path, PathBuf};
    use std::process::Command;

    const PARENT_DIR: &str = "/var/cache/hoptodesk";
    const UPDATE_DIR: &str = "/var/cache/hoptodesk/update";
    const UPDATE_UNIT: &str = "hoptodesk-update";
    const MAX_PACKAGE_BYTES: usize = 300 * 1024 * 1024;

    pub fn install_as_root(request: &Value) -> Result<String, String> {
        if !crate::platform::is_root() {
            return Err("Only the root service installs updates".to_string());
        }
        let owner = hbb_common::config::custom_owner();
        let current = hbb_common::config::custom_build_id().parse::<u64>().unwrap_or(0);
        let plan = check_request(request, &owner, current)?;
        for tool in ["dpkg", "systemd-run", "systemctl"] {
            if !tool_exists(tool) {
                return Err(format!("This Linux has no {}, so the app cannot update itself", tool));
            }
        }
        if Command::new("systemctl")
            .args(["is-active", "--quiet", UPDATE_UNIT])
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
        {
            return Err("An update is already running on this device".to_string());
        }
        prepare_dir()?;
        let new_path = download_checked(&plan.new, "new.deb")?;
        let rollback_path = download_checked(&plan.rollback, "rollback.deb")?;
        let script = super::update_script(
            &new_path,
            &rollback_path,
            plan.new.build_id,
            plan.rollback.build_id,
            &crate::get_app_name_lower(),
        )?;
        let script = write_private("update.sh", script.as_bytes())?;
        let status = Command::new("systemd-run")
            .arg(format!("--unit={}", UPDATE_UNIT))
            .args(["--collect", "--quiet", "/bin/sh"])
            .arg(&script)
            .status()
            .map_err(|e| format!("Could not start the update: {}", e))?;
        if !status.success() {
            return Err("Could not start the update job".to_string());
        }
        log::info!(
            "Custom update: build {} started, rollback build {}",
            plan.new.build_id,
            plan.rollback.build_id
        );
        Ok(format!("Update to build {} started", plan.new.build_id))
    }

    fn tool_exists(name: &str) -> bool {
        ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .iter()
            .any(|dir| Path::new(dir).join(name).exists())
    }

    fn prepare_dir() -> Result<(), String> {
        for dir in [PARENT_DIR, UPDATE_DIR] {
            match std::fs::symlink_metadata(dir) {
                Ok(meta) => {
                    if !meta.file_type().is_dir() || meta.uid() != 0 {
                        return Err(format!("{} is not a directory owned by root", dir));
                    }
                }
                Err(_) => std::fs::create_dir(dir).map_err(|e| format!("Could not create {}: {}", dir, e))?,
            }
            std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))
                .map_err(|e| format!("Could not secure {}: {}", dir, e))?;
        }
        for name in ["new.deb", "rollback.deb", "update.sh"] {
            let path = Path::new(UPDATE_DIR).join(name);
            if std::fs::symlink_metadata(&path).is_ok() {
                std::fs::remove_file(&path).map_err(|e| format!("Could not clear {}: {}", path.display(), e))?;
            }
        }
        Ok(())
    }

    fn write_private(name: &str, contents: &[u8]) -> Result<PathBuf, String> {
        let path = Path::new(UPDATE_DIR).join(name);
        let mut file = hbb_common::fs::create_private_file(&path)
            .map_err(|e| format!("Could not save {}: {}", path.display(), e))?;
        file.write_all(contents).map_err(|e| {
            std::fs::remove_file(&path).ok();
            format!("Could not save {}: {}", path.display(), e)
        })?;
        Ok(path)
    }

    fn download_checked(package: &Package, name: &str) -> Result<PathBuf, String> {
        let url = package.url();
        let bytes = std::thread::spawn(move || {
            let rt = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
            rt.block_on(async {
                let response = crate::common::make_http_client()
                    .get(&url)
                    .send()
                    .await
                    .map_err(|e| format!("Download failed: {}", e))?;
                if !response.status().is_success() {
                    return Err(format!("Download failed: HTTP {}", response.status()));
                }
                if response.content_length().unwrap_or(0) as usize > MAX_PACKAGE_BYTES {
                    return Err("The package is too large".to_string());
                }
                let bytes = response.bytes().await.map_err(|e| format!("Download failed: {}", e))?;
                if bytes.len() > MAX_PACKAGE_BYTES {
                    return Err("The package is too large".to_string());
                }
                Ok(bytes)
            })
        })
        .join()
        .map_err(|_| "Download thread failed".to_string())??;
        use sha2::{Digest, Sha256};
        if format!("{:x}", Sha256::digest(&bytes)) != package.sha256 {
            return Err(format!("Build {} does not match its sealed checksum", package.build_id));
        }
        write_private(name, &bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn package(build_id: u64) -> Value {
        serde_json::json!({
            "host": UPDATE_HOSTS[0],
            "path": format!("/downloads/custom-builds/42/{}/remotedesk.deb", build_id),
            "sha256": "a".repeat(64),
            "build_id": build_id,
            "seal": "AAAA",
        })
    }

    #[test]
    fn refuses_unbranded_downgrade_and_foreign_hosts() {
        let ok = serde_json::json!({ "package": package(11), "rollback": package(10) });
        assert!(check_request(&ok, "", 10).is_err());
        let older = serde_json::json!({ "package": package(9), "rollback": package(10) });
        assert!(check_request(&older, "u_example", 10).unwrap_err().contains("not newer"));
        let mut foreign = package(11);
        foreign["host"] = serde_json::json!("example.com");
        let req = serde_json::json!({ "package": foreign, "rollback": package(10) });
        assert!(check_request(&req, "u_example", 10).unwrap_err().contains("host"));
        let mut traversal = package(11);
        traversal["path"] = serde_json::json!("/downloads/custom-builds/../x.deb");
        assert!(Package::parse(&traversal).is_err());
        assert!(download_path_ok("/downloads/custom-builds/42/11/remotedesk.deb?exp=1893456000&sig=0a1b2c"));
        assert!(!download_path_ok("/downloads/custom-builds/42/11/remotedesk.deb?exp=1&next=https://example.com"));
        assert!(!download_path_ok("/downloads/custom-builds/42/11/remotedesk.exe"));
        assert!(check_request(&ok, "u_example", 10).unwrap_err().contains("not sealed"));
    }

    #[test]
    fn update_script_is_valid_shell() {
        let script = update_script(
            std::path::Path::new("/var/cache/hoptodesk/update/new.deb"),
            std::path::Path::new("/var/cache/hoptodesk/update/rollback.deb"),
            11,
            10,
            "remotedesk",
        )
        .unwrap();
        let path = std::env::temp_dir().join(format!("hoptodesk-update-test-{}.sh", std::process::id()));
        std::fs::write(&path, &script).unwrap();
        let status = std::process::Command::new("sh").arg("-n").arg(&path).status().unwrap();
        std::fs::remove_file(&path).ok();
        assert!(status.success());
        assert!(script.contains("installing build 11") && script.contains("rolling back to build 10"));
        assert!(script.contains("systemctl is-active --quiet remotedesk && /usr/bin/remotedesk --version"));
        assert!(script.contains("systemctl restart remotedesk"));
        assert!(!script.contains("--value hoptodesk") && !script.contains("restart hoptodesk"));
    }

    #[test]
    fn update_script_refuses_unsafe_app_names() {
        let new = std::path::Path::new("/var/cache/hoptodesk/update/new.deb");
        let old = std::path::Path::new("/var/cache/hoptodesk/update/rollback.deb");
        assert!(update_script(new, old, 11, 10, "").is_err());
        assert!(update_script(new, old, 11, 10, "remote desk").is_err());
        assert!(update_script(new, old, 11, 10, "x;reboot").is_err());
        assert!(update_script(new, old, 11, 10, "hoptodesk").is_ok());
    }

    #[test]
    fn seal_rejects_garbage() {
        assert!(!seal_valid(&["custom-update", UPDATE_HOSTS[0], "11", "u_example"], &"a".repeat(64), "AAAA"));
    }
}
