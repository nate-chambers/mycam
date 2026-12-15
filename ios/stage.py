"""Prepare a private iOS build outside the checkout for Xcode or xtool."""
import argparse
from pathlib import Path
import re
import shutil
import uuid

IOS = Path(__file__).resolve().parent
SOURCES = Path("Sources/MyCamUSB")
PLACEHOLDER = "com.example.MyCamUSB"


def stage(home, target, xcode):
    key = (home / "usb.key").read_bytes()
    if len(key) != 32:
        raise ValueError("Expected a 32-byte MyCam USB key. Check your Windows install.")
    if target.resolve().is_relative_to(IOS.parent):
        raise ValueError("Choose a private build directory outside the source checkout.")

    # Never derive a public bundle identifier from the pairing secret.
    identity = home / "bundle-id.txt"
    if not identity.exists():
        with identity.open("x", encoding="ascii") as file:
            file.write("app.mycam.usb.p" + uuid.uuid4().hex + "\n")
    bundle = identity.read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle):
        raise ValueError("Check the bundle identifier in bundle-id.txt.")

    sources = target / SOURCES
    sources.mkdir(parents=True, exist_ok=True)
    for source in (IOS / SOURCES).glob("*.swift"):
        if source.name != "Pairing.swift":
            shutil.copyfile(source, sources / source.name)
    (sources / "Pairing.swift").write_text(
        'enum Pairing { static let key = "' + key.hex() + '" }\n', encoding="ascii"
    )
    shutil.copyfile(IOS / "Info.plist", target / "Info.plist")
    if xcode:
        project = target / "MyCamUSB.xcodeproj"
        project.mkdir(exist_ok=True)
        template = (IOS / "project.pbxproj").read_text(encoding="utf-8")
        (project / "project.pbxproj").write_text(template.replace(PLACEHOLDER, bundle), encoding="utf-8")
        shutil.copytree(IOS / "Assets.xcassets", target / "Assets.xcassets", dirs_exist_ok=True)
    else:
        shutil.copyfile(IOS / "Package.swift", target / "Package.swift")
        shutil.copyfile(IOS.parent / "web/icon.png", target / "Icon.png")
        template = (IOS / "xtool.yml").read_text(encoding="utf-8")
        (target / "xtool.yml").write_text(template.replace(PLACEHOLDER, bundle), encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("home", type=Path, help="MyCam data directory on the PC")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--xcode", action="store_true")
    mode.add_argument("--xtool", type=Path, metavar="BUILD_DIR")
    args = parser.parse_args()
    stage(args.home, args.home / "Xcode" if args.xcode else args.xtool, args.xcode)
