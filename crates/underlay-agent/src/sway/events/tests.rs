use super::*;

const WINDOW: u32 = 0x8000_0003;
const SUBSCRIBE_REPLY: u32 = 2;

#[test]
fn an_output_event_reapplies_whatever_its_change() {
    assert!(reapplies(OUTPUT, br#"{ "change": "unspecified" }"#));
}

#[test]
fn a_reload_reapplies_but_the_other_workspace_changes_do_not() {
    assert!(reapplies(
        WORKSPACE,
        br#"{ "change": "reload", "old": null, "current": null }"#
    ));
    assert!(!reapplies(
        WORKSPACE,
        br#"{ "change": "focus", "old": null, "current": null }"#
    ));
    assert!(!reapplies(WORKSPACE, br#"{ "change": "init" }"#));
}

#[test]
fn an_input_that_appeared_reapplies_but_a_mapping_does_not() {
    assert!(reapplies(INPUT, br#"{ "change": "added", "input": {} }"#));
    assert!(!reapplies(INPUT, br#"{ "change": "libinput_config", "input": {} }"#));
    assert!(!reapplies(INPUT, br#"{ "change": "removed", "input": {} }"#));
}

#[test]
fn other_frames_do_not_reapply() {
    assert!(!reapplies(WINDOW, br#"{ "change": "new" }"#));
    assert!(!reapplies(SUBSCRIBE_REPLY, br#"{"success": true}"#));
}
