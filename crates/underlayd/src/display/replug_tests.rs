use super::*;

fn connected(scanout: u32, width: u32, height: u32) -> DisplayState {
    DisplayState {
        scanout,
        enabled: true,
        width,
        height,
        refresh_hz: 120,
        ..Default::default()
    }
}

fn displays(states: Vec<DisplayState>) -> &'static Displays {
    Box::leak(Box::new(Displays::new(states).unwrap()))
}

fn shown(displays: &Displays, scanout: u32) -> DisplayState {
    displays.states.lock().unwrap().current[scanout as usize]
}

fn pending(displays: &Displays, scanout: u32) -> ReplugId {
    displays.states.lock().unwrap().replugs[scanout as usize].unwrap().id
}

#[test]
fn a_resized_display_stays_unplugged_until_the_guest_turns_it_off() {
    let displays = displays(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    assert!(!shown(displays, 0).enabled);
    assert!(displays.plug_back(0, PlugBack::GuestTurnedItOff));
    assert_eq!(shown(displays, 0), connected(0, 2336, 1460));
}

#[test]
fn a_change_during_a_replug_is_the_one_plugged_back() {
    let displays = displays(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    displays.update(&[connected(0, 2992, 1934)]);
    assert!(!shown(displays, 0).enabled);
    assert!(displays.plug_back(0, PlugBack::GuestTurnedItOff));
    assert_eq!(shown(displays, 0), connected(0, 2992, 1934));
}

#[test]
fn a_display_turned_off_during_a_replug_stays_off() {
    let displays = displays(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    let off = DisplayState {
        enabled: false,
        ..connected(0, 2336, 1460)
    };
    displays.update(&[off]);
    assert!(!displays.plug_back(0, PlugBack::GuestTurnedItOff));
    assert_eq!(shown(displays, 0), off);
}

#[test]
fn another_display_s_change_leaves_a_replug_pending() {
    let displays = displays(vec![connected(0, 2992, 1934), connected(1, 3840, 2160)]);
    displays.update(&[connected(0, 2336, 1460)]);
    displays.update(&[connected(1, 2560, 1440)]);
    assert!(displays.plug_back(1, PlugBack::GuestTurnedItOff));
    assert!(!shown(displays, 0).enabled);
    assert!(displays.plug_back(0, PlugBack::GuestTurnedItOff));
    assert_eq!(shown(displays, 0), connected(0, 2336, 1460));
}

#[test]
fn an_earlier_replug_s_timeout_leaves_a_later_one_pending() {
    let displays = displays(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    let earlier = pending(displays, 0);
    assert!(displays.plug_back(0, PlugBack::GuestTurnedItOff));
    displays.update(&[connected(0, 2992, 1934)]);
    assert!(!displays.plug_back(0, PlugBack::TimedOut(earlier)));
    assert!(!shown(displays, 0).enabled);
    let later = pending(displays, 0);
    assert!(displays.plug_back(0, PlugBack::TimedOut(later)));
    assert_eq!(shown(displays, 0), connected(0, 2992, 1934));
}
