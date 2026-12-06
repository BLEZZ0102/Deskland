"""Protect redistribution contents and non-destructive wallpaper restoration."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

spec = importlib.util.spec_from_file_location("fieldscape", Path(__file__).parents[1] / "fieldscape.py")
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)


class PackageTests(unittest.TestCase):
    def test_package_preserves_theme_sources_and_licensing(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = host.package(Path(tmp) / "wallpaper.zip")
            with zipfile.ZipFile(archive) as package:
                for page in ("flat.html", "meadow.html", "beach-palms.js", "meadow-boy.js",
                             "meadow-cat.js", "share.js"):
                    self.assertEqual(package.read("contents/scene/" + page),
                                     (host.ROOT / "prototype" / page).read_bytes())
                for notice in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md", "TRADEMARKS.md"):
                    self.assertEqual(package.read(notice), (host.ROOT / notice).read_bytes())
                self.assertEqual(json.loads(package.read("metadata.json"))["KPlugin"]["Id"], host.PLUGIN)
                self.assertFalse(any(".." in Path(p).parts for p in package.namelist()))
                self.assertFalse(any(p.endswith("settings.json") or "/.git/" in p for p in package.namelist()))

    def test_reactivation_keeps_original_backup(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(host, "STATE", Path(tmp)):
            current = [{"id": 1, "screen": 0, "plugin": "org.kde.image"}]
            with patch.object(host, "status", return_value=current), patch.object(host, "plasma"):
                host.activate(0, "beach")
            current[0]["plugin"] = host.PLUGIN
            with patch.object(host, "status", return_value=current), patch.object(host, "plasma"):
                host.activate(0, "meadow")
            saved = json.loads((Path(tmp) / "previous-wallpapers.json").read_text())
            self.assertEqual(saved[0]["plugin"], "org.kde.image")
            self.assertEqual(len(saved), 1)

    def test_missing_screen_does_not_write_backup(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(host, "STATE", Path(tmp)):
            with patch.object(host, "status", return_value=[]), self.assertRaises(SystemExit):
                host.activate(42, "beach")
            self.assertFalse((Path(tmp) / "previous-wallpapers.json").exists())


if __name__ == "__main__":
    unittest.main()
