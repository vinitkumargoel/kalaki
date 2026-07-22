import AppKit
import SwiftUI

/// SET-9 About.
struct AboutSettingsPane: View {

    var body: some View {
        SettingsPage(
            title: "About",
            subtitle: "What this build is, and what it is built on."
        ) {
            identityGroup
            sourceGroup
            acknowledgementsGroup
        }
    }

    // MARK: Identity

    private var identityGroup: some View {
        SettingsGroup(title: "Kalaki") {
            SettingsBlock(separated: false) {
                HStack(alignment: .top, spacing: Theme.spacing16) {
                    Image(nsImage: AppIcon.image(side: 128))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                        .accessibilityLabel("Kalaki app icon")

                    VStack(alignment: .leading, spacing: Theme.spacing4) {
                        Text("Kalaki")
                            .font(Theme.brandTitle)
                            .foregroundColor(Theme.textPrimary)
                        Text("Native macOS MongoDB explorer")
                            .font(Theme.footnote)
                            .foregroundColor(Theme.textSecondary)
                        MonoText(
                            "Version \(KalakiVersions.appVersion) · \(KalakiVersions.build)",
                            color: Theme.textSecondarySoft,
                            size: 11
                        )
                        MonoText(
                            "MongoKitten \(KalakiVersions.mongoKitten)",
                            color: Theme.textSecondarySoft,
                            size: 11
                        )
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Source

    private var sourceGroup: some View {
        SettingsGroup(title: "Source") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(
                        "Kalaki has no published repository yet, so this build points at the "
                        + "checkout it was compiled from rather than inventing a URL."
                    )
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                    MonoText(
                        KalakiVersions.sourceRoot.path,
                        color: Theme.textSecondarySoft,
                        size: 11
                    )

                    SecondaryButton(
                        "Show in Finder",
                        help: KalakiVersions.sourceRootExists
                            ? "Reveal \(KalakiVersions.sourceRoot.path)"
                            : "That checkout is no longer on this Mac"
                    ) {
                        SettingsActions.reveal(KalakiVersions.sourceRoot)
                    }
                    .disabled(!KalakiVersions.sourceRootExists)
                }
            }
        }
    }

    // MARK: Acknowledgements

    private var acknowledgementsGroup: some View {
        SettingsGroup(
            title: "Acknowledgements",
            note: "resolved by SwiftPM"
        ) {
            ForEach(Array(KalakiVersions.acknowledgements.enumerated()), id: \.element.id) { index, package in
                SettingsBlock(separated: index > 0) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spacing12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(package.name)
                                .font(Theme.control)
                                .foregroundColor(Theme.textPrimarySoft)
                            MonoText(package.url, color: Theme.textQuaternary, size: 10)
                        }
                        Spacer(minLength: Theme.spacing8)
                        MonoText(package.version, color: Theme.textSecondarySoft, size: 11)
                        Button {
                            if let url = URL(string: package.url) { SettingsActions.open(url) }
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(Theme.control)
                                .foregroundColor(Theme.accent)
                        }
                        .buttonStyle(.plain)
                        .help("Open \(package.url)")
                        .accessibilityLabel("Open the \(package.name) repository")
                    }
                }
            }
        }
    }
}

#Preview("About") {
    AboutSettingsPane()
        .frame(width: 640, height: 640)
}
