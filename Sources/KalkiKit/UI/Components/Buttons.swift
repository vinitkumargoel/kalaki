import SwiftUI

// MARK: - Styles

/// Filled accent pill — the primary action in every toolbar, sheet footer and empty state
/// (design 1a "Run", 2a "Connect", 2f "＋ New Collection").
struct AccentButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, prominent: prominent)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let prominent: Bool

        var body: some View {
            configuration.label
                .font(prominent ? Theme.bodyStrong : Theme.controlStrong)
                .foregroundColor(.white)
                .padding(.horizontal, prominent ? 14 : 12)
                .padding(.vertical, prominent ? 6 : 5)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(configuration.isPressed ? Theme.accentDark : Theme.accent)
                )
                // `.compositingGroup()` is what makes this *one* control at 40 % rather than a
                // label at 40 % sitting on a fill at 40 %. Without it SwiftUI fades each layer
                // separately, so the white label blends into its own washed-out fill and the
                // button reads as half-enabled — the exact thing visual.html §8 forbids.
                .compositingGroup()
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
    }
}

/// Bordered white pill — secondary actions (design 1a "＋ Insert", 2d "Cancel").
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(Theme.control)
                .foregroundColor(Theme.textPrimarySoft)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(configuration.isPressed ? Theme.tabStripBackground : Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                )
                // Border, fill and label fade as one — see ``AccentButtonStyle``.
                .compositingGroup()
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Rectangle())
        }
    }
}

/// Filled red pill. **Destructive intent only** (PRD §3.1) — `ConfirmCenter` is its only
/// legitimate home.
struct DestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.destructiveText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(Theme.destructive.opacity(configuration.isPressed ? 0.82 : 1))
                )
                // See ``AccentButtonStyle`` — a destructive button that is still armed-looking
                // while disabled is the worst place in the app to get this wrong.
                .compositingGroup()
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
    }
}

/// Text-only accent action — inline links such as 2f's "refresh" and 2b's "Import…".
struct QuietButtonStyle: ButtonStyle {
    var tone: Color?

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, tone: tone)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let tone: Color?

        var body: some View {
            configuration.label
                .font(Theme.controlStrong)
                .foregroundColor(tone ?? Theme.accent)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Rectangle())
        }
    }
}

/// Square bordered control for icon-only actions (design 1a "⟳").
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(Theme.control)
                .foregroundColor(Theme.textPrimarySoft)
                .frame(minWidth: 24)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(configuration.isPressed ? Theme.tabStripBackground : Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                )
                // Border, fill and label fade as one — see ``AccentButtonStyle``.
                .compositingGroup()
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Rectangle())
        }
    }
}

extension ButtonStyle where Self == AccentButtonStyle {
    static var kalkiAccent: AccentButtonStyle { AccentButtonStyle() }
    static var kalkiAccentProminent: AccentButtonStyle { AccentButtonStyle(prominent: true) }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var kalkiSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

extension ButtonStyle where Self == DestructiveButtonStyle {
    static var kalkiDestructive: DestructiveButtonStyle { DestructiveButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var kalkiQuiet: QuietButtonStyle { QuietButtonStyle() }
    static func kalkiQuiet(tone: Color) -> QuietButtonStyle { QuietButtonStyle(tone: tone) }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var kalkiIcon: IconButtonStyle { IconButtonStyle() }
}

// MARK: - Ready-made buttons

/// Primary pill with an optional inline `KeyHint` (design 2a "Connect ↩", 1a "Run ⌘↩").
struct AccentButton: View {
    let title: String
    var command: AppCommand?
    var shortcutText: String?
    var prominent: Bool = false
    var help: String?
    let action: () -> Void

    init(
        _ title: String,
        command: AppCommand? = nil,
        shortcutText: String? = nil,
        prominent: Bool = false,
        help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.command = command
        self.shortcutText = shortcutText
        self.prominent = prominent
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.spacing6) {
                Text(title)
                if let hint { KeyHint(hint, onAccent: true) }
            }
        }
        .buttonStyle(AccentButtonStyle(prominent: prominent))
        .help(help ?? title)
    }

    private var hint: String? { shortcutText ?? command.flatMap { Shortcuts.display(for: $0) } }
}

/// Bordered secondary pill with an optional inline `KeyHint`.
struct SecondaryButton: View {
    let title: String
    var command: AppCommand?
    var shortcutText: String?
    var help: String?
    let action: () -> Void

    init(
        _ title: String,
        command: AppCommand? = nil,
        shortcutText: String? = nil,
        help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.command = command
        self.shortcutText = shortcutText
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.spacing6) {
                Text(title)
                if let hint { KeyHint(hint) }
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .help(help ?? title)
    }

    private var hint: String? { shortcutText ?? command.flatMap { Shortcuts.display(for: $0) } }
}

/// Icon-only control. `help` is mandatory — it is both the tooltip and the VoiceOver label
/// (ORCHESTRATION §6, NFR-2), and visual.html §6 requires that every icon-only control has one
/// *and* that the same command exists in a menu with its full label.
///
/// The glyph is drawn at ``Theme/iconToolbar``; §6's "a 12 px icon still gets a 24 × 24 hit area"
/// comes from ``IconButtonStyle``'s own `minWidth: 24` and padding, which is why this view does
/// not add a box of its own — two nested hit targets would make the control half as tall again.
struct IconButton: View {
    let icon: Icon
    let help: String
    var size: CGFloat = Theme.iconToolbar
    var action: () -> Void

    init(_ icon: Icon, help: String, size: CGFloat = Theme.iconToolbar,
         action: @escaping () -> Void) {
        self.icon = icon
        self.help = help
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            IconView(icon, size: size)
        }
        .buttonStyle(IconButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

#Preview("Buttons") {
    VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
            AccentButton("Run", command: .runQuery) {}
            AccentButton("Add Connection", command: .newConnection, prominent: true) {}
            SecondaryButton("Insert", command: .insertDocument) {}
            SecondaryButton("Export") {}
            IconButton(.refresh, help: "Refresh") {}
        }
        HStack(spacing: 10) {
            AccentButton("Run", command: .runQuery) {}.disabled(true)
            SecondaryButton("Export") {}.disabled(true)
            Button("Drop Collection") {}.buttonStyle(.kalkiDestructive)
            Button("refresh") {}.buttonStyle(.kalkiQuiet)
        }
    }
    .padding(20)
    .background(Theme.contentBackground)
}
