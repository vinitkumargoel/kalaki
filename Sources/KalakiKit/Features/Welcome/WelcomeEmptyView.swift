import SwiftUI

/// Horizontal shake used when the pasteboard does not hold a connection string (design 2b).
/// Suppressed under Reduce Motion by the caller (NFR-2).
struct ShakeEffect: GeometryEffect {

    var travelDistance: CGFloat = 7
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: travelDistance * sin(animatableData * .pi * shakesPerUnit),
                y: 0
            )
        )
    }
}

/// Welcome window, no-connections state (design 2b · STATE-1 "no connections").
///
/// Every control is live: Add Connection opens the edit sheet, Paste connection string parses the
/// real pasteboard through ``MongoURI``, and Import… runs a real `ProfilesStore` import.
struct WelcomeEmptyView: View {

    @ObservedObject var model: WelcomeViewModel
    @ObservedObject private var actions = AppActions.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.statusIdle, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: 56, height: 56)
                Image(systemName: "plus")
                    .font(Theme.uiFixed(22))
                    .foregroundColor(Theme.statusIdle)
            }
            .accessibilityHidden(true)

            Text("No connections yet")
                .font(Theme.heading)
                .foregroundColor(Theme.textPrimary)
                .padding(.top, Theme.spacing14)

            Text("Add a server by URI or form. Passwords and keys never leave the macOS Keychain.")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondarySoft)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 280)
                .padding(.top, Theme.spacing4)

            AccentButton(
                "Add Connection",
                command: .newConnection,
                prominent: true,
                help: canAddConnection
                    ? "Create a new connection"
                    : ConnectionEditorLaunch.unavailableHelp,
                action: model.newConnection
            )
            .disabled(!canAddConnection)
            .padding(.top, Theme.spacing16)

            SecondaryButton(
                "Paste connection string",
                help: canAddConnection
                    ? "Read a MongoDB connection string from the clipboard and pre-fill the editor"
                    : ConnectionEditorLaunch.unavailableHelp
            ) {
                model.pasteConnectionString()
            }
            .disabled(!canAddConnection)
            .padding(.top, Theme.spacing10)
            .modifier(ShakeEffect(animatableData: CGFloat(model.shakeToken)))
            .animation(reduceMotion ? nil : .linear(duration: 0.28), value: model.shakeToken)

            if let pasteError = model.pasteError {
                HStack(spacing: Theme.spacing6) {
                    Image(systemName: MessageTone.error.symbol)
                        .font(Theme.monoTiny)
                        .accessibilityHidden(true)
                    Text(pasteError)
                        .font(Theme.footnote)
                        .multilineTextAlignment(.center)
                }
                .foregroundColor(Theme.errorText)
                .frame(maxWidth: 300)
                .padding(.top, Theme.spacing8)
                .accessibilityLabel("Error: \(pasteError)")
            }

            HStack(spacing: 0) {
                Text("or ")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondarySoft)
                Button("Import…", action: model.beginImport)
                    .buttonStyle(.kalakiQuiet)
                    .font(Theme.footnote)
                    .help("Import connections from a Compass, Studio 3T or Kalaki export file")
                Text(" from Compass, Studio 3T, or a Kalaki export")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondarySoft)
            }
            .padding(.top, Theme.spacing14)
        }
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No connections yet")
    }

    private var canAddConnection: Bool {
        _ = actions.enabledCommands  // observe registration changes
        return ConnectionEditorLaunch.isAvailable
    }
}
