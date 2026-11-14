use std::{
    fs, io,
    os::unix::{
        fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt},
        io::AsRawFd,
    },
    path::{Path, PathBuf},
};

const SHARED_DIR_MODE: u32 = 0o777;
const REPAIR_TRIES: usize = 3;
const STAGING_TRIES: usize = 4;

fn euid() -> u32 {
    unsafe { libc::geteuid() }
}

pub fn prepare(dir: &Path) {
    let euid = euid();
    for _ in 0..REPAIR_TRIES {
        match fs::symlink_metadata(dir) {
            Ok(meta) if meta.is_dir() => {}
            Ok(_) if euid != 0 => return,
            Ok(_) => {
                fs::remove_file(dir).ok();
                fs::create_dir(dir).ok();
            }
            Err(_) => {
                fs::create_dir(dir).ok();
            }
        }
        let handle = match open_dir_no_follow(dir) {
            Ok(handle) => handle,
            Err(err) if err.kind() == io::ErrorKind::PermissionDenied => return,
            Err(_) => continue,
        };
        let Some(meta) = handle.metadata().ok().filter(|meta| meta.is_dir()) else {
            return;
        };
        if meta.uid() != 0 && meta.uid() != euid {
            if euid != 0 || unsafe { libc::fchown(handle.as_raw_fd(), 0, libc::gid_t::MAX) } != 0 {
                return;
            }
            if !still_names(dir, &meta) {
                unsafe { libc::fchown(handle.as_raw_fd(), meta.uid(), libc::gid_t::MAX) };
                continue;
            }
        }
        if meta.mode() & 0o7777 != SHARED_DIR_MODE {
            handle
                .set_permissions(fs::Permissions::from_mode(SHARED_DIR_MODE))
                .ok();
        }
        return;
    }
}

pub fn bind_socket<T>(
    path: &str,
    mode: u32,
    bind: impl FnOnce(&str) -> io::Result<T>,
) -> io::Result<T> {
    let target = Path::new(path);
    let (Some(dir), Some(name)) = (target.parent(), target.file_name()) else {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, path.to_owned()));
    };
    let (Some(base), Some(label)) = (dir.parent(), dir.file_name()) else {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, path.to_owned()));
    };
    if !fit_for_listening(dir) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!("{} is not a directory this process can listen in", dir.display()),
        ));
    }
    if !shields_entries(base) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!("{} lets other users replace its entries", base.display()),
        ));
    }
    let staging = create_staging_dir(base, &label.to_string_lossy())?;
    let staged = staging.join(name);
    let placed = bind_and_link(&staged, target, mode, bind);
    fs::remove_file(&staged).ok();
    fs::remove_dir(&staging).ok();
    placed
}

fn bind_and_link<T>(
    staged: &Path,
    target: &Path,
    mode: u32,
    bind: impl FnOnce(&str) -> io::Result<T>,
) -> io::Result<T> {
    let staged_str = staged
        .to_str()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, staged.display().to_string()))?;
    let listener = bind(staged_str)?;
    fs::set_permissions(staged, fs::Permissions::from_mode(mode))?;
    fs::hard_link(staged, target)?;
    Ok(listener)
}

fn open_dir_no_follow(dir: &Path) -> io::Result<fs::File> {
    fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_DIRECTORY | libc::O_NONBLOCK)
        .open(dir)
}

fn still_names(dir: &Path, meta: &fs::Metadata) -> bool {
    fs::symlink_metadata(dir).map_or(false, |now| {
        now.dev() == meta.dev() && now.ino() == meta.ino()
    })
}

fn fit_for_listening(dir: &Path) -> bool {
    let euid = euid();
    fs::symlink_metadata(dir).map_or(false, |meta| {
        meta.is_dir() && (euid != 0 || meta.uid() == 0)
    })
}

fn shields_entries(base: &Path) -> bool {
    let euid = euid();
    fs::metadata(base).map_or(false, |meta| {
        meta.is_dir()
            && (meta.uid() == 0 || meta.uid() == euid)
            && (meta.mode() & 0o1000 != 0 || meta.mode() & 0o022 == 0)
    })
}

fn create_staging_dir(base: &Path, label: &str) -> io::Result<PathBuf> {
    let mut last = io::Error::from(io::ErrorKind::AlreadyExists);
    for _ in 0..STAGING_TRIES {
        let staging = base.join(format!(".{}-{:08x}", label, rand::random::<u32>()));
        match fs::DirBuilder::new().mode(0o700).create(&staging) {
            Ok(()) => return Ok(staging),
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => last = err,
            Err(err) => return Err(err),
        }
    }
    Err(last)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::{
        fs::symlink,
        net::{UnixListener, UnixStream},
    };

    fn scratch() -> PathBuf {
        let base = std::env::temp_dir().join(format!("ipcd-{:08x}", rand::random::<u32>()));
        fs::DirBuilder::new().mode(0o700).create(&base).unwrap();
        base
    }

    fn mode_of(path: &Path) -> u32 {
        fs::symlink_metadata(path).unwrap().mode() & 0o7777
    }

    fn names_in(dir: &Path) -> Vec<String> {
        let mut names: Vec<String> = fs::read_dir(dir)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }

    fn listen(target: &Path) -> io::Result<UnixListener> {
        bind_socket(target.to_str().unwrap(), 0o777, |at| UnixListener::bind(at))
    }

    #[test]
    fn socket_lands_in_place_with_its_mode() {
        let base = scratch();
        let dir = base.join("S");
        prepare(&dir);
        assert_eq!(mode_of(&dir), SHARED_DIR_MODE);
        let target = dir.join("s");
        let listener = listen(&target).unwrap();
        assert_eq!(mode_of(&target), 0o777);
        UnixStream::connect(&target).unwrap();
        listener.accept().unwrap();
        assert_eq!(names_in(&base), ["S"]);
        fs::remove_dir_all(&base).ok();
    }

    #[test]
    fn planted_socket_link_is_never_followed() {
        let base = scratch();
        let dir = base.join("S");
        prepare(&dir);
        let victim = base.join("victim");
        fs::write(&victim, b"").unwrap();
        fs::set_permissions(&victim, fs::Permissions::from_mode(0o600)).unwrap();
        let target = dir.join("s");
        symlink(&victim, &target).unwrap();
        assert_eq!(listen(&target).unwrap_err().kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(mode_of(&victim), 0o600);
        assert!(fs::symlink_metadata(&target).unwrap().file_type().is_symlink());
        assert_eq!(names_in(&base), ["S", "victim"]);
        fs::remove_dir_all(&base).ok();
    }

    #[test]
    fn planted_dir_link_is_never_followed() {
        let base = scratch();
        let victim = base.join("victim");
        fs::DirBuilder::new().mode(0o700).create(&victim).unwrap();
        let dir = base.join("S");
        symlink(&victim, &dir).unwrap();
        prepare(&dir);
        assert_eq!(mode_of(&victim), 0o700);
        let still_linked = fs::symlink_metadata(&dir).unwrap().file_type().is_symlink();
        assert_eq!(still_linked, euid() != 0);
        if still_linked {
            let refused = listen(&dir.join("s")).unwrap_err();
            assert_eq!(refused.kind(), io::ErrorKind::PermissionDenied);
            assert!(names_in(&victim).is_empty());
        }
        fs::remove_dir_all(&base).ok();
    }
}
