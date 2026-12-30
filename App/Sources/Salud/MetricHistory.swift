import Foundation

enum HistoryRange: Hashable {
    case day, week, month

    var days: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        }
    }
}

// One metric over one period: what a chart draws and what is written above it
struct MetricHistory: Equatable {
    enum Shape { case bars, line, ranges, dots, nights }

    struct Point: Equatable, Identifiable {
        var time: DateInterval
        var value: Int
        var span: ClosedRange<Int>?
        var resting: Int?
        var metres: Int?
        var stretch = 0

        var id: Date { time.start }
        var middle: Date { time.start.addingTimeInterval(time.duration / 2) }
    }

    let metric: Metric
    let range: HistoryRange
    let interval: DateInterval
    var points: [Point] = []
    var latest: Int?
    var total: Int?
    var metres: Int?
    var resting: Int?
    var usual: ClosedRange<Int>?
    // Readings with no other within reach: a line cannot show them
    var loners: [Point] = []

    var shape: Shape {
        switch (metric, range) {
        case (.steps, _), (.stress, _): .bars
        case (.hrv, _): .nights
        case (.heartRate, .day): .line
        case (.oxygen, .day): .dots
        case (.heartRate, _), (.oxygen, _): .ranges
        }
    }

    var span: ClosedRange<Int>? {
        points.flatMap { [$0.span?.lowerBound ?? $0.value, $0.span?.upperBound ?? $0.value] }.span
    }

    func point(at date: Date) -> Point? {
        points.min { abs($0.middle.timeIntervalSince(date)) < abs($1.middle.timeIntervalSince(date)) }
    }

    // MARK: - Loading

    static let longestGap: TimeInterval = 15 * 60

    static func load(_ metric: Metric, _ range: HistoryRange, endingOn day: Date, from store: HistoryStore,
                     calendar: Calendar = .current) async -> MetricHistory {
        let last = calendar.startOfDay(for: day)
        let start = calendar.date(byAdding: .day, value: 1 - range.days, to: last) ?? last
        let end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        var history = MetricHistory(metric: metric, range: range, interval: DateInterval(start: start, end: end))
        let days = await store.days(in: history.interval, calendar: calendar)
        if range == .day {
            let samples = await store.samples(in: history.interval)
            let stress = metric == .stress ? await store.stress(in: history.interval) : []
            history.fill(day: days.first, samples: samples, stress: stress, calendar: calendar)
        } else {
            history.fill(days: days, calendar: calendar)
        }
        return history
    }

    private mutating func fill(day: DaySummary?, samples: [MinuteSample], stress: [StressReading], calendar: Calendar) {
        func hours<T>(_ items: [T], _ date: (T) -> Date) -> [(hour: DateInterval, items: [T])] {
            Dictionary(grouping: items) { calendar.dateInterval(of: .hour, for: date($0)) ?? DateInterval(start: date($0), duration: 3600) }
                .sorted { $0.key.start < $1.key.start }
                .map { ($0.key, $0.value) }
        }
        func readings(_ value: (MinuteSample) -> Int?) -> [Point] {
            samples.compactMap { sample in value(sample).map { Point(time: DateInterval(start: sample.date, duration: 0), value: $0) } }
        }
        switch metric {
        case .steps:
            points = hours(samples.filter { ($0.steps ?? 0) > 0 }, \.date).map { hour in
                Point(time: hour.hour, value: hour.items.reduce(0) { $0 + ($1.steps ?? 0) },
                      metres: hour.items.reduce(0) { $0 + ($1.distance ?? 0) })
            }
            total = day?.steps
            metres = day?.distance
            latest = total
        case .heartRate:
            points = readings(\.heartRate)
            for i in points.indices.dropFirst() {
                let gap = points[i].time.start.timeIntervalSince(points[i - 1].time.start)
                points[i].stretch = points[i - 1].stretch + (gap > Self.longestGap ? 1 : 0)
            }
            loners = Dictionary(grouping: points, by: \.stretch).values.filter { $0.count == 1 }.flatMap { $0 }
            resting = day?.restingHeartRate
            latest = points.last?.value
        case .oxygen:
            points = readings(\.spo2)
            latest = points.last?.value
        case .stress:
            points = hours(stress, \.date).compactMap { hour in
                hour.items.map(\.score).average.map { Point(time: hour.hour, value: $0) }
            }
            total = day?.averageStress
            latest = stress.last?.score
        case .hrv:
            break
        }
    }

    private mutating func fill(days: [DaySummary], calendar: Calendar) {
        points = days.compactMap { day in
            let time = calendar.dateInterval(of: .day, for: day.day) ?? DateInterval(start: day.day, duration: 86400)
            switch metric {
            case .steps: return day.steps.map { Point(time: time, value: $0, metres: day.distance) }
            case .heartRate: return day.averageHeartRate.map { Point(time: time, value: $0, span: day.heartRate, resting: day.restingHeartRate) }
            case .oxygen: return day.averageSpO2.map { Point(time: time, value: $0, span: day.spo2) }
            case .stress: return day.averageStress.map { Point(time: time, value: $0) }
            case .hrv: return day.night?.hrv.map { Point(time: time, value: $0) }
            }
        }
        latest = points.last?.value
        switch metric {
        case .steps:
            total = points.isEmpty ? nil : points.reduce(0) { $0 + $1.value }
            metres = points.compactMap(\.metres).average
        case .heartRate: resting = points.compactMap(\.resting).average
        case .hrv: usual = days.last { $0.night?.hrvBaseline != nil }?.night?.hrvBaseline
        case .oxygen, .stress: break
        }
    }
}

// MARK: - In words

struct Readout: Equatable {
    enum Note: Equatable {
        case distance(Int)
        case resting(Int)
        case usual(ClosedRange<Int>)
    }

    var value: String
    var unit = ""
    var spoken: String
    var when: String
    var note: Note?
}

extension MetricHistory {
    var readout: Readout {
        let note: Readout.Note? = switch metric {
        case .steps: metres.map { .distance($0) }
        case .heartRate: resting.map { .resting($0) }
        case .hrv: usual.map { .usual($0) }
        case .oxygen, .stress: nil
        }
        let value: Int? = switch metric {
        case .steps: range == .day ? total : points.map(\.value).average
        case .stress where range == .day: total
        case .hrv, .stress: points.map(\.value).average
        case .heartRate, .oxygen: nil
        }
        if let value {
            var result = readout(value, when: when, note: note)
            if metric == .steps, range != .day {
                result.unit = String(localized: "al día")
                result.spoken = String(localized: "\(result.spoken) al día")
            }
            return result
        }
        if let span { return readout(span, when: when, note: note) }
        return Readout(value: "—", spoken: String(localized: "Sin datos"), when: when)
    }

    func readout(for point: Point) -> Readout {
        let when = switch (range, shape) {
        case (.day, .bars): (point.time.start..<point.time.end).formatted(.interval.hour().minute())
        case (.day, _): point.time.start.formatted(.dateTime.hour().minute())
        default: point.time.start.dayTitle()
        }
        let note = point.metres.map { Readout.Note.distance($0) } ?? point.resting.map { Readout.Note.resting($0) }
        if shape == .ranges, let span = point.span { return readout(span, when: when, note: note) }
        return readout(point.value, when: when, note: note)
    }

    private var when: String {
        switch range {
        case .day:
            interval.start.dayTitle()
        case .week, .month:
            (interval.start..<interval.end.addingTimeInterval(-3600)).formatted(.interval.day().month(.abbreviated))
        }
    }

    private func readout(_ value: Int, when: String, note: Readout.Note?) -> Readout {
        Readout(value: value.formatted(), unit: metric.unit(for: value), spoken: metric.spoken(value), when: when, note: note)
    }

    private func readout(_ span: ClosedRange<Int>, when: String, note: Readout.Note?) -> Readout {
        guard span.lowerBound < span.upperBound else { return readout(span.lowerBound, when: when, note: note) }
        return Readout(value: "\(span.lowerBound)–\(span.upperBound)", unit: metric.unit,
                       spoken: String(localized: "de \(span.lowerBound) a \(metric.spoken(span.upperBound))"), when: when, note: note)
    }
}

extension Metric {
    // A stress score says little by itself: its level, as Huawei divides them, goes where the unit would
    func unit(for value: Int) -> String {
        guard self == .stress else { return unit }
        return switch value {
        case ..<30: String(localized: "relajado")
        case ..<60: String(localized: "normal")
        case ..<80: String(localized: "medio")
        default: String(localized: "alto")
        }
    }

    func spoken(_ value: Int) -> String {
        switch self {
        case .steps: String(localized: "\(value) pasos")
        case .heartRate: String(localized: "\(value) latidos por minuto")
        case .oxygen: String(localized: "\(value) por ciento")
        case .hrv: String(localized: "\(value) milisegundos")
        case .stress: "\(value), \(unit(for: value))"
        }
    }
}

extension String {
    var firstUppercased: String { prefix(1).uppercased() + dropFirst() }
}

extension Date {
    // "Jueves, 24 dic", or "Jue, 24 dic" where that does not fit
    func dayTitle(short: Bool = false) -> String {
        formatted(.dateTime.weekday(short ? .abbreviated : .wide).day().month(.abbreviated)).firstUppercased
    }

    // The number alone, where "12 AM" or "00 Uhr" do not fit
    var bareHour: String {
        let hour = Calendar.current.component(.hour, from: self)
        return switch Locale.current.hourCycle {
        case .oneToTwelve: "\((hour + 11) % 12 + 1)"
        case .zeroToEleven: "\(hour % 12)"
        default: "\(hour)"
        }
    }

    // Without morning or afternoon, where that is already said
    var bareTime: String {
        switch Locale.current.hourCycle {
        case .oneToTwelve, .zeroToEleven: bareHour + formatted(.verbatim(":\(minute: .twoDigits)", timeZone: .current, calendar: .current))
        default: formatted(.dateTime.hour().minute())
        }
    }
}
