//! The displays the host has unplugged until the guest lets them go. A
//! compositor reads a display's modes when it makes its output, so one that
//! has dropped the output cannot keep the old mode: the agent answers once no
//! running sway has an output for the scanout, and without a sway nothing
//! holds the display.

use crate::scanouts::Scanouts;
use std::collections::BTreeSet;
use std::fs::File;
use std::io::Write;
use std::sync::{Arc, Mutex};
use underlay_proto::agent::Msg;

#[derive(Default)]
struct Inner {
    host: Option<File>,
    unplugging: BTreeSet<u32>,
}

#[derive(Clone, Default)]
pub struct Unplugs(Arc<Mutex<Inner>>);

impl Unplugs {
    pub fn set_host(&self, host: Option<File>) {
        let mut inner = self.0.lock().unwrap();
        inner.host = host;
        inner.unplugging.clear();
    }

    pub fn requested(&self, scanout: u32) {
        self.0.lock().unwrap().unplugging.insert(scanout);
        self.answer();
    }

    /// Answers for every unplugged display no compositor holds; asked again
    /// after each of sway's output events and whenever a sway ends.
    pub fn answer(&self) {
        let mut inner = self.0.lock().unwrap();
        if inner.unplugging.is_empty() {
            return;
        }
        let Some(held) = crate::sway::held_outputs() else {
            return;
        };
        for scanout in let_go(&inner.unplugging, &Scanouts::read(), &held) {
            inner.unplugging.remove(&scanout);
            let mut out = Vec::new();
            Msg::Unplugged { scanout }.encode(&mut out);
            match inner.host.as_mut().map(|host| host.write_all(&out)) {
                Some(Ok(())) => eprintln!("display {scanout} is let go"),
                Some(Err(e)) => {
                    eprintln!("telling the host display {scanout} is let go: {e}");
                    inner.host = None;
                }
                None => {}
            }
        }
    }
}

fn let_go(unplugging: &BTreeSet<u32>, scanouts: &Scanouts, held: &BTreeSet<String>) -> Vec<u32> {
    unplugging
        .iter()
        .copied()
        .filter(|&scanout| scanouts.output(scanout).is_none_or(|output| !held.contains(output)))
        .collect()
}

#[cfg(test)]
mod tests;
