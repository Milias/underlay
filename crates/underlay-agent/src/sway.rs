//! sway, through its IPC: `i3-ipc`, a `u32` length and a `u32` type in the
//! machine's byte order, then the payload, in both directions.
//!
//! Besides the commands other modules send, the agent puts each scanout's
//! output where the Mac puts its screen (see `layout`) and maps each
//! scanout's pointer onto it (see `pointers`), every two seconds, which also
//! restores both after sway reloads its configuration.

use crate::layout::{self, Output};
use crate::pointers::{self, Input};
use crate::scanouts::Scanouts;
use serde::Deserialize;
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use underlay_proto::Placement;

const SCAN: Duration = Duration::from_secs(2);
const TIMEOUT: Duration = Duration::from_secs(1);
const MAGIC: &[u8; 6] = b"i3-ipc";
const HEADER_LEN: usize = 14;
/// The largest reply taken: a compositor's own socket is a user's to serve.
const MAX_REPLY: usize = 1 << 20;

#[derive(Clone, Copy)]
#[repr(u32)]
enum Message {
    RunCommand = 0,
    GetOutputs = 3,
    GetInputs = 100,
}

/// Each running sway's IPC socket, `/run/user/UID/sway-ipc.UID.PID.sock`.
pub fn sockets() -> Vec<PathBuf> {
    crate::prefs::read_dir("/run/user")
        .into_iter()
        .flat_map(crate::prefs::read_dir)
        .filter(|p| p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("sway-ipc.")))
        .collect()
}

fn request(sock: &Path, message: Message, payload: &str) -> std::io::Result<Vec<u8>> {
    let mut s = UnixStream::connect(sock)?;
    s.set_read_timeout(Some(TIMEOUT))?;
    let mut msg = MAGIC.to_vec();
    msg.extend_from_slice(&(payload.len() as u32).to_ne_bytes());
    msg.extend_from_slice(&(message as u32).to_ne_bytes());
    msg.extend_from_slice(payload.as_bytes());
    s.write_all(&msg)?;
    let mut header = [0; HEADER_LEN];
    s.read_exact(&mut header)?;
    let len = u32::from_ne_bytes(header[MAGIC.len()..MAGIC.len() + 4].try_into().unwrap()) as usize;
    if len > MAX_REPLY {
        return Err(std::io::Error::other(format!("a reply of {len} bytes")));
    }
    let mut reply = vec![0; len];
    s.read_exact(&mut reply)?;
    Ok(reply)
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

/// The Mac's arrangement, which each sway's outputs are put in, and the
/// pointers onto them.
#[derive(Clone, Default)]
pub struct Arrangement(Arc<Mutex<Vec<Placement>>>);

impl Arrangement {
    pub fn start(&self) {
        let me = self.clone();
        let spawned = std::thread::Builder::new().name("arrangement".into()).spawn(move || {
            loop {
                me.apply();
                std::thread::sleep(SCAN);
            }
        });
        if let Err(e) = spawned {
            eprintln!("starting the arrangement thread: {e}");
        }
    }

    pub fn update(&self, placements: Vec<Placement>) {
        *self.0.lock().unwrap() = placements;
        self.apply();
    }

    fn apply(&self) {
        let placements = self.0.lock().unwrap().clone();
        let scanouts = Scanouts::read();
        for sock in sockets() {
            let moves = outputs(&sock).map(|o| layout::moves(&placements, &o, &scanouts)).unwrap_or_default();
            let moves: Vec<String> = moves.iter().map(|m| format!("output {} pos {} {}", m.name, m.x, m.y)).collect();
            if !moves.is_empty() && command(&sock, &moves.join("; ")) {
                eprintln!("sway at {}: {}", sock.display(), moves.join(", "));
            }
            // sway drops a pointer's output when it reloads and does not say
            // which pointers have one, so every pointer is mapped on every scan.
            let mappings = inputs(&sock).map(|i| pointers::mappings(&i, &scanouts)).unwrap_or_default();
            let mappings: Vec<String> = mappings
                .iter()
                .map(|m| format!("input \"{}\" map_to_output {}", m.identifier, m.output))
                .collect();
            if !mappings.is_empty() {
                command(&sock, &mappings.join("; "));
            }
        }
    }
}
