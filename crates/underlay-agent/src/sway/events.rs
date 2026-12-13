//! The events of sway after which the arrangement is applied again.

use serde::Deserialize;

const WORKSPACE: u32 = 0x8000_0000;
const OUTPUT: u32 = 0x8000_0001;
const INPUT: u32 = 0x8000_0015;

#[derive(Deserialize)]
struct Change {
    #[serde(default)]
    change: String,
}

/// Whether an event may have left an output out of place or a pointer
/// unmapped: an output came, went or changed, sway reloaded its configuration
/// (which drops the pointers' outputs), or an input appeared. Mapping a
/// pointer is itself an input event, of change `libinput_config`, which must
/// not apply again.
pub fn reapplies(kind: u32, payload: &[u8]) -> bool {
    let change = serde_json::from_slice::<Change>(payload)
        .map(|c| c.change)
        .unwrap_or_default();
    match kind {
        OUTPUT => true,
        WORKSPACE => change == "reload",
        INPUT => change == "added",
        _ => false,
    }
}

#[cfg(test)]
mod tests;
