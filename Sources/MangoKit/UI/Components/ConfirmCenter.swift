import SwiftUI

// MARK: - Choices

/// Outcome of the unsaved-changes guard (STATE-9).
enum UnsavedChoice: String, Sendable {
    case save, discard, cancel
}

/// Internal resolution of any confirmation sheet.
enum ConfirmOutcome: String, Sendable {
    case confirm, cancel, save, discard
}

// MARK: - Request

/// One queued dialog. Value type plus a resolver, so the view layer stays stateless.
final class ConfirmRequest: Identifiable, Equatable {

    enum Style: Equatable {
        /// STATE-4 destructive confirmation. Red confirm button.
        case destructive
        /// STATE-9 unsaved-changes triad.
        case unsavedChanges
    }

    let id = UUID()
    let style: Style
    let title: String
    let message: String
    let confirmLabel: String
    /// Live count line, e.g. "1,284 documents match the current filter." (CRUD-5).
    let countText: String?
    /// When set, the confirm button stays disabled until the user types this exact string
    /// (STATE-4: drop database).
    let typeToConfirm: String?
    /// PROD banner strip plus a 1.5 s enable delay (STATE-4).
    let prodWeight: Bool

    private var resolve: ((ConfirmOutcome) -> Void)?

    init(
        style: Style,
        title: String,
        message: String,
        confirmLabel: String,
        countText: String? = nil,
        typeToConfirm: String? = nil,
        prodWeight: Bool = false,
        resolve: @escaping (ConfirmOutcome) -> Void
    ) {
        self.style = style
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
        self.countText = countText
        self.typeToConfirm = typeToConfirm
        self.prodWeight = prodWeight
        self.resolve = resolve
    }

    /// The two STATE-4 gates, as a pure function so both the view and the tests use the same
    /// rule: the typed string must match, and a PROD dialog must have served its 1.5 s beat.
    func confirmEnabled(typed: String, prodUnlocked: Bool) -> Bool {
        let typeGate = typeToConfirm.map { $0 == typed } ?? true
        let prodGate = !prodWeight || prodUnlocked
        return typeGate && prodGate
    }

    /// Resolves exactly once; later calls are ignored so a sheet dismissal cannot double-resume
    /// a continuation.
    func finish(_ outcome: ConfirmOutcome) {
        guard let resolve else { return }
        self.resolve = nil
        resolve(outcome)
    }

    var isResolved: Bool { resolve == nil }

    static func == (lhs: ConfirmRequest, rhs: ConfirmRequest) -> Bool { lhs.id == rhs.id }
}

// MARK: - Center

/// App-wide confirmation system (STATE-4, STATE-9).
///
/// `await ConfirmCenter.shared.destructive(…)` suspends until the user answers, so a caller
/// reads like a straight line:
///
/// ```swift
/// guard await ConfirmCenter.shared.destructive(
///     title: "Drop database?",
///     message: "This permanently deletes shop and everything in it.",
///     confirmLabel: "Drop Database",
///     typeToConfirm: "shop",
///     prodWeight: profile.isProduction
/// ) else { return }
/// ```
@MainActor
final class ConfirmCenter: ObservableObject {

    static let shared = ConfirmCenter()

    /// The dialog currently on screen.
    @Published private(set) var current: ConfirmRequest?

    /// Requests waiting behind `current`.
    @Published private(set) var queue: [ConfirmRequest] = []

    /// How many dialogs are waiting behind the visible one.
    var queuedCount: Int { queue.count }

    /// PROD enable delay; overridable so tests need not wait 1.5 real seconds.
    var prodDelaySeconds: TimeInterval = Theme.prodConfirmDelaySeconds

    init() {}

    // MARK: Contract API

    /// Returns `true` if confirmed.
    /// - Parameters:
    ///   - typeToConfirm: the user must type this string before the button enables.
    ///   - prodWeight: PROD banner strip + 1.5 s enable delay (STATE-4).
    func destructive(
        title: String,
        message: String,
        confirmLabel: String,
        countText: String? = nil,
        typeToConfirm: String? = nil,
        prodWeight: Bool = false
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            enqueue(
                ConfirmRequest(
                    style: .destructive,
                    title: title,
                    message: message,
                    confirmLabel: confirmLabel,
                    countText: countText,
                    typeToConfirm: typeToConfirm,
                    prodWeight: prodWeight
                ) { outcome in
                    continuation.resume(returning: outcome == .confirm)
                }
            )
        }
    }

    /// Save / Discard / Cancel guard shown when an editor closes dirty (STATE-9).
    func unsavedChanges(itemName: String) async -> UnsavedChoice {
        await withCheckedContinuation { continuation in
            enqueue(
                ConfirmRequest(
                    style: .unsavedChanges,
                    title: "Save changes to \(itemName)?",
                    message: "Your changes will be lost if you don't save them.",
                    confirmLabel: "Save"
                ) { outcome in
                    switch outcome {
                    case .save, .confirm: continuation.resume(returning: .save)
                    case .discard: continuation.resume(returning: .discard)
                    case .cancel: continuation.resume(returning: .cancel)
                    }
                }
            )
        }
    }

    // MARK: Queue

    private func enqueue(_ request: ConfirmRequest) {
        if current == nil {
            current = request
        } else {
            queue.append(request)
        }
    }

    /// Resolves the visible dialog and presents the next queued one.
    func resolve(_ outcome: ConfirmOutcome) {
        let request = current
        current = queue.isEmpty ? nil : queue.removeFirst()
        request?.finish(outcome)
    }

    /// Sheet dismissal by any route (Esc, ⌘W, clicking away) counts as Cancel.
    func cancelCurrent() { resolve(.cancel) }
}

// MARK: - Dialog view

/// The confirmation sheet itself. Rendered by `ConfirmHost` in the app and directly by the
/// snapshot cases, which is why every variable state is injectable.
struct ConfirmDialogView: View {

    let request: ConfirmRequest
    var resolve: (ConfirmOutcome) -> Void
    /// Overrides the PROD enable delay (tests shorten it; snapshots render the locked state).
    var prodDelaySeconds: TimeInterval = Theme.prodConfirmDelaySeconds

    @State private var typed: String
    @State private var prodUnlocked: Bool

    /// - Parameters:
    ///   - initialInput: seeds the type-to-confirm field, so a snapshot can show the satisfied
    ///     variant without depending on `onAppear` firing inside `ImageRenderer`.
    ///   - prodUnlocked: seeds the PROD beat for the same reason.
    init(
        request: ConfirmRequest,
        resolve: @escaping (ConfirmOutcome) -> Void,
        initialInput: String = "",
        prodUnlocked: Bool = false,
        prodDelaySeconds: TimeInterval = Theme.prodConfirmDelaySeconds
    ) {
        self.request = request
        self.resolve = resolve
        self.prodDelaySeconds = prodDelaySeconds
        _typed = State(initialValue: initialInput)
        _prodUnlocked = State(initialValue: prodUnlocked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if request.prodWeight {
                prodStrip
            }

            VStack(alignment: .leading, spacing: Theme.spacing8) {
                Text(request.title)
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)

                Text(request.message)
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let countText = request.countText {
                    MonoText(countText, color: Theme.textPrimarySoft, size: 11.5)
                }

                if let typeToConfirm = request.typeToConfirm {
                    VStack(alignment: .leading, spacing: Theme.spacing4) {
                        Text("Type \(typeToConfirm) to confirm")
                            .font(Theme.footnote)
                            .foregroundColor(Theme.textSecondary)
                        TextField("", text: $typed)
                            .mangoField(mono: true)
                            .frame(width: 240)
                            .accessibilityLabel("Type \(typeToConfirm) to confirm")
                    }
                    .padding(.top, Theme.spacing4)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)

            footer
        }
        .frame(width: Theme.confirmWidth)
        .background(Theme.sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .onAppear { startProdDelay() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(request.title). \(request.message)")
    }

    // MARK: Pieces

    private var prodStrip: some View {
        HStack(spacing: Theme.spacing8) {
            EnvBadge(.prod)
            Text("This is a production connection. Take a second look.")
                .font(Theme.controlStrong)
                .foregroundColor(Theme.envProdText)
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, Theme.spacing8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.envProdBackground)
        .accessibilityLabel("Warning: this is a production connection")
    }

    private var footer: some View {
        HStack(spacing: Theme.spacing8) {
            if !prodEnabled {
                Text(lockNote)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
            }

            Spacer()

            if request.style == .unsavedChanges {
                Button("Don't Save") { resolve(.discard) }
                    .buttonStyle(.mangoSecondary)
                    .help("Close without saving your changes")
            }

            Button("Cancel") { resolve(.cancel) }
                .buttonStyle(.mangoSecondary)
                .keyboardShortcut(.cancelAction)
                .help("Leave everything as it is")

            switch request.style {
            case .destructive:
                Button(request.confirmLabel) { resolve(.confirm) }
                    .buttonStyle(.mangoDestructive)
                    .disabled(!confirmEnabled)
                    .help(confirmHelp)
            case .unsavedChanges:
                Button(request.confirmLabel) { resolve(.save) }
                    .buttonStyle(.mangoAccentProminent)
                    .keyboardShortcut(.defaultAction)
                    .help("Save your changes and close")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .background(Theme.sheetFooterBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderStrongWarm).frame(height: Theme.hairline)
        }
    }

    // MARK: Gates

    private var typeGateSatisfied: Bool {
        guard let expected = request.typeToConfirm else { return true }
        return typed == expected
    }

    private var prodEnabled: Bool { !request.prodWeight || prodUnlocked }

    private var confirmEnabled: Bool {
        request.confirmEnabled(typed: typed, prodUnlocked: prodUnlocked)
    }

    private var lockNote: String {
        String(
            format: "Enabling in %.1f s…",
            prodDelaySeconds
        )
    }

    private var confirmHelp: String {
        if !prodEnabled {
            return "Production safeguard — this button enables a moment after the dialog opens."
        }
        if let expected = request.typeToConfirm, !typeGateSatisfied {
            return "Type \(expected) above to enable this button."
        }
        return request.confirmLabel
    }

    private func startProdDelay() {
        guard request.prodWeight, !prodUnlocked else { return }
        let seconds = prodDelaySeconds
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            prodUnlocked = true
        }
    }
}

// MARK: - Host

private struct ConfirmHost: ViewModifier {
    @ObservedObject private var center = ConfirmCenter.shared

    func body(content: Content) -> some View {
        content.sheet(
            item: Binding(
                get: { center.current },
                set: { if $0 == nil { center.cancelCurrent() } }
            )
        ) { request in
            ConfirmDialogView(
                request: request,
                resolve: { center.resolve($0) },
                prodDelaySeconds: center.prodDelaySeconds
            )
        }
    }
}

extension View {
    /// Installs the app's confirmation sheet in this window.
    func confirmHost() -> some View { modifier(ConfirmHost()) }
}

#Preview("Confirmations") {
    VStack(spacing: 16) {
        ConfirmDialogView(
            request: ConfirmRequest(
                style: .destructive,
                title: "Delete 3 documents?",
                message: "This permanently removes the selected documents from shop.orders.",
                confirmLabel: "Delete 3 Documents",
                countText: "3 of 1,248,003 documents selected"
            ) { _ in },
            resolve: { _ in }
        )
        ConfirmDialogView(
            request: ConfirmRequest(
                style: .destructive,
                title: "Drop database shop?",
                message: "This permanently deletes shop and all 7 collections inside it.",
                confirmLabel: "Drop Database",
                typeToConfirm: "shop",
                prodWeight: true
            ) { _ in },
            resolve: { _ in }
        )
    }
    .padding(20)
    .background(Theme.sheetScrim)
}
