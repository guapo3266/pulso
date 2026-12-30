import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(BandLink.self) private var link
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var overview: Overview?

    private struct Load: Hashable { let revision: Int, today: Date }

    var body: some View {
        ScrollView {
            if let overview {
                if overview.isEmpty {
                    EmptyHistory()
                        .containerRelativeFrame(.vertical) { height, _ in height * 0.8 }
                } else {
                    cards(overview)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color.backdrop)
        .navigationTitle(today.dayTitle(short: typeSize.isAccessibilitySize))
        .toolbar { if overview?.isEmpty != true { BandStatus() } }
        .refreshable { await link.syncAndWait() }
        .followsToday($today)
        .task(id: Load(revision: model.revision, today: today)) {
            let loaded = await Overview.load(today: today, from: model.store)
            guard !Task.isCancelled else { return }
            withAnimation(overview == nil ? nil : .smooth) { overview = loaded }
        }
    }

    private func cards(_ overview: Overview) -> some View {
        VStack(spacing: 12) {
            if let night = overview.night { SleepCard(night: night, day: overview.day(night.interval.end, today)) }
            ForEach(overview.wide) { card($0) }
            if let workout = overview.workout { WorkoutCard(workout: workout, day: overview.day(workout.date, today)) }
            if typeSize.isAccessibilitySize {
                ForEach(overview.pairs.flatMap { $0 }) { card($0) }
            } else {
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    ForEach(overview.pairs, id: \.first?.id) { pair in
                        GridRow {
                            ForEach(pair) { card($0).gridCellColumns(pair.count == 1 ? 2 : 1) }
                        }
                    }
                }
            }
        }
    }

    private func card(_ history: MetricHistory) -> some View {
        MetricCard(history: history, day: overview?.day(history.lastDay, today))
    }
}

// The last of everything. What stopped being measured a week ago has no card.
private struct Overview: Equatable {
    var night: SleepSession?
    var metrics: [MetricHistory] = []
    // Whenever it was: the way to the others
    var workout: Workout?

    var isEmpty: Bool { night == nil && metrics.isEmpty && workout == nil }
    private var hasDays: Bool { night != nil || !metrics.isEmpty }

    // The heart's line needs the room; the others go in pairs
    var wide: [MetricHistory] { metrics.filter { $0.metric == .heartRate } }

    var pairs: [[MetricHistory]] {
        let rest = metrics.filter { $0.metric != .heartRate }
        return stride(from: 0, to: rest.count, by: 2).map { Array(rest[$0..<min($0 + 2, rest.count)]) }
    }

    func day(_ date: Date, _ today: Date) -> Date? { date < today ? date : nil }

    static func load(today: Date, from store: HistoryStore) async -> Overview {
        var overview = await week(endingOn: today, from: store)
        // After a while without the band, the last there was
        if !overview.hasDays, let last = await store.lastDay(), last < today { overview = await week(endingOn: last, from: store) }
        overview.workout = await store.workouts().first
        return overview
    }

    private static func week(endingOn today: Date, from store: HistoryStore) async -> Overview {
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: -6, to: today),
              let end = calendar.date(byAdding: .day, value: 1, to: today) else { return Overview() }
        let days = await store.days(in: DateInterval(start: start, end: end))
        var overview = Overview(night: days.last { $0.night != nil }?.night)
        for metric in Metric.allCases {
            guard let day = days.last(where: { $0.has(metric) }) else { continue }
            let history = metric == .hrv
                ? await MetricHistory.load(metric, .week, endingOn: today, from: store)
                : await MetricHistory.load(metric, .day, endingOn: day.day, from: store)
            overview.metrics.append(history)
        }
        return overview
    }
}

private extension DaySummary {
    func has(_ metric: Metric) -> Bool {
        switch metric {
        case .steps: steps != nil
        case .heartRate: heartRate != nil
        case .oxygen: spo2 != nil
        case .hrv: night?.hrv != nil
        case .stress: stress != nil
        }
    }
}

extension MetricHistory: Identifiable {
    var id: Metric { metric }

    var lastDay: Date { Calendar.current.startOfDay(for: points.last?.time.start ?? interval.start) }
}

// MARK: - Cards

private struct SleepCard: View {
    let night: SleepSession
    let day: Date?

    var body: some View {
        NavigationLink {
            SleepView()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(name: String(localized: "Sueño"), icon: "bed.double.fill", color: .sleep, day: day)
                Figure(Quantity.duration(minutes: night.asleepMinutes))
                Hypnogram(night, thickness: 0.8)
                    .frame(height: 52)
            }
            .card()
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel("Sueño")
        .accessibilityValue([night.asleepMinutes.spokenMinutes, day?.fromToday].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct MetricCard: View {
    let history: MetricHistory
    let day: Date?

    private var metric: Metric { history.metric }
    private var latest: Int { history.latest ?? 0 }

    var body: some View {
        NavigationLink {
            MetricDetailView(metric: metric, range: history.range, day: day ?? Date())
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(name: metric.name, icon: metric.icon, color: metric.color, day: day)
                HStack(alignment: .firstTextBaseline) {
                    Figure(latest.formatted(), metric.unit(for: latest))
                    Spacer(minLength: 8)
                    if let resting = history.resting { NoteView(note: .resting(resting), shape: .line) }
                }
                MetricChart(history: history, isCompact: true)
                    .frame(height: metric == .heartRate ? 60 : 44)
                    .accessibilityHidden(true)
            }
            .card()
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(metric.name)
        .accessibilityValue([metric.spoken(latest), history.resting.map { String(localized: "en reposo, \($0)") }, day?.fromToday].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - The band, in the bar

// Nothing while all is well
private struct BandStatus: ToolbarContent {
    @Environment(BandLink.self) private var link

    private var icon: (name: String, label: String)? {
        switch link.state {
        case .ready:
            if link.syncProblem != nil || link.accountRejected { return ("exclamationmark.applewatch", String(localized: "Problema con la pulsera")) }
            guard let battery = link.battery, battery <= 15 else { return nil }
            return ("battery.25percent", String(localized: "Batería de la pulsera, \(battery) por ciento"))
        case .released: return ("applewatch.slash", String(localized: "Pulsera en Huawei Health"))
        case .failed: return ("exclamationmark.applewatch", String(localized: "Problema con la pulsera"))
        default: return ("applewatch.slash", String(localized: "Pulsera desconectada"))
        }
    }

    var body: some ToolbarContent {
        if link.isSyncing {
            ToolbarItem(placement: .topBarTrailing) {
                ProgressView().accessibilityLabel("Sincronizando")
            }
            .sharedBackgroundVisibility(.hidden)
        } else if let icon {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    BandView()
                } label: {
                    Image(systemName: icon.name)
                }
                .accessibilityLabel(icon.label)
            }
        }
    }
}

private struct EmptyHistory: View {
    @Environment(BandLink.self) private var link

    var body: some View {
        VStack(spacing: 36) {
            BandDrawing(face: link.state.face(battery: link.battery, isSyncing: link.isSyncing, progress: link.syncProgress))
            if link.state == .ready {
                BandProblem()
                Button("Sincronizar", systemImage: "arrow.triangle.2.circlepath") { link.sync() }
                    .mainAction()
                    .disabled(link.isSyncing)
            } else {
                BandRecovery()
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}
