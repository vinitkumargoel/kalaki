import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the Validation tab owns (VALID-1/2, STATE-1/2/3/4, CONN-8).
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ ValidationSnapshots.cases` to `Registry.snapshots`.
///
/// States are installed through ``ValidationModel/installFixture(draft:baseline:phase:loadedAt:saveError:saveErrorDetail:sampleCheck:isSaving:)``
/// because `ImageRenderer` is synchronous and cannot await a server. The validator text is the
/// one really seeded on `shop.reviews`; the live behaviour is covered by `--selftest validation`.
enum ValidationSnapshots {

    static var cases: [SnapshotCase] {
        editorCases + stateCases
    }

    private static let size = CGSize(width: 1_040, height: 680)

    // MARK: - Fixtures

    private static func profile(
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: readOnly ? "acme-prod-reader" : "acme-staging",
            environment: environment,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    /// The `$jsonSchema` seeded on `shop.reviews`, formatted the way the editor formats it.
    static let seededValidator: BSONDocument = [
        "$jsonSchema": [
            "bsonType": "object",
            "required": Document.array(["sku", "rating", "body"]),
            "properties": [
                "sku": ["bsonType": "string"] as BSONDocument,
                "rating": ["bsonType": "int", "minimum": 1, "maximum": 5] as BSONDocument,
                "body": ["bsonType": "string", "maxLength": 4_000] as BSONDocument,
            ] as BSONDocument,
        ] as BSONDocument,
    ]

    private static var seededDraft: ValidationDraft {
        ValidationDraft(
            text: ValidationText.pretty(seededValidator),
            level: .moderate,
            action: .error
        )
    }

    @MainActor
    private static func model(
        collection: String = "reviews",
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging,
        draft: ValidationDraft,
        baseline: ValidationDraft? = nil,
        phase: ValidationModel.Phase,
        saveError: String? = nil,
        saveErrorDetail: String? = nil,
        sampleCheck: ValidationModel.SampleCheck? = nil,
        isSaving: Bool = false
    ) -> ValidationModel {
        let profile = profile(readOnly: readOnly, environment: environment)
        let model = ValidationModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: collection),
            database: "shop",
            collection: collection,
            toasts: ToastCenter(),
            confirms: ConfirmCenter(),
            drafts: ValidationDraftStore()
        )
        model.installFixture(
            draft: draft,
            baseline: baseline,
            phase: phase,
            saveError: saveError,
            saveErrorDetail: saveErrorDetail,
            sampleCheck: sampleCheck,
            isSaving: isSaving
        )
        return model
    }

    // MARK: - Cases

    private static var editorCases: [SnapshotCase] {
        [
            SnapshotCase(name: "validation-loaded", size: size) {
                ValidationView(model: model(draft: seededDraft, phase: .loaded), staticRendering: true)
                    .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-unsaved-changes", size: size) {
                var edited = seededDraft
                edited.level = .strict
                edited.action = .warn
                return ValidationView(
                    model: model(draft: edited, baseline: seededDraft, phase: .loaded),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-invalid-json", size: size) {
                let broken = ValidationDraft(
                    text: "{\n  \"$jsonSchema\": {\n    \"bsonType\": \"object\"\n",
                    level: .moderate,
                    action: .error
                )
                return ValidationView(
                    model: model(draft: broken, baseline: seededDraft, phase: .loaded),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-sample-check", size: size) {
                ValidationView(
                    model: model(
                        draft: seededDraft,
                        phase: .loaded,
                        sampleCheck: ValidationModel.SampleCheck(
                            kind: .failing,
                            count: 137,
                            isEstimate: false,
                            filterText: "{ \"$nor\": [ { \"$jsonSchema\": { … } } ] }",
                            delivered: true
                        )
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }

    private static var stateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "validation-loading", size: size) {
                ValidationView(model: model(draft: .none, phase: .loading), staticRendering: true)
                    .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-empty", size: size) {
                ValidationView(
                    model: model(collection: "events", draft: .none, phase: .noValidator),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-save-failed", size: size) {
                var edited = seededDraft
                edited.text = "{ \"$jsonSchema\": { \"bsonType\": \"notAType\" } }"
                return ValidationView(
                    model: model(
                        draft: edited,
                        baseline: seededDraft,
                        phase: .loaded,
                        saveError: "Could not apply the validation rules. Server error. "
                            + "Unknown type name alias: notAType",
                        saveErrorDetail: "code 9: Unknown type name alias: notAType"
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-saving", size: size) {
                var edited = seededDraft
                edited.level = .strict
                return ValidationView(
                    model: model(
                        draft: edited,
                        baseline: seededDraft,
                        phase: .loaded,
                        isSaving: true
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-read-only", size: size) {
                ValidationView(
                    model: model(
                        readOnly: true,
                        environment: .prod,
                        draft: seededDraft,
                        phase: .loaded
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "validation-load-failed", size: size) {
                ValidationView(
                    model: model(
                        draft: .none,
                        phase: .failed("Server unreachable. Connection refused on 127.0.0.1:27099.")
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }
}

#if DEBUG
#Preview("Validation — loaded") {
    ValidationView(model: ValidationSnapshots.previewModel(dirty: false))
        .frame(width: 1_040, height: 680)
}

#Preview("Validation — unsaved") {
    ValidationView(model: ValidationSnapshots.previewModel(dirty: true))
        .frame(width: 1_040, height: 680)
}

extension ValidationSnapshots {

    @MainActor
    static func previewModel(dirty: Bool) -> ValidationModel {
        var draft = ValidationDraft(
            text: ValidationText.pretty(seededValidator),
            level: .moderate,
            action: .error
        )
        let baseline = draft
        if dirty { draft.level = .strict }
        return model(draft: draft, baseline: baseline, phase: .loaded)
    }
}
#endif
