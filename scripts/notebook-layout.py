#!/usr/bin/env python3
"""Writes the ports, insides, vents and airflow of the 14 and 16-inch MacBook Pro files.

Positions inside were measured on the 14-inch model, by looking at the X-ray in iFixit's 2021
teardown (https://www.ifixit.com/News/54122/macbook-pro-2021-teardown) and Apple's exploded
view (https://support.apple.com/en-us/100550). The X-ray is taken from underneath, so left
and right are swapped here. The 16-inch uses the same layout, scaled to its case.

Ports were measured on Apple's side views (https://support.apple.com/en-us/111901 and 111902),
as distances from the back edge.
"""
import json, pathlib

folder = pathlib.Path(__file__).parent.parent / "Sources/WaftStage/Resources/Macs"

def r(value): return round(value, 1) + 0.0

# The rubber feet, which Apple leaves out of a Mac's height.
FEET = 1.6

def layout(body):
    shell = body["shell"]
    is16 = shell["width"] > 340
    # The height of the deck above the desk.
    deck = FEET + shell["height"] - shell["lid"]
    sx, sz = shell["width"] / 312.6, shell["depth"] / 221.2
    half, half_depth, back = shell["width"] / 2, shell["depth"] / 2, -shell["depth"] / 2
    X = lambda x: r(x * sx)
    Z = lambda z: r(z * sz)
    # Just below the deck, which is 1.8 mm thick.
    ceiling = r(deck - 1.8 - 1.4)
    parts = [
        {"id": "board", "kind": "board", "at": [0, 3.1, 0], "size": [X(278), 0.9, Z(115)],
         "path": [[X(x), Z(z)] for x, z in [(-139, -88), (-127, -96), (127, -96), (139, -88), (139, 19), (-139, 19)]]},
        {"id": "chip", "kind": "chip", "group": "cpu", "at": [0, 4, Z(-39)], "size": [X(33), 2.2, Z(56)]},
        {"id": "vent", "kind": "fins", "tone": "black", "at": [0, 3.4, Z(-103.5)], "size": [X(244), 5, 4]},
    ]
    for side, name, fan in [(-1, "left", 0), (1, "right", 1)]:
        s = side
        diameter = r(68 * sz)
        parts += [
            {"id": f"fan-{name}", "kind": "fan", "fan": fan, "at": [X(98 * s), 3.1, Z(-40)], "size": [diameter, 6.2, diameter], "outlet": [diameter, Z(-33)]},
            {"id": f"fins-{name}", "kind": "fins", "tone": "black", "at": [X(92 * s), 3.1, Z(-81)], "size": [X(76), 3.6, 13]},
            {"id": f"pipe-{name}", "kind": "pipe", "tone": "black", "at": [0, 6.6, 0], "size": [X(110), 1.9, 11.5 if sx < 1.1 else 13],
             "path": [[X(x * s), Z(z)] for x, z in [(128, -79), (100, -79), (62, -79), (47, -70), (36, -50), (23, -41)]]},
            {"id": f"speaker-{name}", "kind": "speaker", "at": [X(140.5 * s), 3.1, Z(82)], "size": [X(17), 5.6, Z(34)]},
            {"id": f"tweeter-{name}", "kind": "speaker", "at": [X(145.5 * s), 3.1, Z(3)], "size": [7, 5, Z(27)]},
            {"id": f"battery-{name}-back", "kind": "battery", "group": "battery", "at": [X(100.5 * s), 3.1, Z(43)], "size": [X(60), 5.6, Z(37)]},
            {"id": f"battery-{name}-front", "kind": "battery", "group": "battery", "at": [X(97 * s), 3.1, Z(83.5)], "size": [X(53), 5.6, Z(38)]},
        ]
    parts += [
        {"id": "storage", "kind": "storage", "label": "SSD", "group": "storage", "at": [X(92), 4, Z(10)], "size": [X(32), 1.4, Z(13)]},
        {"id": "storage-2", "kind": "storage", "group": "storage", "at": [X(-92), 4, Z(10)], "size": [X(32), 1.4, Z(13)]},
        {"id": "battery-middle", "kind": "battery", "group": "battery", "at": [X(-33.5), 3.1, Z(56)], "size": [X(57), 4.4, Z(60)]},
        {"id": "battery", "kind": "battery", "label": "Battery", "group": "battery", "at": [X(33.5), 3.1, Z(56)], "size": [X(57), 4.4, Z(60)]},
        {"id": "ports", "kind": "cans", "at": [0, 4, 0], "size": [X(300), 4.4, Z(80)], "cells": [
            [X(-143), Z(-82), 11, Z(20)], [X(-143), Z(-61), 9, Z(10)], [X(-143), Z(-46), 9, Z(10)], [X(-143), Z(-32), 9, Z(7)],
            [X(143), Z(-79), 12, Z(16)], [X(143), Z(-59), 9, Z(10)], [X(139), Z(-36), 20, Z(26)]]},
        {"id": "trackpad-motor", "kind": "cans", "at": [0, 3.1, Z(98)], "size": [X(66), 3, 9],
         "cells": [[X(x), 0, X(14), 8] for x in (-24, -8, 8, 24)], "tone": "black"},
        {"id": "battery-cable", "kind": "cable", "at": [0, 4.2, 0], "size": [X(9), 0.3, X(8)], "path": [[0, Z(14)], [0, Z(24)], [0, Z(86)]]},
    ]
    reach = 80 if is16 else 72
    # Warm air leaves below the lid, above the curve of the base.
    vent = r(deck - 6.2)
    # The slots under the left and right edges, 64 to 85% of the way from the hinge to the front.
    slot, length = Z(55), Z(46.5)
    flows = []
    for s, fan in [(-1, 0), (1, 1)]:
        radius = r(34 * sz)
        flows += [
            {"role": "intake", "shape": "slot", "fan": fan, "width": 1, "height": 0.8, "reach": reach, "splay": 0.35, "out": [s, -0.05, 0.05],
             "path": [[r((half - 1.7) * s), 3, r(slot - length / 2)], [r((half - 1.7) * s), 3, r(slot + length / 2)]]},
            {"role": "intake", "shape": "stream", "fan": fan, "width": r(length * 0.9), "widthEnd": r(radius * 1.1), "height": 1,
             "path": [[r((half - 3) * s), 3.4, slot], [X(143 * s), ceiling, Z(46)], [X(126 * s), r(ceiling + 0.4), Z(14)], [X(106 * s), r(ceiling + 0.4), Z(-14)]]},
            {"role": "intake", "shape": "swirl", "fan": fan, "width": 1, "height": 1.2, "radius": r(radius * 1.02), "inner": r(radius * 0.5),
             "path": [[X(98 * s), ceiling, Z(-40)]]},
            {"role": "exhaust", "shape": "stream", "fan": fan, "width": r(radius * 1.5), "widthEnd": X(84), "height": 1.4,
             "path": [[X(97 * s), ceiling, Z(-52)], [X(94 * s), ceiling, Z(-74)], [X(86 * s), r(vent + 1), Z(-96)], [X(80 * s), vent, back]]},
            {"role": "exhaust", "shape": "slot", "fan": fan, "width": 1, "height": 2.4, "reach": 170, "splay": 0.42, "out": [r(0.42 * s), 0.16, -1],
             "path": [[X(14 * s), vent, r(back - 0.5)], [X(122 * s), vent, r(back - 0.5)]]},
        ]
    # From the back edge: MagSafe, two Thunderbolt ports and headphones on the left,
    # HDMI, Thunderbolt and the card slot on the right.
    left, right = ([35.4, 53.5, 68.4, 81.7], [35.9, 54.3, 79.2]) if is16 else ([27.8, 46.3, 61.2, 74], [27.7, 46.2, 71])
    y = r(deck - 4.3)
    port = lambda side, distance, width, height: {"side": side, "at": r(back + distance), "y": y, "width": width, "height": height}
    ports = [port("left", at, *size) for at, size in zip(left, [(17.4, 3.6), (8.8, 2.8), (8.8, 2.8), (3.7, 3.7)])]
    ports += [port("right", at, *size) for at, size in zip(right, [(14.3, 4.5), (8.5, 2.8), (26.7, 2.7)])]
    # The groove under each side, with the openings for cool air in it, starts 26 mm from the front.
    groove = 124.6 if is16 else 104.9
    ports += [{"side": side, "at": r(half_depth - 25.8 - groove / 2), "y": r(FEET + 1.5), "width": groove, "height": 1.3} for side in ("left", "right")]
    ports.append({"side": "back", "at": 0, "y": vent, "width": X(242), "height": 2.4})
    body["ports"], body["parts"], body["flows"] = ports, parts, flows

def write(value, depth=0):
    """JSON with one part, port or flow to a line."""
    lines = []
    for key, item in value.items():
        if key in ("ports", "parts", "flows"):
            rows = ",\n".join("    " + json.dumps(row).replace("{", "{ ", 1)[:-1] + " }" for row in item)
            lines.append(f'  "{key}": [\n{rows}\n  ]')
        else:
            text = json.dumps(item)
            lines.append(f'  "{key}": ' + (text.replace("{", "{ ", 1)[:-1] + " }" if isinstance(item, dict) else text))
    return "{\n" + ",\n".join(lines) + "\n}\n"

for name in ("macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"):
    path = folder / f"{name}.json"
    body = json.loads(path.read_text())
    layout(body)
    path.write_text(write(body))
