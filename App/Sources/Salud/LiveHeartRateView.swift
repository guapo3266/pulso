import Charts
import SwiftUI

// The band measures only while this is on screen: its sensor uses a lot of battery
struct LiveHeartRateView: View {
    @Environment(BandLink.self) private var link
    @Environment(\.scenePhase) private var phase
    @State private var hasStarted = false

    private var hasFailed: Bool { hasStarted && phase == .active && link.state == .ready && !link.isMeasuring && link.heartRate == nil }

    var body: some View {
        Group {
            if link.state != .ready {
                ContentUnavailableView("Pulsera desconectada", systemImage: "applewatch.slash")
            } else if hasFailed {
                ContentUnavailableView {
                    Label("No se pudo medir", systemImage: "heart.slash")
                } actions: {
                    Button("Reintentar", action: start).mainAction().padding(.top, 12)
                }
            } else {
                measurement
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if phase == .active { start() } }
        .onChange(of: link.state == .ready && link.isMeasuring, initial: true) { _, isLive in
            UIApplication.shared.isIdleTimerDisabled = isLive
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            stop()
        }
        .onChange(of: phase) { phase == .active ? start() : stop() }
        .onChange(of: link.state) { if link.state == .ready, phase == .active { start() } }
    }

    private var measurement: some View {
        VStack(spacing: 0) {
            Spacer()
            BeatingHeart(link: link)
            Text(link.heartRate.map { "\($0)" } ?? " ")
                .font(.system(size: 132, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText(value: Double(link.heartRate ?? 0)))
                .animation(.snappy, value: link.heartRate)
                .padding(.vertical, -12)
                .overlay { if link.heartRate == nil { ProgressView().controlSize(.large) } }
            Text("lpm")
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(link.heartRate == nil ? 0 : 1)
            Spacer()
            LiveLine(samples: link.heartRateHistory)
                .frame(height: 150)
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pulso")
        .accessibilityValue(link.heartRate.map(Metric.heartRate.spoken) ?? String(localized: "Midiendo"))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func start() {
        link.startHeartRate()
        hasStarted = true
    }

    private func stop() {
        link.stopHeartRate()
        hasStarted = false
    }
}

// Beats at the real rate
private struct BeatingHeart: View {
    let link: BandLink

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beats = 0

    private var isWaiting: Bool { link.heartRate == nil }

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 64))
            .foregroundStyle(isWaiting ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Metric.heartRate.color))
            .keyframeAnimator(initialValue: 1.0, trigger: beats) { heart, scale in
                heart.scaleEffect(scale)
            } keyframes: { _ in
                CubicKeyframe(1.18, duration: 0.1)
                SpringKeyframe(1, duration: 0.25, spring: .snappy)
            }
            .animation(.smooth, value: isWaiting)
            .task(id: isWaiting || reduceMotion) {
                guard !reduceMotion else { return }
                // Read again on every beat, so the rhythm follows the number
                while !Task.isCancelled, let bpm = link.heartRate, bpm > 0 {
                    beats += 1
                    try? await Task.sleep(for: .seconds(60 / Double(bpm)))
                }
            }
    }
}

private struct LiveLine: View {
    let samples: [HeartRateStream.Sample]

    private static let seconds: TimeInterval = 60

    private struct Point: Identifiable {
        let id: Int
        let time: Date
        let bpm: Int
    }

    var body: some View {
        let points = recent
        if let last = points.last {
            let values = points.map(\.bpm)
            let low = Double(values.min() ?? last.bpm), high = Double(values.max() ?? last.bpm)
            let room = max(4, (24 - (high - low)) / 2)
            Chart {
                ForEach(points) {
                    LineMark(x: .value("Hora", $0.time), y: .value("Pulso", $0.bpm))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                PointMark(x: .value("Hora", last.time), y: .value("Pulso", last.bpm))
                    .symbolSize(110)
            }
            .foregroundStyle(Metric.heartRate.color)
            .chartXScale(domain: last.time.addingTimeInterval(-Self.seconds)...last.time.addingTimeInterval(1.5))
            .chartYScale(domain: (low - room)...(high + room))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.35)], startPoint: .leading, endPoint: .trailing)
            }
        } else {
            Color.clear
        }
    }

    private var recent: [Point] {
        guard let end = samples.last?.time else { return [] }
        return samples.enumerated().compactMap { i, sample in
            guard let time = sample.time, end.timeIntervalSince(time) <= Self.seconds else { return nil }
            return Point(id: i, time: time, bpm: sample.bpm)
        }
    }
}
