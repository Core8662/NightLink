# NightLink Co-op `v1.2.0`

A from-scratch, **MIT-licensed**, **zero-Steam / zero-Epic / zero-telemetry** multiplayer co-op mod for **Cyberpunk 2077 Patch 2.51** (`3.0.88.65183`), complete with a standalone Rust UDP room relay, native WinMM spatial voice chat, Windows GUI installer (`NightLink_Installer.exe`), automated release packager, and GitHub Actions Windows CI.

## Live-Verified Status (Patch 2.51)
- **Zero Steam / Zero Epic / Zero Telemetry:** Pure C++20 WinSock2 UDP (`NightLink.dll`, protocol `v5`) supporting **Direct IP/LAN/ZeroTier** (`27077`), **Room-Code Relay** (`nightlink_relay.exe`, `27078`), optional **Room Password / PIN**, **auto-reconnect** (3 retries after >5s heartbeat loss), and live **telemetry** (loss %, TX/RX kbps, jitter ms).
- **Low Overhead:** ~**0.2–0.3 ms/frame** in-game.
- **Patch-Resilient Native Plugin:** Uses only **RED4ext's stable RTTI / `CGlobalFunction` API** — **zero hardcoded `Cyberpunk2077.exe` memory offsets**.
- **Pinned Dependency Compatibility:** Installer pins **`redscript v0.5.32`** (`REDscript 1.0.6` currently fails with `OVERRIDE_RETURN_TYPE_MISMATCH` inside `Codeware 1.23.0`'s `Codeware.Global.reds:42175`).
- **Automated Tests:** **14/14 Direct-IP** + **14/14 Live Relay** + **3 Rust Relay unit tests** (including password rejection/acceptance, 8-player simultaneous stress test, `prop_break`/`tp_bring`/`dbg_heal`, and telemetry/out-of-order resilience).

## What's New in `v1.2.0`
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
plugin/      C++20 RED4ext native plugin (NetCore, VoiceEngine, Main) + 14-test net_test & live_bot
relay/       Zero-dependency Rust UDP room-code relay (port 27078, optional room PIN)
mod/
  r6/scripts/NightLink/NightLink.reds          Redscript bridge, door, device, prop & quickhack hooks
  bin/x64/plugins/cyber_engine_tweaks/mods/    15 CET Lua modules
launcher/    Python/tkinter installer + SHA-256 diagnostics + NightLink_Installer.exe wrapper
scripts/     build.bat & package_release.ps1
.github/     Windows CI workflow (ci.yml)
docs/        ROADMAP.md
```

## Quick Start (Players)
1. Download and extract `NightLink-v1.2.0-CP2077-2.51.zip` from Releases.
2. Double-click `launcher\NightLink_Installer.exe` (no Python required) → click **Install / Update All (2.51)** (or **Verify Install (SHA-256)** to diagnose an existing setup).
3. Launch Cyberpunk 2077 **2.51**, load a save, open CET → **NightLink Co-op v1.2.0** (`Connect`, `Party`, `World`, `Voice`, `Chat`, `Debug`).
4. **LAN / Direct IP:** Host optionally enters a **Room PIN**, picks a **Puppet Preset**, and clicks **Host Game** (UDP `27077`); friends enter the host's IP (and PIN) and click **Join Game**.
5. **Room-Code Relay (no port forwarding):** Run `relay\nightlink_relay.exe` (UDP `27078`), enable **Room-Code Relay**, enter the same room code (e.g. `NC77`) and optional PIN, and host/join.

## Building From Source
Prerequisites: Visual Studio 2022 Build Tools (C++20), Rust (`cargo`), Python 3.12 (+ PyInstaller to rebuild `NightLink_Installer.exe`).
1. Clone `RED4ext.SDK` into `plugin/vendor/RED4ext.SDK`.
2. Build, run 14/14 Direct-IP + 14/14 Live Relay + Rust unit tests, and package:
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
