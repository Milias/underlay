//! A thread per running sway that says when the arrangement is to be applied
//! again (see `events`), and a watch for the sways that start. A sway that
//! ends closes its socket, which ends its thread.

use super::{Message, RUN_USER, events, read_frame, sockets, write_message};
use std::collections::HashSet;
use std::ffi::CString;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};

const SUBSCRIPTIONS: &str = r#"["output","workspace","input"]"#;

/// Listens to every sway there is and every sway that starts, until the
/// watch fails. A sway's socket appears in its user's directory under
/// `/run/user`, a tmpfs mounted there when the user's session starts.
pub fn run(reapply: &Sender<()>) {
    if let Err(e) = follow(reapply) {
        eprintln!("watching {RUN_USER} for sway: {e}");
    }
}

fn follow(reapply: &Sender<()>) -> std::io::Result<()> {
    let mut inotify = inotify()?;
    let mut mountinfo = File::open("/proc/self/mountinfo")?;
    let listening = Arc::new(Mutex::new(HashSet::new()));
    let mut changes = [0; 1024];
    loop {
        let directories = crate::prefs::read_dir(RUN_USER);
        for directory in std::iter::once(PathBuf::from(RUN_USER)).chain(directories) {
            watch(&inotify, &directory);
        }
        for sock in sockets() {
            if listening.lock().unwrap().insert(sock.clone()) {
                let (thread_sock, thread_listening, reapply) = (sock.clone(), listening.clone(), reapply.clone());
                let spawned = std::thread::Builder::new().name("sway-events".into()).spawn(move || {
                    if let Err(e) = listen(&thread_sock, &reapply) {
                        eprintln!("sway at {}: {e}", thread_sock.display());
                    }
                    thread_listening.lock().unwrap().remove(&thread_sock);
                    let _ = reapply.send(());
                });
                if let Err(e) = spawned {
                    eprintln!("starting a sway events thread: {e}");
                    listening.lock().unwrap().remove(&sock);
                }
            }
        }
        wait(&mut inotify, &mut mountinfo, &mut changes)?;
    }
}

/// Blocks until something is created in a watched directory or the mount
/// table changes. A user's runtime directory is a tmpfs mounted over the
/// directory made for it, which leaves a watch on that directory blind.
fn wait(inotify: &mut File, mountinfo: &mut File, changes: &mut [u8]) -> std::io::Result<()> {
    let mut fds = [
        libc::pollfd { fd: inotify.as_raw_fd(), events: libc::POLLIN, revents: 0 },
        libc::pollfd { fd: mountinfo.as_raw_fd(), events: libc::POLLPRI, revents: 0 },
    ];
    // SAFETY: fds is an array of pollfd, and its length is passed with it.
    if unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, -1) } < 0 {
        return Err(std::io::Error::last_os_error());
    }
    if fds[0].revents & libc::POLLIN != 0 {
        let _drained = inotify.read(changes)?;
    }
    // The mount table keeps reporting the change until it is read again.
    if fds[1].revents & (libc::POLLPRI | libc::POLLERR) != 0 {
        mountinfo.seek(SeekFrom::Start(0))?;
        std::io::copy(mountinfo, &mut std::io::sink())?;
    }
    Ok(())
}

/// Asks to apply once subscribed, so that nothing between the last apply and
/// the subscription is missed, then each time an event calls for it.
fn listen(sock: &Path, reapply: &Sender<()>) -> std::io::Result<()> {
    let mut stream = UnixStream::connect(sock)?;
    write_message(&mut stream, Message::Subscribe, SUBSCRIPTIONS)?;
    let _ = reapply.send(());
    loop {
        let (kind, payload) = read_frame(&mut stream)?;
        if events::reapplies(kind, &payload) {
            let _ = reapply.send(());
        }
    }
}

fn inotify() -> std::io::Result<File> {
    // SAFETY: inotify_init1(2) takes only flags.
    let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: fd is a new descriptor nothing else owns.
    Ok(File::from(unsafe { OwnedFd::from_raw_fd(fd) }))
}

/// Has `inotify` read when something is created in `directory`; a directory
/// that is gone is not watched, and watching one twice is one watch.
fn watch(inotify: &File, directory: &Path) {
    let Ok(path) = CString::new(directory.as_os_str().as_bytes()) else {
        return;
    };
    // SAFETY: inotify is an inotify descriptor and path a NUL-terminated string.
    unsafe { libc::inotify_add_watch(inotify.as_raw_fd(), path.as_ptr(), libc::IN_CREATE) };
}
