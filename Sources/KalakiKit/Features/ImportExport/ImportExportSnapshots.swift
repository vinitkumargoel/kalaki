import SwiftUI

/// Snapshot coverage for every state the import / export sheets can be in.
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ ImportExportSnapshots.cases` to `Registry.snapshots`.
///
/// The models come from ``ImportExportFixtures`` and are never started, so nothing here talks to
/// a server; the live behaviour is proven by `swift run Kalaki --selftest import-export`.
enum ImportExportSnapshots {

    static var cases: [SnapshotCase] {
        exportCases + importCases + progressCases
    }

    private static let sheetSize = CGSize(width: 700, height: 520)
    private static let stripSize = CGSize(width: 460, height: 110)

    /// The scrim + static-rendering wrapper every sheet snapshot uses: `ImageRenderer` cannot
    /// rasterise a `ScrollView`'s contents, so the panels lay their rows out flat instead.
    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
            .environment(\.documentsStaticRendering, true)
    }

    // MARK: - Export (IMPEX-1)

    private static var exportCases: [SnapshotCase] {
        [
            SnapshotCase(name: "import-export-export-json", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportConfiguringJSON()) {} }
            },

            SnapshotCase(name: "import-export-export-csv", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportConfiguringCSV()) {} }
            },

            SnapshotCase(name: "import-export-export-fields-loading", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportLoadingFields()) {} }
            },

            SnapshotCase(name: "import-export-export-fields-error", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportFieldsFailed()) {} }
            },

            SnapshotCase(name: "import-export-export-running", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportRunning()) {} }
            },

            SnapshotCase(name: "import-export-export-finished", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportFinished()) {} }
            },

            SnapshotCase(name: "import-export-export-failed", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportFailed()) {} }
            },

            SnapshotCase(name: "import-export-export-cancelled", size: sheetSize) {
                frame { ExportSheet(model: ImportExportFixtures.exportCancelled()) {} }
            },

            SnapshotCase(name: "import-export-export-prod", size: sheetSize) {
                frame {
                    ExportSheet(
                        model: {
                            let model = ImportExportFixtures.exportModel(environment: .prod)
                            model.options.format = .csv
                            model.installPreviewState(
                                phase: .configuring,
                                totalCount: CountResult(
                                    value: 1_284_930,
                                    isEstimate: false,
                                    strategy: .exact,
                                    elapsedMS: 44
                                ),
                                fields: ImportExportFixtures.csvFields
                            )
                            return model
                        }()
                    ) {}
                }
            },
        ]
    }

    // MARK: - Import wizard (IMPEX-2)

    private static var importCases: [SnapshotCase] {
        [
            SnapshotCase(name: "import-export-import-empty", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importEmpty()) {} }
            },

            SnapshotCase(name: "import-export-import-file-loaded", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importFileLoaded()) {} }
            },

            SnapshotCase(name: "import-export-import-file-error", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importFileFailed()) {} }
            },

            SnapshotCase(name: "import-export-import-mapping-csv", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importMappingCSV()) {} }
            },

            SnapshotCase(name: "import-export-import-mapping-json", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importMappingJSON()) {} }
            },

            SnapshotCase(name: "import-export-import-options", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importOptions()) {} }
            },

            SnapshotCase(name: "import-export-import-read-only", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importReadOnly()) {} }
            },

            SnapshotCase(name: "import-export-import-running", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importRunning()) {} }
            },

            SnapshotCase(name: "import-export-import-summary", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importSummaryClean()) {} }
            },

            SnapshotCase(name: "import-export-import-summary-errors", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importSummaryWithErrors()) {} }
            },

            SnapshotCase(name: "import-export-import-summary-cancelled", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importSummaryCancelled()) {} }
            },

            SnapshotCase(name: "import-export-import-run-failed", size: sheetSize) {
                frame { ImportWizardSheet(model: ImportExportFixtures.importRunFailed()) {} }
            },
        ]
    }

    // MARK: - Progress strip on its own (STATE-2)

    private static var progressCases: [SnapshotCase] {
        [
            SnapshotCase(name: "import-export-progress-determinate", size: stripSize) {
                strip(
                    TransferProgress(processed: 31_500, total: 50_000, bytes: 24_117_248, elapsed: 6.4),
                    verb: "Exporting shop.orders"
                )
            },

            SnapshotCase(name: "import-export-progress-indeterminate", size: stripSize) {
                strip(
                    TransferProgress(processed: 26_500, total: nil, bytes: 5_242_880, elapsed: 4.1),
                    verb: "Importing orders-export.ndjson"
                )
            },
        ]
    }

    private static func strip(_ progress: TransferProgress, verb: String) -> some View {
        TransferProgressView(progress: progress, verb: verb)
            .padding(Theme.spacing16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.sheetBackground)
            .environment(\.documentsStaticRendering, true)
    }
}
