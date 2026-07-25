import SwiftUI

/// Every animation the app is allowed to run, with the duration and curve visual.html §5 and §7
/// give it — and nothing else.
///
/// The point of a table like this is not tidiness. Before it, the app animated in eleven places
/// with six durations that no one had chosen together: a status dot pulsing at 0.7 s beside a
/// skeleton sweeping at 1.2 s reads as two unrelated things happening, because it *is* two
/// unrelated decisions. Naming the motions makes the set reviewable, and §7 renders every one of
/// them so a duration can be judged by watching it rather than by reading a number.
///
/// Three rules ride along with the numbers, and they matter more than the numbers:
///
/// - **Motion confirms; it never entertains.** Hover, selection, sorting, column resize, tab
///   content, JSON expansion and scroll position do not animate at all. Each is a state the user
///   asked for directly, and a transition between two states the user chose reads as lag.
/// - **One thing at a time.** A view already showing a skeleton does not also spin its buttons.
/// - **Reduce Motion collapses every duration to zero** — except ``prodArming``, which is a
///   safety delay rather than decoration, and the skeleton, which stops sweeping and holds one
///   flat tone. Nothing here carries information its end state does not.
///
/// Call sites go through ``Motion/animation(_:reduceMotion:)`` or the `.kalkiAnimation` modifier
/// rather than building an `Animation` themselves, so the Reduce Motion rule is applied once.
enum Motion {

    // MARK: - Curves

    /// Things arriving. Decelerating, so the end of the movement is the part you read.
    static func easeOut(_ duration: TimeInterval) -> Animation {
        .timingCurve(0.2, 0.8, 0.3, 1, duration: duration)
    }

    /// Things leaving. Accelerating — departure is not an event.
    static func easeIn(_ duration: TimeInterval) -> Animation {
        .timingCurve(0.4, 0, 1, 1, duration: duration)
    }

    /// Movement that both starts and ends on screen: a pulse, an indeterminate bar.
    static func easeInOut(_ duration: TimeInterval) -> Animation {
        .timingCurve(0.4, 0, 0.2, 1, duration: duration)
    }

    // MARK: - Durations (§5)

    /// Hover and selection are instant, both by mouse and by keyboard. A 120 ms hover fade feels
    /// like lag in a grid, and a selection that eases in feels like the app is deciding.
    static let instant: TimeInterval = 0

    /// Sheet in — slides 12 pt from the title bar and fades. Native sheet feel, no bounce.
    static let sheetIn: TimeInterval = 0.18
    /// Sheet out — a fade only.
    static let sheetOut: TimeInterval = 0.12
    /// Distance a sheet travels on the way in.
    static let sheetOffset: CGFloat = 12

    /// Dialog present — fade plus a hair of scale, from 0.96.
    static let dialogIn: TimeInterval = 0.16
    /// Scale a dialog grows from. No bounce, and no shadow growth.
    static let dialogScale: CGFloat = 0.96

    /// Palette, completion panel, query history, column picker. Fast enough that it reads as
    /// having already been there.
    static let popover: TimeInterval = 0.09
    /// Distance a popover rises on the way in.
    static let popoverOffset: CGFloat = 4

    /// Toast in / out, bottom-right. Failures hold until dismissed; everything else auto-dismisses
    /// after `Theme.toastAutoDismissSeconds`.
    static let toastIn: TimeInterval = 0.14
    static let toastOut: TimeInterval = 0.2

    /// A write that lands on a visible row tints it once. The only animation in the grid.
    static let rowFlash: TimeInterval = 0.6

    /// Skeleton shimmer, looping. §7: same row height and column count as the result that is
    /// coming, and only after ``loadingDelay`` of waiting.
    static let skeleton: TimeInterval = 1.6

    /// How long a wait has to last before any loading affordance appears. Faster than this, show
    /// nothing — a skeleton that flashes for 80 ms is noise, not feedback.
    static let loadingDelay: TimeInterval = 0.2

    /// Monitoring poll interval. The line advances; it does not re-animate.
    static let chartTick: TimeInterval = 2

    /// The destructive button on a PROD dialog is inert while this counts down. Survives Reduce
    /// Motion: it is a safety delay, not decoration.
    static let prodArming: TimeInterval = Theme.prodConfirmDelaySeconds

    // MARK: - Durations (§7)

    /// Button and status-bar spinner. Never in a table cell.
    static let spinner: TimeInterval = 0.8

    /// Connecting dot, live-tail `LIVE` badge.
    static let pulse: TimeInterval = 1.3

    /// Indeterminate progress. Only when the total is genuinely unknown — it never pretends to be
    /// at 90 %.
    static let progressIndeterminate: TimeInterval = 1.35

    /// The rule sliding between module tabs. The labels do not move and the content swaps instantly.
    static let tabUnderline: TimeInterval = 0.15

    /// Focus ring appearing: 2 pt accent border plus a 3 pt 12 % halo.
    static let focusRing: TimeInterval = 0.09

    /// A monitoring sparkline drawing itself, once, on first paint. Later samples slide in.
    static let sparklineDraw: TimeInterval = 1.2

    /// A new live-tail event pushing in from the top. Opacity and 7 pt only — row height never
    /// animates, because a list whose rows change height while streaming cannot be read.
    static let liveTailRow: TimeInterval = 0.2
    static let liveTailOffset: CGFloat = 7

    /// Sidebar collapse (⌘0). Width only, and the results pane reflows once at the end rather
    /// than on every frame.
    static let sidebarCollapse: TimeInterval = 0.2

    /// A disclosure triangle rotating and its children fading in. The tree does not slide,
    /// because long lists jump when it does.
    static let disclosure: TimeInterval = 0.09

    /// The one motion §5's table does not name.
    ///
    /// "Paste connection string" with something unparsable on the clipboard has nothing to report
    /// — no field went red, because there is no field, and no toast fires, because the user has
    /// not asked for anything yet. The macOS answer is to shake the control, and the app has done
    /// that since the welcome window existed. It is listed here rather than left as a loose
    /// `.linear(duration: 0.28)` so it is one of the named motions a reviewer can weigh, and so
    /// Reduce Motion collapses it like the rest.
    static let inputRejected: TimeInterval = 0.28

    // MARK: - Animations

    /// The named animation for each motion above, curve included.
    enum Kind: String, CaseIterable, Sendable {
        case sheetIn, sheetOut, dialogIn, popover, toastIn, toastOut, rowFlash
        case skeleton, spinner, pulse, progressIndeterminate
        case tabUnderline, focusRing, sparklineDraw, liveTailRow, sidebarCollapse, disclosure
        case inputRejected

        var duration: TimeInterval {
            switch self {
            case .sheetIn: return Motion.sheetIn
            case .sheetOut: return Motion.sheetOut
            case .dialogIn: return Motion.dialogIn
            case .popover: return Motion.popover
            case .toastIn: return Motion.toastIn
            case .toastOut: return Motion.toastOut
            case .rowFlash: return Motion.rowFlash
            case .skeleton: return Motion.skeleton
            case .spinner: return Motion.spinner
            case .pulse: return Motion.pulse
            case .progressIndeterminate: return Motion.progressIndeterminate
            case .tabUnderline: return Motion.tabUnderline
            case .focusRing: return Motion.focusRing
            case .sparklineDraw: return Motion.sparklineDraw
            case .liveTailRow: return Motion.liveTailRow
            case .sidebarCollapse: return Motion.sidebarCollapse
            case .disclosure: return Motion.disclosure
            case .inputRejected: return Motion.inputRejected
            }
        }

        /// Looping motions repeat forever; the rest run once.
        var repeats: Bool {
            switch self {
            case .skeleton, .spinner, .pulse, .progressIndeterminate: return true
            default: return false
            }
        }

        /// Only the pulse reverses — a spinner that rewound would read as an error.
        var autoreverses: Bool { self == .pulse }

        fileprivate var base: Animation {
            switch self {
            case .sheetOut:
                return Motion.easeIn(duration)
            case .skeleton, .spinner, .inputRejected:
                return .linear(duration: duration)
            case .pulse, .progressIndeterminate:
                return Motion.easeInOut(duration)
            default:
                return Motion.easeOut(duration)
            }
        }
    }

    /// The animation for `kind`, or `nil` under Reduce Motion so the change lands instantly.
    ///
    /// Every `withAnimation` and `.animation` in the app resolves through here. That is what makes
    /// "Reduce Motion collapses every duration to zero" a property of the app rather than a habit
    /// each view has to remember, and it is why the audit in `StyleAudit` can look for raw
    /// `.easeOut(duration:)` calls outside this file and call them violations.
    static func animation(_ kind: Kind, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        var animation = kind.base
        if kind.repeats {
            animation = animation.repeatForever(autoreverses: kind.autoreverses)
        }
        return animation
    }
}

// MARK: - View sugar

extension View {

    /// `.animation(...)` with the Reduce Motion rule already applied.
    func kalkiAnimation<V: Equatable>(
        _ kind: Motion.Kind,
        reduceMotion: Bool,
        value: V
    ) -> some View {
        animation(Motion.animation(kind, reduceMotion: reduceMotion), value: value)
    }
}

/// Runs `body` inside the named motion, honouring Reduce Motion.
@MainActor
func withKalkiAnimation<Result>(
    _ kind: Motion.Kind,
    reduceMotion: Bool,
    _ body: () throws -> Result
) rethrows -> Result {
    if let animation = Motion.animation(kind, reduceMotion: reduceMotion) {
        return try withAnimation(animation, body)
    }
    return try body()
}
