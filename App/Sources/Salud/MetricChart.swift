import Charts
import SwiftUI

// The same drawing in a card, small and bare, and in its detail, with axes and a selection
struct MetricChart: View {
    let history: MetricHistory
    var isCompact = false
    var selected: MetricHistory.Point?

    @Environment(\.dynamicTypeSize) private var typeSize

    private var color: Color { history.metric.color }

    var body: some View {
        Chart {
            if let usual = history.usual { usualBand(usual) }
            if history.shape == .line, let resting = history.resting { restingLine(resting) }
            if let selected, history.shape != .bars, history.shape != .ranges { cursor(selected) }
            if history.shape == .line {
                line
                ForEach(history.loners) { dot($0, size: 12) }
            } else {
                ForEach(history.points) { mark($0) }
            }
            if let end = isCompact ? history.points.last : selected, history.shape == .line { dot(end, size: 60) }
        }
        .chartXScale(domain: history.interval.start...history.interval.end)
        .chartYScale(domain: scale)
        .chartXAxis { if !isCompact { timeAxis } }
        .chartYAxis { if !isCompact { valueAxis } }
        .chartLegend(.hidden)
    }

    // MARK: - Marks

    @ChartContentBuilder
    private func mark(_ point: MetricHistory.Point) -> some ChartContent {
        switch history.shape {
        case .bars: bar(point)
        case .ranges: capsule(point)
        case .line, .dots: dot(point, size: isCompact ? 18 : 44).opacity(faded(point) ? 0.35 : 1)
        case .nights: night(point)
        }
    }

    private func bar(_ point: MetricHistory.Point) -> some ChartContent {
        BarMark(x: .value("Hora", point.time.start, unit: unit), y: .value(history.metric.name, point.value), width: .ratio(barRatio))
            .foregroundStyle(color)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: barRadius, topTrailingRadius: barRadius, style: .continuous))
            .opacity(faded(point) ? 0.35 : 1)
    }

    @ChartContentBuilder
    private func capsule(_ point: MetricHistory.Point) -> some ChartContent {
        let span = point.span ?? point.value...point.value
        // A day with a single value still has to be seen
        let room = history.metric == .oxygen ? 0.25 : 1.0
        BarMark(x: .value("Día", point.time.start, unit: .day), yStart: .value("Mínimo", Double(span.lowerBound) - room),
                yEnd: .value("Máximo", Double(span.upperBound) + room), width: .ratio(barRatio))
            .foregroundStyle(color)
            .clipShape(Capsule())
            .opacity(faded(point) ? 0.35 : 1)
        if let resting = point.resting {
            PointMark(x: .value("Día", point.time.start, unit: .day), y: .value("Reposo", resting))
                .symbol { RestingMark(size: history.range == .week ? 9 : 5) }
                .opacity(faded(point) ? 0.35 : 1)
        }
    }

    // One mark for the whole day: a reading a minute makes too many for one each
    private var line: some ChartContent {
        LinePlot(history.points, x: .value("Hora", \.id), y: .value("Pulso", \.value), series: .value("Tramo", \.stretch))
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: isCompact ? 1.5 : 2, lineCap: .round, lineJoin: .round))
    }

    @ChartContentBuilder
    private func night(_ point: MetricHistory.Point) -> some ChartContent {
        LineMark(x: .value("Noche", point.middle), y: .value("HRV", point.value))
            .foregroundStyle(color.opacity(0.4))
            .lineStyle(StrokeStyle(lineWidth: isCompact ? 1.5 : 2, lineCap: .round, lineJoin: .round))
        PointMark(x: .value("Noche", point.middle), y: .value("HRV", point.value))
            .symbol {
                Circle()
                    .fill(color)
                    .stroke(Color.card, lineWidth: 2)
                    .frame(width: nightSize(point), height: nightSize(point))
            }
    }

    private func dot(_ point: MetricHistory.Point, size: CGFloat) -> some ChartContent {
        PointMark(x: .value("Hora", point.middle), y: .value(history.metric.name, point.value))
            .foregroundStyle(color)
            .symbolSize(size)
    }

    private func usualBand(_ usual: ClosedRange<Int>) -> some ChartContent {
        RectangleMark(xStart: .value("Desde", history.interval.start), xEnd: .value("Hasta", history.interval.end),
                      yStart: .value("Habitual, mínimo", usual.lowerBound), yEnd: .value("Habitual, máximo", usual.upperBound))
            .foregroundStyle(color.opacity(0.14))
            .cornerRadius(isCompact ? 4 : 8)
    }

    private func restingLine(_ resting: Int) -> some ChartContent {
        RuleMark(y: .value("Reposo", resting))
            .foregroundStyle(Color.secondary)
            .lineStyle(StrokeStyle(lineWidth: isCompact ? 1 : 1.5, dash: [5, 4]))
    }

    private func cursor(_ point: MetricHistory.Point) -> some ChartContent {
        RuleMark(x: .value("Elegido", point.middle))
            .foregroundStyle(Color.secondary.opacity(0.6))
            .lineStyle(StrokeStyle(lineWidth: 1))
    }

    private func faded(_ point: MetricHistory.Point) -> Bool { selected.map { $0.id != point.id } ?? false }

    private func nightSize(_ point: MetricHistory.Point) -> CGFloat {
        let isChosen = point.id == selected?.id || (isCompact && point.id == history.points.last?.id)
        let base: CGFloat = isCompact ? 8 : history.range == .week ? 12 : 9
        return isChosen ? base + 4 : base
    }

    private var unit: Calendar.Component { history.range == .day ? .hour : .day }
    private var barRatio: CGFloat { history.range == .week ? 0.5 : 0.65 }
    private var barRadius: CGFloat { isCompact ? 1.5 : history.range == .week ? 5 : 2.5 }

    // MARK: - Axes

    private var scale: ClosedRange<Double> {
        let low = Double(history.span?.lowerBound ?? 0), high = Double(history.span?.upperBound ?? 0)
        switch history.metric {
        case .steps:
            return 0...max(100, high * 1.05)
        case .stress:
            return 0...100
        case .oxygen:
            return (history.points.isEmpty ? 89 : min(89, low - 1))...101
        case .heartRate:
            guard !history.points.isEmpty else { return 40...120 }
            // Asleep it stays below the resting one, which then sets the top
            let resting = (history.points.compactMap(\.resting) + [history.resting].compactMap { $0 }).map(Double.init)
            return (min(low, resting.min() ?? low) - 5)...(max(high, resting.max() ?? high) + 5)
        case .hrv:
            let bounds = [low, high] + (history.usual.map { [Double($0.lowerBound), Double($0.upperBound)] } ?? [])
            guard !history.points.isEmpty else { return 20...80 }
            return ((bounds.min() ?? low) - 5)...((bounds.max() ?? high) + 5)
        }
    }

    private var hairline: StrokeStyle { StrokeStyle(lineWidth: 0.5) }

    @AxisContentBuilder
    private var timeAxis: some AxisContent {
        switch history.range {
        case .day:
            AxisMarks(values: .stride(by: .hour, count: 6)) { hour in
                AxisGridLine(stroke: hairline).foregroundStyle(Color(uiColor: .separator))
                AxisValueLabel(anchor: .topLeading) {
                    if let time = hour.as(Date.self) { Text(typeSize.isAccessibilitySize ? time.bareHour : time.formatted(.dateTime.hour())) }
                }
            }
        case .week:
            AxisMarks(values: .stride(by: .day)) {
                AxisValueLabel(format: .dateTime.weekday(typeSize.isAccessibilitySize ? .narrow : .abbreviated), centered: true)
            }
        case .month:
            AxisMarks(values: .stride(by: .day, count: 7)) { week in
                AxisGridLine(stroke: hairline).foregroundStyle(Color(uiColor: .separator))
                // The two days left at the end have no room for theirs
                if week.index < 4 { AxisValueLabel(format: typeSize.isAccessibilitySize ? .dateTime.day() : .dateTime.day().month(.abbreviated), anchor: .topLeading) }
            }
        }
    }

    @AxisContentBuilder
    private var valueAxis: some AxisContent {
        switch history.metric {
        case .stress:
            // Where one level ends and the next begins
            AxisMarks(position: .trailing, values: [0, 30, 60, 80]) {
                AxisGridLine(stroke: hairline).foregroundStyle(Color(uiColor: .separator))
                AxisValueLabel()
            }
        case .oxygen:
            AxisMarks(position: .trailing, values: .stride(by: 5)) {
                AxisGridLine(stroke: hairline).foregroundStyle(Color(uiColor: .separator))
                AxisValueLabel()
            }
        default:
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: hairline).foregroundStyle(Color(uiColor: .separator))
                AxisValueLabel()
            }
        }
    }
}

// The resting heart rate on a day's range, and beside its number
struct RestingMark: View {
    var size: CGFloat

    var body: some View {
        Circle()
            .fill(Color.primary)
            .stroke(Color.card, lineWidth: size > 6 ? 2 : 1)
            .frame(width: size, height: size)
    }
}
