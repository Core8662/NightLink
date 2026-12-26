#!/usr/bin/env python3
"""Unit tests for launcher/lua_hotfix.py and nightlink_launcher.py CLI."""

from __future__ import annotations

import io
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

LAUNCHER_DIR = Path(__file__).resolve().parent.parent
if str(LAUNCHER_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCHER_DIR))

import lua_hotfix  # noqa: E402


def _make_archive(entries: dict[str, bytes], root: str = "NightLink-main") -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for rel_path, content in entries.items():
            zf.writestr(f"{root}/{rel_path}", content)
    return buf.getvalue()


def _seed_game_dir(
    root: Path,
    *,
    version_txt: str = "v1.1.0",
    reds_bytes: bytes = b"// NightLink.reds v1\n",
    dll_bytes: bytes = b"MZfake",
    lua_files: dict[str, bytes] | None = None,
) -> Path:
    exe_path = root / "bin" / "x64" / "Cyberpunk2077.exe"
    exe_path.parent.mkdir(parents=True, exist_ok=True)
    exe_path.write_bytes(b"MZexe")

    dll_path = root / lua_hotfix.DLL_REL_PATH
    dll_path.parent.mkdir(parents=True, exist_ok=True)
    dll_path.write_bytes(dll_bytes)

    if version_txt:
        (root / lua_hotfix.VERSION_TXT_REL_PATH).write_text(version_txt + "\n", encoding="utf-8")

    reds_path = root / lua_hotfix.REDS_REL_PATH
    reds_path.parent.mkdir(parents=True, exist_ok=True)
    reds_path.write_bytes(reds_bytes)

    lua_dir = root / lua_hotfix.LUA_REL_DIR
    lua_dir.mkdir(parents=True, exist_ok=True)
    for name, content in (lua_files or {}).items():
        target = lua_dir / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)

    return root


class TestLuaHotfix(unittest.TestCase):
    def test_parse_main_cpp_semver(self) -> None:
        self.assertEqual(
            lua_hotfix.parse_main_cpp_semver(b"aInfo->version = RED4EXT_V1_SEMVER(1, 2, 0);"),
            "v1.2.0",
        )
        self.assertEqual(
            lua_hotfix.parse_main_cpp_semver(b"RED4EXT_V1_SEMVER( 1 ,  3 , 14 )"),
            "v1.3.14",
        )
        self.assertIsNone(lua_hotfix.parse_main_cpp_semver(b"no semver here"))

    def test_build_archive_url_valid_and_invalid(self) -> None:
        self.assertEqual(
            lua_hotfix.build_archive_url("Core8662/NightLink", "main"),
            "https://github.com/Core8662/NightLink/archive/main.zip",
        )
        self.assertEqual(
            lua_hotfix.build_archive_url("Core8662/NightLink", "v1.2.0"),
            "https://github.com/Core8662/NightLink/archive/v1.2.0.zip",
        )
        self.assertEqual(
            lua_hotfix.build_archive_url("Core8662/NightLink", " /fix/hud-align/ "),
            "https://github.com/Core8662/NightLink/archive/fix/hud-align.zip",
        )
        for bad in ("", "   ", "../main", "a..b", "feat branch", "main?foo=bar", "main#x"):
            with self.assertRaises(ValueError, msg=f"Expected ValueError for {bad!r}"):
                lua_hotfix.build_archive_url("Core8662/NightLink", bad)

    def test_apply_lua_happy_path_backups_and_preserves_other_files(self) -> None:
        reds_bytes = b"// same redscript\n"
        main_cpp = b"aInfo->version = RED4EXT_V1_SEMVER(1, 1, 0);"
        with tempfile.TemporaryDirectory() as tmp:
            game_dir = _seed_game_dir(
                Path(tmp) / "game",
                version_txt="v1.1.0",
                reds_bytes=reds_bytes,
                dll_bytes=b"original-dll",
                lua_files={
                    "init.lua": b"-- old init\n",
                    "hud.lua": b"-- same hud\n",
                    "nightlink_config.json": b'{"ip":"10.0.0.1"}',
                },
            )
            backup_root = Path(tmp) / "backups"
            archive = _make_archive(
                {
                    "plugin/src/Main.cpp": main_cpp,
                    lua_hotfix.ARCHIVE_REDS_PATH: reds_bytes,
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "init.lua": b"-- new init\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "hud.lua": b"-- same hud\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "new_mod.lua": b"-- brand new\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "nightlink_config.json": b'{"ip":"EVIL"}',
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "notes.txt": b"ignore me",
                    "mod/red4ext/plugins/NightLink/NightLink.dll": b"new-dll",
                }
            )
            logs: list[str] = []
            report = lua_hotfix.apply_lua_from_archive_bytes(
                archive, game_dir, backup_root, "main", logs.append
            )

            self.assertTrue(report.applied)
            self.assertEqual(report.updated, ["init.lua", "new_mod.lua"])
            self.assertEqual(report.unchanged, ["hud.lua"])
            self.assertEqual(report.warnings, [])
            self.assertEqual(report.remote_semver, "v1.1.0")
            self.assertEqual(report.installed_version, "v1.1.0")
            self.assertFalse(report.reds_changed)

            lua_dir = game_dir / lua_hotfix.LUA_REL_DIR
            self.assertEqual((lua_dir / "init.lua").read_bytes(), b"-- new init\n")
            self.assertEqual((lua_dir / "new_mod.lua").read_bytes(), b"-- brand new\n")
            self.assertEqual((lua_dir / "hud.lua").read_bytes(), b"-- same hud\n")
            self.assertEqual(
                (lua_dir / "nightlink_config.json").read_bytes(), b'{"ip":"10.0.0.1"}'
            )
            self.assertFalse((lua_dir / "notes.txt").exists())
            self.assertEqual((game_dir / lua_hotfix.DLL_REL_PATH).read_bytes(), b"original-dll")
            self.assertEqual((game_dir / lua_hotfix.REDS_REL_PATH).read_bytes(), reds_bytes)
            self.assertEqual(list(lua_dir.rglob("*.nl_tmp")), [])

            self.assertIsNotNone(report.backup_dir)
            assert report.backup_dir is not None
            self.assertEqual(
                (report.backup_dir / lua_hotfix.LUA_REL_DIR / "init.lua").read_bytes(),
                b"-- old init\n",
            )
            self.assertFalse((report.backup_dir / lua_hotfix.LUA_REL_DIR / "hud.lua").exists())

    def test_compatibility_guard_reds_and_semver_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            game_dir = _seed_game_dir(
                Path(tmp) / "game",
                version_txt="v1.1.0",
                reds_bytes=b"// old reds\n",
                lua_files={"init.lua": b"-- v1.1\n"},
            )
            backup_root = Path(tmp) / "backups"
            archive = _make_archive(
                {
                    "plugin/src/Main.cpp": b"RED4EXT_V1_SEMVER(1, 2, 0)",
                    lua_hotfix.ARCHIVE_REDS_PATH: b"// new reds\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "init.lua": b"-- v1.2\n",
                }
            )
            lua_init = game_dir / lua_hotfix.LUA_REL_DIR / "init.lua"

            # Blocked without confirm callback
            logs: list[str] = []
            r1 = lua_hotfix.apply_lua_from_archive_bytes(
                archive, game_dir, backup_root, "main", logs.append
            )
            self.assertFalse(r1.applied)
            self.assertTrue(r1.reds_changed)
            self.assertEqual(len(r1.warnings), 2)
            self.assertEqual(lua_init.read_bytes(), b"-- v1.1\n")

            # Blocked when confirm returns False
            seen: list[list[str]] = []
            r2 = lua_hotfix.apply_lua_from_archive_bytes(
                archive,
                game_dir,
                backup_root,
                "main",
                logs.append,
                confirm_on_warning=lambda w: (seen.append(w) or False),
            )
            self.assertFalse(r2.applied)
            self.assertEqual(len(seen), 1)
            self.assertEqual(lua_init.read_bytes(), b"-- v1.1\n")

            # Allowed when confirm returns True
            r3 = lua_hotfix.apply_lua_from_archive_bytes(
                archive,
                game_dir,
                backup_root,
                "main",
                logs.append,
                confirm_on_warning=lambda _w: True,
            )
            self.assertTrue(r3.applied)
            self.assertEqual(lua_init.read_bytes(), b"-- v1.2\n")

            # Reset and verify force=True bypasses confirmation
            lua_init.write_bytes(b"-- v1.1\n")
            r4 = lua_hotfix.apply_lua_from_archive_bytes(
                archive, game_dir, backup_root, "main", logs.append, force=True
            )
            self.assertTrue(r4.applied)
            self.assertEqual(lua_init.read_bytes(), b"-- v1.2\n")

    def test_path_traversal_entries_ignored(self) -> None:
        reds_bytes = b"// same\n"
        with tempfile.TemporaryDirectory() as tmp:
            game_dir = _seed_game_dir(Path(tmp) / "game", version_txt="v1.1.0", reds_bytes=reds_bytes)
            backup_root = Path(tmp) / "backups"
            archive = _make_archive(
                {
                    "plugin/src/Main.cpp": b"RED4EXT_V1_SEMVER(1, 1, 0)",
                    lua_hotfix.ARCHIVE_REDS_PATH: reds_bytes,
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "init.lua": b"-- safe\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "../../outside.lua": b"-- bad\n",
                    lua_hotfix.ARCHIVE_LUA_PREFIX + "../escape.lua": b"-- bad\n",
                }
            )
            report = lua_hotfix.apply_lua_from_archive_bytes(
                archive, game_dir, backup_root, "main", lambda _m: None
            )
            self.assertTrue(report.applied)
            self.assertEqual(report.updated, ["init.lua"])
            self.assertFalse((game_dir / "bin" / "x64" / "plugins" / "cyber_engine_tweaks" / "outside.lua").exists())
            self.assertFalse((game_dir / "bin" / "x64" / "plugins" / "cyber_engine_tweaks" / "mods" / "escape.lua").exists())

    def test_is_cyberpunk_running_windows_locales(self) -> None:
        cases = [
            ('"Cyberpunk2077.exe","12345","Console","1","4,123,456 K"\r\n', True),
            ('INFO: No tasks are running which match the specified criteria.\r\n', False),
            ('INFORMACIÓN: No hay tareas ejecutándose que coincidan con los criterios especificados.\r\n', False),
        ]
        for stdout, expected in cases:
            with (
                mock.patch.object(lua_hotfix.os, "name", "nt"),
                mock.patch.object(
                    lua_hotfix.subprocess,
                    "run",
                    return_value=subprocess.CompletedProcess(args=[], returncode=0, stdout=stdout),
                ),
            ):
                self.assertEqual(lua_hotfix.is_cyberpunk_running(), expected, msg=stdout)

    def test_launcher_cli_help_documents_hotfix_lua(self) -> None:
        launcher_py = LAUNCHER_DIR / "nightlink_launcher.py"
        res = subprocess.run(
            [sys.executable, str(launcher_py), "--help"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertIn("--hotfix-lua", res.stdout)
        self.assertIn("--ref", res.stdout)
        self.assertIn("--game-dir", res.stdout)
        self.assertIn("--force", res.stdout)


if __name__ == "__main__":
    unittest.main()
