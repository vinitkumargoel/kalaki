import AppKit
import SwiftUI

// MARK: - Presenter

/// Decides which window's overlay ⌘K raises, and holds the open/closed state (PAL-1).
///
/// Every window root that adopts ``SwiftUI/View/paletteHost(workspace:)`` registers itself here
/// with its `NSWindow` and its ``PaletteModel``. Opening picks the key window's host, so ⌘K in a
/// second workspace window opens *that* window's palette with *that* window's context.
@MainActor
final class PalettePresenter: ObservableObject {

    static let shared = PalettePresenter()

    /// The host currently showing the overlay, or `nil` when the palette is closed.
    @Published private(set) var activeHost: UUID?

    private struct Host {
        let model: PaletteModel
        weak var window: NSWindow?
        weak var workspace: WorkspaceModel?
        let registeredAt: Date
    }

    private var hosts: [UUID: Host] = [:]

    init() {}

    // MARK: Registration

    func register(_ id: UUID, model: PaletteModel, window: NSWindow?, workspace: WorkspaceModel?) {
        let existing = hosts[id]
        hosts[id] = Host(
            model: model,
            window: window ?? existing?.window,
            workspace: workspace,
            registeredAt: existing?.registeredAt ?? Date()
        )
        model.requestClose = { [weak self] in self?.close() }
    }

    /// Called once the hosting `NSWindow` exists (SwiftUI creates the view before the window).
    func attachWindow(_ window: NSWindow?, to id: UUID) {
        guard let host = hosts[id], window != nil else { return }
        hosts[id] = Host(
            model: host.model,
            window: window,
            workspace: host.workspace,
            registeredAt: host.registeredAt
        )
    }

    func unregister(_ id: UUID) {
        if activeHost == id { close() }
        hosts[id] = nil
    }

    /// `true` when some window can show the palette right now.
    var hasHost: Bool { !hosts.isEmpty }

    var isOpen: Bool { activeHost != nil }

    func model(for id: UUID) -> PaletteModel? { hosts[id]?.model }

    // MARK: Presentation

    /// ⌘K. Opens over the key window, or closes an open palette.
    func toggle() {
        if isOpen { close() } else { open() }
    }

    /// Opens the palette over the best host: the key window, else the main window, else the most
    /// recently registered one. With no host at all the welcome window is opened first, so ⌘K is
    /// never a no-op.
    func open() {
        guard let id = preferredHostID() else {
            AppActions.shared.perform(.openWelcome)
            // The welcome window registers its host during the next layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, let id = self.preferredHostID() else { return }
                self.present(id)
            }
            return
        }
        present(id)
    }

    private func present(_ id: UUID) {
        guard let host = hosts[id] else { return }
        // Built synchronously so the first rendered frame already has results in it.
        host.model.open(context: PaletteContext.from(workspace: host.workspace))
        activeHost = id
    }

    func close() {
        guard let id = activeHost else { return }
        hosts[id]?.model.teardown()
        activeHost = nil
    }

    private func preferredHostID() -> UUID? {
        if let key = NSApp.keyWindow, let id = hostID(for: key) { return id }
        if let main = NSApp.mainWindow, let id = hostID(for: main) { return id }
        return hosts
            .sorted { $0.value.registeredAt > $1.value.registeredAt }
            .first?
            .key
    }

    private func hostID(for window: NSWindow) -> UUID? {
        hosts.first { $0.value.window === window }?.key
    }

    /// Test isolation.
    func resetForTesting() {
        activeHost = nil
        hosts.removeAll()
    }
}

// MARK: - Window reader

/// Reports the `NSWindow` a SwiftUI view landed in, so the presenter can match ⌘K to the key
/// window. Zero-size and non-interactive.
private struct PaletteWindowReader: NSViewRepresentable {

    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}

// MARK: - Host modifier

/// Attaches the ⌘K overlay to a window root.
private struct PaletteHostModifier: ViewModifier {

    /// The workspace model of the window this host lives in, when it is a workspace window.
    let workspace: WorkspaceModel?

    @StateObject private var model = PaletteModel()
    @ObservedObject private var presenter = PalettePresenter.shared
    @State private var hostID = UUID()

    func body(content: Content) -> some View {
        content
            .background(
                PaletteWindowReader { window in
                    presenter.attachWindow(window, to: hostID)
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            )
            .overlay {
                if presenter.activeHost == hostID {
                    PaletteOverlayView(model: model) { presenter.close() }
                        .transition(.opacity)
                }
            }
            .onAppear {
                presenter.register(hostID, model: model, window: nil, workspace: workspace)
            }
            .onDisappear {
                presenter.unregister(hostID)
            }
    }
}

extension View {
    /// Hosts the ⌘K palette for this window. `workspace` is the window's model when it is a
    /// workspace window; welcome and connection-manager windows pass `nil` and get the
    /// connections-and-commands half of the index.
    func paletteHost(workspace: WorkspaceModel? = nil) -> some View {
        modifier(PaletteHostModifier(workspace: workspace))
    }
}

// MARK: - Workspace root

/// The workspace window root with the palette attached.
///
/// Identical to `WorkspaceView` (T13) plus `.paletteHost(workspace:)`: the model has to be owned
/// one level up from `WorkspaceContentView` for the palette to see the same instance the window
/// draws, and `WorkspaceContentView` is exactly the seam T13 exposes for that.
struct PaletteWorkspaceRoot: View {

    @StateObject private var model = WorkspaceModel()
    @ObservedObject private var hub = SessionHub.shared

    var body: some View {
        WorkspaceContentView(model: model, hub: hub)
            .paletteHost(workspace: model)
    }
}

// MARK: - Module

/// Installs the command palette (PAL-1).
///
/// **Integration point.** One line in `KalakiModules.installAll()`, *after* the window modules:
/// ```swift
/// PaletteModule.install()
/// ```
/// It re-registers the window roots with the overlay attached, so it must run last; calling it
/// twice is harmless (the original providers are remembered here, never re-wrapped).
enum PaletteModule {

    /// The unwrapped scene providers, captured the first time the module installs.
    @MainActor private static var baseWelcome: (() -> AnyView)?
    @MainActor private static var baseConnections: (() -> AnyView)?

    @MainActor
    static func install() {
        PaletteDefaultCommands.install()
        PaletteNamespaceIndex.shared.start()

        AppActions.shared.register(.commandPalette) {
            PalettePresenter.shared.toggle()
        }

        installSceneRoots()
    }

    /// Wraps every window root that should answer ⌘K.
    @MainActor
    private static func installSceneRoots() {
        // The workspace root is replaced rather than wrapped: the palette needs the window's
        // `WorkspaceModel`, which only exists one level above `WorkspaceContentView`.
        AppSceneContent.workspace = { AnyView(PaletteWorkspaceRoot()) }

        if baseWelcome == nil { baseWelcome = AppSceneContent.welcome }
        if let base = baseWelcome {
            AppSceneContent.welcome = { AnyView(base().paletteHost()) }
        }

        if baseConnections == nil { baseConnections = AppSceneContent.connections }
        if let base = baseConnections {
            AppSceneContent.connections = { AnyView(base().paletteHost()) }
        }
    }

    /// Test isolation: forgets the captured providers so a later install re-captures them.
    @MainActor
    static func resetForTesting() {
        baseWelcome = nil
        baseConnections = nil
    }
}
