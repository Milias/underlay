use super::{next_vsync, target_vsync};

const PERIOD_NS: u64 = 8_333_333;

#[test]
fn next_vsync_rounds_up_to_the_timeline() {
    assert_eq!(next_vsync(100, 100, PERIOD_NS), 100);
    assert_eq!(next_vsync(50, 100, PERIOD_NS), 100);
    assert_eq!(next_vsync(101, 100, PERIOD_NS), 100 + PERIOD_NS);
    assert_eq!(next_vsync(100 + 3 * PERIOD_NS, 100, PERIOD_NS), 100 + 3 * PERIOD_NS);
    assert_eq!(next_vsync(100 + 3 * PERIOD_NS + 1, 100, PERIOD_NS), 100 + 4 * PERIOD_NS);
}

#[test]
fn a_frame_ready_before_the_last_one_is_shown_waits_for_the_next_vsync() {
    let last_target = 100 + 5 * PERIOD_NS;
    assert_eq!(
        target_vsync(last_target - 1_000_000, 100, PERIOD_NS, last_target),
        last_target + PERIOD_NS
    );
}

#[test]
fn a_frame_ready_long_after_the_last_one_takes_the_next_vsync() {
    let last_target = 100 + 5 * PERIOD_NS;
    let ready = 100 + 20 * PERIOD_NS + 1;
    assert_eq!(target_vsync(ready, 100, PERIOD_NS, last_target), 100 + 21 * PERIOD_NS);
}
