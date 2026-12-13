use super::*;

fn connector(id: u32, name: &str) -> Connector {
    Connector {
        id,
        name: name.to_owned(),
    }
}

#[test]
fn scanouts_follow_the_creation_order_of_their_connectors_not_their_names() {
    let scanouts = Scanouts::of(vec![
        connector(61, "DP-2"),
        connector(35, "eDP-1"),
        connector(48, "DP-1"),
        connector(74, "HDMI-A-1"),
    ]);
    let names: Vec<_> = (0..4).map(|n| scanouts.output(n)).collect();
    assert_eq!(names, [Some("eDP-1"), Some("DP-1"), Some("DP-2"), Some("HDMI-A-1")]);
    assert_eq!(scanouts.output(4), None);
}
