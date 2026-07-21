// Integrator-owned. Feature agents declare cases in their own files and report the symbol;
// only the wave integrator edits this file.
//
// Convention for feature agents:
//   Sources/MangoKit/Features/<Area>/<Area>SelfTests.swift   ->  enum <Area>SelfTests  { static var cases: [SelfTestCase] }
//   Sources/MangoKit/Features/<Area>/<Area>Snapshots.swift   ->  enum <Area>Snapshots  { static var cases: [SnapshotCase] }
//   Sources/MangoKit/Features/<Area>/<Area>SmokeSteps.swift  ->  enum <Area>SmokeSteps { static var cases: [SmokeStep] }
// then add `+ <Area>SelfTests.cases` (etc.) to the matching aggregate below.

import Foundation

/// The single wiring point between feature case lists and the four verification harnesses.
///
/// All three members are computed, so there is no mutable global state and no ordering
/// dependency between agents' files.
enum Registry {

    /// Everything `swift run Mango --selftest <area>` can run.
    static var selfTests: [SelfTestCase] {
        HarnessSelfTests.cases
            + AppShellSelfTests.cases
            + ModelsSelfTests.cases
            + MongoSelfTests.cases
    }

    /// Everything `swift run Mango --snapshot <dir>` renders.
    static var snapshots: [SnapshotCase] {
        HarnessSnapshots.cases
            + AppShellSnapshots.cases
            + ModelsSnapshots.cases
    }

    /// Everything `MANGO_SMOKE=1 swift run Mango` checks against the booted app.
    static var smokeSteps: [SmokeStep] {
        HarnessSmokeSteps.cases
            + AppShellSmokeSteps.cases
            + ModelsSmokeSteps.cases
    }

    /// Distinct self-test areas, sorted — shown by `--selftest` when an area does not match
    /// and by `--help`.
    static var knownAreas: [String] {
        Array(Set(selfTests.map(\.area))).sorted()
    }
}
