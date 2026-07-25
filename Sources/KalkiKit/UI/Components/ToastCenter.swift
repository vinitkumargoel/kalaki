import SwiftUI

// MARK: - Model

/// One toast (STATE-5).
struct Toast: Identifiable, Equatable {

    /// A trailing button inside the toast — "Reveal" after an export (IMPEX-1), "Undo", …
    struct Action {
        let label: String
        let run: () -> Void
    }

    let id = UUID()
    let tone: MessageTone
    let message: String
    let action: Action?
    let createdAt: Date

    /// Errors are sticky and must be dismissed by hand (STATE-5).
    var isSticky: Bool { tone == .error }

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

// MARK: - Center

/// App-wide toast queue (STATE-5).
///
/// Top-right of the window, stacking, success/warning auto-dismiss after 4 s, error sticky with
/// a ×, at most three visible with a "+N more" collapse counter.
@MainActor
final class ToastCenter: ObservableObject {

    static let shared = ToastCenter()

    /// Everything currently queued, oldest first.
    @Published private(set) var toasts: [Toast] = []

    /// Auto-dismiss delay; overridable so tests do not have to wait four real seconds.
    var autoDismissSeconds: TimeInterval = Theme.toastAutoDismissSeconds

    /// How many toasts render before the stack collapses into a counter.
    let maxVisible = Theme.toastMaxVisible

    private var timers: [UUID: Task<Void, Never>] = [:]

    init() {}

    // MARK: Contract API

    func success(_ msg: String, action: (label: String, run: () -> Void)? = nil) {
        post(tone: .success, message: msg, action: action)
    }

    func warning(_ msg: String, action: (label: String, run: () -> Void)? = nil) {
        post(tone: .warning, message: msg, action: action)
    }

    /// Errors are sticky: they stay until the user dismisses them.
    func error(_ msg: String, action: (label: String, run: () -> Void)? = nil) {
        post(tone: .error, message: msg, action: action)
    }

    func info(_ msg: String, action: (label: String, run: () -> Void)? = nil) {
        post(tone: .neutral, message: msg, action: action)
    }

    // MARK: Queue

    @discardableResult
    func post(
        tone: MessageTone,
        message: String,
        action: (label: String, run: () -> Void)? = nil
    ) -> UUID {
        let toast = Toast(
            tone: tone,
            message: message,
            action: action.map { Toast.Action(label: $0.label, run: $0.run) },
            createdAt: Date()
        )
        toasts.append(toast)

        if !toast.isSticky {
            let id = toast.id
            let delay = autoDismissSeconds
            timers[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.dismiss(id)
            }
        }
        return toast.id
    }

    func dismiss(_ id: UUID) {
        timers[id]?.cancel()
        timers[id] = nil
        toasts.removeAll { $0.id == id }
    }

    func dismissAll() {
        for task in timers.values { task.cancel() }
        timers.removeAll()
        toasts.removeAll()
    }

    /// The three newest toasts — what the host actually draws.
    var visible: [Toast] { Array(toasts.suffix(maxVisible)) }

    /// How many are hidden behind the "+N more" counter.
    var hiddenCount: Int { max(0, toasts.count - maxVisible) }
}

// MARK: - Views

/// A single toast card.
struct ToastView: View {

    let toast: Toast
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
            IconView(toast.tone.icon, size: Theme.iconChrome)
                .foregroundColor(toast.tone.foreground)

            Text(toast.message)
                .font(Theme.control)
                .foregroundColor(toast.tone.foreground)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: Theme.spacing6)

            if let action = toast.action {
                Button(action.label) {
                    action.run()
                    dismiss()
                }
                .buttonStyle(.kalkiQuiet(tone: toast.tone.foreground))
                .help(action.label)
            }

            if toast.isSticky {
                Button(action: dismiss) {
                    IconView(.close, size: Theme.iconRow)
                }
                .buttonStyle(.kalkiQuiet(tone: toast.tone.foreground))
                .help("Dismiss this message")
                .accessibilityLabel("Dismiss this message")
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .padding(.vertical, Theme.spacing8)
        .frame(width: Theme.toastWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(toast.tone.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(toast.tone.border, lineWidth: Theme.hairline)
        )
        .shadow(
            color: Theme.floatingShadow.color,
            radius: Theme.floatingShadow.radius,
            y: Theme.floatingShadow.y
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(toast.tone.accessibilityPrefix): \(toast.message)")
    }
}

/// The top-right stack. Rendered standalone by the snapshot cases and by `ToastHost` inside
/// every window.
struct ToastStackView: View {

    @ObservedObject var center: ToastCenter
    var reduceMotion: Bool = false

    var body: some View {
        VStack(alignment: .trailing, spacing: Theme.spacing8) {
            ForEach(center.visible) { toast in
                ToastView(toast: toast) { center.dismiss(toast.id) }
                    // §5 gives arrival and departure different lengths — 140 ms in, 200 ms out —
                    // so each half of the transition carries its own animation rather than both
                    // inheriting one duration from the enclosing `.animation`.
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity)
                                    .animation(Motion.animation(.toastIn, reduceMotion: false)),
                                removal: .opacity
                                    .animation(Motion.animation(.toastOut, reduceMotion: false))
                            )
                    )
            }

            if center.hiddenCount > 0 {
                Button {
                    center.dismissAll()
                } label: {
                    Text("+\(center.hiddenCount) more — dismiss all")
                        .font(Theme.caption)
                }
                .buttonStyle(.kalkiQuiet(tone: Theme.textSecondary))
                .help("Dismiss every queued message")
            }
        }
        .padding(Theme.spacing12)
        .kalkiAnimation(.toastIn, reduceMotion: reduceMotion, value: center.toasts)
    }
}

/// Window-root overlay that hosts the toast stack (STATE-5: "top-right of window").
private struct ToastHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var center = ToastCenter.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            ToastStackView(center: center, reduceMotion: reduceMotion)
                .allowsHitTesting(!center.toasts.isEmpty)
        }
    }
}

extension View {
    /// Installs the app's toast stack in this window's top-right corner.
    func toastHost() -> some View { modifier(ToastHost()) }
}

#Preview("Toasts") {
    let center = ToastCenter()
    center.success("Inserted 1 document", action: (label: "Reveal", run: {}))
    center.warning("Count is estimated — exact count exceeded 5 s")
    center.error("Export failed: permission denied on shop.orders")
    return ToastStackView(center: center)
        .frame(width: 380, height: 260, alignment: .topTrailing)
        .background(Theme.contentBackground)
}
