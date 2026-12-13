//! The output of the guest's compositor that each scanout of the GPU is.
//! The virtio-gpu driver creates one connector per scanout, in scanout
//! order, and DRM object ids ascend in creation order, so scanout `n` is the
//! connector with the `n`-th smallest id. A compositor names an output after
//! its connector, `eDP-1` or `DP-2` as the monitor's interface goes, so the
//! name says nothing of the scanout.

use std::path::Path;

const DRM_CLASS: &str = "/sys/class/drm";
const DRIVER: &str = "virtio_gpu";

#[derive(Debug, PartialEq, Eq)]
pub struct Connector {
    pub id: u32,
    pub name: String,
}

/// The name of the output of each scanout, by scanout number.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Scanouts(Vec<String>);

impl Scanouts {
    /// The connectors of the guest's virtio-gpu now.
    pub fn read() -> Self {
        Self::of(connectors(Path::new(DRM_CLASS)))
    }

    pub fn of(mut connectors: Vec<Connector>) -> Self {
        connectors.sort_by_key(|c| c.id);
        Self(connectors.into_iter().map(|c| c.name).collect())
    }

    pub fn output(&self, scanout: u32) -> Option<&str> {
        self.0.get(scanout as usize).map(String::as_str)
    }
}

/// The connectors of the virtio-gpu cards under `drm_class`, whose entries
/// are named `card0-DP-1`: the card, then the connector's name.
fn connectors(drm_class: &Path) -> Vec<Connector> {
    crate::prefs::read_dir(drm_class)
        .into_iter()
        .filter_map(|entry| {
            let (card, name) = entry.file_name()?.to_str()?.split_once('-')?;
            if !is_virtio_gpu(&drm_class.join(card)) {
                return None;
            }
            let id = std::fs::read_to_string(entry.join("connector_id"))
                .ok()?
                .trim()
                .parse()
                .ok()?;
            Some(Connector {
                id,
                name: name.to_owned(),
            })
        })
        .collect()
}

/// Whether the card's device carries a virtio device, `virtio3`, that the
/// virtio-gpu driver drives.
fn is_virtio_gpu(card: &Path) -> bool {
    crate::prefs::read_dir(card.join("device"))
        .iter()
        .filter(|child| {
            child
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("virtio"))
        })
        .any(|child| std::fs::read_link(child.join("driver")).is_ok_and(|d| d.file_name().is_some_and(|n| n == DRIVER)))
}

#[cfg(test)]
mod tests;
