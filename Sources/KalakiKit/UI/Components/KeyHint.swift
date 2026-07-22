import SwiftUI

/// Inline shortcut hint — mono 10 pt `#A5A5AA` (PRD §3.1 "Shortcut hints … everywhere an
/// action lives").
///
/// Prefer the `AppCommand` initialiser: it reads the binding out of the `Shortcuts` registry, so
/// a hint can never claim a key the menu bar does not actually bind.
struct KeyHint: View {

    let text: String
    /// On a filled accent surface the hint is white at 75 % rather than grey (design 2a).
    var onAccent: Bool = false

    init(_ text: String, onAccent: Bool = false) {
        self.text = text
        self.onAccent = onAccent
    }

    /// Renders the registered shortcut for `command`, or nothing when it has none.
    init?(_ command: AppCommand, onAccent: Bool = false) {
        guard let display = Shortcuts.display(for: command) else { return nil }
        self.text = display
        self.onAccent = onAccent
    }

    var body: some View {
        Text(text)
            .font(Theme.keyHintFont)
            .foregroundColor(onAccent ? Color.white.opacity(0.75) : Theme.shortcutHint)
            .accessibilityLabel("Keyboard shortcut \(KeyHint.spoken(text))")
    }

    /// Turns `⌘⇧O` into "Command Shift O" for VoiceOver (NFR-2).
    static func spoken(_ display: String) -> String {
        var words: [String] = []
        var remainder = ""
        for character in display {
            switch character {
            case "⌘": words.append("Command")
            case "⇧": words.append("Shift")
            case "⌥": words.append("Option")
            case "⌃": words.append("Control")
            case "↩": words.append("Return")
            case "⌫": words.append("Delete")
            case "⇥": words.append("Tab")
            default: remainder.append(character)
            }
        }
        if !remainder.isEmpty { words.append(remainder) }
        return words.joined(separator: " ")
    }
}

#Preview("Key hints") {
    VStack(alignment: .leading, spacing: 6) {
        ForEach(Shortcuts.all.prefix(8), id: \.command) { shortcut in
            HStack {
                Text(shortcut.command.title).font(Theme.body)
                Spacer()
                KeyHint(shortcut.display)
            }
        }
    }
    .frame(width: 280)
    .padding(20)
    .background(Theme.contentBackground)
}
