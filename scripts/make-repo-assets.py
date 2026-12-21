#!/usr/bin/env python3
"""Writes the README and repository artwork under docs/assets/.

Everything is derived from the shapes of Resources/AppIcon.svg, so the banner, the social
preview and the feature icons stay in step with the app icon. SVG sources are written next
to the PNGs. Needs rsvg-convert (brew install librsvg).

Usage: scripts/make-repo-assets.py
"""
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASSETS = ROOT / "docs" / "assets"

SLATE = "#1F2A37"
BLUE = "#3E8EDE"
LIGHT_BLUE = "#6CB2F2"
AMBER = "#F2A93B"
GREEN = "#2FA84F"
FONT = "Helvetica Neue, Helvetica, Arial, sans-serif"
NAME = "LatchFold"
TAGLINE = "Password-protect a folder on macOS, straight from Finder."
FACTS = "AES-256 at rest  \u00b7  Touch ID  \u00b7  Unlocks in place  \u00b7  Free and open source"


def folder(slot_fill: str) -> str:
    """The folder and latch of the app icon in its 1024 unit space, without the squircle."""
    return f"""
    <path d="M232 300h190l50 50h320a30 30 0 0 1 30 30v380a30 30 0 0 1-30 30H232a30 30 0 0 1-30-30V330a30 30 0 0 1 30-30z" fill="{BLUE}"/>
    <rect x="202" y="420" width="620" height="370" rx="30" fill="{LIGHT_BLUE}"/>
    <rect x="452" y="420" width="132" height="182" rx="26" fill="{BLUE}" opacity="0.45"/>
    <rect x="452" y="330" width="120" height="260" rx="26" fill="{AMBER}"/>
    <circle cx="512" cy="372" r="16" fill="#B8741A"/>
    <rect x="492" y="490" width="40" height="70" rx="14" fill="{slot_fill}"/>"""


def app_icon() -> str:
    return f'<rect x="64" y="64" width="896" height="896" rx="200" fill="{SLATE}"/>' + folder(SLATE)


def folder_body() -> str:
    return f"""
    <path d="M232 300h190l50 50h320a30 30 0 0 1 30 30v380a30 30 0 0 1-30 30H232a30 30 0 0 1-30-30V330a30 30 0 0 1 30-30z" fill="{BLUE}"/>
    <rect x="202" y="420" width="620" height="370" rx="30" fill="{LIGHT_BLUE}"/>"""


def open_folder() -> str:
    """The folder with the latch swung up around its hinge pin and the green badge of an unlocked folder."""
    return folder_body() + f"""
    <g transform="rotate(180 512 372)">
      <rect x="452" y="330" width="120" height="260" rx="26" fill="{AMBER}"/>
      <rect x="492" y="490" width="40" height="70" rx="14" fill="{SLATE}"/>
    </g>
    <circle cx="512" cy="372" r="16" fill="#B8741A"/>
    <circle cx="790" cy="760" r="92" fill="{GREEN}"/>
    <path d="M748 762l30 30 56-62" fill="none" stroke="#FFFFFF" stroke-width="22" stroke-linecap="round" stroke-linejoin="round"/>"""


def banner(dark: bool) -> str:
    """Three states of one folder: plain, locked, unlocked in place."""
    background = SLATE if dark else "#F3F5F8"
    title = "#FFFFFF" if dark else SLATE
    text = "#AEBBCA" if dark else "#566579"
    arrow = "#5C6E84" if dark else "#A9B5C4"
    steps = (
        (250, folder_body(), "Right-click a folder", "Set a password in Finder"),
        (640, folder(SLATE), "Locked", "One encrypted item, AES-256"),
        (1030, open_folder(), "Unlocked in place", "Touch ID or password, same path"),
    )
    parts = []
    for centre, glyph, heading, caption in steps:
        parts.append(f"""
  <g transform="translate({centre - 512 * 0.3:.1f} 14) scale(0.3)">{glyph}
  </g>
  <text x="{centre}" y="292" text-anchor="middle" font-family="{FONT}" font-size="24" font-weight="700" fill="{title}">{heading}</text>
  <text x="{centre}" y="322" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{text}">{caption}</text>""")
    for x in (445, 835):
        parts.append(f"""
  <path d="M{x - 34} 176h68m-22-20l22 20-22 20" fill="none" stroke="{arrow}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>""")
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1280 360" width="1280" height="360" role="img" aria-label="A folder is locked from Finder, stays one encrypted item, and unlocks in place">
  <rect width="1280" height="360" rx="24" fill="{background}"/>{"".join(parts)}
</svg>
"""


def social_preview() -> str:
    """1280 x 640, centred, with everything inside the middle the link previews keep."""
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1280 640" width="1280" height="640" role="img" aria-label="{NAME}: {TAGLINE}">
  <rect width="1280" height="640" fill="#F3F5F8"/>
  <g transform="translate(530 84) scale(0.2148)">{app_icon()}
  </g>
  <text x="640" y="408" text-anchor="middle" font-family="{FONT}" font-size="96" font-weight="700" fill="{SLATE}">{NAME}</text>
  <text x="640" y="474" text-anchor="middle" font-family="{FONT}" font-size="34" fill="#3D4B5C">{TAGLINE}</text>
  <rect x="440" y="508" width="400" height="2" fill="#D5DCE5"/>
  <text x="640" y="552" text-anchor="middle" font-family="{FONT}" font-size="24" fill="#66758A" xml:space="preserve">{FACTS}</text>
</svg>
"""


def line_icon(body: str) -> str:
    """A 24 unit line icon in the folder blue, readable on light and dark pages."""
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="{BLUE}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  {body}
</svg>
"""


ICONS = {
    "finder": '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 11v4"/>',
    "unlock": '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V7.5a4 4 0 0 1 7.6-1.7"/>',
    "touch-id": '<path d="M6 8.5A7 7 0 0 1 19 12v2"/><path d="M5 12v1.5a13 13 0 0 0 1 5"/><path d="M9 12a3 3 0 0 1 6 0v3a11 11 0 0 0 1 4.5"/><path d="M12 12v3a14 14 0 0 0 1.2 5.5"/><path d="M9 15.500a13 13 0 0 0 .9 4.500"/>',
    "recovery": '<circle cx="8" cy="14" r="4"/><path d="M11 11l8-8"/><path d="M16 6l2.500 2.500"/><path d="M14 8l1.500 1.500"/>',
    "policy": '<path d="M12 3l7 3v5.500c0 4.300-2.900 7.600-7 9.500-4.100-1.900-7-5.200-7-9.500V6z"/><path d="M12 8.500v4.500"/><path d="M12 16.200v.1"/>',
    "auto-lock": '<circle cx="12" cy="12" r="8.500"/><path d="M12 7.500V12l3 2"/>',
    "settings": '<path d="M4 7h9"/><path d="M17 7h3"/><circle cx="15" cy="7" r="2"/><path d="M4 17h3"/><path d="M11 17h9"/><circle cx="9" cy="17" r="2"/>',
    "updates": '<circle cx="12" cy="12" r="8.500"/><path d="M12 7.500v8"/><path d="M8.500 12.500l3.500 3.500 3.500-3.500"/>',
}


def write_svg(path: pathlib.Path, svg: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(svg, encoding="utf-8")


def render(svg: pathlib.Path, png: pathlib.Path, width: int) -> None:
    subprocess.run(["rsvg-convert", "-w", str(width), "-o", str(png), str(svg)], check=True)


def main() -> None:
    render(ROOT / "Resources" / "AppIcon.svg", ASSETS / "app-icon.png", 256)
    for name, dark in (("banner-light", False), ("banner-dark", True)):
        write_svg(ASSETS / f"{name}.svg", banner(dark))
        render(ASSETS / f"{name}.svg", ASSETS / f"{name}.png", 1280)
    write_svg(ASSETS / "social-preview.svg", social_preview())
    render(ASSETS / "social-preview.svg", ASSETS / "social-preview.png", 1280)
    for name, body in ICONS.items():
        write_svg(ASSETS / "icons" / f"{name}.svg", line_icon(body))


if __name__ == "__main__":
    main()
