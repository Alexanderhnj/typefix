#!/usr/bin/env python3
"""Writes scripts/dmg/DS_Store: the size, background and icon places of the DMG's Finder window.

Only needed after changing the layout. release.sh copies the finished file into the DMG, so a release needs
none of this. Run on a Mac, with no other disk called Typefix open:

  python3 -m venv /tmp/dmg && /tmp/dmg/bin/pip install ds_store mac_alias
  /tmp/dmg/bin/python scripts/dmg/layout.py
"""
import pathlib, shutil, subprocess, tempfile
from ds_store import DSStore
from mac_alias import Alias

here = pathlib.Path(__file__).resolve().parent
volume = pathlib.Path("/Volumes/Typefix")
assert not volume.exists(), "eject the disk called Typefix first"

with tempfile.TemporaryDirectory() as work:
    image = f"{work}/layout.dmg"
    subprocess.run(["hdiutil", "create", "-quiet", "-volname", "Typefix", "-size", "10m", "-fs", "HFS+", image], check=True)
    subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", image], check=True)
    try:
        # Finder finds the picture again by the disk's name and this path
        (volume / ".background").mkdir()
        shutil.copy(here / "background.tiff", volume / ".background/background.tiff")
        with DSStore.open(str(volume / ".DS_Store"), "w+") as d:
            d["."]["bwsp"] = {
                "WindowBounds": "{{200, 160}, {640, 428}}", "ShowSidebar": False, "ShowToolbar": False,
                "ShowStatusBar": False, "ShowPathbar": False, "ShowTabView": False, "ContainerShowSidebar": False,
            }
            d["."]["icvp"] = {
                "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 112.0, "textSize": 13.0,
                "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "labelOnBottom": True,
                "showIconPreview": True, "showItemInfo": False, "backgroundType": 2,
                "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
                "backgroundImageAlias": Alias.for_file(str(volume / ".background/background.tiff")).to_bytes(),
            }
            d["."]["vSrn"] = ("long", 1)
            d["Typefix.app"]["Iloc"] = (170, 190)
            d["Applications"]["Iloc"] = (470, 190)
        shutil.copy(volume / ".DS_Store", here / "DS_Store")
    finally:
        subprocess.run(["hdiutil", "detach", "-quiet", str(volume)], check=True)
