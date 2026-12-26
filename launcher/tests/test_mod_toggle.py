#!/usr/bin/env python3
"""Unit tests for launcher/mod_toggle.py and toggle CLI flags."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LAUNCHER_DIR = Path(__file__).resolve().parent.parent
if str(LAUNCHER_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCHER_DIR))

import mod_toggle  # noqa: E402


def _seed_modded_game(root: Path) -> Path:
    files = {
        "bin/x64/Cyberpunk2077.exe": b"exe",
        "bin/x64/winmm.dll": b"red4ext-loader",
        "bin/x64/version.dll": b"cet-loader",
        "red4ext/plugins/NightLink/NightLink.dll": b"nl-dll",
        "red4ext/plugins/Codeware/Codeware.dll": b"codeware-dll",
        "r6/scripts/NightLink/NightLink.reds": b"nl-reds",
        "r6/scripts/OtherMod/Other.reds": b"other-reds",
        "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/init.lua": b"-- nl init",
        "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/nightlink_config.json": b'{"ip":"10.0.0.1"}',
        "bin/x64/plugins/cyber_engine_tweaks/mods/OtherMod/init.lua": b"-- other init",
    }
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(content)
    return root


class TestModToggle(unittest.TestCase):
    def test_disable_and_enable_nightlink_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gd = _seed_modded_game(Path(tmp) / "cp2077")
            self.assertEqual(mod_toggle.get_toggle_status(gd).mode, "enabled")

            res = mod_toggle.disable_mods(gd, "nightlink", lambda _m: None)
            self.assertEqual(res.action, "disabled")
            self.assertEqual(res.mode, "nightlink")
            self.assertFalse((gd / "red4ext/plugins/NightLink").exists())
            self.assertFalse((gd / "r6/scripts/NightLink").exists())
            self.assertFalse((gd / "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink").exists())
            # Loaders and other mods remain active
            self.assertTrue((gd / "bin/x64/winmm.dll").exists())
            self.assertTrue((gd / "bin/x64/version.dll").exists())
            self.assertTrue((gd / "r6/scripts/OtherMod/Other.reds").exists())
            self.assertTrue((gd / "red4ext/plugins/Codeware/Codeware.dll").exists())

            st = mod_toggle.get_toggle_status(gd)
            self.assertEqual(st.mode, "nightlink")
            self.assertEqual(len(st.disabled_paths), 3)

            en = mod_toggle.enable_mods(gd, lambda _m: None)
            self.assertEqual(en.action, "enabled")
            self.assertEqual(en.mode, "enabled")
            self.assertEqual(
                (gd / "bin/x64/plugins/cyber_engine_tweaks/mods/NightLink/nightlink_config.json").read_bytes(),
                b'{"ip":"10.0.0.1"}',
            )
            self.assertFalse((gd / mod_toggle.DISABLE_ROOT_NAME).exists())

    def test_disable_all_vanilla_and_restore(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gd = _seed_modded_game(Path(tmp) / "cp2077")
            res = mod_toggle.disable_mods(gd, "all", lambda _m: None)
            self.assertEqual(res.action, "disabled")
            self.assertEqual(res.mode, "all")
            self.assertFalse((gd / "bin/x64/winmm.dll").exists())
            self.assertFalse((gd / "bin/x64/version.dll").exists())
            self.assertFalse((gd / "r6/scripts").exists())
            self.assertFalse((gd / "red4ext/plugins/NightLink").exists())

            en = mod_toggle.enable_mods(gd, lambda _m: None)
            self.assertEqual(en.action, "enabled")
            self.assertEqual(en.mode, "enabled")
            self.assertEqual((gd / "bin/x64/winmm.dll").read_bytes(), b"red4ext-loader")
            self.assertEqual((gd / "bin/x64/version.dll").read_bytes(), b"cet-loader")
            self.assertEqual((gd / "r6/scripts/NightLink/NightLink.reds").read_bytes(), b"nl-reds")
            self.assertEqual((gd / "r6/scripts/OtherMod/Other.reds").read_bytes(), b"other-reds")
            self.assertFalse((gd / mod_toggle.DISABLE_ROOT_NAME).exists())

    def test_upgrade_from_nightlink_disabled_to_vanilla_then_restore(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gd = _seed_modded_game(Path(tmp) / "cp2077")
            mod_toggle.disable_mods(gd, "nightlink", lambda _m: None)
            res = mod_toggle.disable_mods(gd, "all", lambda _m: None)
            self.assertEqual(res.mode, "all")
            self.assertFalse((gd / "bin/x64/winmm.dll").exists())
            self.assertFalse((gd / "r6/scripts").exists())

            en = mod_toggle.enable_mods(gd, lambda _m: None)
            self.assertEqual(en.mode, "enabled")
            self.assertTrue((gd / "r6/scripts/NightLink/NightLink.reds").exists())
            self.assertTrue((gd / "r6/scripts/OtherMod/Other.reds").exists())
            self.assertTrue((gd / "red4ext/plugins/NightLink/NightLink.dll").exists())

    def test_restore_does_not_overwrite_existing_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gd = _seed_modded_game(Path(tmp) / "cp2077")
            mod_toggle.disable_mods(gd, "nightlink", lambda _m: None)
            # Simulate user manually reinstalling a newer DLL while stashed
            conflict = gd / "red4ext/plugins/NightLink/NightLink.dll"
            conflict.parent.mkdir(parents=True, exist_ok=True)
            conflict.write_bytes(b"new-manual-dll")

            logs: list[str] = []
            en = mod_toggle.enable_mods(gd, logs.append)
            self.assertEqual(conflict.read_bytes(), b"new-manual-dll")
            self.assertEqual(en.mode, "nightlink")
            self.assertEqual(en.skipped, ["red4ext/plugins/NightLink"])
            self.assertTrue(any("overwriting" in w for w in en.warnings))

    def test_cli_disable_enable_roundtrip(self) -> None:
        launcher_py = LAUNCHER_DIR / "nightlink_launcher.py"
        with tempfile.TemporaryDirectory() as tmp:
            gd = _seed_modded_game(Path(tmp) / "cp2077")
            r_dis = subprocess.run(
                [sys.executable, str(launcher_py), "--disable-mods", "all", "--game-dir", str(gd)],
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            )
            self.assertEqual(r_dis.returncode, 0, msg=r_dis.stdout + r_dis.stderr)
            self.assertFalse((gd / "bin/x64/winmm.dll").exists())

            r_en = subprocess.run(
                [sys.executable, str(launcher_py), "--enable-mods", "--game-dir", str(gd)],
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            )
            self.assertEqual(r_en.returncode, 0, msg=r_en.stdout + r_en.stderr)
            self.assertTrue((gd / "bin/x64/winmm.dll").exists())
            self.assertTrue((gd / "r6/scripts/NightLink/NightLink.reds").exists())


if __name__ == "__main__":
    unittest.main()
