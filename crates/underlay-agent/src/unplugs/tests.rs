use super::*;
use crate::scanouts::Connector;

fn scanouts() -> Scanouts {
    Scanouts::of(vec![
        Connector {
            id: 35,
            name: "eDP-1".to_owned(),
        },
        Connector {
            id: 48,
            name: "DP-1".to_owned(),
        },
    ])
}

fn set<T: Ord + Clone>(items: &[T]) -> BTreeSet<T> {
    items.iter().cloned().collect()
}

#[test]
fn a_display_is_held_while_a_compositor_has_its_output() {
    let held = set(&["eDP-1".to_owned(), "DP-1".to_owned()]);
    assert!(let_go(&set(&[0, 1]), &scanouts(), &held).is_empty());
}

#[test]
fn a_display_is_let_go_once_no_compositor_has_its_output() {
    let held = set(&["DP-1".to_owned()]);
    assert_eq!(let_go(&set(&[0, 1]), &scanouts(), &held), [0]);
}

#[test]
fn a_scanout_without_a_connector_is_let_go() {
    assert_eq!(let_go(&set(&[5]), &scanouts(), &set(&["eDP-1".to_owned()])), [5]);
}
