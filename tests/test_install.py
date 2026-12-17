import plistlib
from pathlib import Path
import tempfile
import unittest

from ios.stage import IOS, SOURCES, stage


class Install(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name) / "Windows data"
        self.home.mkdir()
        self.key = bytes(range(32))
        (self.home / "usb.key").write_bytes(self.key)

    def test_xcode_and_xtool_share_identity_and_key(self):
        mac = self.home / "Xcode"
        wsl = self.home / "Ubuntu"
        stage(self.home, mac, xcode=True)
        bundle = (self.home / "bundle-id.txt").read_text().strip()
        self.assertTrue(bundle.startswith("app.mycam.usb.p"))
        stage(self.home, wsl, xcode=False)
        project = (mac / "MyCamUSB.xcodeproj/project.pbxproj").read_text()
        self.assertEqual(project.count("PRODUCT_BUNDLE_IDENTIFIER = " + bundle + ";"), 2)
        self.assertIn("bundleID: " + bundle, (wsl / "xtool.yml").read_text())
        self.assertNotIn(self.key.hex(), project)
        self.assertTrue((mac / "Assets.xcassets/AppIcon.appiconset/AppIcon.png").is_file())
        for folder in mac, wsl:
            self.assertIn(self.key.hex(), (folder / SOURCES / "Pairing.swift").read_text())
            info = plistlib.loads((folder / "Info.plist").read_bytes())
            for permission in ("Camera", "Microphone", "PhotoLibraryAdd"):
                self.assertTrue(info["NS" + permission + "UsageDescription"])
            self.assertNotIn("NSPhotoLibraryUsageDescription", info)
            self.assertTrue((folder / SOURCES / "LocalCapture.swift").is_file())
            for swift in (folder / SOURCES).glob("*.swift"):
                self.assertIn(swift.name + " in Sources", project)

    def test_preserves_existing_install(self):
        (self.home / "bundle-id.txt").write_text("net.example.mycam\n")
        for _ in range(2):
            stage(self.home, self.home / "Xcode", xcode=True)
        self.assertEqual((self.home / "bundle-id.txt").read_text().strip(), "net.example.mycam")
        self.assertEqual((self.home / "usb.key").read_bytes(), self.key)

    def test_bad_input_cannot_be_exported(self):
        with self.assertRaises(ValueError):
            stage(self.home, IOS, xcode=True)
        (self.home / "usb.key").write_bytes(b"short")
        with self.assertRaises(ValueError):
            stage(self.home, self.home / "Xcode", xcode=True)
        (self.home / "usb.key").write_bytes(self.key)
        (self.home / "bundle-id.txt").write_text("invalid id;\n")
        with self.assertRaises(ValueError):
            stage(self.home, self.home / "Xcode", xcode=True)
        self.assertFalse((self.home / "Xcode").exists())
