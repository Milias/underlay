//! sway, through its IPC: `i3-ipc`, a `u32` length and a `u32` type in the
//! machine's byte order, then the payload, in both directions.
//!
//! Besides the commands other modules send, the agent puts each scanout's
//! output where the Mac puts its screen (see `layout`) and maps each
//! scanout's pointer onto it (see `pointers`), whenever the Mac sends new
//! placements and whenever sway says something changed that undoes either:
//! an output, a reload of its configuration or a new input (see `follow`).

mod events;
mod follow;

use crate::layout::{self, Output};
use crate::pointers::{self, Input};
use crate::scanouts::Scanouts;
use crate::unplugs::Unplugs;
use serde::Deserialize;
use std::collections::BTreeSet;
use std::io::{ErrorKind, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use underlay_proto::Placement;

const RUN_USER: &str = "/run/user";
const TIMEOUT: Duration = Duration::from_secs(1);
const MAGIC: &[u8; 6] = b"i3-ipc";
const HEADER_LEN: usize = 14;
/// The largest reply taken: a compositor's own socket is a user's to serve.
const MAX_REPLY: usize = 1 << 20;

#[derive(Clone, Copy)]
#[repr(u32)]
enum Message {
    RunCommand = 0,
    Subscribe = 2,
    GetOutputs = 3,
    GetInputs = 100,
}

/// Each running sway's IPC socket, `/run/user/UID/sway-ipc.UID.PID.sock`.
pub fn sockets() -> Vec<PathBuf> {
    crate::prefs::read_dir(RUN_USER)
        .into_iter()
        .flat_map(crate::prefs::read_dir)
        .filter(|p| p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("sway-ipc.")))
        .collect()
}

fn write_message(stream: &mut UnixStream, message: Message, payload: &str) -> std::io::Result<()> {
    let mut msg = MAGIC.to_vec();
    msg.extend_from_slice(&(payload.len() as u32).to_ne_bytes());
    msg.extend_from_slice(&(message as u32).to_ne_bytes());
    msg.extend_from_slice(payload.as_bytes());
    stream.write_all(&msg)
}

/// The type and payload of the next reply or event.
fn read_frame(stream: &mut UnixStream) -> std::io::Result<(u32, Vec<u8>)> {
    let mut header = [0; HEADER_LEN];
    stream.read_exact(&mut header)?;
    let len = u32::from_ne_bytes(header[MAGIC.len()..MAGIC.len() + 4].try_into().unwrap()) as usize;
    if len > MAX_REPLY {
        return Err(std::io::Error::other(format!("a reply of {len} bytes")));
    }
    let kind = u32::from_ne_bytes(header[MAGIC.len() + 4..].try_into().unwrap());
    let mut payload = vec![0; len];
    stream.read_exact(&mut payload)?;
    Ok((kind, payload))
}

fn request(sock: &Path, message: Message, payload: &str) -> std::io::Result<Vec<u8>> {
    let mut s = UnixStream::connect(sock)?;
    s.set_read_timeout(Some(TIMEOUT))?;
    write_message(&mut s, message, payload)?;
    Ok(read_frame(&mut s)?.1)
}

/// Runs a sway command; false if sway could not be asked.
pub fn command(sock: &Path, command: &str) -> bool {
    request(sock, Message::RunCommand, command).is_ok()
}

#[derive(Deserialize)]
struct Position {
    x: i32,
    y: i32,
}

#[derive(Deserialize)]
struct Reply {
    name: String,
    active: bool,
    #[serde(default)]
    scale: f64,
    rect: Position,
}

fn outputs(sock: &Path) -> Option<Vec<Output>> {
    let reply = request(sock, Message::GetOutputs, "").ok()?;
    let replies: Vec<Reply> = serde_json::from_slice(&reply).ok()?;
    Some(
        replies
            .into_iter()
            .filter(|r| r.active)
            .map(|r| Output {
                name: r.name,
                scale: r.scale,
                x: r.rect.x,
                y: r.rect.y,
            })
            .collect(),
    )
}

#[derive(Deserialize)]
struct OutputName {
    name: String,
}

/// The outputs of every running sway, enabled or not; None if a sway could
/// not be asked.
pub fn held_outputs() -> Option<BTreeSet<String>> {
    let mut held = BTreeSet::new();
    for sock in sockets() {
        match request(&sock, Message::GetOutputs, "") {
            Ok(reply) => match serde_json::from_slice::<Vec<OutputName>>(&reply) {
                Ok(outputs) => held.extend(outputs.into_iter().map(|o| o.name)),
                Err(e) => {
                    eprintln!("sway at {}: its outputs: {e}", sock.display());
                    return None;
                }
            },
            Err(e) if matches!(e.kind(), ErrorKind::ConnectionRefused | ErrorKind::NotFound) => {}
            Err(e) => {
                eprintln!("sway at {}: {e}", sock.display());
                return None;
            }
        }
    }
    Some(held)
}

#[derive(Deserialize)]
struct InputReply {
    identifier: String,
    name: String,
}

fn inputs(sock: &Path) -> Option<Vec<Input>> {
    let reply = request(sock, Message::GetInputs, "").ok()?;
    let replies: Vec<InputReply> = serde_json::from_slice(&reply).ok()?;
    Some(
        replies
            .into_iter()
            .map(|r| Input {
                identifier: r.identifier,
                name: r.name,
            })
            .collect(),
    )
}

#[derive(Deserialize)]
struct Libinput {
    natural_scroll: Option<String>,
    accel_profile: Option<String>,
}

#[derive(Deserialize)]
struct ScrollReply {
    #[serde(rename = "type")]
    kind: String,
    libinput: Option<Libinput>,
}

/// Whether every pointer sway has moves on libinput's flat profile and,
/// with `natural`, every touchpad and pointer scrolls naturally as it says;
/// None if sway could not be asked.
pub fn scrolling_matches(sock: &Path, natural: Option<bool>) -> Option<bool> {
    let reply = request(sock, Message::GetInputs, "").ok()?;
    let replies: Vec<ScrollReply> = serde_json::from_slice(&reply).ok()?;
    let flat = replies
        .iter()
        .filter(|r| r.kind == "pointer")
        .filter_map(|r| r.libinput.as_ref()?.accel_profile.as_deref())
        .all(|profile| profile == "flat");
    let wanted = natural.map(|natural| if natural { "enabled" } else { "disabled" });
    let natural = replies
        .iter()
        .filter(|r| r.kind == "touchpad" || r.kind == "pointer")
        .filter_map(|r| r.libinput.as_ref()?.natural_scroll.as_deref())
        .all(|state| wanted.is_none_or(|wanted| state == wanted));
    Some(flat && natural)
}

/// The Mac's arrangement, which each sway's outputs are put in, and the
/// pointers onto them.
#[derive(Clone)]
pub struct Arrangement {
    placements: Arc<Mutex<Vec<Placement>>>,
    reapply: Sender<()>,
    unplugs: Unplugs,
}

impl Arrangement {
    pub fn start(unplugs: Unplugs) -> Self {
        let (reapply, requests) = channel();
        let me = Self {
            placements: Arc::default(),
            reapply,
            unplugs,
        };
        let applier = me.clone();
        let follower = me.reapply.clone();
        let spawned = std::thread::Builder::new().name("arrangement".into()).spawn(move || {
            while requests.recv().is_ok() {
                while requests.try_recv().is_ok() {}
                applier.apply();
            }
        });
        if let Err(e) = spawned {
            eprintln!("starting the arrangement thread: {e}");
        }
        let spawned = std::thread::Builder::new()
            .name("sway-follow".into())
            .spawn(move || follow::run(&follower));
        if let Err(e) = spawned {
            eprintln!("starting the sway follower thread: {e}");
        }
        me
    }

    pub fn update(&self, placements: Vec<Placement>) {
        *self.placements.lock().unwrap() = placements;
        let _ = self.reapply.send(());
    }

    fn apply(&self) {
        let placements = self.placements.lock().unwrap().clone();
        let scanouts = Scanouts::read();
        for sock in sockets() {
            let moves = outputs(&sock).map(|o| layout::moves(&placements, &o, &scanouts)).unwrap_or_default();
            let moves: Vec<String> = moves.iter().map(|m| format!("output {} pos {} {}", m.name, m.x, m.y)).collect();
            if !moves.is_empty() && command(&sock, &moves.join("; ")) {
                eprintln!("sway at {}: {}", sock.display(), moves.join(", "));
            }
            // sway drops a pointer's output when it reloads and does not say
            // which pointers have one, so every pointer is mapped every time.
            let mappings = inputs(&sock).map(|i| pointers::mappings(&i, &scanouts)).unwrap_or_default();
            let mappings: Vec<String> = mappings
                .iter()
                .map(|m| format!("input \"{}\" map_to_output {}", m.identifier, m.output))
                .collect();
            if !mappings.is_empty() {
                command(&sock, &mappings.join("; "));
            }
        }
        self.unplugs.answer();
    }
}
