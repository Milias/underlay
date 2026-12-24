//! SIGTERM, which the app sends when the guest does not power off in time,
//! stops the VM as a power-off does. A process that ends with its VM alive
//! leaves the guest's memory to macOS, which may keep it until a restart.

use anyhow::{Result, ensure};
use std::os::fd::RawFd;
use std::sync::atomic::{AtomicI32, Ordering};
use std::time::Duration;

/// How long libkrun gets to destroy the VM: it waits a second for the vCPUs.
/// SIGALRM ends the process after that.
const STOP_TIMEOUT: Duration = Duration::from_secs(5);

static STOP: AtomicI32 = AtomicI32::new(-1);

/// Only calls that are safe in a signal handler.
extern "C" fn stop(_signal: libc::c_int) {
    let one = 1u64.to_ne_bytes();
    // SAFETY: `STOP` is libkrun's stop eventfd, set before the handler was.
    unsafe {
        libc::write(STOP.load(Ordering::Relaxed), one.as_ptr().cast(), one.len());
        libc::alarm(STOP_TIMEOUT.as_secs() as libc::c_uint);
    }
}

/// From now on SIGTERM stops the VM whose stop eventfd is `eventfd`.
pub fn stops_vm(eventfd: RawFd) -> Result<()> {
    STOP.store(eventfd, Ordering::Relaxed);
    let handler: extern "C" fn(libc::c_int) = stop;
    // SAFETY: the handler makes only async-signal-safe calls.
    let previous = unsafe { libc::signal(libc::SIGTERM, handler as libc::sighandler_t) };
    ensure!(previous != libc::SIG_ERR, "handling SIGTERM: {}", std::io::Error::last_os_error());
    Ok(())
}

pub fn now() {
    // SAFETY: raises a signal this process handles.
    unsafe { libc::raise(libc::SIGTERM) };
}
