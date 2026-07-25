// Integrator-owned. Feature agents declare cases in their own files and report the symbol;
// only the wave integrator edits this file.
//
// Convention for feature agents:
//   Sources/KalkiKit/Features/<Area>/<Area>SelfTests.swift   ->  enum <Area>SelfTests  { static var cases: [SelfTestCase] }
//   Sources/KalkiKit/Features/<Area>/<Area>Snapshots.swift   ->  enum <Area>Snapshots  { static var cases: [SnapshotCase] }
//   Sources/KalkiKit/Features/<Area>/<Area>SmokeSteps.swift  ->  enum <Area>SmokeSteps { static var cases: [SmokeStep] }
// then add `+ <Area>SelfTests.cases` (etc.) to the matching aggregate below.

import Foundation

/// The single wiring point between feature case lists and the four verification harnesses.
///
/// All three members are computed, so there is no mutable global state and no ordering
/// dependency between agents' files.
enum Registry {

    /// Everything `swift run Kalki --selftest <area>` can run.
    static var selfTests: [SelfTestCase] {
        HarnessSelfTests.cases
            + AppShellSelfTests.cases
            + AccessibilitySelfTests.cases
            + ModelsSelfTests.cases
            + MongoSelfTests.cases
            + WelcomeSelfTests.cases
            + ConnectionManagerSelfTests.cases
            + ConnectionEditSelfTests.cases
            + WorkspaceSelfTests.cases
            + SettingsSelfTests.cases
            + DocumentsSelfTests.cases
            + DocumentsTableSelfTests.cases
            + JSONTreeSelfTests.cases
            + DocumentEditSelfTests.cases
            + OverviewSelfTests.cases
            + SchemaSelfTests.cases
            + IndexesSelfTests.cases
            + MonitoringSelfTests.cases
            + PaletteSelfTests.cases
            + AggregationSelfTests.cases
            + ValidationSelfTests.cases
            + ExplainSelfTests.cases
            + ImportExportSelfTests.cases
            + AssistSelfTests.cases
            + CodeExportSelfTests.cases
            + LiveTailSelfTests.cases
            + ProfilerSelfTests.cases
            + IntegrationSelfTests.cases
            + InteractionAuditSelfTests.cases
            + StateAuditSelfTests.cases
            + ResilienceSelfTests.cases
            + StyleAuditSelfTests.cases
            + DesignAuditSelfTests.cases
    }

    /// Everything `swift run Kalki --snapshot <dir>` renders.
    static var snapshots: [SnapshotCase] {
        HarnessSnapshots.cases
            + AppShellSnapshots.cases
            + ModelsSnapshots.cases
            + WelcomeSnapshots.cases
            + ConnectionManagerSnapshots.cases
            + ConnectionEditSnapshots.cases
            + WorkspaceSnapshots.cases
            + SettingsSnapshots.cases
            + DocumentsSnapshots.cases
            + DocumentsTableSnapshots.cases
            + JSONTreeSnapshots.cases
            + DocumentEditSnapshots.cases
            + OverviewSnapshots.cases
            + SchemaSnapshots.cases
            + IndexesSnapshots.cases
            + MonitoringSnapshots.cases
            + PaletteSnapshots.cases
            + AggregationSnapshots.cases
            + ValidationSnapshots.cases
            + ExplainSnapshots.cases
            + ImportExportSnapshots.cases
            + AssistSnapshots.cases
            + CodeExportSnapshots.cases
            + LiveTailSnapshots.cases
            + ProfilerSnapshots.cases
            + ContextMenuSnapshots.cases
    }

    /// Everything `KALKI_SMOKE=1 swift run Kalki` checks against the booted app.
    static var smokeSteps: [SmokeStep] {
        // Feature steps run after the shell steps: several of them assert against windows and
        // headless AppKit state the shell steps prepare.
        HarnessSmokeSteps.cases
            + AppShellSmokeSteps.cases
            + ModelsSmokeSteps.cases
            + WelcomeSmokeSteps.cases
            + ConnectionManagerSmokeSteps.cases
            + WorkspaceSmokeSteps.cases
            + SettingsSmokeSteps.cases
            + DocumentsSmokeSteps.cases
            + DocumentsTableSmokeSteps.cases
            + JSONTreeSmokeSteps.cases
            + DocumentEditSmokeSteps.cases
            + OverviewSmokeSteps.cases
            + SchemaSmokeSteps.cases
            + IndexesSmokeSteps.cases
            + MonitoringSmokeSteps.cases
            + PaletteSmokeSteps.cases
            + AggregationSmokeSteps.cases
            + ValidationSmokeSteps.cases
            + ExplainSmokeSteps.cases
            + ImportExportSmokeSteps.cases
    }

    /// Distinct self-test areas, sorted — shown by `--selftest` when an area does not match
    /// and by `--help`.
    static var knownAreas: [String] {
        Array(Set(selfTests.map(\.area))).sorted()
    }
}
