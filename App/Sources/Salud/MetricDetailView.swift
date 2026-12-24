import Charts
import SwiftUI

struct MetricDetailView: View {
    let metric: Metric

    @Environment(AppModel.self) private var model
    @Environment(BandLink.self) private var link
    @State private var range: HistoryRange
    @State private var lastDay: Date
    @State private var today: Date
    @State private var history: MetricHistory?
    @State private var firstDay: Date?
    @State private var touched: Date?

    init(metric: Metric, range: HistoryRange = .day, day: Date = Date()) {
        self.metric = metric
        // HRV is one value a night
        _range = State(initialValue: metric == .hrv && range == .day ? .week : range)
        _lastDay = State(initialValue: Calendar.current.startOfDay(for: day))
        _today = State(initialValue: Calendar.current.startOfDay(for: Date()))
    }

    private struct Load: Hashable { let revision: Int, range: HistoryRange, lastDay: Date }

    private var selected: MetricHistory.Point? { touched.flatMap { history?.point(at: $0) } }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Periodo", selection: $range) {
                    if metric != .hrv { Text("D").tag(HistoryRange.day).accessibilityLabel("Día") }
                    Text("S").tag(HistoryRange.week).accessibilityLabel("Semana")
                    Text("M").tag(HistoryRange.month).accessibilityLabel("Mes")
                }
                .pickerStyle(.segmented)
                if let history {
                    chart(history)
                    if metric == .heartRate, link.state == .ready { liveButton }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color.backdrop)
        .navigationTitle(metric.name)
        .navigationBarTitleDisplayMode(.inline)
        .followsToday($today)
        .onChange(of: today) { old, new in if lastDay == old { lastDay = new } }
        .sensoryFeedback(.selection, trigger: selected?.id) { _, new in new != nil }
        .task(id: Load(revision: model.revision, range: range, lastDay: lastDay)) {
            firstDay = await model.store.firstDay()
            let loaded = await MetricHistory.load(metric, range, endingOn: lastDay, from: model.store)
            guard !Task.isCancelled else { return }
            touched = nil
            withAnimation(history == nil ? nil : .smooth(duration: 0.3)) { history = loaded }
        }
    }

    private func chart(_ history: MetricHistory) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ReadoutHeader(readout: selected.map { history.readout(for: $0) } ?? history.readout, shape: history.shape) {
                HStack(spacing: 0) {
                    stepButton("chevron.left", "Anterior", by: -1)
                        .disabled(firstDay.map { history.interval.start <= $0 } ?? true)
                    stepButton("chevron.right", "Siguiente", by: 1)
                        .disabled(lastDay >= today)
                }
            }
            MetricChart(history: history, selected: selected)
                .chartXSelection(value: $touched)
                .frame(height: 300)
                .id(history.interval)
                .transition(.opacity)
                .accessibilityLabel("Gráfica de \(metric.name)")
        }
        .card()
    }

    private func stepButton(_ icon: String, _ label: String, by direction: Int) -> some View {
        Button {
            let moved = Calendar.current.date(byAdding: .day, value: direction * range.days, to: lastDay) ?? lastDay
            lastDay = min(moved, today)
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }

    private var liveButton: some View {
        NavigationLink {
            LiveHeartRateView()
        } label: {
            Label("En vivo", systemImage: "heart.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }
}

// The number of the period, or of what the finger is on
private struct ReadoutHeader<Steps: View>: View {
    let readout: Readout
    let shape: MetricHistory.Shape
    @ViewBuilder let steps: Steps

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(readout.when)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                steps.padding(.trailing, -12)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Figure(readout.value, readout.unit, style: .largeTitle, unitStyle: .title3)
                    .accessibilityLabel(readout.spoken)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                if let note = readout.note { NoteView(note: note, shape: shape) }
            }
        }
    }
}

// The second figure, with the mark that stands for it in the chart
struct NoteView: View {
    let note: Readout.Note
    let shape: MetricHistory.Shape

    var body: some View {
        HStack(spacing: 5) {
            switch note {
            case .distance(let metres):
                Text(Measurement(value: Double(metres), unit: UnitLength.meters)
                    .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0...1)))))
                    .fontWeight(.semibold)
            case .resting(let value):
                if shape == .ranges {
                    RestingMark(size: 9)
                } else {
                    DashedKey().stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).frame(width: 18, height: 2)
                }
                Text("Reposo").foregroundStyle(.secondary)
                Text("\(value)").fontWeight(.semibold)
            case .usual(let range):
                RoundedRectangle(cornerRadius: 3).fill(Metric.hrv.color.opacity(0.3)).frame(width: 14, height: 12)
                Text("Habitual").foregroundStyle(.secondary)
                Text("\(range.lowerBound)–\(range.upperBound)").fontWeight(.semibold)
            }
        }
        .font(.system(.subheadline, design: .rounded).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}

private struct DashedKey: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
