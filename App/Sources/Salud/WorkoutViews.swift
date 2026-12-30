import Charts
import SwiftUI

extension Color {
    static let workout = Color(light: 0x2E9E4F, dark: 0x3DB463)
}

extension Sport {
    // Symbols come and go between versions of iOS
    var icon: String { UIImage(systemName: symbol) == nil ? "figure.mixed.cardio" : symbol }
}

extension Workout {
    var minutes: Int { max(1, Int((Double(seconds) / 60).rounded())) }
}

// The last one, among the cards of the day
struct WorkoutCard: View {
    let workout: Workout
    let day: Date?

    var body: some View {
        NavigationLink {
            WorkoutsView()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(name: workout.sport.title, icon: workout.sport.icon, color: .workout, day: day)
                HStack(alignment: .firstTextBaseline) {
                    Figure(Quantity.duration(minutes: workout.minutes))
                    Spacer(minLength: 8)
                    if let distance = workout.distance {
                        Text(distance.metres).font(.system(.subheadline, design: .rounded, weight: .semibold).monospacedDigit())
                    }
                }
            }
            .card()
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(workout.sport.title)
        .accessibilityValue([workout.minutes.spokenMinutes, workout.distance?.metres, day?.fromToday].compactMap { $0 }.joined(separator: ", "))
    }
}

struct WorkoutsView: View {
    @Environment(AppModel.self) private var model
    @State private var months: [(month: Date, workouts: [Workout])] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(months, id: \.month) { month in
                    Text(month.month.formatted(.dateTime.month(.wide).year()).firstUppercased)
                        .font(.headline)
                        .padding(.top, 12)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(month.workouts) { workout in
                        NavigationLink { WorkoutView(workout: workout) } label: { WorkoutRow(workout: workout) }
                            .buttonStyle(CardButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color.backdrop)
        .navigationTitle("Entrenamientos")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.revision) {
            let calendar = Calendar.current
            months = Dictionary(grouping: await model.store.workouts()) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
                .sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
        }
    }
}

private struct WorkoutRow: View {
    let workout: Workout
    @ScaledMetric private var iconWidth: CGFloat = 32
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        HStack(spacing: 14) {
            Image(systemName: workout.sport.icon)
                .font(.title2)
                .foregroundStyle(Color.workout)
                .frame(width: iconWidth)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(workout.sport.title).font(.body.weight(.semibold))
                    Text(workout.date, format: .dateTime.weekday(.abbreviated).day().hour().minute())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Figure(Quantity.duration(minutes: workout.minutes), style: .title3)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

struct WorkoutView: View {
    let workout: Workout
    @ScaledMetric private var iconHeight: CGFloat = 20

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(workout.interval.hours)
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Figure(Quantity.duration(minutes: workout.minutes), style: .largeTitle, unitStyle: .title3)
                    }
                    if workout.points.contains(where: { $0.heartRate != nil }) {
                        WorkoutHeartRate(workout: workout).frame(height: 220)
                    }
                }
                .card()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(facts) { fact in
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: fact.icon).foregroundStyle(fact.color).font(.subheadline.weight(.semibold)).frame(height: iconHeight)
                            Figure(fact.value, fact.unit, style: .title2)
                        }
                        .card()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(fact.id)
                        .accessibilityValue("\(fact.value) \(fact.unit)")
                    }
                }
                if workout.kilometres.count > 1 { Kilometres(seconds: workout.kilometres).card() }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color.backdrop)
        .navigationTitle(workout.sport.title)
        .navigationSubtitle(workout.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Fact: Identifiable {
        let id: String
        let icon: String
        let color: Color
        let value: String
        let unit: String
    }

    private var facts: [Fact] {
        var facts: [Fact] = []
        if let average = workout.averageHeartRate { facts.append(Fact(id: String(localized: "Pulso medio"), icon: "heart.fill", color: Metric.heartRate.color, value: "\(average)", unit: Metric.heartRate.unit)) }
        if let distance = workout.distance {
            let isShort = distance < 1000
            facts.append(Fact(id: String(localized: "Distancia"), icon: "point.topleft.down.to.point.bottomright.curvepath.fill", color: .workout,
                              value: isShort ? "\(distance)" : (Double(distance) / 1000).formatted(.number.precision(.fractionLength(2))), unit: isShort ? String(localized: "m") : String(localized: "km")))
        }
        if let pace = workout.pace, pace < 3600, workout.isOnFoot { facts.append(Fact(id: String(localized: "Ritmo"), icon: "speedometer", color: Metric.oxygen.color, value: pace.clock, unit: String(localized: "/km"))) }
        if let calories = workout.calories { facts.append(Fact(id: String(localized: "Calorías"), icon: "flame.fill", color: Metric.steps.color, value: calories.formatted(), unit: String(localized: "kcal"))) }
        if let steps = workout.steps {
            let isRope = workout.kind == 21
            facts.append(Fact(id: isRope ? String(localized: "Saltos") : Metric.steps.name, icon: isRope ? "figure.jumprope" : "shoeprints.fill", color: Metric.steps.color, value: steps.formatted(), unit: ""))
        }
        return facts
    }
}

private extension Workout {
    // Where minutes per kilometre mean something
    var isOnFoot: Bool { [1, 2, 4, 5, 11, 13, 14].contains(kind) }
}

private struct WorkoutHeartRate: View {
    let workout: Workout

    private struct Beat: Identifiable {
        let id: Date
        let value: Int
        let stretch: Int
    }

    // A pause breaks the line
    private var beats: [Beat] {
        var beats: [Beat] = []
        for point in workout.points {
            guard let value = point.heartRate else { continue }
            let time = Date(timeIntervalSince1970: TimeInterval(point.time))
            let isPause = beats.last.map { time.timeIntervalSince($0.id) > 180 } ?? false
            beats.append(Beat(id: time, value: value, stretch: (beats.last?.stretch ?? 0) + (isPause ? 1 : 0)))
        }
        return beats
    }

    var body: some View {
        let beats = beats
        Chart {
            LinePlot(beats, x: .value("Hora", \.id), y: .value("Pulso", \.value), series: .value("Tramo", \.stretch))
                .foregroundStyle(Metric.heartRate.color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .chartXScale(domain: workout.interval.start...workout.interval.end)
        .chartYScale(domain: ((beats.map(\.value).min() ?? 60) - 5)...((beats.map(\.value).max() ?? 160) + 5))
        .chartXAxis {
            // Thirds, so that the last one has room for its label too
            AxisMarks(values: (0..<3).map { workout.interval.start + workout.interval.duration * Double($0) / 3 }) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(uiColor: .separator))
                // Morning or afternoon is said above
                AxisValueLabel(format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute(), anchor: .topLeading)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(uiColor: .separator))
                AxisValueLabel()
            }
        }
        .accessibilityLabel("Gráfica del pulso")
    }
}

// The longer the bar the faster it went
private struct Kilometres: View {
    let seconds: [Int]
    @ScaledMetric private var numberWidth: CGFloat = 24

    var body: some View {
        let fastest = seconds.min() ?? 1
        VStack(spacing: 10) {
            ForEach(Array(seconds.enumerated()), id: \.offset) { index, pace in
                HStack(spacing: 10) {
                    Text("\(index + 1)").foregroundStyle(.secondary).frame(width: numberWidth, alignment: .trailing)
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Color.workout.opacity(pace == fastest ? 1 : 0.45))
                            .frame(width: proxy.size.width * CGFloat(fastest) / CGFloat(max(1, pace)))
                    }
                    .frame(height: 10)
                    Text(pace.clock)
                }
                .font(.system(.subheadline, design: .rounded, weight: .medium).monospacedDigit())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Kilómetro \(index + 1)")
                .accessibilityValue(pace.clock)
            }
        }
    }
}

private extension Int {
    // Seconds as 5:42
    var clock: String { "\(self / 60):\(self % 60 < 10 ? "0" : "")\(self % 60)" }
}

extension Int {
    // 850 m, 4.2 km. In kilometres everywhere, as the band gives the pace of each one.
    var metres: String {
        let length = self < 1000 ? Measurement(value: Double(self), unit: UnitLength.meters) : Measurement(value: Double(self) / 1000, unit: UnitLength.kilometers)
        return length.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
}
