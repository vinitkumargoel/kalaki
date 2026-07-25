#!/usr/bin/env python3
"""Regenerate Sources/KalkiKit/UI/IconGeometry.swift from design/visual.html §6.

The 63 glyphs are drawn once, in the specification, as `<symbol>` elements on a 16 × 16 grid.
This script copies that geometry into Swift *verbatim* — path data stays the exact `d` string
the document ships, so a reviewer can diff the two by eye and the app cannot drift from the
spec the way a hand-transcribed icon set would. It is the same single-source rule `BrandMark`
follows, applied to the icon library.

    Scripts/gen-icons.py            rewrite the generated file
    Scripts/gen-icons.py --check    exit 1 if the file is stale (CI / style audit)

Only the SVG subset the specification actually uses is understood: `path`, `circle`, `ellipse`
and `rect`. Anything else is a hard error rather than a silent omission — a glyph that half
survives the trip is worse than one that fails the build.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPEC = ROOT / "design" / "visual.html"
OUT = ROOT / "Sources" / "KalkiKit" / "UI" / "IconGeometry.swift"

# Swift case names that cannot be derived by camel-casing the spec's id: `import` is a keyword,
# and `updown` is one word in SVG but two in English.
OVERRIDES = {"import": "importDocs", "chevron-updown": "chevronUpDown"}


def camel(name: str) -> str:
    if name in OVERRIDES:
        return OVERRIDES[name]
    head, *rest = name.split("-")
    return head + "".join(part.capitalize() for part in rest)


def num(text: str) -> str:
    """Normalise an SVG number for Swift, keeping the spec's own value."""
    value = text.strip()
    if value.startswith("."):
        value = "0" + value
    elif value.startswith("-."):
        value = "-0" + value[1:]
    return value


def attrs(fragment: str) -> dict[str, str]:
    return dict(re.findall(r'([a-zA-Z-]+)="([^"]*)"', fragment))


def element_swift(tag: str, raw: dict[str, str]) -> str:
    filled = raw.get("fill") == "currentColor"
    opacity = raw.get("opacity")

    if tag == "path":
        shape = '.path("%s")' % raw["d"]
    elif tag == "circle":
        shape = ".circle(cx: %s, cy: %s, r: %s)" % (
            num(raw["cx"]), num(raw["cy"]), num(raw["r"]))
    elif tag == "ellipse":
        shape = ".ellipse(cx: %s, cy: %s, rx: %s, ry: %s)" % (
            num(raw["cx"]), num(raw["cy"]), num(raw["rx"]), num(raw["ry"]))
    elif tag == "rect":
        shape = ".rect(x: %s, y: %s, width: %s, height: %s, radius: %s)" % (
            num(raw["x"]), num(raw["y"]), num(raw["width"]), num(raw["height"]),
            num(raw.get("rx", "0")))
    else:
        raise SystemExit("gen-icons: unsupported SVG element <%s> — teach the generator or "
                         "redraw the glyph with the supported subset" % tag)

    parts = [shape]
    if filled:
        parts.append("filled: true")
    if opacity is not None:
        parts.append("opacity: %s" % num(opacity))
    return "IconElement(%s)" % ", ".join(parts)


def build() -> str:
    html = SPEC.read_text(encoding="utf-8")
    symbols = re.findall(r'<symbol id="i-([a-z0-9-]+)" viewBox="0 0 16 16">(.*?)</symbol>',
                         html, re.S)
    if not symbols:
        raise SystemExit("gen-icons: found no <symbol> elements in %s" % SPEC)

    seen: set[str] = set()
    cases: list[str] = []
    for name, body in symbols:
        if name in seen:
            raise SystemExit("gen-icons: duplicate glyph id 'i-%s'" % name)
        seen.add(name)

        elements = [element_swift(tag, attrs(frag))
                    for tag, frag in re.findall(r"<([a-z]+)([^>]*)/>", body)]
        if not elements:
            raise SystemExit("gen-icons: glyph 'i-%s' has no drawable elements" % name)

        rendered = ",\n                ".join(elements)
        cases.append("        case .%s:\n            return [\n                %s,\n            ]"
                     % (camel(name), rendered))

    header = '''// GENERATED FILE — do not edit by hand. Run `Scripts/gen-icons.py` instead.
//
// Source of truth: `design/visual.html` §6 Iconography — the 63 `<symbol>` elements, copied
// here with their path data unchanged so the two can be diffed by eye. The specification is
// the drawing; this file is a transcription of it, and the generator is what keeps the
// transcription honest. See `Icon.swift` for the type this extends and the rules §6 sets out
// (one 16 × 16 grid, one stroke weight per optical size, `currentColor` only).

import CoreGraphics

extension Icon {

    /// The glyph's drawable elements, in the 16 × 16 design space, back to front.
    var elements: [IconElement] {
        switch self {
'''
    return header + "\n".join(cases) + "\n        }\n    }\n}\n"


def main() -> int:
    generated = build()
    check = "--check" in sys.argv[1:]
    current = OUT.read_text(encoding="utf-8") if OUT.exists() else None

    if check:
        if current != generated:
            print("gen-icons: %s is stale — run Scripts/gen-icons.py" % OUT.relative_to(ROOT),
                  file=sys.stderr)
            return 1
        print("gen-icons: %s is current" % OUT.relative_to(ROOT))
        return 0

    OUT.write_text(generated, encoding="utf-8")
    glyphs = generated.count("        case .")
    print("gen-icons: wrote %d glyphs to %s" % (glyphs, OUT.relative_to(ROOT)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
