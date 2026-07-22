import Foundation
import XCTest

@testable import KalakiKit

/// T30 close-out hostile pass: the adversarial session, kept as a regression suite.
///
/// Drives the real view models against the live dev server with deliberately hostile input —
/// unparseable and semantically bogus filters, a read-only PROD profile against every mutating
/// service entry point, and rapid tab churn. Every path must land in a designed state: a parse
/// issue, a classified `KalakiError`, or a result. Never a crash, never an unexplained blank.
@MainActor
final class HostilePassTests: XCTestCase {

    private func session(readOnly: Bool = false, prod: Bool = false) -> MongoSession {
        MongoSession(
            target: MongoTarget(
                id: UUID(),
                name: prod ? "hostile-prod" : "hostile",
                uri: DevServers.standalone,
                isReadOnly: readOnly
            )
        )
    }

    private func profile(readOnly: Bool = false, prod: Bool = false) -> ConnectionProfile {
        var p = ConnectionProfile(
            name: prod ? "hostile-prod" : "hostile",
            environment: prod ? .prod : .dev,
            uriString: DevServers.standalone
        )
        p.isReadOnly = readOnly
        return p
    }

    private func wait(_ label: String, seconds: Double = 30, until: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if until() { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTFail("timed out waiting for \(label)")
    }

    // MARK: Garbage in the query bar

    func testGarbageFiltersProduceDesignedStatesNotCrashes() async throws {
        let s = session()
        defer { Task { await s.disconnect() } }
        try await s.connect()

        let model = DocumentsModel(
            tabID: UUID(),
            target: TabTarget(connectionID: UUID(), database: "shop", collection: "orders"),
            database: "shop",
            collection: "orders",
            session: s,
            profile: profile(),
            toasts: ToastCenter()
        )

        let garbage = [
            "{oops",
            "}{",
            "",
            "null",
            "[1,2,3]",
            "{\"status\": }",
            "{\"$nope\": 1}",
            "{\"a\": \"\u{0}\u{1}\"}",
            String(repeating: "{\"a\":", count: 200) + "1" + String(repeating: "}", count: 200),
            "{\"$where\": \"while(true){}\"}",
        ]
        for text in garbage {
            model.draft.filterText = text
            model.draft.limitText = "-5"
            model.draft.skipText = "notanumber"
            model.draft.sortText = "{{{"
            model.run(resetSkip: true, recordHistory: false)
            try await wait("run to settle for \(text.prefix(20))", seconds: 60) { !model.phase.isRunning }
            // Either a parse issue, a classified server error, or a result — never a crash and
            // never an empty unexplained screen.
            let explained: Bool
            switch model.phase {
            case .error, .loaded: explained = true
            case .idle, .running: explained = !model.issues.isEmpty
            }
            XCTAssertTrue(explained, "no designed state for filter \(text)")
        }

        // Second pass: options are valid, so a syntactically fine but semantically hostile
        // filter actually reaches the server and its error has to come back classified.
        for text in ["{\"$nope\": 1}", "{\"status\": {\"$bogus\": 1}}", "{\"$where\": \"while(true){}\"}"] {
            model.draft.filterText = text
            model.draft.limitText = "50"
            model.draft.skipText = "0"
            model.draft.sortText = "{}"
            model.draft.maxTimeMSText = "2000"
            model.run(resetSkip: true, recordHistory: false)
            try await wait("server pass for \(text)", seconds: 60) { !model.phase.isRunning }
            switch model.phase {
            case .error(let error):
                XCTAssertFalse(
                    error.headline.isEmpty,
                    "server rejection of \(text) produced an empty message"
                )
            case .loaded:
                break  // the server accepted it; still a designed state
            case .idle, .running:
                XCTAssertFalse(model.issues.isEmpty, "no designed state for \(text)")
            }
        }
    }

    // MARK: Read-only PROD profile sweep

    func testReadOnlyProdProfileBlocksEveryMutationEntryPoint() async throws {
        let ro = session(readOnly: true, prod: true)
        defer { Task { await ro.disconnect() } }
        try await ro.connect()

        let scratch = DevServers.scratchDatabase(forTask: "t30hostile")
        var blocked = 0
        func expectBlocked(_ label: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                XCTFail("\(label) was allowed on a read-only profile")
            } catch KalakiError.readOnlyProfile {
                blocked += 1
            } catch {
                XCTFail("\(label) threw \(error) instead of KalakiError.readOnlyProfile")
            }
        }

        await expectBlocked("dropCollection") { try await ro.dropCollection(db: scratch, coll: "x") }
        await expectBlocked("dropDatabase") { try await ro.dropDatabase(name: scratch) }
        await expectBlocked("createCollection") { try await ro.createCollection(db: scratch, name: "x") }
        await expectBlocked("deleteMany") { _ = try await ro.deleteMany(db: scratch, coll: "x", filter: [:]) }
        XCTAssertEqual(blocked, 4)
    }

    // MARK: Rapid tab churn

    func testRapidTabOpenAndCloseLeavesNoOrphans() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-hostile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProfilesStore(directory: directory, fileName: "connections.json", purgesKeychainOnRemove: false)
        let p = profile()
        store.upsert(p)

        let model = WorkspaceModel(
            hub: SessionHub(),
            profiles: store,
            toasts: ToastCenter(),
            confirms: ConfirmCenter(),
            layoutStore: nil
        )

        for round in 0..<60 {
            model.openTab(
                kind: .documents,
                target: TabTarget(connectionID: p.id, database: "shop", collection: "orders"),
                inNewTab: true
            )
            if round % 3 == 0, let id = model.tabs.last?.id { model.closeTab(id: id) }
        }
        for tab in model.tabs { model.closeTab(id: tab.id) }
        XCTAssertTrue(model.tabs.isEmpty, "tabs left behind: \(model.tabs.count)")
        XCTAssertNil(model.activeTabID)
    }
}
