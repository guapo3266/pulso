import SwiftUI

extension SleepSession {
    // From top to bottom, only the ones the night has. A nap's sleep counts as light.
    var lanes: [SleepStage] { [.awake, .rem, .light, .deep].filter { minutes(inLane: $0) > 0 } }

    func minutes(inLane lane: SleepStage) -> Int { minutes(lane) + (lane == .light ? minutes(.nap) : 0) }

    // Pieces in a row of the same lane are one
    fileprivate var blocks: [Segment] {
        segments.reduce(into: []) { blocks, segment in
            var segment = segment
            if segment.stage == .nap { segment.stage = .light }
            if let last = blocks.last, last.stage == segment.stage, segment.start - last.end < 60 {
                blocks[blocks.count - 1].minutes = (segment.end - last.start) / 60
            } else {
                blocks.append(segment)
            }
        }
    }
}

// The night as steps between lanes
struct Hypnogram: View {
    let session: SleepSession
    let lanes: [SleepStage]
    let thickness: Double

    init(_ session: SleepSession, lanes: [SleepStage]? = nil, thickness: Double = 0.62) {
        self.session = session
        self.lanes = lanes ?? session.lanes
        self.thickness = thickness
    }

    var body: some View {
        Canvas { context, size in
            guard session.end > session.start, !lanes.isEmpty else { return }
            let lane = size.height / CGFloat(lanes.count)
            let scale = size.width / CGFloat(session.end - session.start)
            func x(_ time: Int) -> CGFloat { CGFloat(time - session.start) * scale }

            var steps = Path()
            var bars: [(CGRect, Color)] = []
            var previous: (end: Int, y: CGFloat)?
            let height = lane * thickness
            for block in session.blocks {
                guard let row = lanes.firstIndex(of: block.stage) else { continue }
                let y = lane * (CGFloat(row) + 0.5)
                if let previous, block.start - previous.end < 60 {
                    // From edge to edge, a little into the rounded corners
                    let inset = (height / 2 - 3) * (y > previous.y ? 1 : -1)
                    steps.move(to: CGPoint(x: x(block.start), y: previous.y + inset))
                    steps.addLine(to: CGPoint(x: x(block.start), y: y - inset))
                }
                let width = max(2, x(block.end) - x(block.start) - 1)
                bars.append((CGRect(x: x(block.start) + 0.5, y: y - height / 2, width: width, height: height), block.stage.color))
                previous = (block.end, y)
            }
            context.stroke(steps, with: .color(.secondary.opacity(0.45)), lineWidth: 1)
            for (rect, color) in bars {
                context.fill(Path(roundedRect: rect, cornerRadius: min(5, rect.width / 2, rect.height / 2), style: .continuous), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

// The big one: each lane carries its name and its minutes, so it needs no legend
struct NightChart: View {
    let session: SleepSession

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var laneHeight: CGFloat = 50

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(session.lanes, id: \.self) { lane in
                    VStack(alignment: .leading, spacing: 6) {
                        label(lane)
                        Hypnogram(session, lanes: [lane], thickness: 1)
                            .frame(height: 22)
                            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 5))
                    }
                }
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(session.lanes, id: \.self) { label($0).frame(height: laneHeight) }
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 6) {
                    Hypnogram(session)
                        .frame(height: laneHeight * CGFloat(session.lanes.count))
                        .background { grid }
                    hours
                }
            }
        }
    }

    private func label(_ lane: SleepStage) -> some View {
        let minutes = session.minutes(inLane: lane)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(alignment: .firstTextBaseline)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        return layout {
            Text(lane.name)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Figure(Quantity.duration(minutes: minutes), style: .subheadline, unitStyle: .caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lane.name)
        .accessibilityValue(minutes.spokenMinutes)
    }

    private var grid: some View {
        Canvas { context, size in
            var lines = Path()
            for row in 0...session.lanes.count {
                let y = size.height * CGFloat(row) / CGFloat(session.lanes.count)
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(lines, with: .color(Color(uiColor: .separator)), lineWidth: 0.5)
        }
    }

    // Whole hours under the lanes
    private var hours: some View {
        GeometryReader { proxy in
            ForEach(ticks, id: \.self) { tick in
                Text(tick, format: .dateTime.hour())
                    .fixedSize()
                    .position(x: proxy.size.width * tick.timeIntervalSince(session.interval.start) / session.interval.duration, y: proxy.size.height / 2)
            }
        }
        .frame(height: 14)
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private var ticks: [Date] {
        let every = session.interval.duration > 5 * 3600 ? 2 : 1
        let edge = session.interval.duration * 0.04
        var result: [Date] = []
        Calendar.current.enumerateDates(startingAfter: session.interval.start, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) { date, _, stop in
            guard let date, date.timeIntervalSince(session.interval.end) < -edge else { return stop = true }
            if Calendar.current.component(.hour, from: date) % every == 0, date.timeIntervalSince(session.interval.start) > edge { result.append(date) }
        }
        return result
    }
}
