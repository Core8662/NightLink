# NightLink Full Co-op Roadmap (`v0.1` → `v1.4.0`)

NightLink is an open-source, MIT-licensed, **zero-Steam / zero-Epic / zero-telemetry** multiplayer co-op mod for **Cyberpunk 2077 Patch 2.51+**, built around a patch-resilient RED4ext RTTI native plugin (`NightLink.dll`), lightweight Lua/Redscript scripts, and an optional standalone Rust UDP relay (`nightlink_relay.exe`).

---

## Milestone 1 — Core Foundation (`v0.1.0` — Done)
- [x] Pure C++20 WinSock2 UDP networking core (`NetCore`, up to 8 players, Direct IP/LAN/Tailscale).
- [x] RED4ext RTTI plugin (`NightLink.dll`) with **zero hardcoded game offsets**.
- [x] Redscript native declarations (`NightLink.reds`).
- [x] Codeware dynamic puppet spawner with velocity extrapolation & weapon swap sync.
- [x] CET ImGui overlay (Host / Join / Disconnect, connected players + TP, time & weather sync, chat).
- [x] Pure-stdlib Python GUI + `--check` CLI installer for Patch 2.51 dependencies.
- [x] Automated loopback UDP test suite.

## Milestone 2 — Vehicles, Appearance & Combat (`v0.2.0` — Done)
- [x] **Vehicle Sync (`PKT_VEHICLE`):** 30 Hz vehicle transform, quaternion, velocity & active/destroyed state relay; dynamic spawning & foot-puppet hiding while driving.
- [x] **Appearance & Clothing Sync:** Body gender (`M`/`F`) + equipped visual clothing records (`EquipmentSystemPlayerData.GetVisualItemInSlot`) onto gender-matched remote puppets.
- [x] **Locomotion / Posture Driver:** `NightLinkBridge.ApplyPuppetAnim` (`AnimFeature_NPCState`) for idle/walk/crouch/aim/downed states.
- [x] **Weapon Fire & Hit Sync:** Magazine-drop shot detection, crosshair hit check, muzzle flash & hit reaction FX, toggleable **Friendly Fire / PvP**.
- [x] **Downed / Revive Loop:** Automatic downed state at `<= 2%` HP, nearby **Revive** button within 4 m restoring 50% HP, and **Give Up**.
- [x] **3-Peer Multi-Client Loopback Tests** (5/5 passing).

## Milestone 3 — Shared World, NPCs, Quests & Zero-Steam Relay (`v0.3.0` — Done)
- [x] **C++ Batched NPC & Boss Health Sync (`PKT_NPC_BATCH`):** Single compact binary UDP packet carrying up to 24 combat/boss NPCs per tick (`netId`, `recordId`, `pos`, `yaw`, `hpPct`, `flags`), keeping Lua frame time low.
- [x] **Quest Fact Allow-List & Loop Suppression:** Safe replication of co-op quest facts (`q001_`..`q116_`, `sq`, `mq`, `sts_`, `ep1_`) with 2.5 s echo suppression.
- [x] **Dialogue Choice Voting:** In-overlay quick party vote (`vote_start` / `vote_cast`) with live tallies.
- [x] **Zero-Steam UDP Relay Mode (`PKT_RELAY_REG`):** Room-code matchmaking through any self-hosted or friend-hosted relay with zero Steam/Epic dependency.
- [x] **Standalone Rust Relay Server (`nightlink_relay.exe`):** Zero-dependency `std::net::UdpSocket` forwarder in `relay/`.
- [x] **Live Script Frame-Time Profiling:** Rolling `ms/frame` counter in the NightLink overlay.
- [x] **6/6 Direct-IP + 6/6 Live Relay End-to-End Integration Tests.**

## Milestone 4 — Live 2.51 Tuning & Immersive Co-op (`v0.4.0` — Done)
- [x] **Vehicle Passenger Seating:** One-click `Ride` passenger seat follow offset (`vehicles.lua`).
- [x] **Authoritative NPC Damage Routing:** Guest shots on mirrored `nightlink_npc` entities route via `npc_hit` to the Host (`NightLinkBridge.ApplyNpcDamageByHash`).
- [x] **Native Spatial UDP Voice:** Pure Windows `winmm.lib` 8 kHz G.711 mu-law voice (`VoiceEngine.cpp`, `PKT_VOICE`, 3 m → 45 m linear rolloff, PTT toggle, volume slider).
- [x] **Persistent Settings:** Auto-saved `nightlink_config.json` (`config.lua`).

## Milestone 5 — Full Story Campaign Co-op & Release (`v1.0.0` – `v1.1.0` — Done)
- [x] **Cutscene Skip Voting & Braindance Timeline Sync:** `scenes.lua` (`skip_vote`, `bd` timeline state).
- [x] **Shared Police Heat & Device Sync:** `world.lua` (`PreventionSystem` heat sync + `device` events).
- [x] **Co-op Session Snapshot:** One-click non-destructive `nightlink_snapshot.txt` export (`savefold.lua`).
- [x] **Tabbed UI & Stylized `// NIGHTLINK` Lobby HUD:** Compact `Connect` / `Party` / `World` / `Voice` / `Chat` / `Debug` tabs.
- [x] **Non-Story Combat Puppets, Async Weapon Equip, Sandevistan/Optical Camo & PvP Quickhacks (`v1.1.0`).**
- [x] **10/10 Direct-IP + 10/10 Live Relay Automated Tests.**

## Milestone 7 — Hardening, Real Combat & Scale Foundation (`v1.4.0` — Code Complete)
- [x] **M0 — 8-Player Synthetic Stress Harness:** `debuglab.lua` spawns 7 orbiting puppets + 24 NPCs + 3 slerping vehicles at 60 Hz with avg/p95/max frame time, Lua GC (`KB` & `KB/s`), and `tamper` / `replay` drop counters.
- [x] **M1 — NLK1 `v6` Encrypted Transport & Hardened Relay:** Vendored Monocypher `4.0.3` (X25519 + BLAKE2b + XChaCha20-Poly1305 AEAD), 64-bit sliding anti-replay window, fresh outer counter per reliable retransmit, congestion pacing, plus relay token-bucket rate limiting, bad-PIN IP backoff, and opaque `PKT_ENCRYPTED (15)` forwarding (`6/6` Rust unit tests).
- [x] **M2 — Hot-Loop Migration & Dual Weapons:** Redscript `ApplyEntityTransform` / `ApplyVehicleTransformQuat`, delta-gated `LookAtAddEvent`, and dual weapon-slot tracking (`WeaponRight` + `WeaponLeft`).
- [x] **M3 — Engine-Native Combat Pipeline:** `DamageSystem.ConvertHitDataToDamageInfo` (strips `ImmortalTarget`) & `NPCPuppet.DamagePipelineFinalized` hooks, exact head hit-shape detection, timestamped `hit` claims, `200 ms` capsule rewind validation (`NightLink_ValidateHit`), and `EnforcePvpNoDilation` for PvP cyberware.
- [x] **M4 — Wideband Opus Voice & Campaign Prep:** Statically linked `libopus v1.5.2` (16 kHz, 20 kbps, 20 ms frames, FEC/PLC) over `winmm.lib`, 5-Tier Scene State Machine (`scenes.lua`), and read-only join-time save fingerprint + `// SAVE DIVERGENCE` HUD banner (`quests.lua`, `hud.lua`).
- [x] **M5 — Automated Verification & CI:** `18/18` Direct-IP + `18/18` Live Relay + `6/6` Rust unit tests, updated `.github/workflows/ci.yml` and `release.yml`, and `v1.4.0` launcher/packaging.
- [ ] **Live Multi-PC Patch 2.51 Playtest & Tag `v1.4.0`:** Validate V-body rendering, 8P frame budget, Opus voice under jitter, and real PvP hitbox sync live.

## Deferred to `v1.5+`
- [ ] **Headless Rust PvP Match Arbiter** (`nightlink_relay.exe --arbiter`).
- [ ] **`sav.dat` Save-Splicing & Isolated Co-op Save Slots.**

---

## Milestone 6 — PvP Polish, World Devices, Telemetry & CI (`v1.2.0` – `v1.3.0` — Done)
- [x] **Workstream 1 — Destructible Props, Lifts & Hackable Devices:** Redscript `0.5.32`-safe `ExplosiveDevice.Explode`, `GameObject.OnHit` (gated by `PhysicalDestructionComponent`), `ScriptableDeviceComponentPS.SetDeviceState`, `!IsLiftDoor()` loop suppression, and persistent `World` tab toggles.
- [x] **Workstream 2 — 2-Player PvP, 60 Hz Aim Tracking & Automatic Quickhack Scanner Hook:** `LookAtAddEvent` (`RightHand` + `Eyes`), `OnStatusEffectApplied` scanner upload capture, headshot detection (`1.6x`), hitmarker + floating damage, kill/downed feed, and toggleable PvP Scoreboard.
- [x] **Workstream 3 — 3D Overhead Nameplates, Directional Strafing, Seating & Presets:** 3D-to-2D nameplates (60 m), local-space strafing (`animMotionTableAction` 3/6/8/9), driver seating & clean exit wrapper reset, and 5 selectable non-story combat NPC presets.
- [x] **Workstream 4 — Vehicle & NPC Sync Polish:** Headlights/horn/destroyed sync (`flags` bits 1/2/3), quaternion slerp + velocity extrapolation, clean passenger unmount beside door, and AI-neutralized walking NPC mirrors with Debug status readout.
- [x] **Workstream 5 — Protocol v5 Hardening:** Optional Room Password/PIN (Direct IP & Relay), live `NightLink_NetStats()` telemetry (loss %, TX/RX kbps, jitter ms), >5s auto-reconnect (3 retries), and expanded **14/14** Direct-IP + Live Relay + 3 Rust Relay tests.
- [x] **Workstream 6 — Launcher Diagnostics & CI:** SHA-256 **Verify Install**, conflicting mod check (`ChoomLink`/`CoopNet`), `nightlink_version.txt` marker, **Clean Cache**, download progress %, and Windows GitHub Actions CI (`.github/workflows/ci.yml`).
- [ ] **Live 2-PC Patch 2.51 Validation:** Run full 2-PC test pass on Patch 2.51 and capture `redscript_r6.log` / `cyber_engine_tweaks.log`.
