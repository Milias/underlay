use super::{Bytes, CACHE_BUDGET, excess, file_cache};

const MEMINFO: &str = "\
MemTotal:       50331648 kB
MemFree:        40000000 kB
Active:          3000000 kB
Inactive:        2000000 kB
Active(anon):     111111 kB
Inactive(anon):   222222 kB
Active(file):       1000 kB
Inactive(file):      500 kB
Unevictable:           0 kB
";

#[test]
fn the_file_cache_is_the_active_and_inactive_file_pages_in_bytes() {
    assert_eq!(file_cache(MEMINFO), Some(Bytes(1500 * 1024)));
}

#[test]
fn a_meminfo_without_a_file_field_has_no_file_cache() {
    let without_inactive = MEMINFO.replace("Inactive(file):      500 kB\n", "");
    assert_eq!(file_cache(&without_inactive), None);
}

#[test]
fn a_cache_within_the_budget_reclaims_nothing() {
    assert_eq!(excess(CACHE_BUDGET), None);
    assert_eq!(excess(Bytes(CACHE_BUDGET.0 - 1)), None);
}

#[test]
fn a_cache_over_the_budget_reclaims_the_excess() {
    assert_eq!(excess(Bytes(CACHE_BUDGET.0 + 4096)), Some(Bytes(4096)));
}
