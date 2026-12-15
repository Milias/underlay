use anyhow::{Context, Result};
use std::ffi::c_int;
use std::io;

pub(super) fn raise_to_kernel_cap() -> Result<libc::rlim_t> {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: a valid out pointer.
    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) } != 0 {
        return Err(io::Error::last_os_error()).context("getrlimit(RLIMIT_NOFILE)");
    }
    limit.rlim_cur = limit.rlim_max.min(max_files_per_process()?);
    // SAFETY: a valid in pointer.
    if unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &limit) } != 0 {
        return Err(io::Error::last_os_error()).context("setrlimit(RLIMIT_NOFILE)");
    }
    Ok(limit.rlim_cur)
}

fn max_files_per_process() -> Result<libc::rlim_t> {
    let mut value: c_int = 0;
    let mut size = size_of::<c_int>();
    // SAFETY: a NUL-terminated name and an out buffer of the size passed.
    let ret = unsafe {
        libc::sysctlbyname(
            c"kern.maxfilesperproc".as_ptr(),
            (&raw mut value).cast(),
            &mut size,
            std::ptr::null_mut(),
            0,
        )
    };
    if ret != 0 {
        return Err(io::Error::last_os_error()).context("sysctl kern.maxfilesperproc");
    }
    libc::rlim_t::try_from(value).context("kern.maxfilesperproc is negative")
}
