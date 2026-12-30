import Foundation

// Reads what the band recorded since last time into the history. Everything can be read twice without harm, so each
// reading starts a little before the previous one ended, and one that breaks off starts over next time.
@MainActor
struct SyncEngine {
    let session: HuaweiSession
    let store: HistoryStore
    // nil while the band has not told them
    let capabilities: BandCapabilities?

    // A band keeps about a week; what is older comes back empty
    static let firstReading: TimeInterval = 14 * 86400

    // As the technical log calls them
    enum Part: String {
        case steps = "Pasos", activity = "Actividad", stress = "Estrés", sleep = "Sueño", workouts = "Entrenamientos"

        // Inside a sentence
        var name: String {
            switch self {
            case .steps: String(localized: "pasos")
            case .activity: String(localized: "actividad")
            case .stress: String(localized: "estrés")
            case .sleep: String(localized: "sueño")
            case .workouts: String(localized: "entrenamientos")
            }
        }
    }

    struct Report: Equatable {
        var parts = 0
        var failed: [Part] = []
        // Of the failed ones, those the band did not answer at all
        var unanswered = 0
        var isComplete: Bool { failed.isEmpty }
        var isEmpty: Bool { failed.count == parts }
        // The link is up and nobody listens at the other end
        var isDead: Bool { parts > 0 && unanswered == parts }
    }

    // `changed` is called whenever there is something new to show. A part that fails is reported and the others go on;
    // only losing the connection ends it. The files of stress and sleep, the expensive part, are left out when they were
    // read less than `filesEvery` seconds ago. `progress` goes from 0 to 1 over all the parts.
    func run(now: Date = Date(), filesEvery: TimeInterval = 0, progress: (Double) -> Void = { _ in }, changed: () -> Void = {}) async throws -> Report {
        var report = Report()
        var marks = await store.marks()

        func isDue(_ mark: Date?) -> Bool { mark.map { !(0..<filesEvery).contains(now.timeIntervalSince($0)) } ?? true }

        let readsStress = capabilities?.supports(0x20, 0x09) == true && isDue(marks.stress)
        let readsSleep = isDue(marks.sleep)
        let readsWorkouts = capabilities?.supports(Workouts.serviceId, Workouts.Command.list) == true
        let lastMinutes = since(marks.activity, now: now, overlap: 1800)

        // The seconds each part takes on a Band 10, more or less. The minutes depend on how long it has been, and a file on
        // the band, which needs a while to get it ready however small it is.
        let totalsTime = 0.5, stressTime = 3.0, sleepTime = 2.5, workoutsTime = 1.0
        let activityTime = 1 + 4.5 * now.timeIntervalSince(lastMinutes) / 86400
        let time = totalsTime + activityTime + (readsStress ? stressTime : 0) + (readsSleep ? sleepTime : 0) + (readsWorkouts ? workoutsTime : 0)
        var done = 0.0

        func part(_ part: Part, takes seconds: Double, _ work: () async throws -> Void) async throws {
            report.parts += 1
            do {
                try await work()
                changed()
            } catch HuaweiSessionError.disconnected, HuaweiSessionError.notPaired {
                // Not paired any more: the connection went while something was being stored
                throw HuaweiSessionError.disconnected
            } catch {
                if case HuaweiSessionError.timeout = error { report.unanswered += 1 }
                session.log(.error, "\(part.rawValue): \(error)")
                report.failed.append(part)
            }
            done += seconds
            progress(min(1, done / time))
        }

        try await part(.steps, takes: totalsTime) {
            try await store.set(try await session.dayTotals(), at: now)
        }
        try await part(.activity, takes: activityTime) {
            var isEmpty = true
            try await session.samples(from: lastMinutes, to: now, progress: { progress(min(1, (done + activityTime * $0) / time)) }) {
                try await store.add($0)
                if !$0.isEmpty { isEmpty = false }
            }
            // A busy band may answer that it has nothing (FINDINGS.md): ask for the same again next time
            guard !isEmpty else { return }
            marks.activity = now
            try await store.set(marks)
        }
        if readsStress {
            try await part(.stress, takes: stressTime) {
                guard try await file(.stress, since: since(marks.stress, now: now, overlap: 6 * 3600), now: now, read: { bytes in
                    let readings = StressFile.parse(bytes)
                    try await store.add(readings)
                    return readings.count
                }) else { return }
                marks.stress = now
                try await store.set(marks)
            }
        }
        if readsSleep {
            try await part(.sleep, takes: sleepTime) {
                // Taken for a band without sequence_data it would be asked for the old records, and the nights it has
                // would count as read
                guard let capabilities, !(capabilities.supports(0x01, 0x37) && capabilities.expanded.isEmpty) else {
                    throw HuaweiSessionError.unsupported("faltan las capacidades")
                }
                let start = since(marks.sleep, now: now, overlap: 36 * 3600)
                if capabilities.has(BandCapabilities.Bit.sequenceSleep) {
                    guard try await file(.sleep, since: start, now: now, read: { bytes in
                        let nights = SleepSequence.parse(bytes)
                        try await store.add(nights)
                        return nights.count
                    }) else { return }
                } else {
                    try await store.add(SleepSession.sessions(from: try await session.sleepPieces(from: start, to: now)))
                }
                marks.sleep = now
                try await store.set(marks)
            }
        }
        if readsWorkouts {
            try await part(.workouts, takes: workoutsTime) {
                try await session.workouts(from: await store.workoutsStart(at: now), to: now, isKnown: { await store.has($0, at: now) },
                                           each: { try await store.add([$0]) })
            }
        }
        return report
    }

    private func since(_ mark: Date?, now: Date, overlap: TimeInterval) -> Date {
        let oldest = now.addingTimeInterval(-Self.firstReading)
        guard let mark, mark <= now else { return oldest }
        return max(oldest, mark.addingTimeInterval(-overlap))
    }

    // The bytes are stored before anyone tries to understand them: the band may not hand the file out twice.
    // False when the band never offered it, so the same period has to be asked for again
    private func file(_ kind: FileDownload.Kind, since start: Date, now: Date, read: ([UInt8]) async throws -> Int) async throws -> Bool {
        let downloaded: [UInt8]?
        do {
            downloaded = try await session.download(kind, from: start, to: now, keep: { try await store.keepRaw($0, name: kind.name, at: now) })
        } catch is FileDownload.NotOffered {
            session.log(.info, "\(kind.name): la pulsera no lo ofreció")
            return false
        }
        // With nothing new, the last one again: it may be one that nobody understood, and the band does not repeat it
        var latest = downloaded
        if latest == nil { latest = await store.lastRaw(kind.name) }
        guard let bytes = latest else { return true }
        let count = try await read(bytes)
        guard count > 0 || bytes.count <= kind.emptySize else {
            throw HuaweiAuthError.unexpected("\(kind.name): \(bytes.count) B sin registros conocidos")
        }
        if downloaded != nil { session.log(.success, "\(kind.name): \(count) registros") }
        return true
    }
}
