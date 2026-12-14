use super::*;
use crate::scanouts::Connector;

const NAMES: [&str; 5] = ["eDP-1", "DP-1", "DP-2", "HDMI-A-1", "DP-3"];

fn scanouts() -> Scanouts {
    Scanouts::of(
        NAMES
            .iter()
            .enumerate()
            .map(|(id, name)| Connector {
                id: id as u32,
                name: name.to_string(),
            })
            .collect(),
    )
}

fn output(scanout: usize, scale: f64, x: i32, y: i32) -> Output {
    Output {
        name: NAMES[scanout].to_owned(),
        scale,
        x,
        y,
    }
}

fn at(scanout: u32, x: i32, y: i32) -> Placement {
    Placement { scanout, x, y }
}

fn mv(scanout: usize, x: i32, y: i32) -> Move {
    Move {
        name: NAMES[scanout].to_owned(),
        x,
        y,
    }
}

#[test]
fn a_two_by_two_of_scaled_monitors_is_laid_out_in_logical_pixels() {
    let placements = [at(1, 0, 0), at(2, 3840, 0), at(3, 0, 2160), at(4, 3840, 2160)];
    let outputs = [
        output(1, 2.0, 0, 0),
        output(2, 2.0, 1920, 0),
        output(3, 2.0, 0, 1080),
        output(4, 2.0, 3000, 0),
    ];
    assert_eq!(moves(&placements, &outputs, &scanouts()), [mv(4, 1920, 1080)]);
}

#[test]
fn a_panel_scaled_more_than_the_monitors_above_it_stays_below_them() {
    let placements = [at(1, 0, 0), at(2, 3840, 0), at(0, 2344, 2216)];
    let outputs = [output(1, 1.0, 0, 0), output(2, 1.0, 3840, 0), output(0, 1.5, 0, 0)];
    assert_eq!(moves(&placements, &outputs, &scanouts()), [mv(0, 2344, 2216)]);
}

#[test]
fn the_layout_starts_at_the_origin_whatever_the_main_display() {
    let placements = [at(1, -3840, -500), at(2, 0, 0)];
    let outputs = [output(1, 1.0, 0, 0), output(2, 1.0, 0, 0)];
    assert_eq!(moves(&placements, &outputs, &scanouts()), [mv(2, 3840, 500)]);
}

#[test]
fn an_output_is_placed_by_its_scanout_not_by_its_name() {
    let placements = [at(0, 0, 0), at(3, 3840, 0)];
    let outputs = [output(0, 1.0, 100, 100), output(3, 1.0, 0, 0)];
    assert_eq!(moves(&placements, &outputs, &scanouts()), [mv(0, 0, 0), mv(3, 3840, 0)]);
}

#[test]
fn an_output_the_compositor_lacks_leaves_the_others_where_they_are() {
    let placements = [at(0, -2000, 0), at(1, 0, 0)];
    let outputs = [output(1, 1.0, 0, 0)];
    assert_eq!(moves(&placements, &outputs, &scanouts()), []);
}

#[test]
fn an_output_without_a_placement_is_left_alone() {
    let outputs = [output(1, 1.0, 7, 7)];
    assert_eq!(moves(&[], &outputs, &scanouts()), []);
}
