# NightLink Co-op `v1.4.0`

A from-scratch, **MIT-licensed**, **zero-Steam / zero-Epic / zero-telemetry** multiplayer co-op mod for **Cyberpunk 2077 Patch 2.51** (`3.0.88.65183`), complete with encrypted NLK1 `v6` transport, static wideband `libopus` spatial voice chat, a hardened standalone Rust UDP room relay, Windows GUI installer (`NightLink_Installer.exe`), automated release packager, and GitHub Actions Windows CI.

## Live-Verified Status (Patch 2.51)
- **Zero Steam / Zero Epic / Zero Telemetry:** Pure C++20 WinSock2 UDP (`NightLink.dll`, protocol **NLK1 `v6`**) with **Monocypher `4.0.3`** (ephemeral X25519 + BLAKE2b + XChaCha20-Poly1305 AEAD), **64-bit sliding anti-replay window**, congestion-aware reliable retry backoff, **200 ms capsule rewind buffer**, and live **telemetry** (loss %, TX/RX kbps, jitter ms, tamper/replay drop counters).
- **Low Overhead:** Redscript hot-loop transforms (`ApplyEntityTransform`, `ApplyVehicleTransformQuat`), delta-gated `LookAtAddEvent`, and a built-in **8-player synthetic stress harness** in `Debug` (7 orbiting puppets + 24 NPCs + 3 vehicles at 60 Hz with avg/p95/max frame time & Lua GC telemetry).
- **Patch-Resilient Native Plugin:** Uses only **RED4ext's stable RTTI / `CGlobalFunction` API** — **zero hardcoded `Cyberpunk2077.exe` memory offsets**.
- **Pinned Dependency Compatibility:** Installer pins **`redscript v0.5.32`** (`REDscript 1.0.6` currently fails with `OVERRIDE_RETURN_TYPE_MISMATCH` inside `Codeware 1.23.0`'s `Codeware.Global.reds:42175`).
- **Automated Tests:** **18/18 Direct-IP** + **18/18 Live Relay** + **6/6 Rust Relay unit tests** (including AEAD tamper & plaintext rejection, 64-bit sliding replay window, 200 ms rewind validation, Opus 16 kHz FEC/PLC recovery, relay rate limiting & PIN backoff, password rejection/acceptance, and 8-player simultaneous stress test).

## What's New in `v1.4.0` (Hardening, Real Combat & Scale Foundation)
- **M0 — 8-Player Synthetic Stress Harness (`debuglab.lua`, `init.lua`):**
  - One-click **Start 8P Stress** toggle spawns 7 orbiting puppets, 24 mirrored NPCs, and 3 slerping vehicles fed locally at 60 Hz, with live `avg / p95 / max ms/frame`, Lua GC (`KB` & `KB/s`), and `tamper` / `replay` drop counters.
- **M1 — NLK1 `v6` Encrypted Transport & Hardened Relay (`NetCore.{hpp,cpp}`, `plugin/src/crypto/monocypher.{c,h}`, `relay/src/main.rs`):**
  - Vendored **Monocypher `4.0.3`** for ephemeral X25519 handshakes, BLAKE2b domain-separated PIN hashing, and XChaCha20-Poly1305 AEAD (`PKT_ENCRYPTED = 15`).
  - 64-bit sliding anti-replay window (fresh outer counter per reliable retransmit), congestion-aware retry backoff (`120–1200 ms`) & `State` pacing, plus relay token-bucket rate limiting (`300 pkt/s`, burst `450`), bad-PIN IP backoff, and opaque ciphertext forwarding.
- **M2 — Hot-Loop Migration & Dual Weapons (`NightLink.reds`, `puppets.lua`, `npcs.lua`, `vehicles.lua`):**
  - Thin Lua loops call `NightLinkBridge.ApplyEntityTransform` / `ApplyVehicleTransformQuat` directly, delta-gate `LookAtAddEvent` updates (`> 0.35 m` or `> 2.5 deg`), and sync dual weapon slots (`WeaponRight` + `WeaponLeft`).
- **M3 — Engine-Native Combat Pipeline (`NightLink.reds`, `combat.lua`, `cyberware.lua`):**
  - `@wrapMethod(DamageSystem) ConvertHitDataToDamageInfo` (strips `ImmortalTarget` on NightLink entities) and `@wrapMethod(NPCPuppet) DamagePipelineFinalized` (exact head hit-shape detection + `attackComputed.GetAttackValues()`).
  - Timestamped `hit` claims verified against `NightLink_ValidateHit` (200 ms capsule rewind buffer in `NetCore.cpp`), plus `EnforcePvpNoDilation` so Sandevistan/Kerenzikov never freeze remote players in PvP.
- **M4 — Wideband Opus Spatial Voice & Campaign Prep (`VoiceEngine.{hpp,cpp}`, `scenes.lua`, `quests.lua`, `hud.lua`):**
  - Statically linked **`libopus v1.5.2`** (16 kHz wideband, 20 kbps, 20 ms frames, in-band FEC + PLC) over zero-DLL Windows `winmm.lib` with 3 m → 45 m spatial rolloff.
  - Formal 5-Tier Scene State Machine (`scenes.lua`) and read-only join-time quest/journal fingerprint check displaying an amber `// SAVE DIVERGENCE` HUD banner (`quests.lua`, `hud.lua`).
- **M5 — Expanded Tests & Release Packaging (`.github/workflows/`, `scripts/`):**
  - CI and Release workflows build static `libopus`, compile `monocypher.c`, run `18/18` Direct-IP + `18/18` Relay + `6/6` Rust tests + Python launcher tests, and package `NightLink-v1.4.0-CP2077-2.51.zip` + `NightLink_Installer.exe`.

## What Was Added in `v1.2.0` – `v1.3.0`
- **Destructible Prop, Lift & Hackable Device Sync (`NightLink.reds`, `world.lua`):**
  - Verified Redscript `0.5.32`-safe `ExplosiveDevice.Explode` and `GameObject.OnHit` (gated by `PhysicalDestructionComponent`) hooks + `NightLinkDeviceQueue` for lifts and hackable devices (`ScriptableDeviceComponentPS.SetDeviceState`, excluding `IsLiftDoor()` echo loops).
  - Persistent **Prop Sync** and **Lift / Device Sync** toggles in the `World` tab (`config.lua`).
- **Real 2-Player PvP, 60 Hz Aim Tracking & Automatic Quickhack Scanner Hook (`puppets.lua`, `combat.lua`, `cyberware.lua`, `hud.lua`):**
  - 60 Hz `LookAtAddEvent` (`RightHand` + `Eyes`) aiming 25 m along each remote peer's networked `(yaw, pitch)` ray.
  - Automatic scanner quickhack upload capture (`OnStatusEffectApplied` for `Overheat`, `ShortCircuit`, `RebootOptics`, `Contagion`) for synced NPCs and PvP puppets (when Friendly Fire is ON), with clean disconnect/`DOWNED` upload cancellation.
  - Headshot detection (`1.6x` damage multiplier near `z + 1.55`), crisp center-screen hitmarker + floating damage, fading kill/downed feed (`PlayerA DOWNED PlayerB [Nue]`), and a toggleable **PvP Scoreboard** (Downs / Revives / Damage + Reset Stats) in the `Party` and `Debug` tabs.
- **3D Overhead Nameplates, Directional Strafing, Vehicle Seating & Puppet Presets (`hud.lua`, `puppets.lua`, `appearance.lua`):**
  - 3D-to-2D projected overhead nameplates within 60 m (name, HP bar, distance, `[CAR]`/`[DOWNED]` badge; toggleable in `Party` tab).
  - Local-space velocity projection into `animMotionTableAction` (`3` Forward, `6` Backward, `8` StrafeLeft, `9` StrafeRight) for directional armed strafing.
  - Clean driver seating animation (`inVehicle`/`seat_front_left`) when remote vehicle exists, cleared cleanly on exit.
  - 5 selectable non-story combat NPC presets in the `Connect` tab (`Afterlife Netrunner`, `Tyger Claws Merc`, `Militech Soldier`, `Mox Guard`, `Arasaka Agent`) synced in the `look` payload.
- **Vehicle & NPC Sync Polish (`vehicles.lua`, `npcs.lua`, `debuglab.lua`):**
  - Vehicle headlights, horn, and destroyed state sync (`flags` bits 1/2/3), quaternion slerp + velocity extrapolation, and clean passenger exit (`UnmountVehiclePassenger` + beside-door teleport).
  - Mirrored NPCs use `neutralizeMirrorAI` + `SetWorldTransform` + `crowd_locomotion` walking legs, with live `hostActive` / `guestMirrors` counts in the `Debug` tab.
- **Protocol v5 Hardening, Launcher Diagnostics & CI (`NetCore.cpp`, `relay/src/main.rs`, `nightlink_launcher.py`, `.github/workflows/ci.yml`):**
  - Optional Room Password / PIN across Direct IP and Relay (`NightLink_SetPassword`), live `NightLink_NetStats()` telemetry in `Debug`, and automatic transient-drop reconnect.
  - Launcher **Verify Install (SHA-256)** + conflicting mod detector (`ChoomLink`/`CoopNet`), `nightlink_version.txt` marker, **Clean Cache** button, and download progress %.
  - Automated Windows GitHub Actions CI verifying Rust tests, C++20 14/14 Direct-IP + Live Relay tests, Python syntax, and Patch 2.51 Redscript/offset guardrails.

## Architecture
```text
plugin/      C++20 RED4ext native plugin (NetCore v6, Monocypher 4.0.3, Opus VoiceEngine, Main) + 18-test net_test
relay/       Zero-dependency Rust UDP room-code relay (port 27078, rate-limited, opaque v6 forwarding)
mod/
  r6/scripts/NightLink/NightLink.reds          Redscript bridge, door, device, prop & quickhack hooks
  bin/x64/plugins/cyber_engine_tweaks/mods/    15 CET Lua modules
launcher/    Python/tkinter installer + SHA-256 diagnostics + NightLink_Installer.exe wrapper
scripts/     build.bat & package_release.ps1
.github/     Windows CI workflow (ci.yml)
docs/        ROADMAP.md
```

## Quick Start (Players)
1. Download and extract `NightLink-v1.4.0-CP2077-2.51.zip` from Releases.
2. Double-click `launcher\NightLink_Installer.exe` (no Python required) → click **Install / Update All (2.51)** (or **Verify Install (SHA-256)** to diagnose an existing setup).
3. Launch Cyberpunk 2077 **2.51**, load a save, open CET → **NightLink Co-op v1.4.0** (`Connect`, `Party`, `World`, `Voice`, `Chat`, `Debug`).
4. **LAN / Direct IP:** Host optionally enters a **Room PIN**, picks a **Puppet Preset**, and clicks **Host Game** (UDP `27077`); friends enter the host's IP (and PIN) and click **Join Game**.
5. **Room-Code Relay (no port forwarding):** Run `relay\nightlink_relay.exe` (UDP `27078`), enable **Room-Code Relay**, enter the same room code (e.g. `NC77`) and optional PIN, and host/join.

## Building From Source
Prerequisites: Visual Studio 2022 Build Tools (C++20), CMake (for `scripts/build_opus.ps1`), Rust (`cargo`), Python 3.12 (+ PyInstaller to rebuild `NightLink_Installer.exe`).
1. Clone `RED4ext.SDK` into `plugin/vendor/RED4ext.SDK`.
2. Build, run 18/18 Direct-IP + 18/18 Live Relay + 6/6 Rust unit tests, and package:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\package_release.ps1
```
3. Optional CLI diagnostics:
```powershell
python launcher\nightlink_launcher.py --check
python launcher\nightlink_launcher.py --verify
```

## License
MIT — see [LICENSE](LICENSE).
