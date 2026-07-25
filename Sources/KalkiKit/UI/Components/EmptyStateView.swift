import SwiftUI

/// STATE-1 empty state: dashed icon medallion, one-line explanation, primary CTA
/// (design 2b "No connections yet").
///
/// Every empty state in the app renders through this component so they cannot drift apart.
struct EmptyStateView: View {

    /// Optional call to action rendered as the accent pill.
    struct CTA {
        let title: String
        var command: AppCommand?
        var shortcutText: String?
        let action: () -> Void

        init(
            _ title: String,
            command: AppCommand? = nil,
            shortcutText: String? = nil,
            action: @escaping () -> Void
        ) {
            self.title = title
            self.command = command
            self.shortcutText = shortcutText
            self.action = action
        }
    }

    /// Optional secondary, bordered action under the CTA.
    struct SecondaryAction {
        let title: String
        let action: () -> Void

        init(_ title: String, action: @escaping () -> Void) {
            self.title = title
            self.action = action
        }
    }

    let icon: Icon
    let title: String
    let message: String
    var cta: CTA?
    var secondary: SecondaryAction?
    /// Extra line under the actions — e.g. the active filter on a zero-result query (STATE-1).
    var footnote: String?

    init(
        icon: Icon,
        title: String,
        message: String,
        cta: CTA? = nil,
        secondary: SecondaryAction? = nil,
        footnote: String? = nil
    ) {
        self.icon = icon
        self.title = title
        self.message = message
        self.cta = cta
        self.secondary = secondary
        self.footnote = footnote
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .strokeBorder(
                        Theme.borderStrong,
                        style: StrokeStyle(lineWidth: Theme.hairline, dash: [4, 3])
                    )
                    .frame(width: Theme.emptyStateMedallion, height: Theme.emptyStateMedallion)
                // §6: the empty state is the one place a glyph is drawn this large, and the one
                // tone quieter than the text it sits above — the medallion is the emphasis, the
                // glyph inside it only has to name the thing that is missing.
                IconView(icon, size: Theme.iconEmpty)
                    .foregroundColor(Theme.textQuaternary)
            }
            .accessibilityHidden(true)

            Text(title)
                .font(Theme.heading)
                .foregroundColor(Theme.textPrimary)
                .padding(.top, Theme.spacing14)

            Text(message)
                .font(Theme.body)
                .foregroundColor(Theme.textSecondarySoft)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 300)
                .padding(.top, Theme.spacing4)

            if let cta {
                AccentButton(
                    cta.title,
                    command: cta.command,
                    shortcutText: cta.shortcutText,
                    prominent: true,
                    action: cta.action
                )
                .padding(.top, Theme.spacing16)
            }

            if let secondary {
                SecondaryButton(secondary.title, action: secondary.action)
                    .padding(.top, Theme.spacing10)
            }

            if let footnote {
                Text(footnote)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondarySoft)
                    .multilineTextAlignment(.center)
                    .padding(.top, Theme.spacing14)
            }
        }
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title). \(message)")
    }
}

#Preview("Empty state") {
    EmptyStateView(
        icon: .plus,
        title: "No connections yet",
        message: "Add a server by URI or form. Passwords and keys never leave the macOS Keychain.",
        cta: .init("Add Connection", command: .newConnection) {},
        secondary: .init("Paste connection string") {},
        footnote: "or Import… from Compass, Studio 3T, or a Kalki export"
    )
    .frame(width: 444, height: 470)
    .background(Theme.contentBackground)
}
