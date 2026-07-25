import AppKit
import SwiftUI

// MARK: - Spinner

/// The 10 pt ring from 2e. Drawn rather than an `NSProgressIndicator` so the state survives
/// `ImageRenderer` and matches the design's stroke colours exactly.
struct ConnectionTestSpinner: View {

    @Environment(\.connectionEditorStaticRendering) private var isStatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Theme.statusIdle, lineWidth: 1.5)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .padding(0.75)
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
        }
        .frame(width: 10, height: 10)
        // NFR-2: Reduce Motion turns the perpetual rotation off; the arc still reads as
        // "working" next to the live phase text, so no state is lost.
        .animation(
            reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false),
            value: isSpinning
        )
        .onAppear {
            guard !isStatic else { return }
            isSpinning = true
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Failure panel

/// The burnt-orange failure panel from 2e: bold classified headline, softer cause line, and a
/// `Details ⌄` disclosure holding the selectable raw error (CONN-5, STATE-3).
struct ConnectionTestFailurePanel: View {

    let failure: ConnectionTestFailure
    var retry: (() -> Void)?
    /// Opens the disclosure on first render — used by the snapshot of the expanded state.
    var initiallyExpanded: Bool = false

    /// `nil` until the user touches the disclosure, so `initiallyExpanded` decides the first
    /// render (`ImageRenderer` never runs `onAppear`).
    @State private var expandedOverride: Bool?

    private var isExpanded: Bool { expandedOverride ?? initiallyExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapTight) {
            VStack(alignment: .leading, spacing: Theme.stepMicro) {
                (
                    Text("✕ \(failure.headline)").font(Theme.controlStrong)
                        + Text(" \(failure.continuation)").font(Theme.control)
                )
                .foregroundColor(Theme.errorText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

                // Top-aligned with a spacer so the disclosure stays at the trailing edge of the
                // first line instead of being pushed around by a wrapping cause sentence.
                HStack(alignment: .top, spacing: Theme.gapInline) {
                    Text(failure.cause)
                        .font(Theme.control)
                        .foregroundColor(Theme.errorTextSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                    Spacer(minLength: Theme.gapInline)

                    Button {
                        expandedOverride = !isExpanded
                    } label: {
                        Text(isExpanded ? "Details ⌃" : "Details ⌄")
                    }
                    .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
                    .help(isExpanded ? "Hide the raw error" : "Show the raw error")
                    .accessibilityLabel(isExpanded ? "Hide details" : "Show details")

                    if let retry, failure.isRetryable {
                        Button("Retry", action: retry)
                            .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
                            .help("Run the connection test again")
                    }
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.gapTight) {
                    Text(failure.details)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.errorTextSoft)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Copy error") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            "\(failure.headline) \(failure.continuation)\n\(failure.cause)\n\n\(failure.details)",
                            forType: .string
                        )
                        ToastCenter.shared.success("Error copied")
                    }
                    .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
                    .help("Copy the classified message and the raw server error")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.errorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.errorBorder, lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection test failed: \(failure.summary)")
    }
}

// MARK: - Result

/// Just the result half of the test row — the four outcome states of 2e.
struct ConnectionTestResultView: View {

    let state: ConnectionTestState
    var cancel: () -> Void = {}
    var retry: (() -> Void)?
    var detailsExpanded: Bool = false

    var body: some View {
        switch state {
        case .idle:
            EmptyView()

        case .testing(let progress):
            HStack(spacing: Theme.gapTight) {
                ConnectionTestSpinner()
                Text(progress.text)
                    .font(Theme.control)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                Button("Cancel", action: cancel)
                    .buttonStyle(.kalkiQuiet)
                    .help("Stop the connection test")
            }
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gapLabel)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(Theme.chipBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .strokeBorder(Theme.borderStrongWarm, lineWidth: Theme.hairline)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Testing connection: \(progress.text)")

        case .success(let success):
            SuccessPill(text: success.pillText)

        case .failure(let failure):
            ConnectionTestFailurePanel(
                failure: failure,
                retry: retry,
                initiallyExpanded: detailsExpanded
            )
        }
    }
}

// MARK: - Button

/// The secondary *Test Connection* action on its own.
///
/// Split out from ``ConnectionTestRow`` so the sheet footer can place the button on the action
/// line while a multi-line failure panel takes the line above it, without either of them being
/// rebuilt a second time somewhere else.
struct ConnectionTestButton: View {

    var isEnabled: Bool = true
    var disabledReason: String?
    var run: () -> Void

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        if isStatic {
            Text("Test Connection")
                .font(Theme.controlStrong)
                .foregroundColor(Theme.textPrimarySoft)
                .fixedSize()
                .padding(.horizontal, Theme.gutterTight)
                .padding(.vertical, ConnectionEditMetrics.fieldPaddingVertical)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                )
                .opacity(isEnabled ? 1 : 0.45)
        } else {
            Button(action: run) {
                Text("Test Connection").font(Theme.controlStrong)
            }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!isEnabled)
                .help(disabledReason ?? "Test these settings against the server without saving")
                .accessibilityLabel("Test connection")
        }
    }
}

// MARK: - Row

/// The Test Connection button with its live result beside it (2e).
///
/// The sheet composes the two halves itself so a failure panel can wrap over the full footer
/// width; this pairing is what the 2e state board renders, and what a reviewer compares.
struct ConnectionTestRow: View {

    let state: ConnectionTestState
    var isEnabled: Bool = true
    var disabledReason: String?
    var run: () -> Void
    var cancel: () -> Void = {}
    var detailsExpanded: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.gapInline) {
            ConnectionTestButton(isEnabled: isEnabled, disabledReason: disabledReason, run: run)

            ConnectionTestResultView(
                state: state,
                cancel: cancel,
                retry: run,
                detailsExpanded: detailsExpanded
            )

            // A failure panel fills the row; the pills sit left with the slack after them.
            if !state.isFailure { Spacer(minLength: 0) }
        }
    }
}
