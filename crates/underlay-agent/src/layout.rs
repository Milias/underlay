//! Where the Mac's arrangement puts each output of the guest's compositor.

use crate::scanouts::Scanouts;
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

/// The outputs that are not where the arrangement puts them. A placement is
/// in the scanout's pixels, and the whole arrangement is shrunk by the
/// smallest scale there is, so an output scaled more than another shrinks
/// within its screen's place instead of over a neighbor. The layout starts at
/// the top left of the outputs there are. An output is the one of the scanout
/// `scanouts` says it is.
pub fn moves(placements: &[Placement], outputs: &[Output], scanouts: &Scanouts) -> Vec<Move> {
    let shrink = outputs.iter().map(|output| output.scale).fold(f64::INFINITY, f64::min);
    let wanted: Vec<Wanted> = outputs
        .iter()
        .filter_map(|output| {
            let placement = placements
                .iter()
                .find(|p| scanouts.output(p.scanout) == Some(output.name.as_str()))?;
            Some(Wanted {
                output,
                x: (placement.x as f64 / shrink).round() as i32,
                y: (placement.y as f64 / shrink).round() as i32,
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
mod tests;
