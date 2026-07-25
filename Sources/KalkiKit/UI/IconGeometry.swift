// GENERATED FILE — do not edit by hand. Run `Scripts/gen-icons.py` instead.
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
        case .db:
            return [
                IconElement(.ellipse(cx: 8, cy: 3.6, rx: 5.2, ry: 1.9)),
                IconElement(.path("M2.8 3.6v8.8c0 1.05 2.33 1.9 5.2 1.9s5.2-.85 5.2-1.9V3.6")),
                IconElement(.path("M2.8 8c0 1.05 2.33 1.9 5.2 1.9s5.2-.85 5.2-1.9")),
            ]
        case .collection:
            return [
                IconElement(.rect(x: 2, y: 3, width: 12, height: 10, radius: 1.4)),
                IconElement(.path("M2 6.4h12M6.2 6.4V13")),
            ]
        case .view:
            return [
                IconElement(.path("M8 2.2l5.6 2.6L8 7.4 2.4 4.8z")),
                IconElement(.path("M2.4 8l5.6 2.6L13.6 8")),
                IconElement(.path("M2.4 11.2l5.6 2.6 5.6-2.6")),
            ]
        case .doc:
            return [
                IconElement(.path("M4 2.2h4.8L12 5.4v8.4H4z")),
                IconElement(.path("M8.6 2.4v3.2h3.2")),
                IconElement(.path("M6 8.6h4M6 10.8h2.6")),
            ]
        case .index:
            return [
                IconElement(.circle(cx: 5.2, cy: 8, r: 2.6)),
                IconElement(.path("M7.8 8h6.2M12.4 8v2.4M10.2 8v1.7")),
            ]
        case .server:
            return [
                IconElement(.rect(x: 2, y: 2.6, width: 12, height: 4.4, radius: 1.2)),
                IconElement(.rect(x: 2, y: 9, width: 12, height: 4.4, radius: 1.2)),
                IconElement(.circle(cx: 4.6, cy: 4.8, r: 0.75), filled: true),
                IconElement(.circle(cx: 4.6, cy: 11.2, r: 0.75), filled: true),
            ]
        case .connection:
            return [
                IconElement(.path("M6.6 9.4a2.6 2.6 0 0 1 0-3.7l2-2a2.6 2.6 0 0 1 3.7 3.7l-.9.9")),
                IconElement(.path("M9.4 6.6a2.6 2.6 0 0 1 0 3.7l-2 2a2.6 2.6 0 0 1-3.7-3.7l.9-.9")),
            ]
        case .connectionOff:
            return [
                IconElement(.path("M6.9 9.1a2.6 2.6 0 0 1 .3-3.4l2-2a2.6 2.6 0 0 1 3.7 3.7l-1.2 1.2")),
                IconElement(.path("M9.1 6.9a2.6 2.6 0 0 1-.3 3.4l-2 2a2.6 2.6 0 0 1-3.7-3.7")),
                IconElement(.path("M2 2l12 12")),
            ]
        case .aggregate:
            return [
                IconElement(.path("M2.2 3.2h11.6L9.4 8.4v4.6L6.6 11.6V8.4z")),
            ]
        case .schema:
            return [
                IconElement(.path("M3.2 13.4V7.6M6.4 13.4V3.4M9.6 13.4V9.6M12.8 13.4V6")),
            ]
        case .validation:
            return [
                IconElement(.path("M8 2l4.8 1.8v3.9c0 2.9-2 4.9-4.8 5.7-2.8-.8-4.8-2.8-4.8-5.7V3.8z")),
                IconElement(.path("M5.9 7.7l1.5 1.5 2.9-3")),
            ]
        case .explain:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.4)),
                IconElement(.circle(cx: 8, cy: 8, r: 1.9)),
                IconElement(.path("M8 .9v1.7M8 13.4v1.7M.9 8h1.7M13.4 8h1.7")),
            ]
        case .live:
            return [
                IconElement(.path("M1.4 8.2h2.7l1.9-4.6L8.6 12l1.9-3.8h3.9")),
            ]
        case .profiler:
            return [
                IconElement(.circle(cx: 8, cy: 9, r: 5)),
                IconElement(.path("M8 6.4V9l1.8 1.1")),
                IconElement(.path("M6.4 1.8h3.2M8 1.8v2.2")),
            ]
        case .monitor:
            return [
                IconElement(.path("M2.4 11.6a6 6 0 1 1 11.2 0")),
                IconElement(.path("M8 11.4l2.8-3.6")),
                IconElement(.circle(cx: 8, cy: 11.6, r: 0.9), filled: true),
            ]
        case .plus:
            return [
                IconElement(.path("M8 3.2v9.6M3.2 8h9.6")),
            ]
        case .docPlus:
            return [
                IconElement(.path("M4 2.2h4.8L12 5.4v3.1")),
                IconElement(.path("M4 2.2v11.6h4")),
                IconElement(.path("M8.6 2.4v3.2h3.2")),
                IconElement(.path("M11.4 9.8v4.2M9.3 11.9h4.2")),
            ]
        case .importDocs:
            return [
                IconElement(.path("M8 2v7.2")),
                IconElement(.path("M5.2 6.6L8 9.4l2.8-2.8")),
                IconElement(.path("M2.4 10.8v1.6a1.2 1.2 0 0 0 1.2 1.2h8.8a1.2 1.2 0 0 0 1.2-1.2v-1.6")),
            ]
        case .export:
            return [
                IconElement(.path("M8 9.4V2.2")),
                IconElement(.path("M5.2 5L8 2.2 10.8 5")),
                IconElement(.path("M2.4 10.8v1.6a1.2 1.2 0 0 0 1.2 1.2h8.8a1.2 1.2 0 0 0 1.2-1.2v-1.6")),
            ]
        case .refresh:
            return [
                IconElement(.path("M13.2 8A5.2 5.2 0 1 1 11.5 4.1")),
                IconElement(.path("M13.6 2.4v3.2h-3.2")),
            ]
        case .run:
            return [
                IconElement(.path("M4.6 3.1l8 4.9-8 4.9z"), filled: true),
            ]
        case .filter:
            return [
                IconElement(.path("M2.6 4.2h10.8M4.6 8h6.8M6.4 11.8h3.2")),
            ]
        case .search:
            return [
                IconElement(.circle(cx: 7.1, cy: 7.1, r: 4.1)),
                IconElement(.path("M10.2 10.2l3.4 3.4")),
            ]
        case .columns:
            return [
                IconElement(.rect(x: 2, y: 3, width: 12, height: 10, radius: 1.4)),
                IconElement(.path("M6.2 3v10M10 3v10")),
            ]
        case .more:
            return [
                IconElement(.circle(cx: 3.6, cy: 8, r: 1.15), filled: true),
                IconElement(.circle(cx: 8, cy: 8, r: 1.15), filled: true),
                IconElement(.circle(cx: 12.4, cy: 8, r: 1.15), filled: true),
            ]
        case .copy:
            return [
                IconElement(.rect(x: 5.4, y: 5.4, width: 8, height: 8, radius: 1.3)),
                IconElement(.path("M10.6 5.4V3.9a1.3 1.3 0 0 0-1.3-1.3H3.9a1.3 1.3 0 0 0-1.3 1.3v5.4a1.3 1.3 0 0 0 1.3 1.3h1.5")),
            ]
        case .edit:
            return [
                IconElement(.path("M11.3 2.4l2.3 2.3-8 8-3 .7.7-3z")),
                IconElement(.path("M9.8 3.9l2.3 2.3")),
            ]
        case .trash:
            return [
                IconElement(.path("M2.8 4.4h10.4")),
                IconElement(.path("M6 4.4V2.9h4v1.5")),
                IconElement(.path("M4.3 4.4l.6 8.5a.9.9 0 0 0 .9.8h4.4a.9.9 0 0 0 .9-.8l.6-8.5")),
                IconElement(.path("M6.7 7v3.9M9.3 7v3.9")),
            ]
        case .close:
            return [
                IconElement(.path("M4.2 4.2l7.6 7.6M11.8 4.2l-7.6 7.6")),
            ]
        case .chevronDown:
            return [
                IconElement(.path("M4 6.2L8 10.2l4-4")),
            ]
        case .chevronUp:
            return [
                IconElement(.path("M4 9.8L8 5.8l4 4")),
            ]
        case .chevronLeft:
            return [
                IconElement(.path("M9.8 3.6L5.8 8l4 4.4")),
            ]
        case .minus:
            return [
                IconElement(.path("M3.2 8h9.6")),
            ]
        case .network:
            return [
                IconElement(.path("M5 13.4V2.6M2.6 5L5 2.6 7.4 5")),
                IconElement(.path("M11 2.6v10.8M8.6 11l2.4 2.4 2.4-2.4")),
            ]
        case .chevronRight:
            return [
                IconElement(.path("M6.2 3.6L10.2 8l-4 4.4")),
            ]
        case .chevronUpDown:
            return [
                IconElement(.path("M5.2 6.4L8 3.6l2.8 2.8M5.2 9.6L8 12.4l2.8-2.8")),
            ]
        case .sidebar:
            return [
                IconElement(.rect(x: 2, y: 3, width: 12, height: 10, radius: 1.4)),
                IconElement(.path("M6.4 3v10")),
                IconElement(.path("M2.6 3.6h3.2v8.8H2.6z"), filled: true, opacity: 0.22),
            ]
        case .external:
            return [
                IconElement(.path("M7.2 3.2H3.9a1.1 1.1 0 0 0-1.1 1.1v7.8a1.1 1.1 0 0 0 1.1 1.1h7.8a1.1 1.1 0 0 0 1.1-1.1V8.8")),
                IconElement(.path("M9.4 2.6h4v4M13.4 2.6L7.6 8.4")),
            ]
        case .code:
            return [
                IconElement(.path("M5.8 4.4L2.4 8l3.4 3.6M10.2 4.4L13.6 8l-3.4 3.6")),
            ]
        case .drag:
            return [
                IconElement(.circle(cx: 6.2, cy: 4, r: 1.05), filled: true),
                IconElement(.circle(cx: 9.8, cy: 4, r: 1.05), filled: true),
                IconElement(.circle(cx: 6.2, cy: 8, r: 1.05), filled: true),
                IconElement(.circle(cx: 9.8, cy: 8, r: 1.05), filled: true),
                IconElement(.circle(cx: 6.2, cy: 12, r: 1.05), filled: true),
                IconElement(.circle(cx: 9.8, cy: 12, r: 1.05), filled: true),
            ]
        case .star:
            return [
                IconElement(.path("M8 2.4l1.75 3.55 3.91.57-2.83 2.76.67 3.9L8 11.32l-3.5 1.86.67-3.9L2.34 6.5l3.91-.57z")),
            ]
        case .check:
            return [
                IconElement(.path("M3.4 8.4l3.1 3.1 6.1-7")),
            ]
        case .checkCircle:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M5.5 8.1l1.8 1.8 3.3-3.7")),
            ]
        case .warning:
            return [
                IconElement(.path("M8 2.4l6 10.2H2z")),
                IconElement(.path("M8 6.4v3M8 11.1v.05")),
            ]
        case .error:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M6.1 6.1l3.8 3.8M9.9 6.1l-3.8 3.8")),
            ]
        case .info:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M8 7.3v3.4M8 5.3v.05")),
            ]
        case .lock:
            return [
                IconElement(.rect(x: 3.4, y: 7, width: 9.2, height: 6.4, radius: 1.4)),
                IconElement(.path("M5.6 7V5.4a2.4 2.4 0 0 1 4.8 0V7")),
            ]
        case .shield:
            return [
                IconElement(.path("M8 2l4.8 1.8v3.9c0 2.9-2 4.9-4.8 5.7-2.8-.8-4.8-2.8-4.8-5.7V3.8z")),
            ]
        case .clock:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M8 4.8V8l2.2 1.4")),
            ]
        case .bolt:
            return [
                IconElement(.path("M9.1 1.8L3.9 8.9h3.4l-.4 5.3 5.2-7.1H8.7z")),
            ]
        case .eye:
            return [
                IconElement(.path("M1.6 8S4 3.9 8 3.9 14.4 8 14.4 8 12 12.1 8 12.1 1.6 8 1.6 8z")),
                IconElement(.circle(cx: 8, cy: 8, r: 1.9)),
            ]
        case .eyeOff:
            return [
                IconElement(.path("M6.2 4.3A6.6 6.6 0 0 1 8 4.1c4 0 6.4 3.9 6.4 3.9a13 13 0 0 1-2.2 2.6")),
                IconElement(.path("M3.9 5.6A12.6 12.6 0 0 0 1.6 8s2.4 3.9 6.4 3.9a6.4 6.4 0 0 0 2.3-.4")),
                IconElement(.path("M2.4 2.4l11.2 11.2")),
            ]
        case .pause:
            return [
                IconElement(.path("M6 3.4v9.2M10 3.4v9.2")),
            ]
        case .play:
            return [
                IconElement(.path("M5 3.4l7 4.6-7 4.6z")),
            ]
        case .stopCircle:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.rect(x: 6.1, y: 6.1, width: 3.8, height: 3.8, radius: 0.7), filled: true),
            ]
        case .slash:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M4.1 4.1l7.8 7.8")),
            ]
        case .sliders:
            return [
                IconElement(.path("M2.6 4.8h5.2M11 4.8h2.4M2.6 11.2h2.4M8.6 11.2h4.8")),
                IconElement(.circle(cx: 9.4, cy: 4.8, r: 1.6)),
                IconElement(.circle(cx: 6.6, cy: 11.2, r: 1.6)),
            ]
        case .contrast:
            return [
                IconElement(.circle(cx: 8, cy: 8, r: 5.6)),
                IconElement(.path("M8 2.4a5.6 5.6 0 0 1 0 11.2z"), filled: true),
            ]
        case .keyboard:
            return [
                IconElement(.rect(x: 1.6, y: 4, width: 12.8, height: 8, radius: 1.4)),
                IconElement(.path("M4.2 6.6h.05M6.7 6.6h.05M9.3 6.6h.05M11.8 6.6h.05M5.4 9.4h5.2")),
            ]
        case .wrench:
            return [
                IconElement(.path("M9.9 2.6a3.6 3.6 0 0 0-3.4 5.7L2.9 11.9a1.3 1.3 0 0 0 1.8 1.8l3.6-3.6a3.6 3.6 0 0 0 5-4.4l-2 2-1.8-1.8z")),
            ]
        case .inbox:
            return [
                IconElement(.path("M2 8.6h3.2l1 1.9h3.6l1-1.9H14")),
                IconElement(.path("M3.9 3.2h8.2L14 8.6v3.1a1.2 1.2 0 0 1-1.2 1.2H3.2A1.2 1.2 0 0 1 2 11.7V8.6z")),
            ]
        case .mask:
            return [
                IconElement(.rect(x: 2, y: 4.4, width: 12, height: 7.2, radius: 1.6)),
                IconElement(.circle(cx: 5.4, cy: 8, r: 0.95), filled: true),
                IconElement(.circle(cx: 8, cy: 8, r: 0.95), filled: true),
                IconElement(.circle(cx: 10.6, cy: 8, r: 0.95), filled: true),
            ]
        case .history:
            return [
                IconElement(.path("M2.9 8a5.2 5.2 0 1 0 1.6-3.7")),
                IconElement(.path("M2.4 2.6v3.2h3.2")),
                IconElement(.path("M8 5.4V8l2 1.3")),
            ]
        }
    }
}
