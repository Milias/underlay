use super::*;
use crate::scanouts::Connector;

fn scanouts(names: &[&str]) -> Scanouts {
    Scanouts::of(
        names
            .iter()
            .enumerate()
            .map(|(id, name)| Connector {
                id: id as u32,
                name: name.to_string(),
            })
            .collect(),
    )
}

fn pointer(scanout: u8) -> Input {
    Input {
        identifier: format!("6900:{}:Underlay_Pointer_{scanout}", 257 + scanout as u32),
        name: underlay_proto::pointer_name(scanout),
    }
}

fn mapping(scanout: u8, output: &str) -> Mapping {
    Mapping {
        identifier: pointer(scanout).identifier,
        output: output.to_owned(),
    }
}

#[test]
fn each_pointer_goes_to_the_output_of_its_scanout_whatever_the_names() {
    let outputs = scanouts(&["eDP-1", "DP-1", "DP-2", "HDMI-A-1"]);
    let inputs = [pointer(3), pointer(0), pointer(2), pointer(1)];
    assert_eq!(
        mappings(&inputs, &outputs),
        [
            mapping(3, "HDMI-A-1"),
            mapping(0, "eDP-1"),
            mapping(2, "DP-2"),
            mapping(1, "DP-1")
        ]
    );
}

#[test]
fn a_pointer_without_an_output_and_other_devices_are_left_alone() {
    let keyboard = Input {
        identifier: "6900:256:Underlay_Keyboard".into(),
        name: "Underlay Keyboard".into(),
    };
    assert_eq!(mappings(&[pointer(4), keyboard], &scanouts(&["DP-1"])), []);
}
