//! Where the Mac's arrangement puts each output of the guest's compositor.

use underlay_proto::Placement;

/// An output as the compositor has it: its position in the layout, in
/// logical pixels, and its scale.
pub struct Output {
    pub name: String,
    pub scale: f64,
    pub x: i32,
    pub y: i32,
}

/// An output to put at a position in the layout.
#[derive(Debug, PartialEq, Eq)]
pub struct Move {
    pub name: String,
    pub x: i32,
    pub y: i32,
}

struct Wanted<'a> {
    output: &'a Output,
    x: i32,
    y: i32,
}

/// The name the guest gives scanout `n`.
fn output_name(scanout: u32) -> String {
    format!("Virtual-{}", scanout + 1)
}

/// The outputs that are not where the arrangement puts them. A placement is
/// in the scanout's pixels, so the layout position is that over the output's
/// scale, and the layout starts at the top left of the outputs there are.
pub fn moves(placements: &[Placement], outputs: &[Output]) -> Vec<Move> {
    let wanted: Vec<Wanted> = outputs
        .iter()
        .filter_map(|output| {
            let placement = placements.iter().find(|p| output_name(p.scanout) == output.name)?;
            Some(Wanted {
                output,
                x: (placement.x as f64 / output.scale).round() as i32,
                y: (placement.y as f64 / output.scale).round() as i32,
            })
        })
        .collect();
    let left = wanted.iter().map(|w| w.x).min().unwrap_or(0);
    let top = wanted.iter().map(|w| w.y).min().unwrap_or(0);
    wanted
        .iter()
        .filter_map(|w| {
            let (x, y) = (w.x - left, w.y - top);
            ((w.output.x, w.output.y) != (x, y)).then(|| Move {
                name: w.output.name.clone(),
                x,
                y,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn output(scanout: u32, scale: f64, x: i32, y: i32) -> Output {
        Output {
            name: output_name(scanout),
            scale,
            x,
            y,
        }
    }

    fn at(scanout: u32, x: i32, y: i32) -> Placement {
        Placement { scanout, x, y }
    }

    fn mv(scanout: u32, x: i32, y: i32) -> Move {
        Move {
            name: output_name(scanout),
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
        assert_eq!(moves(&placements, &outputs), [mv(4, 1920, 1080)]);
    }

    #[test]
    fn the_layout_starts_at_the_origin_whatever_the_main_display() {
        let placements = [at(1, -3840, -500), at(2, 0, 0)];
        let outputs = [output(1, 1.0, 0, 0), output(2, 1.0, 0, 0)];
        assert_eq!(moves(&placements, &outputs), [mv(2, 3840, 500)]);
    }

    #[test]
    fn an_output_the_compositor_lacks_leaves_the_others_where_they_are() {
        let placements = [at(0, -2000, 0), at(1, 0, 0)];
        let outputs = [output(1, 1.0, 0, 0)];
        assert_eq!(moves(&placements, &outputs), []);
    }

    #[test]
    fn an_output_without_a_placement_is_left_alone() {
        let outputs = [output(1, 1.0, 7, 7)];
        assert_eq!(moves(&[], &outputs), []);
    }
}
