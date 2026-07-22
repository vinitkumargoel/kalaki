import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Case

/// One renderable UI state, captured as a PNG by `swift run Kalaki --snapshot <dir>`.
///
/// Every state a task owns (empty, loading, loaded, error, warning, success, read-only, PROD,
/// destructive dialog…) needs its own case — a state with no snapshot counts as not built.
/// Name files `<area>-<state>`; the runner appends `.png`.
public struct SnapshotCase {

    /// File stem, e.g. `workspace-loading`. Lowercase, hyphenated, unique across the app.
    public let name: String

    /// Logical (unscaled) point size the view is rendered at.
    public let size: CGSize

    /// Builds the view. Main-actor isolated because SwiftUI view construction is.
    public let view: @MainActor () -> AnyView

    public init<Content: View>(
        name: String,
        size: CGSize,
        @ViewBuilder view: @escaping @MainActor () -> Content
    ) {
        self.name = name
        self.size = size
        self.view = { AnyView(view()) }
    }
}

// MARK: - Errors

public enum SnapshotError: Error, CustomStringConvertible {
    case renderProducedNoImage(String)
    case pngEncodingFailed(String)
    case imageNotDecodable
    case bitmapContextUnavailable

    public var description: String {
        switch self {
        case .renderProducedNoImage(let name): return "snapshot '\(name)': ImageRenderer returned no image"
        case .pngEncodingFailed(let name): return "snapshot '\(name)': PNG encoding failed"
        case .imageNotDecodable: return "snapshot data could not be decoded as an image"
        case .bitmapContextUnavailable: return "could not create an RGBA8 bitmap context"
        }
    }

    public var localizedDescription: String { description }
}

// MARK: - Pixel inspection

/// Cheap statistics over a rendered PNG, so tests can assert "not blank" on real pixels
/// rather than on file existence.
public struct SnapshotPixels {
    public let width: Int
    public let height: Int
    /// Distinct RGBA values found (counting stops once it exceeds a few thousand).
    public let distinctColors: Int
    /// Fraction of sampled pixels with alpha > 0.
    public let opaqueFraction: Double

    /// A single flat colour, or effectively fully transparent, means nothing was drawn.
    public var isBlank: Bool { distinctColors <= 1 || opaqueFraction < 0.01 }
}

// MARK: - Runner

/// Renders ``SnapshotCase`` values to PNG files using SwiftUI's `ImageRenderer`.
///
/// Works in a process with no window: `prepareHeadlessAppKit()` boots `NSApp` with a
/// `.prohibited` activation policy (no dock tile, no menu bar, never activates) which is enough
/// for AppKit/CoreText-backed SwiftUI rendering.
public enum SnapshotRunner {

    /// Retina rendering — 1 point becomes 2 pixels.
    public static let defaultScale: CGFloat = 2

    /// Boots the minimum AppKit machinery SwiftUI rendering needs, without showing anything.
    @MainActor
    public static func prepareHeadlessAppKit() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited {
            app.setActivationPolicy(.prohibited)
        }
    }

    /// Renders one case to PNG data.
    @MainActor
    public static func renderPNG(_ snapshot: SnapshotCase, scale: CGFloat = defaultScale) throws -> Data {
        prepareHeadlessAppKit()

        let content = snapshot.view()
            .frame(width: snapshot.size.width, height: snapshot.size.height)

        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(snapshot.size)
        renderer.isOpaque = false

        guard let image = renderer.cgImage else {
            throw SnapshotError.renderProducedNoImage(snapshot.name)
        }
        guard let data = encodePNG(image) else {
            throw SnapshotError.pngEncodingFailed(snapshot.name)
        }
        return data
    }

    /// Renders one case and writes `<directory>/<name>.png`, returning the file URL.
    @MainActor
    @discardableResult
    public static func write(
        _ snapshot: SnapshotCase,
        to directory: URL,
        scale: CGFloat = defaultScale
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try renderPNG(snapshot, scale: scale)
        let url = directory.appendingPathComponent(snapshot.name).appendingPathExtension("png")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Renders every case into `directory`, emitting one line per written file.
    /// Returns the URLs written and the names that failed to render.
    @MainActor
    @discardableResult
    public static func writeAll(
        _ snapshots: [SnapshotCase],
        to directory: URL,
        scale: CGFloat = defaultScale,
        emit: (String) -> Void = { line in print(line); fflush(stdout) }
    ) -> (written: [URL], failures: [(name: String, reason: String)]) {

        var written: [URL] = []
        var failures: [(name: String, reason: String)] = []

        for snapshot in snapshots {
            do {
                let url = try write(snapshot, to: directory, scale: scale)
                written.append(url)
                emit(url.path)
            } catch {
                let reason = String(describing: error)
                failures.append((snapshot.name, reason))
                emit("SNAPSHOT FAILED \(snapshot.name): \(reason)")
            }
        }
        return (written, failures)
    }

    // MARK: - Inspection

    /// Decodes PNG (or any ImageIO-readable) data and measures how much was actually drawn.
    public static func inspect(imageData: Data) throws -> SnapshotPixels {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SnapshotError.imageNotDecodable
        }
        return try inspect(image: image)
    }

    /// Measures a `CGImage` by redrawing it into a known RGBA8 buffer.
    public static func inspect(image: CGImage) throws -> SnapshotPixels {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            return SnapshotPixels(width: width, height: height, distinctColors: 0, opaqueFraction: 0)
        }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        var distinct = Set<UInt32>()
        var opaque = 0
        var sampled = 0

        try buffer.withUnsafeMutableBytes { raw -> Void in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw SnapshotError.bitmapContextUnavailable
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

            // Sample a grid — full scans of a 2x retina image are needlessly slow.
            let step = max(1, min(width, height) / 128)
            let pixels = base.assumingMemoryBound(to: UInt8.self)
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let offset = y * bytesPerRow + x * 4
                    let packed = UInt32(pixels[offset]) << 24
                        | UInt32(pixels[offset + 1]) << 16
                        | UInt32(pixels[offset + 2]) << 8
                        | UInt32(pixels[offset + 3])
                    if distinct.count < 4096 { distinct.insert(packed) }
                    if pixels[offset + 3] > 0 { opaque += 1 }
                    sampled += 1
                    x += step
                }
                y += step
            }
        }

        return SnapshotPixels(
            width: width,
            height: height,
            distinctColors: distinct.count,
            opaqueFraction: sampled == 0 ? 0 : Double(opaque) / Double(sampled)
        )
    }

    // MARK: - Self check

    /// A deliberately colourful case the harness renders to prove the renderer itself works.
    /// Not part of the product UI — T01 owns the design system.
    static let selfCheckCase = SnapshotCase(name: "harness-selfcheck", size: CGSize(width: 320, height: 180)) {
        HarnessSelfCheckView()
    }

    // MARK: - PNG encoding

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

// MARK: - Self-check view

/// Minimal non-blank view: a gradient, shapes and text, so a successful render is
/// distinguishable from an empty canvas by pixel statistics alone.
struct HarnessSelfCheckView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.98, green: 0.65, blue: 0.16), Color(red: 0.72, green: 0.24, blue: 0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 8) {
                Circle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 44, height: 44)
                Text("Kalaki harness")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                Text("snapshot renderer OK")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
    }
}
