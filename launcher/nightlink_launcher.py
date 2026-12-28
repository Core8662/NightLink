#!/usr/bin/env python3
"""NightLink Launcher & Dependency Installer (Cyberpunk 2077 Patch 2.51).

Pure Python 3 stdlib (tkinter, urllib, zipfile, json, shutil, pathlib, threading).
No external pip dependencies required.

Usage:
  python nightlink_launcher.py                         # Launch GUI
  python nightlink_launcher.py --check                 # Read-only check of game dir & GitHub 2.51 releases
  python nightlink_launcher.py --hotfix-lua            # Live-update only CET Lua scripts from GitHub
  python nightlink_launcher.py --disable-mods all      # Disable all mods (Vanilla mode)
  python nightlink_launcher.py --enable-mods           # Re-enable previously disabled mods
"""

from __future__ import annotations

import argparse
import ctypes
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import urllib.error
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

from lua_hotfix import (
    hotfix_lua_from_github,
    is_cyberpunk_running,
    read_installed_nightlink_version,
)
from mod_toggle import (
    disable_mods,
    enable_mods,
    get_toggle_status,
)

APP_TITLE = "NightLink Co-op Installer (Patch 2.51)"
NIGHTLINK_REPO = "Core8662/NightLink"
NIGHTLINK_VERSION = "v1.4.0"
if getattr(sys, "frozen", False):
    _EXE_DIR = Path(sys.executable).resolve().parent
    PROJECT_ROOT = _EXE_DIR.parent if (_EXE_DIR.parent / "mod").is_dir() else _EXE_DIR
else:
    PROJECT_ROOT = Path(__file__).resolve().parent.parent
MOD_DIR = PROJECT_ROOT / "mod"
CACHE_DIR = PROJECT_ROOT / "launcher" / "cache"
DOWNLOADS_DIR = Path.home() / "Downloads"
BACKUP_ROOT = PROJECT_ROOT / "launcher" / "backups"

USER_AGENT = "NightLink-Installer/1.0 (+https://github.com/nightlink)"


@dataclass
class Dependency:
    key: str
    name: str
    repo: str
    detect_rel: str
    asset_regex: str
    local_zip_glob: Optional[str] = None
    pinned_tag: Optional[str] = None
    installed_version: str = "Not found"
    latest_version: str = "Unknown"
    download_url: str = ""
    local_zip: Optional[Path] = None
    status: str = "Pending"


DEPENDENCIES = [
    Dependency(
        key="red4ext",
        name="RED4ext",
        repo="WopsS/RED4ext",
        detect_rel="red4ext/RED4ext.dll",
        asset_regex=r"^RED4ext.*\.zip$",
        local_zip_glob="RED4ext*.zip",
    ),
    Dependency(
        key="redscript",
        name="redscript",
        repo="jac3km4/redscript",
        detect_rel="engine/tools/scc.exe",
        asset_regex=r"^redscript.*\.zip$",
        local_zip_glob="redscript*.zip",
        # REDscript 1.0.6 fails on Codeware 1.23.0 (Codeware.Global.reds:42175 OVERRIDE_RETURN_TYPE_MISMATCH).
        pinned_tag="v0.5.32",
    ),
    Dependency(
        key="codeware",
        name="Codeware",
        repo="psiberx/cp2077-codeware",
        detect_rel="red4ext/plugins/Codeware/Codeware.dll",
        asset_regex=r"^Codeware.*\.zip$",
        local_zip_glob="Codeware*.zip",
    ),
    Dependency(
        key="archivexl",
        name="ArchiveXL",
        repo="psiberx/cp2077-archive-xl",
        detect_rel="red4ext/plugins/ArchiveXL/ArchiveXL.dll",
        asset_regex=r"^ArchiveXL.*\.zip$",
        local_zip_glob="ArchiveXL*.zip",
    ),
    Dependency(
        key="tweakxl",
        name="TweakXL",
        repo="psiberx/cp2077-tweak-xl",
        detect_rel="red4ext/plugins/TweakXL/TweakXL.dll",
        asset_regex=r"^TweakXL.*\.zip$",
        local_zip_glob="TweakXL*.zip",
    ),
    Dependency(
        key="cet",
        name="Cyber Engine Tweaks (CET)",
        repo="maximegmd/CyberEngineTweaks",
        detect_rel="bin/x64/plugins/cyber_engine_tweaks.asi",
        asset_regex=r"^cet.*\.zip$",
        local_zip_glob="CET*1.39.2*.zip",
    ),
]


def get_pe_version(path: Path) -> Optional[str]:
    """Read ProductVersion/FileVersion from a Windows PE file using PowerShell (read-only)."""
    if not path.exists():
        return None
    if os.name == "nt":
        try:
            ps_cmd = (
                f"$vi=(Get-Item -LiteralPath '{str(path).replace(chr(39), chr(39)*2)}').VersionInfo; "
                "Write-Output \"$($vi.ProductVersion)|$($vi.FileVersion)\""
            )
            res = subprocess.run(
                ["powershell", "-NoProfile", "-Command", ps_cmd],
                capture_output=True,
                text=True,
                timeout=8,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            if res.returncode == 0:
                parts = res.stdout.strip().split("|")
                prod = parts[0].strip() if parts else ""
                fver = parts[1].strip() if len(parts) > 1 else ""
                return fver or prod or "Installed"
        except Exception:
            pass
    return "Installed"


def detect_game_dir() -> Optional[Path]:
    candidates: list[Path] = [
        Path(r"C:\Program Files (x86)\Steam\steamapps\common\Cyberpunk 2077"),
        Path(r"C:\Program Files (x86)\GOG Galaxy\Games\Cyberpunk 2077"),
        Path(r"C:\GOG Games\Cyberpunk 2077"),
        Path(r"C:\Program Files\Epic Games\Cyberpunk2077"),
    ]
    vdf = Path(r"C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf")
    if vdf.exists():
        try:
            text = vdf.read_text(encoding="utf-8", errors="ignore")
            for m in re.finditer(r'"path"\s+"([^"]+)"', text):
                lib = Path(m.group(1).replace("\\\\", "\\"))
                candidates.append(lib / "steamapps" / "common" / "Cyberpunk 2077")
        except Exception:
            pass

    seen: set[str] = set()
    for c in candidates:
        key = str(c).lower()
        if key in seen:
            continue
        seen.add(key)
        try:
            if (c / "bin" / "x64" / "Cyberpunk2077.exe").exists():
                return c
        except OSError:
            continue
    return None


def find_local_zip(dep: Dependency) -> Optional[Path]:
    if not dep.local_zip_glob or not DOWNLOADS_DIR.exists():
        return None
    matches = sorted(
        DOWNLOADS_DIR.glob(dep.local_zip_glob),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    # Only reuse Downloads zip automatically for CET 1.39.2 (known 2.51 build) or redscript 0.5.32
    for m in matches:
        name = m.name.lower()
        if dep.key == "cet" and "1.39.2" in name:
            return m
        if dep.key == "redscript" and "0.5.32" in name:
            return m
    return None


def query_latest_release(dep: Dependency) -> tuple[str, str, Optional[str]]:
    """Query GitHub release API (pinned tag if set, else latest). Returns (tag, asset_url, error)."""
    if dep.pinned_tag:
        url = f"https://api.github.com/repos/{dep.repo}/releases/tags/{dep.pinned_tag}"
    else:
        url = f"https://api.github.com/repos/{dep.repo}/releases/latest"
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "application/vnd.github+json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        tag = str(data.get("tag_name") or "unknown")
        assets = data.get("assets") or []
        rx = re.compile(dep.asset_regex, re.IGNORECASE)
        chosen_url = ""
        for asset in assets:
            aname = str(asset.get("name") or "")
            if rx.match(aname) and not any(
                bad in aname.lower() for bad in ("pdb", "source", "debug", "mac", "linux")
            ):
                chosen_url = str(asset.get("browser_download_url") or "")
                break
        if not chosen_url:
            for asset in assets:
                aname = str(asset.get("name") or "")
                if aname.lower().endswith(".zip") and "pdb" not in aname.lower():
                    chosen_url = str(asset.get("browser_download_url") or "")
                    break
        return tag, chosen_url, None
    except urllib.error.HTTPError as e:
        return "Unavailable", "", f"HTTP {e.code}"
    except Exception as e:
        return "Unavailable", "", str(e)


def inspect_all(game_dir: Optional[Path], log_fn: Callable[[str], None]) -> list[Dependency]:
    results: list[Dependency] = []
    for base in DEPENDENCIES:
        dep = Dependency(
            key=base.key,
            name=base.name,
            repo=base.repo,
            detect_rel=base.detect_rel,
            asset_regex=base.asset_regex,
            local_zip_glob=base.local_zip_glob,
            pinned_tag=base.pinned_tag,
        )
        if game_dir:
            target = game_dir / dep.detect_rel
            ver = get_pe_version(target)
            dep.installed_version = ver if ver else "Not installed"
        else:
            dep.installed_version = "Unknown (no game dir)"

        dep.local_zip = find_local_zip(dep)
        tag, durl, err = query_latest_release(dep)
        dep.latest_version = tag
        dep.download_url = durl

        if err:
            if dep.local_zip:
                dep.status = f"Local zip ready ({dep.local_zip.name})"
            else:
                dep.status = f"GitHub check failed ({err})"
            log_fn(f"[WARN] {dep.name}: {dep.status}")
        else:
            norm_tag = tag.lstrip("vV")
            if dep.installed_version == "Not installed":
                dep.status = f"Missing -> will install {tag}"
            elif norm_tag and norm_tag in dep.installed_version:
                dep.status = f"Up to date ({tag})"
            elif dep.local_zip and dep.installed_version == "Installed":
                dep.status = f"Local zip ready ({dep.local_zip.name})"
            else:
                dep.status = f"Update available ({dep.installed_version} -> {tag})"
            log_fn(
                f"[INFO] {dep.name}: installed={dep.installed_version} | latest={tag} | "
                f"asset={'OK' if durl else 'MISSING'}"
                + (f" | local={dep.local_zip.name}" if dep.local_zip else "")
            )
        results.append(dep)
    return results


def backup_existing(game_dir: Path, rel_path: Path, backup_dir: Path) -> None:
    src = game_dir / rel_path
    if src.exists() and src.is_file():
        dst = backup_dir / rel_path
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def download_file(url: str, dest: Path, log_fn: Callable[[str], None]) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    log_fn(f"Downloading {dest.name}...")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp, open(dest, "wb") as out:
        total_hdr = resp.headers.get("Content-Length")
        total = int(total_hdr) if (total_hdr and total_hdr.isdigit()) else 0
        downloaded = 0
        next_mark = 25
        while True:
            chunk = resp.read(65536)
            if not chunk:
                break
            out.write(chunk)
            downloaded += len(chunk)
            if total > 0:
                pct = int((downloaded * 100) / total)
                if pct >= next_mark:
                    log_fn(f"  {dest.name}: {pct}% ({downloaded // 1024} / {total // 1024} KB)")
                    while next_mark <= pct:
                        next_mark += 25
    log_fn(f"  Downloaded {dest.name} ({downloaded // 1024} KB)")


def extract_zip_with_backup(zip_path: Path, game_dir: Path, backup_dir: Path, log_fn: Callable[[str], None]) -> None:
    log_fn(f"Extracting {zip_path.name} -> {game_dir}")
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            rel = Path(info.filename)
            if rel.is_absolute() or ".." in rel.parts:
                continue
            backup_existing(game_dir, rel, backup_dir)
            dest = game_dir / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, open(dest, "wb") as dst:
                shutil.copyfileobj(src, dst)


def version_marker_path(game_dir: Path) -> Path:
    return game_dir / "bin" / "x64" / "plugins" / "cyber_engine_tweaks" / "mods" / "NightLink" / "nightlink_version.txt"


def write_nightlink_version_marker(game_dir: Path, version_tag: str) -> None:
    marker = version_marker_path(game_dir)
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text(version_tag.strip() + "\n", encoding="utf-8")


def get_installed_nightlink_version(game_dir: Path) -> str:
    marker = version_marker_path(game_dir)
    if marker.exists():
        try:
            txt = marker.read_text(encoding="utf-8", errors="ignore").strip()
            if txt:
                return txt
        except OSError:
            pass
    dll = game_dir / "red4ext" / "plugins" / "NightLink" / "NightLink.dll"
    return get_pe_version(dll) or "Not installed"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def verify_install_sha256(game_dir: Path, log_fn: Callable[[str], None]) -> bool:
    log_fn("=== NightLink Diagnostics & SHA-256 Verification ===")
    issues = 0
    installed_ver = get_installed_nightlink_version(game_dir)
    log_fn(f"Installed NightLink version: {installed_ver}")

    for dep in DEPENDENCIES:
        target = game_dir / dep.detect_rel
        if not target.exists():
            log_fn(f"[MISSING] {dep.name}: {dep.detect_rel}")
            issues += 1
        else:
            ver = get_pe_version(target) or "Installed"
            note = f" (pinned {dep.pinned_tag})" if dep.pinned_tag else ""
            log_fn(f"[OK] {dep.name}: {ver}{note}")

    if MOD_DIR.exists():
        checked = 0
        for src in sorted(MOD_DIR.rglob("*")):
            if not src.is_file():
                continue
            rel = src.relative_to(MOD_DIR)
            dst = game_dir / rel
            if not dst.exists():
                log_fn(f"[MISSING] {rel}")
                issues += 1
                continue
            sh_src = sha256_file(src)
            sh_dst = sha256_file(dst)
            checked += 1
            if sh_src != sh_dst:
                log_fn(f"[MISMATCH] {rel} (installed={sh_dst[:12]}.. expected={sh_src[:12]}..)")
                issues += 1
        log_fn(f"Verified {checked} NightLink file(s) against local mod bundle.")
    else:
        core_files = [
            "red4ext/plugins/NightLink/NightLink.dll",
            "r6/scripts/NightLink/NightLink.reds",
            "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/init.lua",
            "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/sync.lua",
        ]
        for rel_s in core_files:
            dst = game_dir / rel_s
            if dst.exists():
                log_fn(f"[OK] {rel_s} sha256={sha256_file(dst)[:16]}..")
            else:
                log_fn(f"[MISSING] {rel_s}")
                issues += 1

    conflict_names = ("choomlink", "coopnet", "cybermp", "cyberpunkmp")
    scan_dirs = [
        game_dir / "bin" / "x64" / "plugins" / "cyber_engine_tweaks" / "mods",
        game_dir / "red4ext" / "plugins",
        game_dir / "r6" / "scripts",
    ]
    for sdir in scan_dirs:
        if not sdir.exists():
            continue
        for child in sdir.iterdir():
            if any(bad in child.name.lower() for bad in conflict_names):
                log_fn(f"[CONFLICT] Leftover competing co-op mod detected: {child.relative_to(game_dir)}")
                issues += 1

    if issues == 0:
        log_fn("[PASS] All dependencies, NightLink files (SHA-256), and conflict checks passed!")
        return True
    log_fn(f"[WARN] Verification finished with {issues} issue(s) found.")
    return False


def clean_cache(log_fn: Callable[[str], None]) -> None:
    if not CACHE_DIR.exists():
        log_fn("[INFO] Cache directory is already empty.")
        return
    files = 0
    freed = 0
    for p in list(CACHE_DIR.rglob("*")):
        if p.is_file():
            try:
                freed += p.stat().st_size
                p.unlink()
                files += 1
            except OSError as e:
                log_fn(f"[WARN] Could not remove {p.name}: {e}")
    log_fn(f"[OK] Cleaned cache: {files} file(s) removed ({freed / (1024 * 1024):.2f} MB freed).")


def install_nightlink_mod(game_dir: Path, log_fn: Callable[[str], None], version_tag: str = NIGHTLINK_VERSION) -> None:
    if not MOD_DIR.exists():
        raise FileNotFoundError(f"Mod directory missing: {MOD_DIR}")
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    backup_dir = BACKUP_ROOT / f"nightlink_{ts}"
    count = 0
    for src in MOD_DIR.rglob("*"):
        if not src.is_file():
            continue
        rel = src.relative_to(MOD_DIR)
        backup_existing(game_dir, rel, backup_dir)
        dst = game_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        count += 1
        log_fn(f"  Installed {rel}")
    write_nightlink_version_marker(game_dir, version_tag)
    log_fn(f"[OK] NightLink {version_tag} installed ({count} files).")


def uninstall_nightlink_mod(game_dir: Path, log_fn: Callable[[str], None]) -> None:
    targets = [
        game_dir / "red4ext" / "plugins" / "NightLink",
        game_dir / "r6" / "scripts" / "NightLink",
        game_dir / "r6" / "tweaks" / "NightLink",
        game_dir / "archive" / "pc" / "mod" / "nightlink_v_puppet.archive",
        game_dir / "bin" / "x64" / "plugins" / "cyber_engine_tweaks" / "mods" / "NightLink",
    ]
    removed = 0
    for t in targets:
        if t.exists():
            if t.is_dir():
                shutil.rmtree(t)
            else:
                t.unlink()
            log_fn(f"  Removed {t.relative_to(game_dir)}")
            removed += 1
    log_fn(f"[OK] Uninstalled NightLink ({removed} entries removed).")


def query_nightlink_release() -> tuple[str, str, Optional[str]]:
    """Query latest NightLink release from GitHub. Returns (tag, asset_url, error)."""
    url = f"https://api.github.com/repos/{NIGHTLINK_REPO}/releases/latest"
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "application/vnd.github+json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        tag = str(data.get("tag_name") or "unknown")
        assets = data.get("assets") or []
        chosen_url = ""
        for asset in assets:
            aname = str(asset.get("name") or "")
            if aname.lower().startswith("nightlink") and aname.lower().endswith(".zip"):
                chosen_url = str(asset.get("browser_download_url") or "")
                break
        return tag, chosen_url, None
    except urllib.error.HTTPError as e:
        return "Unavailable", "", f"HTTP {e.code}"
    except Exception as e:
        return "Unavailable", "", str(e)


def _extract_nightlink_zip(zip_path: Path, game_dir: Path, log_fn: Callable[[str], None]) -> int:
    """Extract mod/ entries from a NightLink release zip into game_dir (and relay exe locally)."""
    copied = 0
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            norm = info.filename.replace("\\", "/")
            if norm.startswith("mod/"):
                rel = norm[len("mod/"):]
                if not rel:
                    continue
                target = game_dir / Path(rel)
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info, "r") as src, target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                copied += 1
            elif norm == "relay/nightlink_relay.exe":
                target = PROJECT_ROOT / "relay" / "nightlink_relay.exe"
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info, "r") as src, target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
    log_fn(f"[OK] Installed {copied} NightLink file(s) from {zip_path.name}")
    return copied


def update_nightlink_from_github(game_dir: Path, log_fn: Callable[[str], None]) -> bool:
    """Check GitHub Releases for latest NightLink zip and install into game_dir."""
    tag, durl, err = query_nightlink_release()
    if err or not durl:
        log_fn(f"[INFO] GitHub NightLink update unavailable ({err or 'no zip asset'}); using bundled mod files.")
        if MOD_DIR.exists():
            install_nightlink_mod(game_dir, log_fn, NIGHTLINK_VERSION)
            return True
        return False
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    fname = f"NightLink-{tag}.zip"
    zip_path = CACHE_DIR / fname
    log_fn(f"Downloading NightLink {tag} from {NIGHTLINK_REPO}...")
    download_file(durl, zip_path, log_fn)
    _extract_nightlink_zip(zip_path, game_dir, log_fn)
    write_nightlink_version_marker(game_dir, tag)
    log_fn(f"[OK] Recorded installed version marker: {tag}")
    return True


def install_all_deps_and_mod(
    game_dir: Path, deps: list[Dependency], log_fn: Callable[[str], None]
) -> None:
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    backup_dir = BACKUP_ROOT / f"deps_{ts}"
    CACHE_DIR.mkdir(parents=True, exist_ok=True)

    for dep in deps:
        if dep.local_zip and dep.local_zip.exists():
            zip_path = dep.local_zip
            log_fn(f"Reusing local archive for {dep.name}: {zip_path.name}")
        elif dep.download_url:
            fname = dep.download_url.rsplit("/", 1)[-1]
            zip_path = CACHE_DIR / fname
            if not zip_path.exists():
                download_file(dep.download_url, zip_path, log_fn)
            else:
                log_fn(f"Using cached archive for {dep.name}: {zip_path.name}")
        else:
            log_fn(f"[SKIP] {dep.name}: no download URL or local zip available.")
            continue
        extract_zip_with_backup(zip_path, game_dir, backup_dir, log_fn)

    update_nightlink_from_github(game_dir, log_fn)
    log_fn(f"[DONE] All dependencies + NightLink installed! Backups saved to {backup_dir}")


def run_cli_check(game_dir_override: Optional[Path] = None) -> int:
    print(f"=== {APP_TITLE} — Read-Only Check ===")
    game_dir = game_dir_override or detect_game_dir()
    if game_dir:
        exe = game_dir / "bin" / "x64" / "Cyberpunk2077.exe"
        exe_ver = get_pe_version(exe)
        print(f"Game directory: {game_dir}")
        print(f"Cyberpunk2077.exe: {exe_ver}")
    else:
        print("Game directory: NOT FOUND")

    nl_dll = MOD_DIR / "red4ext" / "plugins" / "NightLink" / "NightLink.dll"
    relay_exe = PROJECT_ROOT / "relay" / "nightlink_relay.exe"
    print(f"Built NightLink.dll: {'PRESENT (' + str(nl_dll.stat().st_size) + ' B)' if nl_dll.exists() else 'MISSING'}")
    print(f"Built nightlink_relay.exe: {'PRESENT (' + str(relay_exe.stat().st_size) + ' B)' if relay_exe.exists() else 'MISSING'}")
    nl_tag, nl_url, nl_err = query_nightlink_release()
    print(f"NightLink GitHub ({NIGHTLINK_REPO}): latest={nl_tag} | asset={'OK' if nl_url else (nl_err or 'MISSING')}")
    print("\nChecking required Patch 2.51 dependencies:")
    deps = inspect_all(game_dir, print)

    print("\nSummary:")
    for d in deps:
        print(f"  - {d.name:28s} | {d.status}")
    return 0


def run_cli_hotfix_lua(ref: str, game_dir_override: Optional[Path] = None, force: bool = False) -> int:
    print(f"=== {APP_TITLE} — Hotfix Lua (Live) ===")
    game_dir = game_dir_override or detect_game_dir()
    if not game_dir or not (game_dir / "bin" / "x64" / "Cyberpunk2077.exe").exists():
        print("[ERROR] Cyberpunk 2077 directory not found. Pass --game-dir PATH.")
        return 1
    if is_cyberpunk_running():
        print("Cyberpunk 2077 is running — hotfixing Lua only (DLL/Redscript untouched).")
    installed_hint = (
        read_installed_nightlink_version(game_dir)
        or get_pe_version(game_dir / "red4ext" / "plugins" / "NightLink" / "NightLink.dll")
    )
    try:
        report = hotfix_lua_from_github(
            game_dir,
            NIGHTLINK_REPO,
            ref,
            BACKUP_ROOT,
            USER_AGENT,
            print,
            force=force,
            confirm_on_warning=None,
            installed_version_hint=installed_hint,
        )
    except Exception as e:
        print(f"[ERROR] {e}")
        return 1
    if not report.applied:
        return 2
    return 0


def run_cli_disable_mods(mode: str, game_dir_override: Optional[Path] = None) -> int:
    print(f"=== {APP_TITLE} — Disable Mods ({mode}) ===")
    game_dir = game_dir_override or detect_game_dir()
    if not game_dir or not (game_dir / "bin" / "x64" / "Cyberpunk2077.exe").exists():
        print("[ERROR] Cyberpunk 2077 directory not found. Pass --game-dir PATH.")
        return 1
    if is_cyberpunk_running():
        print("[BLOCKED] Close Cyberpunk 2077 before disabling mods.")
        return 2
    try:
        disable_mods(game_dir, mode, print)
    except Exception as e:
        print(f"[ERROR] {e}")
        return 1
    return 0


def run_cli_enable_mods(game_dir_override: Optional[Path] = None) -> int:
    print(f"=== {APP_TITLE} — Enable Mods ===")
    game_dir = game_dir_override or detect_game_dir()
    if not game_dir or not (game_dir / "bin" / "x64" / "Cyberpunk2077.exe").exists():
        print("[ERROR] Cyberpunk 2077 directory not found. Pass --game-dir PATH.")
        return 1
    if is_cyberpunk_running():
        print("[BLOCKED] Close Cyberpunk 2077 before re-enabling mods.")
        return 2
    try:
        enable_mods(game_dir, print)
    except Exception as e:
        print(f"[ERROR] {e}")
        return 1
    return 0


def run_gui() -> None:
    import tkinter as tk
    from tkinter import filedialog, messagebox, scrolledtext, ttk

    root = tk.Tk()
    root.title(APP_TITLE)
    root.geometry("780x610")
    root.minsize(700, 520)

    detected = detect_game_dir()
    game_var = tk.StringVar(value=str(detected) if detected else "")
    lua_ref_var = tk.StringVar(value="main")
    mode_var = tk.StringVar(value="Mods: Unknown")
    deps_state: list[Dependency] = []

    top = ttk.Frame(root, padding=10)
    top.pack(fill=tk.X)
    ttk.Label(top, text="Cyberpunk 2077 Directory:").pack(side=tk.LEFT)
    entry = ttk.Entry(top, textvariable=game_var, width=58)
    entry.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=6)

    def browse() -> None:
        chosen = filedialog.askdirectory(title="Select Cyberpunk 2077 folder")
        if chosen:
            game_var.set(chosen)
            refresh_mode_label(Path(chosen))

    ttk.Button(top, text="Browse...", command=browse).pack(side=tk.LEFT)

    tree_frame = ttk.Frame(root, padding=(10, 0, 10, 6))
    tree_frame.pack(fill=tk.BOTH, expand=True)
    cols = ("name", "installed", "latest", "status")
    tree = ttk.Treeview(tree_frame, columns=cols, show="headings", height=8)
    tree.heading("name", text="Dependency")
    tree.heading("installed", text="Installed")
    tree.heading("latest", text="Latest GitHub")
    tree.heading("status", text="Status")
    tree.column("name", width=190)
    tree.column("installed", width=150)
    tree.column("latest", width=110)
    tree.column("status", width=260)
    tree.pack(fill=tk.BOTH, expand=True)

    btn_row1 = ttk.Frame(root, padding=(10, 4, 10, 2))
    btn_row1.pack(fill=tk.X)
    btn_row2 = ttk.Frame(root, padding=(10, 2, 10, 2))
    btn_row2.pack(fill=tk.X)
    btn_row3 = ttk.Frame(root, padding=(10, 2, 10, 4))
    btn_row3.pack(fill=tk.X)

    log_box = scrolledtext.ScrolledText(root, height=11, state=tk.DISABLED, font=("Consolas", 9))
    log_box.pack(fill=tk.BOTH, expand=True, padx=10, pady=(4, 10))

    def log_ui(msg: str) -> None:
        def _append() -> None:
            log_box.configure(state=tk.NORMAL)
            log_box.insert(tk.END, msg + "\n")
            log_box.see(tk.END)
            log_box.configure(state=tk.DISABLED)

        root.after(0, _append)

    def refresh_mode_label(gd: Optional[Path]) -> None:
        if not gd or not (gd / "bin" / "x64" / "Cyberpunk2077.exe").exists():
            root.after(0, lambda: mode_var.set("Mods: Unknown"))
            return
        st = get_toggle_status(gd)
        if st.mode == "all":
            label = f"Mods: Vanilla Mode ({len(st.disabled_paths)} disabled)"
        elif st.mode == "nightlink":
            label = f"Mods: NightLink Disabled ({len(st.disabled_paths)} stashed)"
        else:
            label = "Mods: Enabled"
        root.after(0, lambda val=label: mode_var.set(val))

    def refresh_tree(deps: list[Dependency], nl_status: Optional[tuple[str, str, str]] = None) -> None:
        def _upd() -> None:
            for item in tree.get_children():
                tree.delete(item)
            if nl_status:
                tree.insert("", tk.END, values=("NightLink Co-op", nl_status[0], nl_status[1], nl_status[2]))
            for d in deps:
                tree.insert("", tk.END, values=(d.name, d.installed_version, d.latest_version, d.status))

        root.after(0, _upd)

    def get_valid_game_dir() -> Optional[Path]:
        p = Path(game_var.get().strip())
        if not (p / "bin" / "x64" / "Cyberpunk2077.exe").exists():
            messagebox.showerror(
                APP_TITLE,
                "Could not find bin\\x64\\Cyberpunk2077.exe in the selected directory.",
            )
            return None
        return p

    def ensure_game_closed(action_name: str) -> bool:
        if is_cyberpunk_running():
            messagebox.showwarning(
                APP_TITLE,
                f"Cyberpunk2077.exe is currently running.\n\n"
                f"Windows locks NightLink.dll and Redscript only compiles on game launch, "
                f"so '{action_name}' cannot run safely while the game is open.\n\n"
                "Close Cyberpunk 2077 first, or click 'Hotfix Lua (Live)' for Lua-only fixes.",
            )
            log_ui(f"[BLOCKED] Close Cyberpunk 2077 before running '{action_name}'.")
            return False
        return True

    def ensure_mods_enabled(gd: Path, action_name: str) -> bool:
        st = get_toggle_status(gd)
        if st.mode != "enabled":
            messagebox.showwarning(
                APP_TITLE,
                f"Mods are currently disabled ({st.mode} mode).\n\n"
                f"Click 'Enable Mods' before running '{action_name}' so files aren't duplicated.",
            )
            log_ui(f"[BLOCKED] Re-enable mods before running '{action_name}'.")
            return False
        return True

    def ask_yes_no_threadsafe(title: str, message: str) -> bool:
        done = threading.Event()
        answer = [False]

        def _prompt() -> None:
            try:
                answer[0] = bool(messagebox.askyesno(title, message))
            finally:
                done.set()

        root.after(0, _prompt)
        done.wait()
        return answer[0]

    def set_busy(busy: bool) -> None:
        st = tk.DISABLED if busy else tk.NORMAL
        for b in buttons:
            root.after(0, lambda btn=b, state=st: btn.configure(state=state))
        root.after(0, lambda state=st: ref_entry.configure(state=state))

    def do_check() -> None:
        gd = get_valid_game_dir()
        if not gd:
            return
        refresh_mode_label(gd)
        set_busy(True)

        def worker() -> None:
            nonlocal deps_state
            log_ui("Checking installed versions and latest GitHub releases...")
            exe_ver = get_pe_version(gd / "bin" / "x64" / "Cyberpunk2077.exe")
            log_ui(f"Game EXE: {exe_ver}")
            t_state = get_toggle_status(gd)
            if t_state.mode != "enabled":
                log_ui(f"[INFO] Mod toggle state: {t_state.mode} ({len(t_state.disabled_paths)} item(s) stashed).")
            nl_tag, nl_url, nl_err = query_nightlink_release()
            nl_file_ver = read_installed_nightlink_version(gd)
            nl_inst = nl_file_ver or get_installed_nightlink_version(gd)
            if t_state.mode != "enabled" and nl_inst == "Not installed":
                nl_inst = "Disabled (stashed)"
            current_ver = nl_file_ver or nl_inst
            if t_state.mode == "all":
                nl_st = (nl_inst, nl_tag, "Disabled (Vanilla Mode)")
            elif t_state.mode == "nightlink":
                nl_st = (nl_inst, nl_tag, "Disabled (NightLink only)")
            elif nl_err:
                nl_st = (nl_inst, nl_tag, f"GitHub check failed ({nl_err})")
            elif nl_url and nl_tag != current_ver:
                nl_st = (nl_inst, nl_tag, f"Update available ({nl_tag})")
                log_ui(f"[UPDATE] NightLink {nl_tag} available on GitHub!")
            else:
                nl_st = (nl_inst, nl_tag, f"Up to date ({nl_tag})")
            deps_state = inspect_all(gd, log_ui)
            refresh_tree(deps_state, nl_st)
            refresh_mode_label(gd)
            set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_install_all() -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_game_closed("Install / Update All (2.51)") or not ensure_mods_enabled(gd, "Install / Update All (2.51)"):
            return
        if not messagebox.askyesno(
            APP_TITLE,
            f"Close Cyberpunk 2077 before installing.\n\nDownload/install all Patch 2.51 dependencies + latest NightLink from GitHub ({NIGHTLINK_REPO})?",
        ):
            return
        set_busy(True)

        def worker() -> None:
            nonlocal deps_state
            try:
                if not deps_state:
                    deps_state = inspect_all(gd, log_ui)
                    refresh_tree(deps_state)
                install_all_deps_and_mod(gd, deps_state, log_ui)
                deps_state = inspect_all(gd, log_ui)
                refresh_tree(deps_state)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                refresh_mode_label(gd)
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_install_mod_only() -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_game_closed("Update NightLink (GitHub)") or not ensure_mods_enabled(gd, "Update NightLink (GitHub)"):
            return
        set_busy(True)

        def worker() -> None:
            try:
                update_nightlink_from_github(gd, log_ui)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                refresh_mode_label(gd)
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_hotfix_lua() -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_mods_enabled(gd, "Hotfix Lua (Live)"):
            return
        ref = lua_ref_var.get().strip() or "main"
        set_busy(True)

        def worker() -> None:
            try:
                if is_cyberpunk_running():
                    log_ui("Cyberpunk 2077 is running — hotfixing Lua only (DLL/Redscript untouched).")
                installed_hint = (
                    read_installed_nightlink_version(gd)
                    or get_pe_version(gd / "red4ext" / "plugins" / "NightLink" / "NightLink.dll")
                )

                def confirm_cb(warnings: list[str]) -> bool:
                    bullet_list = "\n".join(f"• {w}" for w in warnings)
                    return ask_yes_no_threadsafe(
                        APP_TITLE,
                        "Compatibility warning detected for live Lua hotfix:\n\n"
                        f"{bullet_list}\n\n"
                        "Apply Lua-only files anyway?",
                    )

                hotfix_lua_from_github(
                    gd,
                    NIGHTLINK_REPO,
                    ref,
                    BACKUP_ROOT,
                    USER_AGENT,
                    log_ui,
                    force=False,
                    confirm_on_warning=confirm_cb,
                    installed_version_hint=installed_hint,
                )
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_disable(mode: str, label: str, detail: str) -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_game_closed(label):
            return
        if not messagebox.askyesno(APP_TITLE, detail):
            return
        set_busy(True)

        def worker() -> None:
            try:
                disable_mods(gd, mode, log_ui)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                refresh_mode_label(gd)
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_disable_nightlink() -> None:
        do_disable(
            "nightlink",
            "Disable NightLink",
            "Temporarily disable NightLink Co-op only (other mods stay active)?\n\n"
            "Files are safely moved to .nightlink_disabled/ inside the game folder and can be restored with 'Enable Mods'.",
        )

    def do_disable_all() -> None:
        do_disable(
            "all",
            "Disable All (Vanilla)",
            "Temporarily disable NightLink AND mod loaders (RED4ext, CET, r6/scripts) for a normal/vanilla playthrough?\n\n"
            "Nothing is deleted — click 'Enable Mods' anytime to restore everything.",
        )

    def do_enable_mods() -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_game_closed("Enable Mods"):
            return
        set_busy(True)

        def worker() -> None:
            try:
                enable_mods(gd, log_ui)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                refresh_mode_label(gd)
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_uninstall() -> None:
        gd = get_valid_game_dir()
        if not gd or not ensure_game_closed("Uninstall NightLink") or not ensure_mods_enabled(gd, "Uninstall NightLink"):
            return
        if not messagebox.askyesno(APP_TITLE, "Remove NightLink mod files from the game directory?"):
            return
        set_busy(True)

        def worker() -> None:
            try:
                uninstall_nightlink_mod(gd, log_ui)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                refresh_mode_label(gd)
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_launch() -> None:
        gd = get_valid_game_dir()
        if not gd:
            return
        exe = gd / "bin" / "x64" / "Cyberpunk2077.exe"
        try:
            if os.name == "nt" and "steamapps" in str(gd).lower():
                os.startfile("steam://rungameid/1091500")  # type: ignore[attr-defined]
                log_ui("Launched Cyberpunk 2077 via Steam (steam://rungameid/1091500).")
            else:
                subprocess.Popen([str(exe)], cwd=str(exe.parent))
                log_ui(f"Launched {exe}")
        except Exception as e:
            log_ui(f"[ERROR] Could not launch game: {e}")

    def do_start_relay() -> None:
        relay_exe = PROJECT_ROOT / "relay" / "nightlink_relay.exe"
        if not relay_exe.exists():
            messagebox.showerror(APP_TITLE, f"Relay binary not found:\n{relay_exe}")
            return
        try:
            subprocess.Popen([str(relay_exe), "--port", "27078"], cwd=str(relay_exe.parent))
            log_ui("Started local NightLink Relay on UDP 27078 (zero-Steam room codes enabled).")
        except Exception as e:
            log_ui(f"[ERROR] Could not start relay: {e}")

    def do_verify() -> None:
        gd = get_valid_game_dir()
        if not gd:
            return
        set_busy(True)

        def worker() -> None:
            try:
                verify_install_sha256(gd, log_ui)
            except Exception as e:
                log_ui(f"[ERROR] {e}")
            finally:
                set_busy(False)

        threading.Thread(target=worker, daemon=True).start()

    def do_clean_cache() -> None:
        clean_cache(log_ui)

    row1_buttons = [
        ttk.Button(btn_row1, text="Check Status", command=do_check),
        ttk.Button(btn_row1, text="Install / Update All (2.51)", command=do_install_all),
        ttk.Button(btn_row1, text="Update NightLink (GitHub)", command=do_install_mod_only),
        ttk.Button(btn_row1, text="Hotfix Lua (Live)", command=do_hotfix_lua),
    ]
    for b in row1_buttons:
        b.pack(side=tk.LEFT, padx=3)
    ttk.Label(btn_row1, text="Ref:").pack(side=tk.LEFT, padx=(6, 2))
    ref_entry = ttk.Entry(btn_row1, textvariable=lua_ref_var, width=12)
    ref_entry.pack(side=tk.LEFT, padx=2)

    row2_buttons = [
        ttk.Button(btn_row2, text="Verify Install (SHA-256)", command=do_verify),
        ttk.Button(btn_row2, text="Clean Cache", command=do_clean_cache),
        ttk.Button(btn_row2, text="Uninstall NightLink", command=do_uninstall),
        ttk.Button(btn_row2, text="Start Relay (27078)", command=do_start_relay),
        ttk.Button(btn_row2, text="Launch CP2077", command=do_launch),
    ]
    for b in row2_buttons:
        b.pack(side=tk.LEFT, padx=3)

    row3_buttons = [
        ttk.Button(btn_row3, text="Disable NightLink", command=do_disable_nightlink),
        ttk.Button(btn_row3, text="Disable All (Vanilla)", command=do_disable_all),
        ttk.Button(btn_row3, text="Enable Mods", command=do_enable_mods),
    ]
    for b in row3_buttons:
        b.pack(side=tk.LEFT, padx=3)
    ttk.Label(btn_row3, textvariable=mode_var).pack(side=tk.LEFT, padx=(10, 2))

    buttons = row1_buttons + row2_buttons + row3_buttons

    if detected:
        log_ui(f"Auto-detected Cyberpunk 2077: {detected}")
        refresh_mode_label(detected)
        do_check()
    else:
        log_ui("Select your Cyberpunk 2077 directory and click 'Check Status'.")

    root.mainloop()


def main() -> int:
    parser = argparse.ArgumentParser(description=APP_TITLE)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Read-only check of game directory, built NightLink.dll, and GitHub 2.51 releases",
    )
    parser.add_argument(
        "--verify",
        action="store_true",
        help="Verify installed NightLink files (SHA-256), dependencies, and conflicting mods",
    )
    parser.add_argument(
        "--hotfix-lua",
        action="store_true",
        help="Live-update only CET Lua scripts from GitHub (safe while Cyberpunk 2077 is open)",
    )
    parser.add_argument(
        "--ref",
        default="main",
        help="GitHub branch, tag, or commit SHA to pull Lua scripts from (default: main)",
    )
    parser.add_argument(
        "--disable-mods",
        choices=("nightlink", "all"),
        default=None,
        help="Reversibly disable NightLink only ('nightlink') or all mod loaders ('all' for vanilla play)",
    )
    parser.add_argument(
        "--enable-mods",
        action="store_true",
        help="Re-enable mods previously disabled with --disable-mods",
    )
    parser.add_argument(
        "--game-dir",
        type=Path,
        default=None,
        help="Override auto-detected Cyberpunk 2077 directory for CLI commands",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Proceed with --hotfix-lua even if native DLL or Redscript drift warning is detected",
    )
    args = parser.parse_args()
    if args.check:
        return run_cli_check(game_dir_override=args.game_dir)
    if args.verify:
        gd = args.game_dir or detect_game_dir()
        if not gd:
            print("[ERROR] Cyberpunk 2077 directory not found. Pass --game-dir PATH.")
            return 1
        return 0 if verify_install_sha256(gd, print) else 1
    if args.hotfix_lua:
        return run_cli_hotfix_lua(ref=args.ref, game_dir_override=args.game_dir, force=args.force)
    if args.disable_mods:
        return run_cli_disable_mods(mode=args.disable_mods, game_dir_override=args.game_dir)
    if args.enable_mods:
        return run_cli_enable_mods(game_dir_override=args.game_dir)
    run_gui()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
