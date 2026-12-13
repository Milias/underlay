//! `org.underlay.Host` on the system bus: what the host tells the agent that
//! a desktop may want and Linux has no device for: the notch and where the
//! Mac puts each screen.
//!
//!   service   org.underlay.Host
//!   object    /org/underlay/Host
//!   interface org.underlay.Host1
//!     property Notches    a(uuuuu), read, emits PropertiesChanged
//!     property Placements a(uii),   read, emits PropertiesChanged
//!
//! Each notch is (scanout, x, y, width, height) in that scanout's pixels,
//! origin top left; scanout n is the output of the n-th connector of the guest's GPU,
//! which the guest names after the monitor's interface (see `scanouts`).
//! A screen without a notch is left out. Each placement is (scanout, x, y),
//! the screen's top left corner in the scanout's pixels, in the Mac's
//! arrangement, whose origin is the main display's: negative for a screen
//! left of or above it. A scanout without a screen is left out. Read them
//! with
//!
//!   busctl get-property org.underlay.Host /org/underlay/Host \
//!       org.underlay.Host1 Notches
//!   busctl get-property org.underlay.Host /org/underlay/Host \
//!       org.underlay.Host1 Placements
//!
//! sway is moved to match (see `sway`); another desktop can follow the
//! property.
//!
//! The bus is a nicety: power-off and the clock never wait for it, and the
//! service comes back, with what it had, at the next update after the bus
//! restarts.

use std::collections::BTreeMap;
use std::sync::mpsc::Receiver;
use std::time::Duration;

use underlay_proto::{Notch, Placement};
use zbus::blocking::connection::Builder;
use zbus::interface;

const NAME: &str = "org.underlay.Host";
const PATH: &str = "/org/underlay/Host";

/// What the host told the agent that a desktop may want.
pub enum Update {
    Notch(Notch),
    Placements(Vec<Placement>),
}

#[derive(Clone, Default)]
struct Host {
    notches: BTreeMap<u32, Notch>,
    placements: Vec<Placement>,
}

impl Host {
    fn apply(&mut self, update: &Update) {
        match update {
            Update::Notch(n) => {
                self.notches.insert(n.scanout, *n);
            }
            Update::Placements(list) => self.placements.clone_from(list),
        }
    }
}

#[interface(name = "org.underlay.Host1")]
impl Host {
    /// (scanout, x, y, width, height) of each screen's notch, in the
    /// scanout's pixels, origin top left.
    #[zbus(property)]
    fn notches(&self) -> Vec<(u32, u32, u32, u32, u32)> {
        self.notches
            .values()
            .filter(|n| n.width > 0 && n.height > 0)
            .map(|n| (n.scanout, n.x, n.y, n.width, n.height))
            .collect()
    }

    /// (scanout, x, y) of each screen's top left corner in the Mac's
    /// arrangement, in the scanout's pixels.
    #[zbus(property)]
    fn placements(&self) -> Vec<(u32, i32, i32)> {
        self.placements.iter().map(|p| (p.scanout, p.x, p.y)).collect()
    }
}

/// Serves the bus until the process ends, taking updates from `rx`.
pub fn serve(rx: Receiver<Update>) {
    let mut host = Host::default();
    let mut said = false;
    loop {
        let conn = Builder::system()
            .and_then(|b| b.name(NAME))
            .and_then(|b| b.serve_at(PATH, host.clone()))
            .and_then(|b| b.build());
        let conn = match conn {
            Ok(c) => {
                eprintln!("serving {NAME} on the system bus");
                said = false;
                c
            }
            Err(e) => {
                if !said {
                    eprintln!("the system bus: {e}; retrying");
                    said = true;
                }
                // Keep up with updates while there is no bus.
                while let Ok(update) = rx.recv_timeout(Duration::from_secs(5)) {
                    host.apply(&update);
                }
                continue;
            }
        };
        // A bus that went away shows up as the next update failing.
        loop {
            let Ok(update) = rx.recv() else { return };
            host.apply(&update);
            if let Err(e) = publish(&conn, &update) {
                eprintln!("{NAME}: {e}");
                break;
            }
        }
    }
}

fn publish(conn: &zbus::blocking::Connection, update: &Update) -> zbus::Result<()> {
    let iface = conn.object_server().interface::<_, Host>(PATH)?;
    iface.get_mut().apply(update);
    let emitter = iface.signal_emitter();
    match update {
        Update::Notch(_) => zbus::block_on(iface.get().notches_changed(emitter)),
        Update::Placements(_) => zbus::block_on(iface.get().placements_changed(emitter)),
    }
}
