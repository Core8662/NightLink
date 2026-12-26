#!/usr/bin/env python3
"""Reversible mod disable/enable manager for NightLink Co-op.

Allows players to disable either NightLink only or all CP2077 mod loaders
(RED4ext, CET, and redscript scripts) for a normal/vanilla playthrough, then
re-enable everything cleanly without deleting configs or mod files.

Pure Python 3 stdlib module designed to stay decoupled from nightlink_launcher.py.
"""

from __future__ import annotations

import json
import os
import shutil
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

DISABLE_ROOT_NAME = ".nightlink_disabled"
MANIFEST_NAME = "manifest.json"

NIGHTLINK_PATHS: tuple[str, ...] = (
    "red4ext/plugins/NightLink",
    "r6/scripts/NightLink",
    "r6/tweaks/NightLink",
    "archive/pc/mod/nightlink_v_puppet.archive",
    "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink",
)

VANILLA_TARGETS: tuple[str, ...] = (
    "bin/x64/winmm.dll",    # RED4ext loader (disables RED4ext + plugins)
    "bin/x64/version.dll",  # CET loader (disables CET + Lua mods)
    "red4ext/plugins/NightLink",
    "r6/tweaks/NightLink",
    "archive/pc/mod/nightlink_v_puppet.archive",
    "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink",
    "r6/scripts",           # Redscript source folder (includes r6/scripts/NightLink)
)


@dataclass
class ToggleStatus:
    mode: str  # "enabled", "nightlink", or "all"
    disabled_paths: list[str]
    stash_dir: Path


@dataclass
class ToggleResult:
    action: str  # "disabled", "enabled", or "noop"
    mode: str
    moved: list[str]
    skipped: list[str]
    warnings: list[str]


def _stash_root(game_dir: Path) -> Path:
    return game_dir / DISABLE_ROOT_NAME


def _manifest_path(game_dir: Path) -> Path:
    return _stash_root(game_dir) / MANIFEST_NAME


def _is_safe_relpath(rel: str) -> bool:
    if not rel or rel.startswith("/") or rel.startswith("\\") or ":" in rel:
        return False
    norm = rel.replace("\\", "/")
    parts = norm.split("/")
    return not any(p in ("", ".", "..") for p in parts)


def _load_manifest(game_dir: Path) -> dict:
    mpath = _manifest_path(game_dir)
    if not mpath.is_file():
        return {"mode": "enabled", "entries": []}
    try:
        data = json.loads(mpath.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return {"mode": "enabled", "entries": []}
        entries = data.get("entries")
        if not isinstance(entries, list):
            entries = []
        valid_entries: list[dict] = []
        for e in entries:
            if not isinstance(e, dict):
                continue
            rel = e.get("rel")
            stashed = e.get("stashed") or rel
            if isinstance(rel, str) and isinstance(stashed, str) and _is_safe_relpath(rel) and _is_safe_relpath(stashed):
                valid_entries.append({"rel": rel, "stashed": stashed})
        mode = str(data.get("mode") or "enabled")
        if mode not in ("enabled", "nightlink", "all") or not valid_entries:
            mode = "enabled" if not valid_entries else "nightlink"
        return {"mode": mode, "entries": valid_entries}
    except Exception:
        return {"mode": "enabled", "entries": []}


def _save_manifest(game_dir: Path, manifest: dict) -> None:
    sroot = _stash_root(game_dir)
    mpath = _manifest_path(game_dir)
    entries = manifest.get("entries") or []
    if not entries:
        if mpath.exists():
            mpath.unlink()
        _prune_empty_dirs(sroot)
        return
    sroot.mkdir(parents=True, exist_ok=True)
    tmp = mpath.with_name(mpath.name + ".nl_tmp")
    tmp.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    os.replace(tmp, mpath)


def _prune_empty_dirs(root: Path) -> None:
    if not root.exists():
        return
    for dirpath, _dirnames, _filenames in os.walk(root, topdown=False):
        p = Path(dirpath)
        try:
            if not any(p.iterdir()):
                p.rmdir()
        except OSError:
            pass


def get_toggle_status(game_dir: Path) -> ToggleStatus:
    """Inspect whether NightLink or all mods are currently disabled."""
    manifest = _load_manifest(game_dir)
    entries = manifest.get("entries") or []
    paths = [e["rel"] for e in entries]
    mode = manifest.get("mode", "enabled") if paths else "enabled"
    return ToggleStatus(mode=mode, disabled_paths=paths, stash_dir=_stash_root(game_dir))


def disable_mods(
    game_dir: Path,
    mode: str,
    log_fn: Callable[[str], None],
) -> ToggleResult:
    """Disable NightLink only (mode='nightlink') or all mod loaders (mode='all')."""
    if mode not in ("nightlink", "all"):
        raise ValueError(f"Unsupported disable mode: {mode!r} (expected 'nightlink' or 'all')")

    targets = NIGHTLINK_PATHS if mode == "nightlink" else VANILLA_TARGETS
    bucket = "nightlink" if mode == "nightlink" else "vanilla"
    sroot = _stash_root(game_dir)
    manifest = _load_manifest(game_dir)
    entries: list[dict] = list(manifest.get("entries") or [])
    existing_rels = {e["rel"] for e in entries}

    moved: list[str] = []
    skipped: list[str] = []
    warnings: list[str] = []

    for rel in targets:
        if rel in existing_rels:
            skipped.append(rel)
            continue
        src = game_dir / Path(rel)
        if not src.exists():
            skipped.append(rel)
            continue
        stashed_rel = f"{bucket}/{rel}"
        dst = sroot / Path(stashed_rel)
        if dst.exists():
            msg = f"Stash target already exists, skipping: {rel}"
            warnings.append(msg)
            log_fn(f"[WARN] {msg}")
            skipped.append(rel)
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(src), str(dst))
        entries.append({"rel": rel, "stashed": stashed_rel})
        existing_rels.add(rel)
        moved.append(rel)
        log_fn(f"  [DISABLED] {rel}")

    if not moved and not entries:
        log_fn("[INFO] No matching mod files found to disable.")
        return ToggleResult(action="noop", mode="enabled", moved=[], skipped=skipped, warnings=warnings)

    new_mode = "all" if (mode == "all" or manifest.get("mode") == "all") else "nightlink"
    _save_manifest(game_dir, {"mode": new_mode, "entries": entries})

    if moved:
        label = "All mods (Vanilla Mode)" if new_mode == "all" else "NightLink"
        log_fn(f"[OK] Disabled {label} ({len(moved)} item(s) moved to {DISABLE_ROOT_NAME}/).")
        return ToggleResult(action="disabled", mode=new_mode, moved=moved, skipped=skipped, warnings=warnings)

    log_fn(f"[INFO] Already disabled ({new_mode} mode).")
    return ToggleResult(action="noop", mode=new_mode, moved=[], skipped=skipped, warnings=warnings)


def enable_mods(
    game_dir: Path,
    log_fn: Callable[[str], None],
) -> ToggleResult:
    """Restore all previously disabled mod files and loaders from the stash."""
    sroot = _stash_root(game_dir)
    manifest = _load_manifest(game_dir)
    entries: list[dict] = list(manifest.get("entries") or [])

    if not entries:
        log_fn("[INFO] Mods are already enabled (nothing in disable stash).")
        return ToggleResult(action="noop", mode="enabled", moved=[], skipped=[], warnings=[])

    # Restore in reverse order so nested paths (e.g. r6/scripts/NightLink) come
    # back cleanly after parent folders (e.g. r6/scripts).
    remaining: list[dict] = []
    moved: list[str] = []
    skipped: list[str] = []
    warnings: list[str] = []

    for entry in reversed(entries):
        rel = entry["rel"]
        stashed_rel = entry.get("stashed") or rel
        src = sroot / Path(stashed_rel)
        dst = game_dir / Path(rel)

        if not src.exists():
            msg = f"Stashed item missing, removing from manifest: {rel}"
            warnings.append(msg)
            log_fn(f"[WARN] {msg}")
            skipped.append(rel)
            continue

        if dst.exists():
            msg = f"Target already exists, left stashed to avoid overwriting: {rel}"
            warnings.append(msg)
            log_fn(f"[WARN] {msg}")
            remaining.append(entry)
            skipped.append(rel)
            continue

        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(src), str(dst))
        moved.append(rel)
        log_fn(f"  [ENABLED] {rel}")

    remaining.reverse()
    new_mode = manifest.get("mode", "nightlink") if remaining else "enabled"
    _save_manifest(game_dir, {"mode": new_mode, "entries": remaining})

    if moved:
        log_fn(f"[OK] Re-enabled {len(moved)} item(s). Ready for modded co-op!")
        return ToggleResult(action="enabled", mode=new_mode, moved=moved, skipped=skipped, warnings=warnings)

    return ToggleResult(action="noop", mode=new_mode, moved=[], skipped=skipped, warnings=warnings)
