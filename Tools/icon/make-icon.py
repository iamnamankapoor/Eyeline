#!/usr/bin/env python3
"""Writes Eyeline's app icon as an Icon Composer document (App/AppIcon.icon).

The icon is a notch at the top edge with three lines of script below it: the line being read is solid,
the lines still to come recede. Layers are full-bleed 1024-point squares; macOS masks the corners and
adds its own glass lighting.

usage: python3 Tools/icon/make-icon.py App/AppIcon.icon
"""
import json, os, sys

out = sys.argv[1]
assets = os.path.join(out, "Assets")
os.makedirs(assets, exist_ok=True)

def svg(body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>\n'

def bar(y, width, opacity):
    x = 512 - width / 2
    return svg(f'<rect x="{x}" y="{y}" width="{width}" height="112" rx="56" fill="#FFFCF5" fill-opacity="{opacity}"/>')

# The notch hangs from the top edge and flares where it meets it, as the prompter does on screen.
w, h, r, e = 392, 116, 48, 30
l, rt = 512 - w / 2, 512 + w / 2
notch = svg(
    f'<path d="M{l - e} 0 Q{l} 0 {l} {e} L{l} {h - r} Q{l} {h} {l + r} {h} L{rt - r} {h} Q{rt} {h} {rt} {h - r} L{rt} {e} Q{rt} 0 {rt + e} 0 Z" fill="#0B0A09"/>'
    '<circle cx="512" cy="56" r="16" fill="#1D1D21"/><circle cx="512" cy="56" r="8.5" fill="#06070B"/>'
    '<circle cx="507" cy="51" r="2.6" fill="#8FA3D8" fill-opacity="0.7"/>'
)

files = {
    "notch.svg": notch,
    "line-reading.svg": bar(292, 600, 1.0),
    "line-next.svg": bar(468, 704, 0.6),
    "line-later.svg": bar(644, 500, 0.32),
}
for name, text in files.items():
    with open(os.path.join(assets, name), "w") as f:
        f.write(text)

def layer(name, glass, dark_fill=None):
    result = {"glass": glass, "image-name": f"{name}.svg", "name": name}
    if dark_fill:
        # In the dark appearance the background goes black, so the notch needs its own tone to stay visible.
        result["fill-specializations"] = [{"appearance": "dark", "value": {"solid": dark_fill}}]
    return result

document = {
    # Amber at the top to orange at the bottom: stage light.
    "fill": {"linear-gradient": ["display-p3:1.00000,0.77000,0.30000,1.00000", "display-p3:0.93000,0.41000,0.10000,1.00000"]},
    "groups": [
        {"layers": [layer("notch", False, "extended-gray:0.26000,1.00000")], "shadow": {"kind": "none", "opacity": 0.5}, "translucency": {"enabled": False, "value": 0.5}},
        {"layers": [layer("line-reading", True), layer("line-next", True), layer("line-later", True)],
         "shadow": {"kind": "neutral", "opacity": 0.35}, "translucency": {"enabled": False, "value": 0.5}},
    ],
    "supported-platforms": {"squares": ["macOS"]},
}
with open(os.path.join(out, "icon.json"), "w") as f:
    json.dump(document, f, indent=2)
    f.write("\n")
print("wrote", out)
