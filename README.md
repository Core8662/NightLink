# NightLink Co-op `v1.1.0`

A from-scratch, **MIT-licensed**, **zero-Steam / zero-Epic / zero-telemetry** multiplayer co-op mod for **Cyberpunk 2077 Patch 2.51** (`3.0.88.65183`), complete with a standalone Rust UDP room relay, native WinMM spatial voice chat, compiled Windows GUI installer (`NightLink_Installer.exe`), and automated release packager.

## Live-Verified Status (Patch 2.51)
- **Zero Steam / Zero Epic / Zero Telemetry:** Pure C++20 WinSock2 UDP (`NightLink.dll`, protocol `v4`) supporting **Direct IP/LAN/ZeroTier** (`27077`) and **Room-Code Relay** (`nightlink_relay.exe`, `27078`).
- **Low Overhead:** ~**0.2 ms/frame peak** in-game.
- **Patch-Resilient Native Plugin:** Uses only **RED4ext's stable RTTI / `CGlobalFunction` API** — **zero hardcoded `Cyberpunk2077.exe` memory offsets**.
- **Pinned Dependency Compatibility:** Installer pins **`redscript v0.5.32`** (`REDscript 1.0.6` currently fails with `OVERRIDE_RETURN_TYPE_MISMATCH` inside `Codeware 1.23.0`'s `Codeware.Global.reds:42175`).
- **Automated Tests:** **10/10 Direct-IP** + **10/10 Live Relay (`NC77`)** passing.

## Features
- **Remote Player Puppets & Full Combat Animations (`puppets.lua`):**
  - Spawns non-story combat NPCs (`Character.afterlife_merc_netrunner_wa` / `Character.kab_tyger_claws_gangster1_ranged1_copperhead_ma`) so CP2077 never locks the player's trigger (`NoShootingAtFriendly`).
  - Full AI neutralization on attach (`moveComponent`, `movePoliciesComponent`, `AIComponent`, `ReactionManager`, `SenseComponent`, `TargetTracker`, `HitReactionComponent`, god mode).
  - Async seeded-`ItemID` weapon equip (`WeaponRight` + `OwnerType = 1` + weapon-type anim wrappers).
  - Runtime `EnumInt(...)` combat states (`highLevelState`, `upperBodyState`, `stanceState`, `locomotionMode`), 16-sample C++ snapshot interpolation buffer (1–2 cm accuracy), walking/jogging/running, crouching, aiming, firing VFX (`PushEventToObjAndItems("Shoot")` + `TriggerWeaponEffects`), reloading, jumping (`moveExplorationType.Jump`), and netrunner quickhack casting (`QuickhackAction` + `fx_netrunner_hack`).
  - Deferred 100 ms `cooldown` on `F → M` gender switches + 3s missing-entity auto-respawn watchdog.
- **Combat, PvP & Cyberware (`combat.lua`, `cyberware.lua`):**
  - Firearms, melee swings, grenade cues, Friendly Fire toggle (`AIA_Hostile` attitude when ON), non-lethal **DOWNED (2%) → Revive (50%)**, 60 Hz PvP mode, and tunable interpolation buffer (`20–150 ms`).
  - Sandevistan & Optical Camo sync; PvP quickhack **2.0s upload progress bar** + `ui_hacking_start` audio before applying status effects (`Overheat`, `ShortCircuit`, `RebootOptics`, `Contagion`).
- **Stylized `// NIGHTLINK` Lobby HUD (`hud.lua`):**
  - Non-interactive angular Cyberpunk overlay positioned below the top-right Current Mission tracker showing all lobby players, segmented HP bars, distance, ping, wanted stars, `[CAR]`/`[DOWNED]` badges, and incoming quickhack upload progress.
- **Vehicles, NPCs & World (`vehicles.lua`, `npcs.lua`, `world.lua`, `NightLink.reds`):**
  - 30 Hz vehicle sync + front-right passenger seating (`MountingRequest`).
  - 10 Hz host-authoritative hostile/boss NPC batching (up to 24), Boss HP bars, local duplicate hiding, and guest→host damage routing (`npc_hit`).
  - Event-driven **doors** (`DoorControllerPS.SetIsOpened`) and **destructible/exploding props** (`NightLinkPropQueue`, `ExplosiveDevice.Explode`, `GameObject.OnPhysicalDestructionEvent`, 5s dedup TTL, O(1) hash lookup + 2.5 m fallback).
  - **Independent wanted levels by default** (`[*:N]` badges) with optional shared police heat, time/weather sync, opt-in allow-listed quest fact sync, party dialogue voting, Braindance playback sync, and majority cutscene skip voting.
- **Voice, Chat & Debug Lab (`VoiceEngine.cpp`, `debuglab.lua`):**
  - Pure Windows `winmm.lib` 8 kHz G.711 mu-law spatial voice (`3 m → 45 m` rolloff, PTT, volume).
  - Built-in **Debug** tab: **Bring All Players to Me**, **TP to Nearest Player**, **Heal All (100%)**, **Sync Sunny Noon**, **Clear Wanted**, **Resync Outfit & Weapon**, flat baseplate teleports, Clean Baseplate toggle, and local puppet lab (`#99`).

## Architecture
```text
plugin/      C++20 RED4ext native plugin (NetCore, VoiceEngine, Main) + net_test & live_bot
relay/       Zero-dependency Rust UDP room-code relay (port 27078)
mod/
  r6/scripts/NightLink/NightLink.reds          Redscript bridge, door & prop hooks
  bin/x64/plugins/cyber_engine_tweaks/mods/    15 CET Lua modules
launcher/    Python/tkinter installer + compiled NightLink_Installer.exe launcher wrapper
scripts/     build.bat & package_release.ps1
docs/        ROADMAP.md
```

## Quick Start (Players)
1. Download and extract `NightLink-v1.1.0-CP2077-2.51.zip` from Releases.
2. Double-click `launcher\NightLink_Installer.exe` (no Python required) → click **Install / Update All (2.51)**.
3. Launch Cyberpunk 2077 **2.51**, load a save, open CET → **NightLink Co-op v1.1.0** (`Connect`, `Party`, `World`, `Voice`, `Chat`, `Debug`).
4. **LAN / Direct IP:** Host clicks **Host Game** (UDP `27077`); friends enter the host's IP and click **Join Game**.
5. **Room-Code Relay (no port forwarding):** Run `relay\nightlink_relay.exe` (UDP `27078`), enable **Room-Code Relay**, enter the same room code (e.g. `NC77`), and host/join.

## Building From Source
Prerequisites: Visual Studio 2022 Build Tools (C++20), Rust (`cargo`), Python 3.12 (+ PyInstaller to rebuild `NightLink_Installer.exe`).
1. Clone `RED4ext.SDK` into `plugin/vendor/RED4ext.SDK`.
2. Build, run 10/10 Direct-IP + 10/10 Relay tests, and package:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\package_release.ps1
```
3. Optional read-only dependency check:
```powershell
python launcher\nightlink_launcher.py --check
```

## License
MIT — see [LICENSE](LICENSE).
