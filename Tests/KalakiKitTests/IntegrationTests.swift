import Foundation
import SwiftUI
import XCTest

@testable import KalakiKit

/// Wave-integration tests: the wiring that no single feature owns.
///
/// If a later wave adds a feature area and forgets to register it in `Support/Registry.swift`,
/// or breaks the module-installation hook, these go red.
@MainActor
final class IntegrationTests: XCTestCase {

    // MARK: - Registry wiring

    /// Every `*SelfTests` / `*Snapshots` / `*SmokeSteps` list that exists must be reachable from
    /// the CLI, not just from its own test file.
    func testRegistryAggregatesEveryFeatureArea() {
        let areas = Set(Registry.selfTests.map(\.area))
        for expected in [
            "harness", "shell", "models", "mongo",
            "welcome", "connection-manager", "connection-edit", "workspace", "settings",
            "documents", "table", "json-tree", "document-crud",
            "overview", "schema", "indexes", "monitoring", "palette",
            "integration",
        ] {
            XCTAssertTrue(areas.contains(expected), "--selftest \(expected) is not registered")
        }

        let snapshots = Registry.snapshots.map(\.name)
        for prefix in [
            "welcome-", "connection-manager-", "connection-edit-", "workspace-", "settings-",
            "documents-", "table-", "json-", "tree-", "document-crud-",
            "overview-", "schema-", "indexes-", "monitoring-", "palette-",
        ] {
            XCTAssertTrue(
                snapshots.contains { $0.hasPrefix(prefix) },
                "no \(prefix)* snapshots are registered"
            )
        }

        let smoke = Registry.smokeSteps.map(\.name)
        for prefix in [
            "shell/", "welcome/", "connection-manager/", "workspace/", "settings/",
            "documents/", "table/", "json-tree/", "document-crud/",
            "overview-", "schema/", "indexes/", "monitoring/", "palette/",
        ] {
            XCTAssertTrue(
                smoke.contains { $0.hasPrefix(prefix) },
                "no \(prefix)* smoke steps are registered"
            )
        }

        // The connection-manager window has to be rasterisable by the time its step runs, so its
        // steps must come after the shell's.
        let shellIndex = try? XCTUnwrap(smoke.firstIndex { $0.hasPrefix("shell/") })
        let managerIndex = try? XCTUnwrap(smoke.firstIndex { $0.hasPrefix("connection-manager/") })
        if let shellIndex, let managerIndex {
            XCTAssertLessThan(shellIndex, managerIndex)
        }
    }

    // MARK: - Module installation

    func testInstallAllFillsEveryWindowAndSeam() {
        KalakiModules.installAll()

        XCTAssertNotNil(AppSceneContent.welcome)
        XCTAssertNotNil(AppSceneContent.connections)
        XCTAssertNotNil(AppSceneContent.workspace)
        XCTAssertTrue(ConnectionEditorLaunch.isAvailable)
        XCTAssertTrue(AppActions.shared.canPerform(.newConnection))
        XCTAssertTrue(AppActions.shared.canPerform(.settings))
        XCTAssertNotNil(WorkspaceIntegration.editConnection)
        XCTAssertNotNil(WorkspaceIntegration.newConnection)
    }

    /// A `.edit` request for a profile that has since been deleted must not open an empty sheet.
    func testEditRequestForAMissingProfileDoesNotOpenTheSheet() {
        KalakiModules.installAll()
        ConnectionEditorPresenter.shared.dismiss()

        ConnectionEditorLaunch.present(.edit(profileID: UUID()))
        XCTAssertNil(ConnectionEditorPresenter.shared.request)
    }

    // MARK: - Sheet host arbitration

    /// Every window root attaches `.connectionEditSheet()`, and the presenter is a singleton, so
    /// exactly one host may own a request — otherwise the same sheet opens in every window.
    func testOnlyOneWindowHostPresentsTheEditor() {
        let presenter = ConnectionEditorPresenter()
        let first = UUID(), second = UUID()
        presenter.registerHost(first)
        presenter.registerHost(second)

        presenter.newConnection()
        presenter.claim(host: first, isKeyWindow: false)
        presenter.claim(host: second, isKeyWindow: true)
        XCTAssertEqual(presenter.presentingHost, second, "the key window presents")

        presenter.dismiss()
        XCTAssertNil(presenter.presentingHost)
        XCTAssertNil(presenter.request)

        // Closing the presenting window takes the request with it.
        presenter.newConnection()
        presenter.claim(host: first, isKeyWindow: true)
        XCTAssertEqual(presenter.presentingHost, first)
        presenter.unregisterHost(first)
        XCTAssertNil(presenter.request)
    }

    // MARK: - Cross-feature self-tests

    /// The `integration` area, driven from the test target as well as the CLI.
    func testIntegrationSelfTestsPass() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            IntegrationSelfTests.cases,
            area: IntegrationSelfTests.area,
            emit: { lines.append($0) }
        )
        XCTAssertTrue(report.allPassed, "integration self-tests failed:\n" + lines.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(report.total, 3)
    }
}
