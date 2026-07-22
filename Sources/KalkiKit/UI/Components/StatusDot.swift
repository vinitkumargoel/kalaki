import SwiftUI

/// The five connection/activity states a dot can express (CONN-7, SHELL-3, STATE-6, STATE-8).
enum StatusState: String, CaseIterable, Identifiable, Sendable {
    case connected
    case connecting
    case reconnecting
    case idle
    case disconnected
    case error
    case activity

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .connected: return Theme.statusConnected
        case .connecting, .reconnecting, .activity: return Theme.statusActivity
        case .idle, .disconnected: return Theme.statusIdle
        case .error: return Theme.errorText
        }
    }

    /// Short label used by the status bar and VoiceOver.
    var label: String {
        switch self {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .reconnecting: return "Reconnecting"
        case .idle: return "Idle"
        case .disconnected: return "Disconnected"
        case .error: return "Connection error"
        case .activity: return "Working"
        }
    }

    /// States that pulse to signal work in flight — suppressed under Reduce Motion (NFR-2).
    var pulses: Bool {
        switch self {
        case .connecting, .reconnecting, .activity: return true
        default: return false
        }
    }
}

/// Connection / activity indicator dot (design 1a status bar, 2f sidebar).
struct StatusDot: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let state: StatusState
    var size: CGFloat = Theme.statusDotSize

    @State private var pulsing = false

    init(_ state: StatusState, size: CGFloat = Theme.statusDotSize) {
        self.state = state
        self.size = size
    }

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: size, height: size)
            .opacity(shouldPulse && pulsing ? 0.35 : 1)
            .animation(
                shouldPulse
                    ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                    : nil,
                value: pulsing
            )
            .onAppear { if shouldPulse { pulsing = true } }
            .accessibilityLabel(state.label)
    }

    private var shouldPulse: Bool { state.pulses && !reduceMotion }
}

#Preview("Status dots") {
    HStack(spacing: 14) {
        ForEach(StatusState.allCases) { state in
            VStack(spacing: 4) {
                StatusDot(state, size: Theme.statusDotSizeLarge)
                Text(state.label).font(Theme.caption).foregroundColor(Theme.textTertiary)
            }
        }
    }
    .padding(20)
    .background(Theme.contentBackground)
}
