# -*- coding: utf-8 -*-
"""Layout of the disk image, read by dmgbuild (see scripts/make-dmg.sh).

dmgbuild writes the .DS_Store itself and never talks to Finder. The usual way through
AppleScript does not work: Finder runs the commands but never stores the view settings in
the image, and there is no Finder on a CI runner anyway.

The three values come from scripts/make-dmg.sh with -D: the app bundle, the background image
and nothing else. Positions belong to scripts/make-dmg-background.swift, which draws the
arrow between the two icons.
"""

import os

app = defines["app"]  # noqa: F821 (dmgbuild provides "defines")
background = defines["background"]  # noqa: F821

files = [app]
symlinks = {"Applications": "/Applications"}

format = "UDZO"
# The window size includes the title bar: about 82 points more than the 640 x 400 picture.
window_rect = ((200, 140), (640, 482))
icon_size = 112
icon_locations = {
    os.path.basename(app): (170, 190),
    "Applications": (470, 190),
    # Hidden files lie outside the window, for people who let Finder show them.
    ".background.png": (900, 700),
    ".DS_Store": (900, 700),
    ".fseventsd": (900, 700),
    ".Trashes": (900, 700),
}

default_view = "icon-view"
show_icon_preview = False
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
arrange_by = None
grid_offset = (0, 0)
label_pos = "bottom"
text_size = 13
