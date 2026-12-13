//! Each scanout's absolute pointer over the output of that scanout.

use crate::scanouts::Scanouts;

/// An input device as the compositor has it.
pub struct Input {
    pub identifier: String,
    pub name: String,
}

/// A pointer to map to an output.
#[derive(Debug, PartialEq, Eq)]
pub struct Mapping {
    pub identifier: String,
    pub output: String,
}

/// The pointers whose scanout has an output, each with that output.
pub fn mappings(inputs: &[Input], scanouts: &Scanouts) -> Vec<Mapping> {
    inputs
        .iter()
        .filter_map(|input| {
            let scanout = underlay_proto::pointer_scanout(&input.name)?;
            let output = scanouts.output(scanout.into())?;
            Some(Mapping {
                identifier: input.identifier.clone(),
                output: output.to_owned(),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests;
