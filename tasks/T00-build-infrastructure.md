# T00 — build infrastructure & verification harnesses

Status: DONE · Owner: T00

Owns: `Package.swift`, `Sources/Mango/`, `Sources/MangoKit/Support/`, `Sources/MangoKit/App/MangoApp.swift` (temporary; T01 replaces), `Tests/MangoKitTests/TestSupport.swift`, `Tests/MangoKitTests/HarnessTests.swift`, `.gitignore`.

---

## What exists now

Package layout is exactly ORCHESTRATION §2:

```
Package.swift                     library MangoKit + executable Mango + testTarget MangoKitTests
Sources/Mango/main.swift          `await MangoLauncher.run(arguments: CommandLine.arguments)` — nothing else
Sources/MangoKit/Support/         Launcher, SelfTest, SnapshotRunner, Smoke, Registry, DevServers, HarnessCases
Sources/MangoKit/App/MangoApp.swift   minimal window so the binary boots — T01 replaces it
Tests/MangoKitTests/              TestSupport.swift (shared helpers) + HarnessTests.swift
```

macOS 14, swift-tools-version 5.10, `swiftLanguageVersions: [.v5]`. Only `MangoLauncher` (and the
harness value types) are `public`; everything else is internal and reached via `@testable import MangoKit`.

## The four harnesses — how to feed them

Declare your cases **in your own files**. Do not edit `Support/Registry.swift`; report the symbols
and the wave integrator wires them.

```swift
// Sources/MangoKit/Features/<Area>/<Area>SelfTests.swift
enum <Area>SelfTests {
    static var cases: [SelfTestCase] {
        [
            SelfTestCase(area: "<area>", name: "does-a-thing") { try await …ance },     // nonisolated
            SelfTestCase.mainActor(area: "<area>", name: "vm-loads") { await vm.load() } // @MainActor
        ]
    }
}

// Sources/MangoKit/Features/<Area>/<Area>Snapshots.swift
enum <Area>Snapshots {
    static var cases: [SnapshotCase] {
        [SnapshotCase(name: "<area>-error", size: CGSize(width: 900, height: 600)) { MyView(state: .error) }]
    }
}

// Sources/MangoKit/Features/<Area>/<Area>SmokeSteps.swift
enum <Area>SmokeSteps {
    static var cases: [SmokeStep] {
        [SmokeStep(name: "<area>/opens") { try expect(…, "…") }]
    }
}
```

Assertions available inside any case: `expect(_:_)`, `expectEqual(_:_:_)`, `expectUnwrap(_:_)`.
They throw `SelfTestFailure`, whose message is printed under the FAIL line.

## Commands

| Command | Behaviour |
|---|---|
| `swift build` | warning-clean |
| `swift test --filter <Area>` | XCTest; live-server integration allowed |
| `swift run Mango --selftest [area\|all]` | `PASS/FAIL area/name (12 ms)` per case + summary; exit 1 on any failure **or** if the area matched nothing |
| `swift run Mango --snapshot [dir]` | writes `<dir>/<name>.png` at scale 2, prints each path; exit 1 if any case failed to render (default dir `.artifacts/snapshots`) |
| `MANGO_SMOKE=1 swift run Mango` | boots the real windows, waits for a visible window, runs smoke steps, prints `SMOKE OK` / `SMOKE FAIL: <reason>` |
| `swift run Mango --version` / `--help` | version / usage incl. registered self-test areas |
| unknown flag | usage error on stderr, exit 2 |

`MANGO_WATCHDOG_SECONDS=<n>` overrides every watchdog deadline (smoke default 120 s, headless
modes 600 s). The watchdog is a plain background thread that calls `exit(1)`, so a wedged AppKit
main thread still terminates the process.

## Test helpers (`Tests/MangoKitTests/TestSupport.swift`)

- `TestEnv.liveURI` / `TestEnv.liveURI(database:)` — the seeded standalone server.
- `TestEnv.withLiveDatabase(_:_)` — connect, run, always disconnect the cluster.
- `TestEnv.withScratchDatabase(area:_)` — creates `mango_test_<area>`, runs the body, **always** drops it.
- `TestEnv.withTemporaryDirectory(_)`, `TestEnv.assertThrows(_:_)`.

URIs live in `Support/DevServers.swift` (`standalone`, `replicaSet`, `authRoot`, `authReader`,
`authMissingCredentials`, `refused`, `timingOut`, `badDNS`). Never hard-code a URI in a test.

## Completion note

Shipped: the MangoKit/Mango/MangoKitTests split, `MangoLauncher` argv dispatch (app · `--selftest` ·
`--snapshot` · `--version` · `--help` · `MANGO_SMOKE=1`), the self-test runner, the headless
`ImageRenderer` snapshot runner (scale 2, PNG, pixel inspection), the smoke runner with a
non-cancellable watchdog, `Registry` as the single wiring point, `DevServers` constants, and 12
harness tests. All four harnesses verified green end to end, and their red paths verified too
(injected failing self-test → exit 1; injected failing smoke step → `SMOKE FAIL` + exit 1;
`MANGO_WATCHDOG_SECONDS=0` → watchdog kills the process). PRD IDs: none directly — this is the
infrastructure every other task's evidence rests on. Handed off: `Sources/MangoKit/App/MangoApp.swift`
is a two-view bootstrap that T01 must replace wholesale.
