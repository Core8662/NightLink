#!/usr/bin/env python3
"""Live CET Lua hotfix engine and running-game guard for NightLink Co-op.

Pure Python 3 stdlib module designed to stay decoupled from the main launcher
GUI so it can be merged cleanly across launcher versions.
"""

from __future__ import annotations

import datetime
import hashlib
import io
import os
import re
import shutil
import subprocess
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

LUA_REL_DIR = Path("bin") / "x64" / "plugins" / "cyber_engine_tweaks" / "mods" / "NightLink"
REDS_REL_PATH = Path("r6") / "scripts" / "NightLink" / "NightLink.reds"
DLL_REL_PATH = Path("red4ext") / "plugins" / "NightLink" / "NightLink.dll"
VERSION_TXT_REL_PATH = Path("red4ext") / "plugins" / "NightLink" / "nightlink_version.txt"

ARCHIVE_LUA_PREFIX = "mod/bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/"
ARCHIVE_REDS_PATH = "mod/r6/scripts/NightLink/NightLink.reds"
ARCHIVE_MAIN_CPP_PATH = "plugin/src/Main.cpp"

_SEMVER_RE = re.compile(r"RED4EXT_V1_SEMVER\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
_MAJOR_MINOR_RE = re.compile(r"^\s*v?(\d+)\.(\d+)", re.IGNORECASE)
_REF_RE = re.compile(r"^[A-Za-z0-9._/\-]+$")


@dataclass
class HotfixReport:
    ref: str
    updated: list[str]
    unchanged: list[str]
    backup_dir: Optional[Path]
    warnings: list[str]
    applied: bool
    remote_semver: Optional[str]
    installed_version: Optional[str]
    reds_changed: bool


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_cyberpunk_running() -> bool:
    """Return True if Cyberpunk2077.exe appears in the Windows process list."""
    if os.name != "nt":
        return False
    try:
        res = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq Cyberpunk2077.exe", "/FO", "CSV", "/NH"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        return any(
            line.strip().lower().startswith('"cyberpunk2077.exe"')
            for line in res.stdout.splitlines()
        )
    except Exception:
        return False


def parse_main_cpp_semver(source_bytes: bytes) -> Optional[str]:
    """Extract RED4EXT_V1_SEMVER(x, y, z) from plugin/src/Main.cpp as 'vx.y.z'."""
    text = source_bytes.decode("utf-8", errors="ignore")
    m = _SEMVER_RE.search(text)
    if not m:
        return None
    return f"v{m.group(1)}.{m.group(2)}.{m.group(3)}"


def parse_major_minor(ver: Optional[str]) -> Optional[tuple[int, int]]:
    """Parse leading major.minor integers from a version string."""
    if not ver:
        return None
    m = _MAJOR_MINOR_RE.match(ver)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def read_installed_nightlink_version(game_dir: Path) -> Optional[str]:
    """Read the installed NightLink version marker if present."""
    ver_file = game_dir / VERSION_TXT_REL_PATH
    if not ver_file.is_file():
        return None
    try:
        for line in ver_file.read_text(encoding="utf-8", errors="ignore").splitlines():
            stripped = line.strip()
            if stripped:
                return stripped
    except OSError:
        return None
    return None


def build_archive_url(repo: str, ref: str) -> str:
    """Build a GitHub archive zip URL for a branch, tag, or commit SHA."""
    cleaned = ref.strip().strip("/")
    if not cleaned or ".." in cleaned or not _REF_RE.fullmatch(cleaned):
        raise ValueError(f"Invalid GitHub ref: {ref!r}")
    encoded = urllib.parse.quote(cleaned, safe="/")
    return f"https://github.com/{repo}/archive/{encoded}.zip"


def _strip_archive_root(zip_entry_name: str) -> Optional[str]:
    """Strip the leading '<repo>-<ref>/' directory from a GitHub zip entry."""
    norm = zip_entry_name.replace("\\", "/")
    parts = norm.split("/", 1)
    if len(parts) < 2 or not parts[1]:
        return None
    return parts[1]


def _is_safe_lua_relpath(rel_subpath: str) -> bool:
    """Validate a relative path under the NightLink CET Lua directory."""
    if not rel_subpath or rel_subpath.startswith("/") or rel_subpath.startswith("\\"):
        return False
    if not rel_subpath.lower().endswith(".lua"):
        return False
    if ":" in rel_subpath:
        return False
    parts = rel_subpath.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return False
    return True


def inspect_archive_compatibility(
    zip_bytes: bytes,
    game_dir: Path,
    installed_version_hint: Optional[str] = None,
) -> tuple[Optional[str], Optional[str], bool, list[str]]:
    """Inspect a GitHub repo archive against the installed DLL and Redscript."""
    remote_main: Optional[bytes] = None
    remote_reds: Optional[bytes] = None

    with zipfile.ZipFile(io.BytesIO(zip_bytes), "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            rel = _strip_archive_root(info.filename)
            if rel == ARCHIVE_MAIN_CPP_PATH:
                remote_main = zf.read(info)
            elif rel == ARCHIVE_REDS_PATH:
                remote_reds = zf.read(info)

    remote_semver = parse_main_cpp_semver(remote_main) if remote_main is not None else None
    installed_version = read_installed_nightlink_version(game_dir) or installed_version_hint
    reds_changed = False
    warnings: list[str] = []

    dll_path = game_dir / DLL_REL_PATH
    if not dll_path.is_file():
        warnings.append(
            "NightLink.dll is not installed yet — close Cyberpunk 2077 and run a full install first."
        )

    if remote_reds is not None:
        local_reds = game_dir / REDS_REL_PATH
        if not local_reds.is_file():
            reds_changed = True
            warnings.append(
                "NightLink.reds is missing locally — close Cyberpunk 2077 and run a full update to install it."
            )
        else:
            try:
                local_hash = _sha256_bytes(local_reds.read_bytes())
                remote_hash = _sha256_bytes(remote_reds)
                if local_hash != remote_hash:
                    reds_changed = True
                    warnings.append(
                        "NightLink.reds changed in this ref — Redscript only recompiles on game launch. "
                        "Close Cyberpunk 2077 and run a full update if Lua calls new Redscript hooks."
                    )
            except OSError as exc:
                reds_changed = True
                warnings.append(f"Could not read local NightLink.reds for comparison: {exc}")

    remote_mm = parse_major_minor(remote_semver)
    installed_mm = parse_major_minor(installed_version)
    if remote_mm is not None and installed_mm is not None and remote_mm != installed_mm:
        warnings.append(
            f"Native plugin version mismatch (installed {installed_version} vs archive {remote_semver}) — "
            "close Cyberpunk 2077 and run a full update so NightLink.dll matches Lua."
        )

    return remote_semver, installed_version, reds_changed, warnings


def apply_lua_from_archive_bytes(
    zip_bytes: bytes,
    game_dir: Path,
    backup_root: Path,
    ref: str,
    log_fn: Callable[[str], None],
    *,
    force: bool = False,
    confirm_on_warning: Optional[Callable[[list[str]], bool]] = None,
    installed_version_hint: Optional[str] = None,
) -> HotfixReport:
    """Apply only CET *.lua files from a GitHub archive zip into game_dir."""
    remote_semver, installed_version, reds_changed, warnings = inspect_archive_compatibility(
        zip_bytes, game_dir, installed_version_hint=installed_version_hint
    )

    lua_files: dict[str, bytes] = {}
    with zipfile.ZipFile(io.BytesIO(zip_bytes), "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            rel = _strip_archive_root(info.filename)
            if not rel or not rel.startswith(ARCHIVE_LUA_PREFIX):
                continue
            subpath = rel[len(ARCHIVE_LUA_PREFIX):]
            if not _is_safe_lua_relpath(subpath):
                continue
            lua_files[subpath] = zf.read(info)

    if not lua_files:
        raise ValueError(f"No NightLink Lua scripts found in archive for ref '{ref}'.")

    if warnings and not force:
        for warn in warnings:
            log_fn(f"[WARN] {warn}")
        if confirm_on_warning is None or not confirm_on_warning(warnings):
            log_fn(
                "[CANCELLED] Hotfix Lua aborted due to native/Redscript mismatch "
                "(use --force or confirm to override)."
            )
            return HotfixReport(
                ref=ref,
                updated=[],
                unchanged=[],
                backup_dir=None,
                warnings=warnings,
                applied=False,
                remote_semver=remote_semver,
                installed_version=installed_version,
                reds_changed=reds_changed,
            )

    lua_dir = game_dir / LUA_REL_DIR
    lua_dir.mkdir(parents=True, exist_ok=True)
    updated: list[str] = []
    unchanged: list[str] = []
    backup_dir: Optional[Path] = None
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")

    for subpath in sorted(lua_files):
        data = lua_files[subpath]
        dst = lua_dir / Path(subpath)
        dst_resolved = dst.resolve()
        if lua_dir.resolve() not in dst_resolved.parents:
            continue

        if dst.is_file():
            try:
                if _sha256_bytes(dst.read_bytes()) == _sha256_bytes(data):
                    unchanged.append(subpath)
                    continue
            except OSError:
                pass
            if backup_dir is None:
                backup_dir = backup_root / f"lua_hotfix_{ts}"
            bak = backup_dir / LUA_REL_DIR / Path(subpath)
            bak.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(dst, bak)

        dst.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = dst.with_name(dst.name + ".nl_tmp")
        try:
            tmp_path.write_bytes(data)
            os.replace(tmp_path, dst)
        except Exception:
            if tmp_path.exists():
                try:
                    tmp_path.unlink()
                except OSError:
                    pass
            raise

        updated.append(subpath)
        log_fn(f"  [LUA] Updated {subpath}")

    if updated:
        log_fn(
            f"[OK] Hotfixed {len(updated)} Lua file(s) from '{ref}' "
            f"({len(unchanged)} unchanged). In Cyberpunk 2077, open the CET overlay "
            "and click 'Reload All Mods'!"
        )
    else:
        log_fn(f"[OK] All {len(unchanged)} Lua file(s) already match '{ref}'. No reload needed.")

    return HotfixReport(
        ref=ref,
        updated=updated,
        unchanged=unchanged,
        backup_dir=backup_dir,
        warnings=warnings,
        applied=True,
        remote_semver=remote_semver,
        installed_version=installed_version,
        reds_changed=reds_changed,
    )


def download_repo_archive(repo: str, ref: str, user_agent: str, timeout: int = 30) -> bytes:
    """Download a repository snapshot zip from GitHub without hitting the REST API."""
    url = build_archive_url(repo, ref)
    req = urllib.request.Request(url, headers={"User-Agent": user_agent})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def hotfix_lua_from_github(
    game_dir: Path,
    repo: str,
    ref: str,
    backup_root: Path,
    user_agent: str,
    log_fn: Callable[[str], None],
    *,
    force: bool = False,
    confirm_on_warning: Optional[Callable[[list[str]], bool]] = None,
    installed_version_hint: Optional[str] = None,
) -> HotfixReport:
    """Fetch a GitHub repo archive for ref and hotfix only NightLink's CET Lua files."""
    log_fn(f"Fetching NightLink Lua scripts from {repo}@{ref}...")
    zip_bytes = download_repo_archive(repo, ref, user_agent)
    return apply_lua_from_archive_bytes(
        zip_bytes,
        game_dir,
        backup_root,
        ref,
        log_fn,
        force=force,
        confirm_on_warning=confirm_on_warning,
        installed_version_hint=installed_version_hint,
    )
