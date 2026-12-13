use super::*;

fn stopped() -> Presents {
    let (wake_rx, wake_tx) = wake_pipe().unwrap();
    // Keep the timer stopped for deterministic interleaving.
    Presents {
        scanouts: Mutex::new(([Scanout::default(); MAX_SCANOUTS], Counts::default())),
        changed: Condvar::new(),
        shown: AtomicU32::new(0),
        lead_ns: DEFAULT_LEAD_NS,
        early_ns: DEFAULT_EARLY_NS,
        wake_rx,
        wake_tx,
    }
}

#[test]
fn fast_frames_leave_room_for_the_previous_refresh() {
    let mut s = Scanout::default();
    let hz120 = 8_333_333;
    let early = 2_000_000;
    assert_eq!(s.head_start(1, hz120, early), early);
    s.released = (10_000_000, RELEASED_TIMED);
    assert_eq!(s.head_start(11_500_000, hz120, early), early);
    s.released = (15_000_000, RELEASED_TIMED);
    assert_eq!(s.head_start(16_500_000, hz120, early), 500_000);
    s.released = (20_000_000, RELEASED_REPORTED);
    assert_eq!(s.head_start(23_000_000, hz120, early), 500_000);
    assert_eq!(s.head_start(25_000_000, hz120, early), early);
    s.released = (26_000_000, RELEASED_TIMED);
    assert_eq!(s.head_start(27_100_000, hz120, early), early);
    s.released = (28_000_000, RELEASED_TIMED);
    assert_eq!(s.head_start(29_100_000, hz120, early), 500_000);
    s.released = (30_000_000, RELEASED_DEADLINE);
    assert_eq!(s.head_start(30_100_000, hz120, early), early);
    assert_eq!(s.head_start(31_100_000, hz120, 0), 0);
}

#[test]
fn undrained_wake_does_not_release_a_replacement() {
    let p = stopped();
    for id in 0..2 {
        p.reset(id, Some(1));
        assert!(p.pending(id, 1));
        p.shown(id, 1, 1, now_ns(), 8_333_333);
    }
    assert!(p.pending(0, 2));
    assert_eq!(p.take(), 2);
    p.shown(0, 1, 2, now_ns(), 8_333_333);
    assert_eq!(p.take(), 1);
    assert_eq!(p.take(), 0);

    assert!(p.pending(0, 3));
    p.reset(0, Some(2));
    assert!(p.pending(0, 1));
    assert_eq!(p.take(), 0);
    // A report before registration needs no new fence. The previous
    // fence still belongs to the worker and needs its wakeup.
    p.shown(0, 2, 2, now_ns(), 8_333_333);
    assert!(!p.pending(0, 2));
    assert_eq!(p.take(), 1);
}

#[test]
fn future_timeline_falls_back_to_the_deadline() {
    let p = stopped();
    p.reset(0, Some(1));
    p.shown(0, 1, 1, u64::MAX, 8_333_333);
    assert!(p.pending(0, 2));
    assert!(!p.scanouts.lock().unwrap().0[0].pending.unwrap().timed);
}

#[test]
fn rate_change_retires_old_clock_without_reallocating_surfaces() {
    let p = stopped();
    p.reset(0, Some(1));
    let old = now_ns().saturating_sub(1);
    p.shown(0, 1, 1, old, 8_333_333);
    assert!(p.pending(0, 2));
    p.output_changed(0, true);
    assert_eq!(p.take(), 1);
    assert!(p.pending(0, 3));
    p.shown(0, 1, 3, old, 8_333_333);
    assert_eq!(p.take(), 0);
    assert!(p.scanouts.lock().unwrap().0[0].vsync.is_none());
    p.shown(0, 1, 3, now_ns(), 16_666_667);
    assert_eq!(p.take(), 1);
    assert_eq!(p.scanouts.lock().unwrap().0[0].vsync.unwrap().1, 16_666_667);
}

#[test]
fn disconnected_mirror_cannot_hold_up_remaining_output() {
    let p = stopped();
    for id in 0..2 {
        p.reset(id, Some(1));
        assert!(p.pending(id, 1));
    }
    p.output_changed(1, false);
    assert_eq!(p.take(), 2);
    assert!(!p.pending(1, 2));
    p.reset(1, Some(2));
    assert!(!p.pending(1, 1));
    p.shown(0, 1, 1, now_ns(), 8_333_333);
    assert_eq!(p.take(), 1);
    p.output_changed(1, true);
    assert!(p.pending(1, 2));
    p.shown(1, 2, 2, now_ns(), 16_666_667);
    assert_eq!(p.take(), 2);
}

#[test]
fn replug_rejects_old_reports_and_resets_the_clock() {
    let p = stopped();
    p.reset(1, Some(7));
    p.shown(1, 7, 100, now_ns(), 8_333_333);
    assert!(p.pending(1, 101));
    p.reset(1, None);
    assert_eq!(p.take(), 2);
    p.reset(1, Some(8));
    assert!(p.pending(1, 1));
    p.shown(1, 7, 101, now_ns(), 8_333_333);
    assert_eq!(p.take(), 0);
    assert!(p.scanouts.lock().unwrap().0[1].vsync.is_none());
    p.shown(1, 8, 1, now_ns(), 16_666_667);
    assert_eq!(p.take(), 2);
    p.shown(1, 8, 2, now_ns(), 16_666_667);
    assert!(!p.pending(1, 2));
}

#[test]
fn next_vsync_rounds_up_to_the_timeline() {
    let p = 8_333_333;
    assert_eq!(next_vsync(100, 100, p), 100);
    assert_eq!(next_vsync(50, 100, p), 100);
    assert_eq!(next_vsync(101, 100, p), 100 + p);
    assert_eq!(next_vsync(100 + 3 * p, 100, p), 100 + 3 * p);
    assert_eq!(next_vsync(100 + 3 * p + 1, 100, p), 100 + 4 * p);
}

const PERIOD_NS: u64 = 8_333_333;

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
