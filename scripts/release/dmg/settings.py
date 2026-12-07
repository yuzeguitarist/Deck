# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

# The disk image for dmgbuild, which runs this file with the names given on its command line in
# `defines`: app (Deck.app) and folder (this folder).

import json
import os

app, folder = defines["app"], defines["folder"]
with open(os.path.join(folder, "layout.json"), encoding="utf-8") as file:
    layout = json.load(file)

files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/deck.icns")
background = os.path.join(folder, "background.tiff")

format = "ULMO"
filesystem = "HFS+"

default_view = "icon-view"
# The picture starts below the title bar, which is 28 points high before macOS 26 and 32 since. The
# window ends short of the picture's lower edge, so neither leaves a strip without painting.
window_rect = (
    (layout["window"]["x"], layout["window"]["y"]),
    (layout["background"]["width"], layout["background"]["height"] + 20),
)
icon_size = layout["iconSize"]
text_size = layout["textSize"]
icon_locations = {
    os.path.basename(app): (layout["app"]["x"], layout["app"]["y"]),
    "Applications": (layout["applications"]["x"], layout["applications"]["y"]),
}
