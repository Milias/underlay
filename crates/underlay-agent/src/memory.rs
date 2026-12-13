//! The guest's file cache, held to a budget. Linux keeps file pages until
//! memory runs short, which a guest with this much RAM never does, so the
//! Mac would hold all of it. Every so often what the cache holds beyond the
//! budget is reclaimed, coldest pages first; the guest has no swap, so only
//! file pages go. Free page reporting then returns them to the Mac.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Bytes(u64);

impl Bytes {
    fn from_kib(kib: u64) -> Self {
        Self(kib * 1024)
    }
}

/// A desktop's working set of binaries, libraries, fonts and browser files.
const CACHE_BUDGET: Bytes = Bytes(4 << 30);

fn file_cache(meminfo: &str) -> Option<Bytes> {
    let kib = |field: &str| {
        meminfo.lines().find_map(|line| {
            line.strip_prefix(field)?
                .strip_prefix(':')?
                .trim()
                .strip_suffix(" kB")?
                .parse::<u64>()
                .ok()
        })
    };
    Some(Bytes::from_kib(kib("Active(file)")? + kib("Inactive(file)")?))
}

fn excess(cache: Bytes) -> Option<Bytes> {
    cache.0.checked_sub(CACHE_BUDGET.0).filter(|over| *over > 0).map(Bytes)
}

#[cfg(target_os = "linux")]
pub(crate) fn start() {
    use std::time::Duration;
    const PERIOD: Duration = Duration::from_secs(30);
    let spawned = std::thread::Builder::new().name("memory".into()).spawn(|| {
        let mut said = false;
        loop {
            std::thread::sleep(PERIOD);
            if let Err(e) = trim()
                && !said
            {
                eprintln!("trimming the guest's file cache: {e:#}");
                said = true;
            }
        }
    });
    if let Err(e) = spawned {
        eprintln!("starting the memory thread: {e}");
    }
}

#[cfg(target_os = "linux")]
fn trim() -> anyhow::Result<()> {
    use anyhow::Context;
    const MEMINFO: &str = "/proc/meminfo";
    const RECLAIM: &str = "/sys/fs/cgroup/memory.reclaim";
    let meminfo = std::fs::read_to_string(MEMINFO).with_context(|| format!("reading {MEMINFO}"))?;
    let cache = file_cache(&meminfo).with_context(|| format!("no Active(file) and Inactive(file) in {MEMINFO}"))?;
    let Some(over) = excess(cache) else { return Ok(()) };
    match std::fs::write(RECLAIM, over.0.to_string()) {
        // The kernel reclaimed less than asked, which is how it says the cache is in use.
        Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => Ok(()),
        written => written.with_context(|| format!("writing {RECLAIM}")),
    }
}

#[cfg(test)]
mod tests;
