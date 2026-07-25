import SwiftUI

/// The ⌘F find-in-results bar (VIEW-3, KEY ⌘F).
///
/// macOS-style: a rounded field, the live `3 of 41` count, previous/next steppers bound to ⇧↩/↩,
/// and Done bound to Esc. Every hint on it is a shortcut that really works — ↩ through
/// `onSubmit`, ⇧↩ and Esc through the two buttons' `keyboardShortcut`s.
struct DocumentFindBar: View {

    @ObservedObject var json: DocumentJSONModel
    /// `ImageRenderer` cannot rasterise an AppKit-backed editor, so snapshots draw the typed text
    /// as a label inside the same chrome.
    var staticRendering = false

    @FocusState private var focused: Bool

    private var query: Binding<String> {
        Binding(get: { json.find.query }, set: { json.setFindQuery($0) })
    }

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            field

            if let countText = json.find.countText {
                Text(countText)
                    .font(Theme.monoSmall)
                    .foregroundColor(json.find.hasMatches ? Theme.textSecondary : Theme.errorText)
                    .accessibilityLabel(
                        json.find.hasMatches ? "Match \(countText)" : "No results for \(json.find.query)"
                    )
            }

            Spacer(minLength: Theme.gapInline)

            Button {
                json.previousMatch()
            } label: {
                Image(systemName: "chevron.up").font(Theme.control)
            }
            .buttonStyle(IconButtonStyle())
            .keyboardShortcut(.return, modifiers: .shift)
            .disabled(!json.find.hasMatches)
            .help("Previous match (⇧↩)")
            .accessibilityLabel("Previous match")

            Button {
                json.nextMatch()
            } label: {
                Image(systemName: "chevron.down").font(Theme.control)
            }
            .buttonStyle(IconButtonStyle())
            .disabled(!json.find.hasMatches)
            .help("Next match (↩)")
            .accessibilityLabel("Next match")

            Button("Done") { json.closeFind() }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help("Close the find bar (Esc)")
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapInline)
        // The bar spans the results pane the way every macOS find bar does; the field keeps its
        // 320 pt width on the leading edge and the steppers ride the trailing edge.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderStrongWarm).frame(height: Theme.hairline)
        }
        .onAppear { focused = true }
    }

    private var field: some View {
        HStack(spacing: Theme.gapLabel) {
            Image(systemName: "magnifyingglass")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondarySoft)
                .accessibilityHidden(true)

            if staticRendering {
                Text(json.find.query.isEmpty ? "Find in results" : json.find.query)
                    .font(Theme.control)
                    .foregroundColor(json.find.query.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Find in results", text: query)
                    .textFieldStyle(.plain)
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimary)
                    .focused($focused)
                    .onSubmit { json.nextMatch() }
                    .accessibilityLabel("Find in results")
            }

            if !json.find.query.isEmpty {
                Button {
                    json.setFindQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.control)
                        .foregroundColor(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the search text")
                .accessibilityLabel("Clear the search text")
            }
        }
        .padding(.horizontal, Theme.gapInline)
        .padding(.vertical, Theme.step1)
        .frame(maxWidth: 320)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
        )
    }
}
