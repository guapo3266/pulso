import SwiftUI

struct SleepView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var nights: [Night]?
    // nil follows the last night
    @State private var chosen: Date?

    private struct Load: Hashable { let revision: Int, today: Date }

    private var night: Night? {
        nights?.first { $0.day == chosen } ?? nights?.last { $0.main != nil } ?? nights?.last { !$0.sessions.isEmpty }
    }

    var body: some View {
        ScrollView {
            if let nights, let night {
                VStack(spacing: 12) {
                    NightStrip(nights: nights, chosen: night.day) { day in
                        withAnimation(.smooth(duration: 0.3)) { chosen = day }
                    }
                    if let main = night.main { content(main) }
                    ForEach(night.naps, id: \.start) { NapCard(nap: $0) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            } else if nights != nil {
                ContentUnavailableView("Sin noches", systemImage: "bed.double.fill")
                    .containerRelativeFrame(.vertical) { height, _ in height * 0.8 }
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color.backdrop)
        .navigationTitle((night?.day ?? today).dayTitle(short: typeSize.isAccessibilitySize))
        .followsToday($today)
        .onChange(of: today) { chosen = nil }
        .sensoryFeedback(.selection, trigger: chosen)
        .task(id: Load(revision: model.revision, today: today)) {
            let loaded = await Night.load(today: today, from: model.store)
            guard !Task.isCancelled else { return }
            nights = loaded
        }
    }

    @ViewBuilder
    private func content(_ night: SleepSession) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            NightHeader(night: night)
            NightChart(session: night)
        }
        .card()
        let figures = NightFigure.all(of: night)
        if typeSize.isAccessibilitySize {
            ForEach(figures) { NightFigureCard(figure: $0) }
        } else {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(Array(stride(from: 0, to: figures.count, by: 2)), id: \.self) { i in
                    GridRow {
                        ForEach(figures[i..<min(i + 2, figures.count)]) {
                            NightFigureCard(figure: $0).gridCellColumns(i + 1 == figures.count ? 2 : 1)
                        }
                    }
                }
            }
            // As tall as its cards need, and each card as tall as its row
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// What was slept until waking up on one day
private struct Night: Identifiable, Equatable {
    static let weeks = 4

    let day: Date
    var sessions: [SleepSession] = []

    var id: Date { day }
    var main: SleepSession? { sessions.filter { !$0.isNap }.max { $0.asleepMinutes < $1.asleepMinutes } }
    var naps: [SleepSession] { sessions.filter { $0 != main } }
    var asleepMinutes: Int { (main ?? sessions.first)?.asleepMinutes ?? 0 }

    // Whole weeks up to today, from the first with a night. Empty without any.
    static func load(today: Date, from store: HistoryStore) async -> [Night] {
        let calendar = Calendar.current
        // startOfDay again: where the clocks change at midnight a day begins at 1:00
        let days = (0..<weeks * 7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today).map(calendar.startOfDay(for:)) }
        guard let start = days.first, let end = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        let byDay = Dictionary(grouping: await store.sleep(in: DateInterval(start: start, end: end))) { calendar.startOfDay(for: $0.interval.end) }
        let nights = days.map { Night(day: $0, sessions: byDay[$0] ?? []) }
        guard let first = nights.firstIndex(where: { !$0.sessions.isEmpty }) else { return [] }
        return Array(nights.dropFirst(first / 7 * 7))
    }
}

// The last nights as bars: how long each one was, and the way to it
private struct NightStrip: View {
    let nights: [Night]
    let chosen: Date
    let choose: (Date) -> Void

    @ScaledMetric(relativeTo: .caption) private var letterHeight: CGFloat = 26

    var body: some View {
        let longest = max(1, nights.map(\.asleepMinutes).max() ?? 1)
        // Measured: with containerRelativeFrame the nights got no width at all in a simulated iPhone 12
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(nights) { night in
                        bar(night, height: 52 * CGFloat(night.asleepMinutes) / CGFloat(longest)).frame(width: proxy.size.width / 7)
                    }
                }
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
        }
        .frame(height: 52 + 4 + letterSize)
    }

    private var letterSize: CGFloat { min(40, letterHeight) }

    private func bar(_ night: Night, height: CGFloat) -> some View {
        let isChosen = night.day == chosen
        return Button { choose(night.day) } label: {
            VStack(spacing: 4) {
                Capsule()
                    .fill(Color.sleep.opacity(isChosen ? 1 : 0.35))
                    .frame(width: 12, height: max(12, height))
                    .opacity(night.sessions.isEmpty ? 0 : 1)
                    .frame(height: 52, alignment: .bottom)
                Text(night.day, format: .dateTime.weekday(.narrow))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isChosen ? AnyShapeStyle(Color.backdrop) : AnyShapeStyle(.secondary))
                    .frame(width: letterSize, height: letterSize)
                    .background { if isChosen { Circle().fill(Color.primary) } }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(night.sessions.isEmpty)
        .accessibilityLabel(night.day.dayTitle())
        .accessibilityValue(night.sessions.isEmpty ? String(localized: "Sin datos") : night.asleepMinutes.spokenMinutes)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct NightHeader: View {
    let night: SleepSession

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Figure(Quantity.duration(minutes: night.asleepMinutes), style: .largeTitle, unitStyle: .title3)
                Text(night.interval.hours)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Dormido")
            .accessibilityValue("\(night.asleepMinutes.spokenMinutes), \(night.interval.hours)")
            Spacer(minLength: 12)
            if let score = night.score { ScoreRing(score: score) }
        }
    }
}

private struct ScoreRing: View {
    let score: Int

    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 68

    var body: some View {
        ZStack {
            Circle().stroke(Color.sleep.opacity(0.2), lineWidth: size * 0.11)
            Circle()
                .trim(from: 0, to: CGFloat(min(100, max(0, score))) / 100)
                .stroke(Color.sleep, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText(value: Double(score)))
        }
        .frame(width: size, height: size)
        .padding(size * 0.055)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Puntuación")
        .accessibilityValue("\(score) de 100")
    }
}

// MARK: - The night's measurements

private struct NightFigure: Identifiable {
    enum Extra {
        case usual(ClosedRange<Int>)    // where it normally is
        case span(ClosedRange<Int>)     // between which values it moved
        case lowest(Int)
    }

    let name: String
    let icon: String
    let color: Color
    let value: Int
    let unit: String
    let spokenValue: String
    var extra: Extra?

    var id: String { name }

    static func all(of night: SleepSession) -> [NightFigure] {
        var figures: [NightFigure] = []
        if let hrv = night.hrv {
            figures.append(NightFigure(name: Metric.hrv.name, icon: Metric.hrv.icon, color: Metric.hrv.color, value: hrv, unit: Metric.hrv.unit, spokenValue: Metric.hrv.spoken(hrv),
                                       extra: night.hrvBaseline.map { .usual($0) }))
        }
        if let heartRate = night.heartRate {
            var extra: Extra?
            if let low = night.lowestHeartRate, let high = night.highestHeartRate, low < high { extra = .span(low...high) }
            figures.append(NightFigure(name: Metric.heartRate.name, icon: Metric.heartRate.icon, color: Metric.heartRate.color, value: heartRate, unit: Metric.heartRate.unit,
                                       spokenValue: Metric.heartRate.spoken(heartRate), extra: extra))
        }
        if let oxygen = night.spo2 {
            figures.append(NightFigure(name: Metric.oxygen.name, icon: Metric.oxygen.icon, color: Metric.oxygen.color, value: oxygen, unit: Metric.oxygen.unit,
                                       spokenValue: Metric.oxygen.spoken(oxygen),
                                       extra: night.lowestSpO2.map { .lowest($0) }))
        }
        if let breathing = night.breathing {
            figures.append(NightFigure(name: String(localized: "Respiración"), icon: "wind", color: .breathing, value: breathing, unit: String(localized: "rpm"),
                                       spokenValue: String(localized: "\(breathing) respiraciones por minuto")))
        }
        return figures
    }

    var spoken: String {
        switch extra {
        case .usual(let range): String(localized: "\(spokenValue), habitual de \(range.lowerBound) a \(range.upperBound)")
        case .span(let range): String(localized: "\(spokenValue), de \(range.lowerBound) a \(range.upperBound)")
        case .lowest(let lowest): String(localized: "\(spokenValue), mínimo \(lowest)")
        case nil: spokenValue
        }
    }
}

private struct NightFigureCard: View {
    let figure: NightFigure

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(name: figure.name, icon: figure.icon, color: figure.color)
            HStack(alignment: .firstTextBaseline) {
                Figure("\(figure.value)", figure.unit)
                Spacer(minLength: 8)
                if case .lowest(let lowest) = figure.extra {
                    Label("\(lowest)", systemImage: "arrow.down")
                        .labelIconToTitleSpacing(2)
                        .font(.system(.subheadline, design: .rounded, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            switch figure.extra {
            case .usual(let range): RangeBar(range: range, value: figure.value, color: figure.color, margin: 0.2)
            case .span(let range): RangeBar(range: range, value: figure.value, color: figure.color, margin: 0)
            default: EmptyView()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figure.name)
        .accessibilityValue(figure.spoken)
    }
}

// Where a value falls in a range. With a margin the track goes on past both ends, for values outside it.
private struct RangeBar: View {
    let range: ClosedRange<Int>
    let value: Int
    let color: Color
    let margin: CGFloat

    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 16

    private var position: CGFloat {
        let length = CGFloat(max(1, range.upperBound - range.lowerBound))
        return min(0.97, max(0.03, margin + (1 - 2 * margin) * CGFloat(value - range.lowerBound) / length))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                Capsule().fill(.quaternary).frame(height: 6)
                Capsule().fill(color.opacity(0.4)).frame(width: width * (1 - 2 * margin), height: 6).offset(x: width * margin)
                Circle().fill(color).stroke(Color.card, lineWidth: 2).frame(width: 14, height: 14).position(x: width * position, y: 3)
                HStack {
                    Text("\(range.lowerBound)")
                    Spacer()
                    Text("\(range.upperBound)")
                }
                .padding(.horizontal, max(0, width * margin - 6))
                .offset(y: 13)
            }
        }
        .frame(height: 14 + labelHeight)
        .font(.system(.caption, design: .rounded).monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

private struct NapCard: View {
    let nap: SleepSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The other half of a broken night is not a nap
            CardTitle(name: nap.isNap ? SleepStage.nap.name : String(localized: "Sueño"), icon: nap.isNap ? "powersleep" : "bed.double.fill", color: .sleep)
            HStack(alignment: .firstTextBaseline) {
                Figure(Quantity.duration(minutes: nap.asleepMinutes))
                Spacer(minLength: 8)
                Text(nap.interval.hours)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}
