import CoreGraphics
import XCTest

@testable import KalkiKit

/// The spacing system (`design/visual.html` §2.1–2.3).
///
/// These are value tests on purpose. The whole point of the token layer is that a screen's padding
/// is decided in one file, so the only way it can regress silently is if someone retunes a token
/// while migrating a view. Pinning the numbers turns that into a failing test instead of a
/// four-pixel drift nobody notices until the next screenshot review.
final class ThemeTests: XCTestCase {

    // MARK: - The scale

    func testScaleIsTheEightStepEightPointDerivedRamp() {
        XCTAssertEqual(Theme.step1, 4)
        XCTAssertEqual(Theme.step2, 8)
        XCTAssertEqual(Theme.step3, 12)
        XCTAssertEqual(Theme.step4, 16)
        XCTAssertEqual(Theme.step5, 24)
        XCTAssertEqual(Theme.step6, 32)
        XCTAssertEqual(Theme.step7, 48)
        XCTAssertEqual(Theme.step8, 64)
    }

    /// The ramp must stay monotonic and gap-free: a step that duplicates or undercuts its
    /// predecessor gives two plausible answers for one gap, which is the defect the scale replaces.
    func testScaleIsStrictlyIncreasing() {
        let ramp = [Theme.step1, Theme.step2, Theme.step3, Theme.step4,
                    Theme.step5, Theme.step6, Theme.step7, Theme.step8]
        for (smaller, larger) in zip(ramp, ramp.dropFirst()) {
            XCTAssertLessThan(smaller, larger, "The spacing ramp must increase at every step.")
        }
    }

    /// 2 and 6 survive the scale only as badge and chip internals, and must stay below `step1`
    /// so nobody mistakes them for a gap between two things the user can point at.
    func testBadgeAndChipInternalsSitBelowTheScale() {
        XCTAssertEqual(Theme.stepMicro, 2)
        XCTAssertEqual(Theme.stepChip, 6)
        XCTAssertLessThan(Theme.stepMicro, Theme.step1)
        XCTAssertLessThan(Theme.stepChip, Theme.step2)
    }

    // MARK: - Semantic tokens

    /// Each semantic token must resolve to the documented step, not to a coincidentally equal
    /// literal — that identity is what lets one edit here retune every screen at once.
    func testSemanticTokensResolveToTheirDocumentedStep() {
        XCTAssertEqual(Theme.gutter, Theme.step4)
        XCTAssertEqual(Theme.gutterTight, Theme.step3)
        XCTAssertEqual(Theme.padSheet, Theme.step5)
        XCTAssertEqual(Theme.padCard, Theme.step4)
        XCTAssertEqual(Theme.gapSection, Theme.step6)
        XCTAssertEqual(Theme.gapRow, Theme.step3)
        XCTAssertEqual(Theme.gapInline, Theme.step2)
        XCTAssertEqual(Theme.gapLabel, Theme.step1)
    }

    func testSemanticTokensHaveTheValuesTheSpecStates() {
        XCTAssertEqual(Theme.gutter, 16)
        XCTAssertEqual(Theme.gutterTight, 12)
        XCTAssertEqual(Theme.padSheet, 24)
        XCTAssertEqual(Theme.padCard, 16)
        XCTAssertEqual(Theme.gapSection, 32)
        XCTAssertEqual(Theme.gapRow, 12)
        XCTAssertEqual(Theme.gapInline, 8)
        XCTAssertEqual(Theme.gapLabel, 4)
    }

    /// The relationships the layout actually depends on, stated as rules rather than numbers so
    /// they keep holding if the scale is ever retuned.
    func testSpacingRelationshipsHold() {
        XCTAssertLessThan(Theme.gutterTight, Theme.gutter,
                          "Dense chrome must inset tighter than the window gutter.")
        XCTAssertGreaterThan(Theme.padSheet, Theme.gutter,
                             "A sheet reads as lifted off the workspace, so it gets more air.")
        XCTAssertEqual(Theme.padCard, Theme.gutter,
                       "A card at the window edge must line up with un-carded content.")
        XCTAssertGreaterThan(Theme.gapSection, Theme.gapRow,
                             "Sections must separate more than the rows inside them.")
        XCTAssertLessThan(Theme.gapLabel, Theme.gapRow,
                          "A label and its field must read as one object, tighter than row to row.")
    }

    // MARK: - Form measure

    func testFormMeasureAndLabelColumn() {
        XCTAssertEqual(Theme.measureForm, 520)
        XCTAssertEqual(Theme.labelColumn, 132)
        XCTAssertLessThan(Theme.labelColumn, Theme.measureForm,
                          "The label column is part of the form measure, not wider than it.")
    }

    // MARK: - Fixed heights (visual.html §2.3)

    /// These were already correct and are load-bearing for the shell's alignment; pin them so a
    /// spacing migration cannot drift them.
    func testFixedChromeHeights() {
        XCTAssertEqual(Theme.toolbarHeight, 48)
        XCTAssertEqual(Theme.tabStripHeight, 34)
        XCTAssertEqual(Theme.statusBarHeight, 26)
        XCTAssertEqual(Theme.dataRowHeight, 28)
        XCTAssertEqual(Theme.headerRowHeight, 26)
        XCTAssertEqual(Theme.sidebarRowHeight, 24)
        XCTAssertEqual(Theme.sidebarWidth, 232)
    }

    // MARK: - Deprecated aliases

    /// The ~900 existing `Theme.spacingN` call sites must keep their exact current values while
    /// the migration runs. Re-pointing an alias at the nearest new step would move every screen in
    /// the app in one commit; this test is what stops that happening by accident.
    func testDeprecatedRawStepsKeepTheirExistingValues() {
        let existing: [(String, CGFloat, CGFloat)] = [
            ("spacing2", Theme.spacing2, 2),
            ("spacing4", Theme.spacing4, 4),
            ("spacing6", Theme.spacing6, 6),
            ("spacing8", Theme.spacing8, 8),
            ("spacing10", Theme.spacing10, 10),
            ("spacing12", Theme.spacing12, 12),
            ("spacing14", Theme.spacing14, 14),
            ("spacing16", Theme.spacing16, 16),
            ("spacing20", Theme.spacing20, 20),
        ]
        for (name, actual, expected) in existing {
            XCTAssertEqual(actual, expected, "Theme.\(name) changed value — existing layout moved.")
        }
    }

    /// The four aliases that are already on the new scale should be interchangeable with it, so
    /// migrating those call sites is provably a no-op on layout.
    func testOnScaleAliasesAreIdenticalToTheirReplacements() {
        XCTAssertEqual(Theme.spacing4, Theme.gapLabel)
        XCTAssertEqual(Theme.spacing8, Theme.gapInline)
        XCTAssertEqual(Theme.spacing12, Theme.gutterTight)
        XCTAssertEqual(Theme.spacing16, Theme.gutter)
        XCTAssertEqual(Theme.spacing2, Theme.stepMicro)
        XCTAssertEqual(Theme.spacing6, Theme.stepChip)
    }

    /// The three off-scale survivors — 10, 14, 20 — have no equal on the new scale. Naming them
    /// here records that migrating them *is* a deliberate layout change, unlike the six above.
    func testOffScaleAliasesHaveNoEqualOnTheNewScale() {
        let scale: Set<CGFloat> = [Theme.step1, Theme.step2, Theme.step3, Theme.step4,
                                   Theme.step5, Theme.step6, Theme.step7, Theme.step8]
        for offScale in [Theme.spacing10, Theme.spacing14, Theme.spacing20] {
            XCTAssertFalse(scale.contains(offScale),
                           "\(offScale) is off-scale; migrating it moves pixels on purpose.")
        }
    }
}
