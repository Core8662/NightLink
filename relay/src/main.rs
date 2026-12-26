use std::collections::HashMap;
use std::env;
use std::net::{SocketAddr, UdpSocket};
use std::time::{Duration, Instant};

const MAGIC: &[u8; 4] = b"NLK1";
const PKT_ACK: u8 = 8;
const PKT_RELAY_REG: u8 = 13;
const DEFAULT_PORT: u16 = 27078;
const MAX_CLIENTS_PER_ROOM: usize = 7;
const STALE_TIMEOUT: Duration = Duration::from_secs(30);
const MAX_PACKET: usize = 1500;

struct Room {
    host: Option<(SocketAddr, Instant)>,
    clients: HashMap<SocketAddr, Instant>,
}

impl Room {
    fn new() -> Self {
        Self {
            host: None,
            clients: HashMap::new(),
        }
    }

    fn prune(&mut self, now: Instant) {
        if let Some((_, last)) = self.host {
            if now.duration_since(last) > STALE_TIMEOUT {
                self.host = None;
            }
        }
        self.clients
            .retain(|_, last| now.duration_since(*last) <= STALE_TIMEOUT);
    }

    fn is_empty(&self) -> bool {
        self.host.is_none() && self.clients.is_empty()
    }
}

fn parse_port() -> u16 {
    let args: Vec<String> = env::args().collect();
    for i in 0..args.len() {
        if args[i] == "--port" && i + 1 < args.len() {
            if let Ok(p) = args[i + 1].parse::<u16>() {
                return p;
            }
        }
    }
    DEFAULT_PORT
}

fn build_ack(seq: u32, peer_id: u8) -> [u8; 10] {
    let mut ack = [0u8; 10];
    ack[0..4].copy_from_slice(MAGIC);
    ack[4] = PKT_ACK;
    ack[5] = peer_id;
    ack[6..10].copy_from_slice(&seq.to_le_bytes());
    ack
}

fn main() -> std::io::Result<()> {
    let port = parse_port();
    let bind_addr = format!("0.0.0.0:{port}");
    let socket = UdpSocket::bind(&bind_addr)?;
    socket.set_read_timeout(Some(Duration::from_millis(500)))?;

    println!("[nightlink_relay v1.0.0] Listening on UDP {bind_addr} (zero-Steam room relay)");

    let mut rooms: HashMap<String, Room> = HashMap::new();
    let mut addr_room: HashMap<SocketAddr, (String, u8)> = HashMap::new();
    let mut buf = [0u8; MAX_PACKET];
    let mut last_prune = Instant::now();

    loop {
        match socket.recv_from(&mut buf) {
            Ok((len, src)) => {
                if len < 10 || &buf[0..4] != MAGIC {
                    continue;
                }
                let pkt_type = buf[4];
                let peer_id = buf[5];
                let seq = u32::from_le_bytes([buf[6], buf[7], buf[8], buf[9]]);
                let now = Instant::now();

                if pkt_type == PKT_RELAY_REG {
                    // Payload: role (1B: 1=host, 2=client) | roomLen (1B) | roomCode (UTF-8, max 16B)
                    if len < 12 {
                        continue;
                    }
                    let role = buf[10];
                    let rlen = buf[11] as usize;
                    if rlen == 0 || rlen > 16 || len < 12 + rlen {
                        continue;
                    }
                    let room_code = String::from_utf8_lossy(&buf[12..12 + rlen])
                        .trim()
                        .to_ascii_uppercase();
                    if room_code.is_empty() {
                        continue;
                    }

                    // Remove from previous room if changed
                    if let Some((old_code, old_role)) = addr_room.get(&src).cloned() {
                        if old_code != room_code || old_role != role {
                            if let Some(old_room) = rooms.get_mut(&old_code) {
                                if old_role == 1 && old_room.host.map(|(a, _)| a) == Some(src) {
                                    old_room.host = None;
                                } else {
                                    old_room.clients.remove(&src);
                                }
                            }
                        }
                    }

                    let room = rooms.entry(room_code.clone()).or_insert_with(Room::new);
                    room.prune(now);
                    let is_new = !addr_room
                        .get(&src)
                        .map(|(c, r)| c == &room_code && *r == role)
                        .unwrap_or(false);

                    if role == 1 {
                        // Prevent overwriting an active host from another endpoint
                        if let Some((existing_host, _)) = room.host {
                            if existing_host != src {
                                println!("[relay] Room '{room_code}': rejected duplicate HOST from {src}");
                                continue;
                            }
                        }
                        room.host = Some((src, now));
                        addr_room.insert(src, (room_code.clone(), 1));
                        if is_new {
                            println!("[relay] Room '{room_code}': HOST registered from {src}");
                        }
                    } else if role == 2 {
                        if !room.clients.contains_key(&src) && room.clients.len() >= MAX_CLIENTS_PER_ROOM {
                            println!("[relay] Room '{room_code}': rejected CLIENT from {src} (room full)");
                            continue;
                        }
                        room.clients.insert(src, now);
                        addr_room.insert(src, (room_code.clone(), 2));
                        if is_new {
                            println!("[relay] Room '{room_code}': CLIENT registered from {src}");
                        }
                    }

                    let ack = build_ack(seq, peer_id);
                    let _ = socket.send_to(&ack, src);
                    continue;
                }

                // Forward normal NLK1 traffic within the sender's room
                let Some((room_code, role)) = addr_room.get(&src).cloned() else {
                    continue;
                };
                let Some(room) = rooms.get_mut(&room_code) else {
                    continue;
                };

                if role == 1 {
                    // Host -> all clients in room
                    if let Some((_, ref mut last)) = room.host {
                        *last = now;
                    }
                    let clients: Vec<SocketAddr> = room.clients.keys().copied().collect();
                    for client_addr in clients {
                        let _ = socket.send_to(&buf[..len], client_addr);
                    }
                } else {
                    // Client -> host in room
                    if let Some(last) = room.clients.get_mut(&src) {
                        *last = now;
                    }
                    if let Some((host_addr, _)) = room.host {
                        let _ = socket.send_to(&buf[..len], host_addr);
                    }
                }
            }
            Err(ref e)
                if e.kind() == std::io::ErrorKind::TimedOut
                    || e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(e) => {
                eprintln!("[relay] UDP recv error: {e}");
            }
        }

        if last_prune.elapsed() >= Duration::from_secs(5) {
            last_prune = Instant::now();
            let now = Instant::now();
            let before = rooms.len();
            for room in rooms.values_mut() {
                room.prune(now);
            }
            rooms.retain(|_, room| !room.is_empty());
            addr_room.retain(|addr, (code, role)| {
                if let Some(room) = rooms.get(code) {
                    if *role == 1 {
                        room.host.map(|(a, _)| a) == Some(*addr)
                    } else {
                        room.clients.contains_key(addr)
                    }
                } else {
                    false
                }
            });
            let removed = before.saturating_sub(rooms.len());
            if removed > 0 {
                println!("[relay] Pruned {removed} empty room(s); active={}", rooms.len());
            }
        }
    }
}
