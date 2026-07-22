import AppKit
import SwiftUI

/// STATE-3 / STATE-6 banner. One component, four tones — red is deliberately absent.
///
/// `detail` is the raw server text: collapsed behind "Details ⌄" (design 2e) and copyable, so an
/// error is never merely printed and swallowed.
struct MessageBanner: View {

    let tone: MessageTone
    let text: String
    var detail: String?
    var retryTitle: String = "Retry"
    var retry: (() -> Void)?
    var dismiss: (() -> Void)?
    /// Opens the "Details ⌄" disclosure straight away — used where the raw server text is the
    /// point (a failed connection test) and by the snapshot of that state.
    var initiallyExpanded: Bool = false

    /// `nil` until the user touches the disclosure, so `initiallyExpanded` decides the first
    /// render. (A seeded `@State` would need `onAppear`, which `ImageRenderer` never runs.)
    @State private var expandedOverride: Bool?

    private var showDetail: Bool { expandedOverride ?? initiallyExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
                Image(systemName: tone.symbol)
                    .font(Theme.control)
                    .foregroundColor(tone.foreground)
                    .accessibilityHidden(true)

                Text(text)
                    .font(Theme.control)
                    .foregroundColor(tone.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                Spacer(minLength: Theme.spacing8)

                if detail != nil {
                    Button {
                        expandedOverride = !showDetail
                    } label: {
                        HStack(spacing: 3) {
                            Text("Details")
                            Image(systemName: showDetail ? "chevron.up" : "chevron.down")
                                .font(Theme.monoTiny)
                        }
                    }
                    .buttonStyle(.kalakiQuiet(tone: tone.foreground))
                    .help(showDetail ? "Hide the raw error" : "Show the raw error")
                }

                if let retry {
                    Button(retryTitle, action: retry)
                        .buttonStyle(.kalakiQuiet(tone: tone.foreground))
                        .help("Try the failed operation again")
                }

                if let dismiss {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(Theme.monoTiny)
                    }
                    .buttonStyle(.kalakiQuiet(tone: tone.foreground))
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss this message")
                }
            }

            if showDetail, let detail {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    Text(detail)
                        .font(Theme.monoSmall)
                        .foregroundColor(tone == .error ? Theme.errorTextSoft : tone.foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Copy error") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\(text)\n\n\(detail)", forType: .string)
                        ToastCenter.shared.success("Error copied")
                    }
                    .buttonStyle(.kalakiQuiet(tone: tone.foreground))
                    .help("Copy the message and the raw server error to the clipboard")
                }
            }
        }
        .padding(.horizontal, Theme.spacing10)
        .padding(.vertical, Theme.spacing8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(tone.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(tone.border, lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tone.accessibilityPrefix): \(text)")
    }
}

/// Burnt-orange error banner (STATE-3). Never red — red is destructive intent only.
struct ErrorBanner: View {
    let text: String
    var detail: String?
    var retry: (() -> Void)?
    var dismiss: (() -> Void)?
    var initiallyExpanded: Bool = false

    init(
        text: String,
        detail: String? = nil,
        retry: (() -> Void)? = nil,
        dismiss: (() -> Void)? = nil,
        initiallyExpanded: Bool = false
    ) {
        self.text = text
        self.detail = detail
        self.retry = retry
        self.dismiss = dismiss
        self.initiallyExpanded = initiallyExpanded
    }

    var body: some View {
        MessageBanner(
            tone: .error,
            text: text,
            detail: detail,
            retry: retry,
            dismiss: dismiss,
            initiallyExpanded: initiallyExpanded
        )
    }
}

/// Slim amber strip under the toolbar while a session reconnects (STATE-6).
struct ReconnectBanner: View {
    let connectionName: String
    let attempt: Int
    var cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            StatusDot(.reconnecting, size: Theme.statusDotSizeSmall)
            Text("Connection lost — reconnecting to \(connectionName) (attempt \(attempt))…")
                .font(Theme.footnote)
                .foregroundColor(Theme.warningText)
            Spacer()
            if let cancel {
                Button("Stop", action: cancel)
                    .buttonStyle(.kalakiQuiet(tone: Theme.warningText))
                    .help("Stop retrying and leave the connection disconnected")
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .frame(height: Theme.headerRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warningBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.warningBorder).frame(height: Theme.hairline)
        }
        .accessibilityLabel("Connection lost, reconnecting to \(connectionName), attempt \(attempt)")
    }
}

/// Green success pill (design 2e SUCCESS row, STATE-10).
struct SuccessPill: View {
    let text: String

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            Image(systemName: "checkmark")
                .font(Theme.controlStrong)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.control)
                .textSelection(.enabled)
        }
        .foregroundColor(Theme.successText)
        .padding(.horizontal, Theme.spacing10)
        .padding(.vertical, Theme.spacing4)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.successBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.successBorder, lineWidth: Theme.hairline)
        )
        .accessibilityLabel("Success: \(text)")
    }
}

/// Amber staleness note with an inline refresh action (STATE-7, DBOV-2).
struct StalenessNote: View {
    let text: String
    var refresh: () -> Void

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            Text(text)
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Button("refresh", action: refresh)
                .buttonStyle(.kalakiQuiet)
                .help("Recompute these statistics from the server now")
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.stalenessRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
    }
}

#Preview("Banners") {
    VStack(spacing: 10) {
        ErrorBanner(
            text: "Authentication failed for user \"app_rw\" (SCRAM-SHA-256).",
            detail: "command find requires authentication (code 13)",
            retry: {}
        )
        MessageBanner(tone: .warning, text: "Count is estimated — the exact count took longer than 5 s.")
        MessageBanner(tone: .success, text: "Index placedAt_-1 created.")
        ReconnectBanner(connectionName: "acme-staging", attempt: 2, cancel: {})
        SuccessPill(text: "MongoDB 8.0.4 · rs0 (3 members) · 42 ms")
        StalenessNote(text: "Stats refreshed 4 min ago —") {}
    }
    .padding(20)
    .frame(width: 560)
    .background(Theme.contentBackground)
}
