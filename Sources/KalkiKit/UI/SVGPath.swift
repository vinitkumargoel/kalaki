import CoreGraphics
import Foundation
import SwiftUI

/// Turns SVG path data into a `Path`.
///
/// This exists so `IconGeometry.swift` can hold the *exact* `d` strings the specification draws
/// (visual.html §6) rather than a hand-converted list of control points. A transcription that a
/// reviewer can diff against the source by eye is worth a parser; a wall of unverifiable
/// coordinates is not.
///
/// The full path grammar is implemented — `M m L l H h V v C c S s Q q T t A a Z z` — even though
/// the icon library uses only part of it. A parser that silently ignores the command a future
/// glyph happens to use would fail as a blank square at run time, which is precisely the failure
/// mode the generated-enum design is meant to make impossible.
enum SVGPath {

    /// Parses `d` in its own coordinate space. Returns an empty path if the data is malformed —
    /// callers get that as a visibly missing glyph, and `IconTests` asserts every shipped glyph
    /// parses to a non-empty path, so malformed data cannot reach a release.
    static func path(from data: String) -> Path {
        var scanner = Scanner(data)
        var path = Path()

        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        /// Reflection anchor for `S`/`T`: the previous segment's trailing control point.
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var command: Character?

        while true {
            scanner.skipSeparators()
            if scanner.isAtEnd { break }

            if let next = scanner.peekCommand() {
                command = next
                scanner.advance()
            } else if command == nil {
                return Path()               // data does not start with a command
            } else if command == "M" {
                command = "L"               // implicit lineto after a moveto
            } else if command == "m" {
                command = "l"
            }

            guard let verb = command else { return Path() }
            let relative = verb.isLowercase
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }

            switch Character(verb.uppercased()) {
            case "M":
                guard let x = scanner.number(), let y = scanner.number() else { return Path() }
                current = point(x, y)
                subpathStart = current
                path.move(to: current)
                lastCubicControl = nil; lastQuadControl = nil

            case "L":
                guard let x = scanner.number(), let y = scanner.number() else { return Path() }
                current = point(x, y)
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadControl = nil

            case "H":
                guard let x = scanner.number() else { return Path() }
                current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadControl = nil

            case "V":
                guard let y = scanner.number() else { return Path() }
                current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadControl = nil

            case "C":
                guard let x1 = scanner.number(), let y1 = scanner.number(),
                      let x2 = scanner.number(), let y2 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return Path() }
                let c1 = point(x1, y1), c2 = point(x2, y2)
                current = point(x, y)
                path.addCurve(to: current, control1: c1, control2: c2)
                lastCubicControl = c2; lastQuadControl = nil

            case "S":
                guard let x2 = scanner.number(), let y2 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return Path() }
                let c1 = reflect(lastCubicControl, about: current)
                let c2 = point(x2, y2)
                current = point(x, y)
                path.addCurve(to: current, control1: c1, control2: c2)
                lastCubicControl = c2; lastQuadControl = nil

            case "Q":
                guard let x1 = scanner.number(), let y1 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return Path() }
                let control = point(x1, y1)
                current = point(x, y)
                path.addQuadCurve(to: current, control: control)
                lastQuadControl = control; lastCubicControl = nil

            case "T":
                guard let x = scanner.number(), let y = scanner.number() else { return Path() }
                let control = reflect(lastQuadControl, about: current)
                current = point(x, y)
                path.addQuadCurve(to: current, control: control)
                lastQuadControl = control; lastCubicControl = nil

            case "A":
                guard let rx = scanner.number(), let ry = scanner.number(),
                      let rotation = scanner.number(),
                      let largeArc = scanner.flag(), let sweep = scanner.flag(),
                      let x = scanner.number(), let y = scanner.number() else { return Path() }
                let end = point(x, y)
                appendArc(to: &path, from: current, to: end, rx: rx, ry: ry,
                          rotationDegrees: rotation, largeArc: largeArc, sweep: sweep)
                current = end
                lastCubicControl = nil; lastQuadControl = nil

            case "Z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil; lastQuadControl = nil

            default:
                return Path()
            }
        }
        return path
    }

    // MARK: - Arcs

    private static func reflect(_ control: CGPoint?, about point: CGPoint) -> CGPoint {
        // With no previous curve the reflection is the current point itself (SVG 8.3.6).
        guard let control else { return point }
        return CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
    }

    /// Endpoint → centre parameterisation (SVG 1.1 F.6.5), then one cubic per ≤ 90° sweep.
    /// `Path` has no elliptical-arc primitive, and approximating with a circular `addArc` plus a
    /// scale transform would distort the stroke width on any non-circular arc.
    private static func appendArc(
        to path: inout Path,
        from start: CGPoint,
        to end: CGPoint,
        rx: CGFloat,
        ry: CGFloat,
        rotationDegrees: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        // F.6.2: a zero radius, or coincident endpoints, degenerates to a straight line.
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0, start != end else {
            path.addLine(to: end)
            return
        }

        let phi = rotationDegrees * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)

        let dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy

        // F.6.6: grow the radii just enough to reach, when the given ones cannot.
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
        }

        let numerator = max(0, rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1)
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var factor = denominator > 0 ? sqrt(numerator / denominator) : 0
        if largeArc == sweep { factor = -factor }

        let cx1 = factor * rx * y1 / ry
        let cy1 = -factor * ry * x1 / rx
        let center = CGPoint(
            x: cosPhi * cx1 - sinPhi * cy1 + (start.x + end.x) / 2,
            y: sinPhi * cx1 + cosPhi * cy1 + (start.y + end.y) / 2
        )

        let startVector = CGPoint(x: (x1 - cx1) / rx, y: (y1 - cy1) / ry)
        let endVector = CGPoint(x: (-x1 - cx1) / rx, y: (-y1 - cy1) / ry)
        let theta = angle(from: CGPoint(x: 1, y: 0), to: startVector)
        var delta = angle(from: startVector, to: endVector)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }

        // A cubic tracks an elliptical arc to well under a tenth of a point over 90°, which is
        // two orders of magnitude finer than a 16 pt glyph can show.
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let alpha = 4.0 / 3.0 * tan(step / 4)

        var angleAt = theta
        for _ in 0..<segments {
            let next = angleAt + step
            let p1 = ellipsePoint(center: center, rx: rx, ry: ry, cosPhi: cosPhi, sinPhi: sinPhi,
                                  angle: angleAt)
            let p2 = ellipsePoint(center: center, rx: rx, ry: ry, cosPhi: cosPhi, sinPhi: sinPhi,
                                  angle: next)
            let d1 = ellipseDerivative(rx: rx, ry: ry, cosPhi: cosPhi, sinPhi: sinPhi,
                                       angle: angleAt)
            let d2 = ellipseDerivative(rx: rx, ry: ry, cosPhi: cosPhi, sinPhi: sinPhi, angle: next)
            path.addCurve(
                to: p2,
                control1: CGPoint(x: p1.x + alpha * d1.x, y: p1.y + alpha * d1.y),
                control2: CGPoint(x: p2.x - alpha * d2.x, y: p2.y - alpha * d2.y)
            )
            angleAt = next
        }
    }

    private static func ellipsePoint(
        center: CGPoint, rx: CGFloat, ry: CGFloat,
        cosPhi: CGFloat, sinPhi: CGFloat, angle: CGFloat
    ) -> CGPoint {
        let x = rx * cos(angle), y = ry * sin(angle)
        return CGPoint(x: center.x + cosPhi * x - sinPhi * y,
                       y: center.y + sinPhi * x + cosPhi * y)
    }

    private static func ellipseDerivative(
        rx: CGFloat, ry: CGFloat, cosPhi: CGFloat, sinPhi: CGFloat, angle: CGFloat
    ) -> CGPoint {
        let x = -rx * sin(angle), y = ry * cos(angle)
        return CGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
    }

    private static func angle(from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dot = a.x * b.x + a.y * b.y
        let magnitude = sqrt((a.x * a.x + a.y * a.y) * (b.x * b.x + b.y * b.y))
        guard magnitude > 0 else { return 0 }
        let value = acos(min(1, max(-1, dot / magnitude)))
        return (a.x * b.y - a.y * b.x) < 0 ? -value : value
    }

    // MARK: - Tokeniser

    /// Path data is not whitespace-delimited: `1.05.85` is two numbers, `8-3` is two numbers, and
    /// a command letter ends the one before it. A `Foundation.Scanner` cannot express that, so the
    /// tokeniser walks the UTF-8 directly.
    private struct Scanner {
        private let characters: [Character]
        private var index: Int = 0

        init(_ string: String) { characters = Array(string) }

        var isAtEnd: Bool { index >= characters.count }

        mutating func advance() { index += 1 }

        mutating func skipSeparators() {
            while index < characters.count,
                  characters[index] == " " || characters[index] == ","
                    || characters[index] == "\n" || characters[index] == "\t"
                    || characters[index] == "\r" {
                index += 1
            }
        }

        func peekCommand() -> Character? {
            guard index < characters.count else { return nil }
            let character = characters[index]
            return "MmLlHhVvCcSsQqTtAaZz".contains(character) ? character : nil
        }

        /// `largeArcFlag` and `sweepFlag` are single digits and may be written unseparated from
        /// what follows them (`a6 6 0 1 1 11.2 0`), so they cannot go through `number()`.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard index < characters.count else { return nil }
            switch characters[index] {
            case "0": index += 1; return false
            case "1": index += 1; return true
            default: return nil
            }
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let start = index
            if index < characters.count, characters[index] == "+" || characters[index] == "-" {
                index += 1
            }
            var sawDigit = false, sawDot = false
            while index < characters.count {
                let character = characters[index]
                if character.isNumber {
                    sawDigit = true
                    index += 1
                } else if character == "." && !sawDot {
                    sawDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard sawDigit else { index = start; return nil }
            // Exponent, e.g. `1e-3`. Absent from the icon set, present in the grammar.
            if index < characters.count, characters[index] == "e" || characters[index] == "E" {
                let mark = index
                index += 1
                if index < characters.count,
                   characters[index] == "+" || characters[index] == "-" { index += 1 }
                var sawExponentDigit = false
                while index < characters.count, characters[index].isNumber {
                    sawExponentDigit = true
                    index += 1
                }
                if !sawExponentDigit { index = mark }
            }
            guard let value = Double(String(characters[start..<index])) else {
                index = start
                return nil
            }
            return CGFloat(value)
        }
    }
}
