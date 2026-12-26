# NightLink Full Co-op Roadmap (`v0.1` → `v1.0`)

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
- [x] **Live Script Frame-Time Profiling:** Rolling `ms/frame` counter in the NightLink overlay so players can measure real-world performance.
- [x] **6/6 Direct-IP + 6/6 Live Relay End-to-End Integration Tests.**

## Milestone 4 — Live 2.51 Tuning & Immersive Co-op (`v0.4.0` — Code Complete, Ready for Live Test)
- [x] **Vehicle Passenger Seating:** One-click `Ride` passenger seat follow offset (`vehicles.lua`).
- [x] **Authoritative NPC Damage Routing:** Guest shots on mirrored `nightlink_npc` entities route via `npc_hit` to the Host (`NightLinkBridge.ApplyNpcDamageByHash`).
- [x] **Native Spatial UDP Voice:** Pure Windows `winmm.lib` 8 kHz G.711 mu-law voice (`VoiceEngine.cpp`, `PKT_VOICE`, 3 m → 45 m linear rolloff, PTT toggle, volume slider).
- [x] **Persistent Settings:** Auto-saved `nightlink_config.json` (`config.lua`).
- [ ] **First Live 2-PC Session on Patch 2.51:** Collect `redscript_r6.log`, `red4ext.log`, and `cyber_engine_tweaks.log` and tune any in-game 2.51 quirks (plus optional custom `.archive` face-morph puppet rig).

## Milestone 5 — Full Story Campaign Co-op & Release (`v1.0.0` — Code Complete)
- [x] **Cutscene Skip Voting & Braindance Timeline Sync:** `scenes.lua` (`skip_vote`, `bd` timeline state).
- [x] **Shared Police Heat & Device Sync:** `world.lua` (`PreventionSystem` heat sync + `device` events).
- [x] **Co-op Session Snapshot:** One-click non-destructive `nightlink_snapshot.txt` export (`savefold.lua`).
- [x] **Tabbed v1.0.0 UI:** Compact `Connect` / `Party` / `World` / `Voice` / `Chat` tabs with live `ms/frame` profiling.
- [x] **Automated Release Packager:** `scripts/package_release.ps1` → `dist/NightLink-v1.0.0-CP2077-2.51.zip`.
- [x] **8/8 Direct-IP + 8/8 Live Relay Automated Tests** (including `PKT_VOICE` mu-law fidelity).
