import AppKit
import SwiftUI

// MARK: - Flash centre (STATE-10)

/// Tracks the rows a mutation just touched so they can be tinted and faded (STATE-10 "subtle row
/// flash (accent tint fade) on newly inserted/updated rows").
///
/// Keyed by ``DocumentKey`` rather than row index, so the flash lands on the right row after the
/// page refresh that follows the write re-orders or re-pages the results.
@MainActor
final class DocumentFlashCenter: ObservableObject {

    static let shared = DocumentFlashCenter()

    /// Keys currently flashing, with the moment the flash started.
    @Published private(set) var flashes: [DocumentKey: Date] = [:]

    /// How long a row stays tinted; overridable so a test need not wait it out in real time.
    var duration: TimeInterval = DocumentEditMetrics.flashSeconds

    /// NFR-2 / SET-8: with Reduce Motion on, the tint appears and disappears without a fade.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var timers: [DocumentKey: Task<Void, Never>] = [:]

    init() {}

    /// Starts (or restarts) the flash on every key.
    func flash(_ keys: [DocumentKey]) {
        guard !keys.isEmpty else { return }
        let now = Date()
        for key in keys {
            flashes[key] = now
            timers[key]?.cancel()
            let seconds = duration
            timers[key] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.clear(key)
            }
        }
    }

    func clear(_ key: DocumentKey) {
        timers[key]?.cancel()
        timers[key] = nil
        flashes[key] = nil
    }

    func clearAll() {
        for key in Array(timers.keys) { clear(key) }
    }

    func isFlashing(_ key: DocumentKey) -> Bool { flashes[key] != nil }

    /// Tint opacity for `key` at `now`: full accent tint at the start, linearly down to nothing
    /// at the end of the window. Returns `0` for a row that is not flashing.
    func tintOpacity(for key: DocumentKey, now: Date = Date()) -> Double {
        guard let started = flashes[key] else { return 0 }
        guard duration > 0 else { return 0 }
        if reduceMotion() { return 1 }
        let progress = now.timeIntervalSince(started) / duration
        return max(0, min(1, 1 - progress))
    }
}

// MARK: - Row modifier

/// Paints the STATE-10 flash behind a result row.
///
/// Attach to any row that renders a document; the tint is the accent row tint, which is exactly
/// what a selected row uses, so a flashed row reads as "this is the one" without inventing a new
/// colour.
struct DocumentFlashHighlight: ViewModifier {

    let key: DocumentKey
    @ObservedObject private var center = DocumentFlashCenter.shared
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .background(Theme.accentTint.opacity(visible ? 1 : 0))
            .onAppear { visible = center.isFlashing(key) }
            .onChange(of: center.flashes[key]) { _, started in
                let isFlashing = started != nil
                // §5 draws this as "accent tint → transparent": the tint lands the instant the
                // write does — it is reporting something that already happened, so easing it in
                // would only delay the report — and the 600 ms belongs to the fade back out.
                if isFlashing || center.reduceMotion() {
                    visible = isFlashing
                } else {
                    withKalkiAnimation(.rowFlash, reduceMotion: false) { visible = false }
                }
            }
            .allowsHitTesting(true)
    }
}

extension View {
    /// STATE-10 row flash. A no-op for rows that were not just written.
    func documentFlashHighlight(key: DocumentKey) -> some View {
        modifier(DocumentFlashHighlight(key: key))
    }
}
