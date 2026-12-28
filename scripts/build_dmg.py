"""Package a signed Mouseaim app as a drag-to-Applications disk image (dmgbuild 1.6.7)."""

import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

from dmgbuild import build_dmg


def package(app: Path, output: Path) -> None:
    app = app.resolve(strict=True)
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    name = info["CFBundleDisplayName"]
    version = info["CFBundleShortVersionString"]
    if name != "Mouseaim" or app.name != f"{name}.app" or info["CFBundleIconName"] != name:
        raise SystemExit("Expected a Mouseaim.app release with the Mouseaim icon.")
    icon = contents / "Resources" / (info["CFBundleIconFile"] + ".icns")
    if not icon.is_file():
        raise SystemExit(f"Missing volume icon: {icon}")
    subprocess.run(["bash", Path(__file__).with_name("verify_signing.sh"), app], check=True)
    archs = subprocess.check_output(["lipo", "-archs", contents / "MacOS" / info["CFBundleExecutable"]], text=True)
    chip = {"arm64": "Apple 芯片", "x86_64": "Intel"}.get(archs.strip(), "通用")
    minimum = info["LSMinimumSystemVersion"].removesuffix(".0")
    background = Path(__file__).resolve().parents[1] / "Design/Installer/Background.swift"
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"{name}-{version}.dmg"
    if target.exists() or target.is_symlink():
        raise SystemExit(f"File already exists: {target}")
    with tempfile.TemporaryDirectory(dir=output.resolve()) as temp:
        work = Path(temp)
        subprocess.run(
            ["xcrun", "swift", background, name, version, f"{chip}   ·   macOS {minimum} 或更高版本"],
            cwd=work, check=True,
        )
        # Never set FinderInfo on the signed app. The window layout belongs in the volume's .DS_Store.
        settings = {
            "files": [str(app)],
            "symlinks": {"Applications": "/Applications"},
            "icon_locations": {app.name: (154, 184), "Applications": (446, 184)},
            "window_rect": ((180, 150), (600, 360)),
            "background": str(work / "Install.tiff"),
            "icon": str(icon),
            "default_view": "icon-view",
            "icon_size": 112,
            "text_size": 14,
            "show_status_bar": False,
            "show_tab_view": False,
            "show_toolbar": False,
            "show_pathbar": False,
            "show_sidebar": False,
            "show_icon_preview": False,
            "show_item_info": False,
            "arrange_by": None,
            "format": "UDZO",
            "compression_level": 9,
            "filesystem": "HFS+",
        }
        image = work / target.name
        build_dmg(str(image), f"{name} {version}", settings=settings)
        subprocess.run(["hdiutil", "verify", image], check=True)
        os.link(image, target)  # Publish atomically without replacing existing packages.
    print(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "dist")
    args = parser.parse_args()
    package(args.app, args.output)
