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

fn shown_by_the_guest(states: Vec<DisplayState>) -> Displays {
    let scanouts: Vec<u32> = states.iter().map(|state| state.scanout).collect();
    let displays = Displays::new(states).unwrap();
    for scanout in scanouts {
        displays.scanout_configured(scanout);
    }
    displays
}

fn shown(displays: &Displays, scanout: u32) -> DisplayState {
    displays.states.lock().unwrap().ports[scanout as usize].mode
}

#[test]
fn a_resized_display_stays_unplugged_until_the_guest_turns_it_off() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    assert_eq!(displays.update(&[connected(0, 2336, 1460)]), [0]);
    assert!(!shown(&displays, 0).enabled);
    displays.scanout_turned_off(0);
    assert_eq!(shown(&displays, 0), connected(0, 2336, 1460));
}

#[test]
fn a_change_during_a_replug_is_the_one_plugged_back() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    assert!(displays.update(&[connected(0, 2992, 1934)]).is_empty());
    assert!(!shown(&displays, 0).enabled);
    displays.scanout_turned_off(0);
    assert_eq!(shown(&displays, 0), connected(0, 2992, 1934));
}

#[test]
fn a_display_turned_off_during_a_replug_stays_off() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    let off = DisplayState {
        enabled: false,
        ..connected(0, 2336, 1460)
    };
    displays.update(&[off]);
    assert!(displays.unplugging().is_empty());
    displays.scanout_turned_off(0);
    assert_eq!(shown(&displays, 0), off);
}

#[test]
fn each_display_is_plugged_back_on_its_own_word() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934), connected(1, 3840, 2160)]);
    displays.update(&[connected(0, 2336, 1460)]);
    displays.update(&[connected(1, 2560, 1440)]);
    assert_eq!(displays.unplugging(), [0, 1]);
    displays.scanout_turned_off(1);
    assert_eq!(displays.unplugging(), [0]);
    assert!(!shown(&displays, 0).enabled);
    displays.scanout_turned_off(0);
    assert_eq!(shown(&displays, 0), connected(0, 2336, 1460));
    assert_eq!(shown(&displays, 1), connected(1, 2560, 1440));
}

#[test]
fn with_an_agent_only_its_word_plugs_a_display_back() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    displays.set_unplug_witness(UnplugWitness::Agent);
    displays.update(&[connected(0, 2336, 1460)]);
    displays.scanout_turned_off(0);
    assert!(!shown(&displays, 0).enabled);
    displays.agent_unplugged(0);
    assert_eq!(shown(&displays, 0), connected(0, 2336, 1460));
}

#[test]
fn without_an_agent_its_word_is_not_taken() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    displays.update(&[connected(0, 2336, 1460)]);
    displays.agent_unplugged(0);
    assert!(!shown(&displays, 0).enabled);
}

#[test]
fn a_display_the_guest_shows_nothing_on_takes_its_new_mode_at_once() {
    let displays = Displays::new(vec![connected(0, 2992, 1934)]).unwrap();
    assert!(displays.update(&[connected(0, 2336, 1460)]).is_empty());
    assert_eq!(shown(&displays, 0), connected(0, 2336, 1460));
}

#[test]
fn a_display_the_guest_turned_off_takes_its_new_mode_at_once() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    displays.scanout_turned_off(0);
    assert!(displays.update(&[connected(0, 2336, 1460)]).is_empty());
    assert_eq!(shown(&displays, 0), connected(0, 2336, 1460));
}

#[test]
fn a_display_that_gains_hdr_is_replugged_for_the_guest_to_read_it_again() {
    let displays = shown_by_the_guest(vec![connected(0, 2992, 1934)]);
    let hdr = DisplayState { hdr: true, ..connected(0, 2992, 1934) };
    assert_eq!(displays.update(&[hdr]), [0]);
    displays.scanout_turned_off(0);
    assert_eq!(shown(&displays, 0), hdr);
}
