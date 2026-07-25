import SwiftUI

// MARK: - Sparkline

/// Axis-less sparkline (MON-2): a hairline baseline, one or two stroked lines, no gridlines,
/// no ticks — the minimal style the design language uses for dense, glanceable data.
struct Sparkline: View {

    /// Plotted series, first is the primary (accent) line.
    let lines: [[Double]]
    /// Shared scale across every line in the card, so "in" and "out" stay comparable.
    let upperBound: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)

                ForEach(Array(lines.enumerated()), id: \.offset) { index, values in
                    let path = Self.path(
                        values: values,
                        upperBound: upperBound,
                        size: geometry.size
                    )
                    if index == 0 {
                        path.fill(Theme.accent.opacity(0.10))
                            .clipShape(Rectangle())
                        Self.strokePath(values: values, upperBound: upperBound, size: geometry.size)
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
                    } else {
                        Self.strokePath(values: values, upperBound: upperBound, size: geometry.size)
                            .stroke(
                                Theme.textTertiary,
                                style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                            )
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// X positions are spread over the full width; a single sample draws a flat line so the card
    /// never looks broken while the ring buffer fills.
    private static func points(
        values: [Double],
        upperBound: Double,
        size: CGSize
    ) -> [CGPoint] {
        guard !values.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let usableHeight = max(1, size.height - 2)
        let scale = upperBound > 0 ? upperBound : 1
        if values.count == 1 {
            let y = size.height - 1 - CGFloat(min(1, values[0] / scale)) * usableHeight
            return [CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]
        }
        let step = size.width / CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            let normalised = CGFloat(min(1, max(0, value / scale)))
            return CGPoint(x: CGFloat(index) * step, y: size.height - 1 - normalised * usableHeight)
        }
    }

    static func strokePath(values: [Double], upperBound: Double, size: CGSize) -> Path {
        var path = Path()
        let points = points(values: values, upperBound: upperBound, size: size)
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        return path
    }

    static func path(values: [Double], upperBound: Double, size: CGSize) -> Path {
        var path = strokePath(values: values, upperBound: upperBound, size: size)
        let points = points(values: values, upperBound: upperBound, size: size)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: size.height))
        path.addLine(to: CGPoint(x: first.x, y: size.height))
        path.closeSubpath()
        return path
    }
}

// MARK: - Card

/// One MON-2 metric card: current value large + mono, sparkline in accent, no axes.
struct MonitoringChartCard: View {

    let metric: MonitoringMetric
    let phase: MonitoringPhase<MonitoringSeries>
    /// Dims the card and says so when the poll loop is asleep.
    let isPolling: Bool

    private var series: MonitoringSeries? { phase.value }
    private var latest: MonitoringSample? { series?.latest }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            header
            content
        }
        .padding(Theme.gutterTight)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackgroundAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.accessibilityText(latest))
    }

    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            Image(systemName: metric.symbol)
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)
            Text(metric.title)
                .font(Theme.sectionLabel)
                .kerning(0.5)
                .foregroundColor(Theme.textTertiary)
            Spacer(minLength: 0)
            Text(metric.unit)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.shortcutHint)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .failed(let error):
            failure(error)
        case .loading:
            waiting
        case .loaded(let series):
            loaded(series)
        }
    }

    @ViewBuilder
    private func loaded(_ series: MonitoringSeries) -> some View {
        let sample = series.latest
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            Text(sample.map(metric.headline) ?? "—")
                .font(Theme.mono(19, .medium))
                .foregroundColor(isPolling ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            Text(sample.map(metric.caption) ?? "")
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)

            Sparkline(lines: lines(series), upperBound: upperBound(series))
                .frame(height: 26)
                .opacity(isPolling ? 1 : 0.55)
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            SkeletonRows(shape: .list, rows: 1)
                .frame(height: Theme.dataRowHeight)
            Text(isPolling ? "Sampling…" : "Resume to sample")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func failure(_ error: KalkiError) -> some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            Text(error.headline)
                .font(Theme.controlStrong)
                .foregroundColor(Theme.errorText)
            Text(shortMessage(error))
                .font(Theme.caption)
                .foregroundColor(Theme.errorTextSoft)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortMessage(_ error: KalkiError) -> String {
        if case .permissionDenied = error {
            return "Needs the clusterMonitor role."
        }
        return MonoText.truncated(error.localizedDescription, limit: 110)
    }

    private func lines(_ series: MonitoringSeries) -> [[Double]] {
        metric.lines.map { series.values($0) }
    }

    /// Shared upper bound with a little headroom, so a flat line does not sit on the ceiling.
    private func upperBound(_ series: MonitoringSeries) -> Double {
        let peak = lines(series).flatMap { $0 }.max() ?? 0
        return peak <= 0 ? 1 : peak * 1.15
    }

    private var helpText: String {
        var text = "\(metric.title) (\(metric.unit)). \(metric.sourceDescription)"
        if let series, !series.isEmpty {
            text += " \(series.count) samples over \(Int(series.windowSeconds.rounded())) s."
        }
        return text
    }
}

#Preview("Monitoring chart cards") {
    let now = Date()
    var series = MonitoringSeries()
    for index in 0..<40 {
        series.append(
            MonitoringSample(
                sampledAt: now.addingTimeInterval(Double(index) * 2 - 80),
                intervalSeconds: 2,
                operationsPerSecond: 120 + Double((index * 37) % 90),
                insertsPerSecond: 3,
                queriesPerSecond: 44,
                updatesPerSecond: 2,
                deletesPerSecond: 0,
                getMoresPerSecond: 12,
                commandsPerSecond: 60,
                connectionsCurrent: 14 + Double(index % 5),
                connectionsAvailable: 51_186,
                memoryResidentMB: 402 + Double(index % 12),
                memoryVirtualMB: 5_120,
                networkInKBPerSecond: 18 + Double((index * 13) % 40),
                networkOutKBPerSecond: 240 + Double((index * 29) % 160)
            )
        )
    }
    return HStack(spacing: 10) {
        ForEach(MonitoringMetric.allCases) { metric in
            MonitoringChartCard(metric: metric, phase: .loaded(series), isPolling: true)
        }
    }
    .padding(12)
    .frame(width: 900)
    .background(Theme.contentBackground)
}
