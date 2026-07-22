import SwiftUI

// MARK: - Environment badge

/// PROD / STG / DEV pill (PRD §3.1 "Env badges"; NAV-1, SHELL-3, CONN-3 — always visible
/// wherever a connection context exists).
struct EnvBadge: View {

    /// The three environments that get a badge. A profile with no environment renders nothing.
    enum Tone: String, CaseIterable, Identifiable, Sendable {
        case prod, staging, dev

        var id: String { rawValue }

        var label: String {
            switch self {
            case .prod: return "PROD"
            case .staging: return "STG"
            case .dev: return "DEV"
            }
        }

        /// Spoken by VoiceOver instead of the abbreviation.
        var accessibilityLabel: String {
            switch self {
            case .prod: return "Production environment"
            case .staging: return "Staging environment"
            case .dev: return "Development environment"
            }
        }

        var foreground: Color {
            switch self {
            case .prod: return Theme.envProdText
            case .staging: return Theme.envStagingText
            case .dev: return Theme.envDevText
            }
        }

        var background: Color {
            switch self {
            case .prod: return Theme.envProdBackground
            case .staging: return Theme.envStagingBackground
            case .dev: return Theme.envDevBackground
            }
        }

        /// Only staging carries a border in the design.
        var border: Color? {
            switch self {
            case .staging: return Theme.envStagingBorder
            default: return nil
            }
        }

        /// Parses the raw environment string stored on a `ConnectionProfile` (CONN-1).
        /// Returns `nil` for "none" / empty, which renders no badge at all.
        static func parse(_ raw: String?) -> Tone? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !raw.isEmpty else { return nil }
            switch raw {
            case "prod", "production": return .prod
            case "stg", "staging", "stage": return .staging
            case "dev", "development", "local": return .dev
            default: return nil
            }
        }
    }

    let tone: Tone

    init(_ tone: Tone) { self.tone = tone }

    /// Convenience for call sites holding the profile's raw environment string.
    init?(rawEnvironment: String?) {
        guard let tone = Tone.parse(rawEnvironment) else { return nil }
        self.tone = tone
    }

    var body: some View {
        Text(tone.label)
            .font(Theme.badge)
            .foregroundColor(tone.foreground)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                    .fill(tone.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                    .strokeBorder(tone.border ?? .clear, lineWidth: tone.border == nil ? 0 : Theme.hairline)
            )
            .accessibilityLabel(tone.accessibilityLabel)
    }
}

// MARK: - Outline badges

/// Small hollow badge used for READ-ONLY and VIEW markers (design 1a / 2a / 2f).
struct OutlineBadge: View {
    let text: String
    let accessibilityText: String
    var help: String?

    var body: some View {
        let badge = Text(text)
            .font(Theme.badgeSmall)
            .foregroundColor(Theme.textSecondarySoft)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                    .strokeBorder(Theme.statusIdle, lineWidth: Theme.hairline)
            )
            .accessibilityLabel(accessibilityText)

        if let help {
            badge.help(help)
        } else {
            badge
        }
    }
}

/// READ-ONLY marker (CONN-8). Its tooltip is the explanation the PRD requires next to every
/// disabled mutating control.
struct ReadOnlyBadge: View {
    /// `true` renders the long form used in list rows with room (CONN-3).
    var expanded: Bool = false

    var body: some View {
        OutlineBadge(
            text: expanded ? "READ-ONLY" : "RO",
            accessibilityText: "Read-only connection",
            help: "This connection is read-only. Inserts, edits, deletes and schema changes are disabled."
        )
    }
}

/// VIEW marker shown instead of a document count for MongoDB views (NAV-1, DBOV-3).
struct ViewBadge: View {
    var body: some View {
        OutlineBadge(
            text: "VIEW",
            accessibilityText: "MongoDB view",
            help: "A MongoDB view — a stored aggregation pipeline, not a collection."
        )
    }
}

// MARK: - Previews

#Preview("Badges") {
    HStack(spacing: 10) {
        EnvBadge(.prod)
        EnvBadge(.staging)
        EnvBadge(.dev)
        ReadOnlyBadge()
        ReadOnlyBadge(expanded: true)
        ViewBadge()
    }
    .padding(20)
    .background(Theme.contentBackground)
}
