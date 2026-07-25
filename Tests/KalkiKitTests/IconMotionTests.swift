import Foundation
import SwiftUI
import XCTest

@testable import KalkiKit

/// The icon library and the motion table, checked against `design/visual.html` itself.
///
/// Both are transcriptions of a document, and a transcription rots quietly: a glyph whose path
/// data got truncated still compiles and still renders — as nothing — and a duration that drifted
/// from the spec still animates. So these tests read the spec at run time rather than restating
/// it. When §6 gains a glyph or §5 changes a number, the failure names the file to regenerate or
/// the constant to move; it never silently agrees with whichever side changed.
final class IconLibraryTests: XCTestCase {

    // MARK: - Spec

    /// `design/visual.html`, found from this file rather than the working directory.
    private static func specSource() throws -> String {
        let root = try StyleAudit.repositoryRoot()
        return try String(
            contentsOf: root.appendingPathComponent("design/visual.html"),
            encoding: .utf8
        )
    }

    /// The `id`s of every `<symbol id="i-…">` in §6's sprite sheet, in document order.
    private static func specSymbolIDs(_ html: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"<symbol id="i-([a-z0-9-]+)""#)
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }
    }

    // MARK: - Geometry

    /// Every glyph draws something.
    ///
    /// This is the failure `IconGeometry.swift` is most exposed to: `SVGPath.path(from:)` returns
    /// an empty `Path` on malformed data rather than trapping, so a `d` string that lost a
    /// character during transcription produces an icon-shaped hole with no diagnostic at all.
    func testEveryGlyphParsesToANonEmptyPath() {
        let box = CGRect(x: 0, y: 0, width: 16, height: 16)
        for icon in Icon.allCases {
            let elements = icon.elements
            XCTAssertFalse(elements.isEmpty, "\(icon.rawValue) has no geometry")
            for (index, element) in elements.enumerated() {
                let path = element.path(in: box)
                XCTAssertFalse(
                    path.isEmpty,
                    "\(icon.rawValue) element \(index) parsed to an empty path — its `d` data is malformed"
                )
            }
        }
    }

    /// Every glyph stays inside the 16 pt box §6 draws it on.
    ///
    /// A stroke legitimately sits half its width outside the fill, so the bound is the design box
    /// grown by one stroke width, not the box itself.
    func testEveryGlyphStaysOnTheGrid() {
        let side = Icon.designSide
        let slack = Icon.strokeWidth(atSize: side)
        let allowed = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: -slack, dy: -slack)
        for icon in Icon.allCases {
            for (index, element) in icon.elements.enumerated() {
                let bounds = element.path(in: CGRect(x: 0, y: 0, width: side, height: side)).boundingRect
                XCTAssertTrue(
                    allowed.contains(bounds),
                    "\(icon.rawValue) element \(index) draws at \(bounds), outside the \(Int(side)) pt grid"
                )
            }
        }
    }

    // MARK: - Spec agreement

    /// The library is exactly §6's sprite sheet — no glyph invented here, none dropped.
    func testTheLibraryMatchesTheSpecSpriteSheet() throws {
        let ids = try Self.specSymbolIDs(Self.specSource())
        XCTAssertFalse(ids.isEmpty, "no <symbol id=\"i-…\"> found in design/visual.html §6")
        XCTAssertEqual(
            Set(Icon.allCases.map(\.rawValue)),
            Set(ids),
            "Icon and visual.html §6 disagree — run `python3 Scripts/gen-icons.py`"
        )
    }

    /// Raw values are the spec's ids verbatim, which is what makes the two diffable by eye.
    func testRawValuesAreSpecIDs() {
        for icon in Icon.allCases {
            XCTAssertEqual(icon, Icon(rawValue: icon.rawValue), "\(icon.rawValue) does not round-trip")
            XCTAssertFalse(icon.rawValue.contains(where: \.isUppercase), "\(icon.rawValue) is not a spec id")
        }
    }

    /// Every glyph can name itself for VoiceOver.
    func testEveryGlyphHasADefaultLabel() {
        for icon in Icon.allCases {
            XCTAssertFalse(icon.defaultLabel.isEmpty, "\(icon.rawValue) has no default accessibility label")
        }
    }

    // MARK: - Optical sizing

    /// §6: "stroke compensates, so weight stays constant" — the stroke thins monotonically as the
    /// glyph grows. A table edit that broke the ordering would make a 24 pt icon heavier than a
    /// 12 pt one, which is the exact artefact the table exists to prevent.
    func testStrokeThinsAsTheGlyphGrows() {
        let sizes: [CGFloat] = [11, 12, 14, 16, 20, 24, 34]
        let widths = sizes.map { Icon.strokeWidth(atSize: $0) }
        for (index, width) in widths.dropFirst().enumerated() {
            XCTAssertLessThan(
                width,
                widths[index],
                "stroke at \(sizes[index + 1]) pt is not thinner than at \(sizes[index]) pt"
            )
        }
        // Clamped at both ends rather than extrapolated to zero or to a slab.
        XCTAssertEqual(Icon.strokeWidth(atSize: 4), widths.first!, accuracy: 0.001)
        XCTAssertEqual(Icon.strokeWidth(atSize: 200), widths.last!, accuracy: 0.001)
    }

    // MARK: - Size tokens

    /// §6's size ladder, and the one rule that ladder carries: a 12 pt icon still gets a 24 pt
    /// hit target.
    func testSizeTokensMatchTheSpecLadder() {
        XCTAssertEqual(Theme.iconRow, 12)
        XCTAssertEqual(Theme.iconChrome, 13)
        XCTAssertEqual(Theme.iconToolbar, 16)
        XCTAssertEqual(Theme.iconFeature, 20)
        XCTAssertEqual(Theme.iconEmpty, 24)
        XCTAssertGreaterThanOrEqual(Theme.iconHitTarget, 24)
        XCTAssertGreaterThan(Theme.emptyStateMedallion, Theme.iconEmpty)
    }
}

// MARK: - Motion

/// §5 and §7's tables, as numbers.
final class MotionTableTests: XCTestCase {

    /// The durations the spec prints. Written out here on purpose: this is the one place the
    /// table is restated, so a change to `Motion` that nobody meant shows up as a diff against
    /// the document rather than as a green test.
    private static let spec: [(Motion.Kind, TimeInterval)] = [
        (.sheetIn, 0.18), (.sheetOut, 0.12), (.dialogIn, 0.16), (.popover, 0.09),
        (.toastIn, 0.14), (.toastOut, 0.2), (.rowFlash, 0.6), (.skeleton, 1.6),
        (.spinner, 0.8), (.pulse, 1.3), (.progressIndeterminate, 1.35),
        (.tabUnderline, 0.15), (.focusRing, 0.09), (.sparklineDraw, 1.2),
        (.liveTailRow, 0.2), (.sidebarCollapse, 0.2), (.disclosure, 0.09),
    ]

    func testDurationsMatchTheSpecTable() {
        for (kind, expected) in Self.spec {
            XCTAssertEqual(kind.duration, expected, accuracy: 0.0001, "\(kind.rawValue) drifted from §5/§7")
        }
    }

    /// Every named motion is covered above, so adding one to `Motion.Kind` without deciding what
    /// the spec says about it fails here rather than shipping at whatever duration it was given.
    func testEveryNamedMotionIsPinnedToTheSpec() {
        let pinned = Set(Self.spec.map(\.0.rawValue))
        let unpinned = Motion.Kind.allCases.map(\.rawValue).filter { !pinned.contains($0) }
        // `inputRejected` is the one motion §5 does not name — see Motion.inputRejected.
        XCTAssertEqual(unpinned, ["inputRejected"], "a Motion.Kind is not pinned to a spec duration")
    }

    /// §5: "Reduce Motion collapses every duration to zero."
    func testReduceMotionCollapsesEveryMotion() {
        for kind in Motion.Kind.allCases {
            XCTAssertNil(Motion.animation(kind, reduceMotion: true), "\(kind.rawValue) still animates")
            XCTAssertNotNil(Motion.animation(kind, reduceMotion: false), "\(kind.rawValue) never animates")
        }
    }

    /// The four looping motions loop and the rest do not, and only the pulse reverses — a spinner
    /// that rewound would read as an error rather than as work in progress.
    func testOnlyTheLoopingMotionsLoop() {
        let looping = Motion.Kind.allCases.filter(\.repeats).map(\.rawValue).sorted()
        XCTAssertEqual(looping, ["progressIndeterminate", "pulse", "skeleton", "spinner"])
        let reversing = Motion.Kind.allCases.filter(\.autoreverses).map(\.rawValue)
        XCTAssertEqual(reversing, ["pulse"])
    }

    /// §5's safety delay is not decoration and must not be collapsed by Reduce Motion — it is the
    /// beat that stops a PROD drop from being one reflex click.
    func testProdArmingIsNotAMotion() {
        XCTAssertEqual(Motion.prodArming, Theme.prodConfirmDelaySeconds)
        XCTAssertFalse(
            Motion.Kind.allCases.contains { $0.rawValue == "prodArming" },
            "PROD arming must not be a Motion.Kind — Reduce Motion would zero it"
        )
    }
}

// MARK: - Window geometry

/// The window sizes §9, §10 and §25 give, and the one relationship between them that matters.
final class WindowGeometryTests: XCTestCase {

    func testWindowSizesMatchTheSpec() {
        XCTAssertEqual(Theme.welcomeWidth, 760)      // §10
        XCTAssertEqual(Theme.welcomeHeight, 460)
        XCTAssertEqual(Theme.minWindowWidth, 960)    // §9
        XCTAssertEqual(Theme.minWindowHeight, 600)
        XCTAssertEqual(Theme.settingsWidth, 720)     // §25
        XCTAssertEqual(Theme.settingsHeight, 520)
    }

    /// The connections manager opens at the size §11 draws it, which it could not do if §9's
    /// workspace minimum were applied to it as well.
    func testTheUtilityFloorLetsTheConnectionsManagerOpenAtItsDesignedSize() {
        XCTAssertLessThanOrEqual(Theme.minUtilityWidth, Theme.connectionsWidth)
        XCTAssertLessThanOrEqual(Theme.minUtilityHeight, Theme.connectionsHeight)
    }

    /// Both default workspace dimensions clear the minimum, or the window would open already
    /// clamped and the default would be a fiction.
    func testTheWorkspaceDefaultClearsItsMinimum() {
        XCTAssertGreaterThanOrEqual(Theme.workspaceWidth, Theme.minWindowWidth)
        XCTAssertGreaterThanOrEqual(Theme.workspaceHeight, Theme.minWindowHeight)
    }
}
