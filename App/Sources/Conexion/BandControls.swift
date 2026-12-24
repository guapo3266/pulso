import Foundation
import Observation

// What the person tells the band: settings, alarms, weather, and one looking for the other
@MainActor @Observable
final class BandControls {
    // Only what was chosen here: the band does not say how it stands
    private(set) var choices: [BandSetting: Bool] = [:]
    // nil until the band has told them
    private(set) var alarms: [BandAlarm]?
    private(set) var isFinding = false
    // The band is looking for this phone
    private(set) var isCalled = false
    // The band did not take the last change
    var hasFailed = false

    let weather: WeatherFeed
    let faces: BandFaces

    @ObservationIgnored private let link: BandLink
    @ObservationIgnored private let ringer = Ringer()
    @ObservationIgnored private var findTask: Task<Void, Never>?
    @ObservationIgnored private var callTask: Task<Void, Never>?
    @ObservationIgnored private var alarmTask: Task<Void, Never>?
    @ObservationIgnored private var lastChange: UUID?

    private static let key = "bandSettings"

    init(link: BandLink) {
        self.link = link
        weather = WeatherFeed(link: link)
        faces = BandFaces(link: link)
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: Bool].self, from: data) {
            choices = saved.reduce(into: [:]) { result, item in BandSetting(rawValue: item.key).map { result[$0] = item.value } }
        }
        link.onReady = { [weak self] in self?.ready(isNew: $0) }
        link.onFindPhone = { [weak self] in self?.call($0) }
        // Not at every request: an answer it does not like would make it ask without end
        link.onWeatherWanted = { [weak self] in self?.weather.refresh(ifOlderThan: 60) }
    }

#if DEBUG
    func demo(choices: [BandSetting: Bool], alarms: [BandAlarm], forecast: Forecast?, isFinding: Bool = false) {
        self.choices = choices
        self.alarms = alarms
        self.isFinding = isFinding
        weather.demo(forecast)
    }
#endif

    private func ready(isNew: Bool) {
        findTask?.cancel()
        isFinding = false
        weather.refresh()
        guard isNew, !choices.isEmpty else { return }
        // Huawei Health had the band meanwhile and may have changed them
        let chosen = choices.filter { link.capabilities?.supports($0.key) == true }
        Task { for (setting, isOn) in chosen { try? await link.perform { try await $0.set(setting, isOn) } } }
    }

    func appBecameActive() { weather.refresh() }

    func appWentToBackground() {
        // Nobody would be left to stop it
        if isFinding { find(false) }
    }

    // MARK: - Settings

    func choose(_ setting: BandSetting, _ isOn: Bool) {
        let before = choices[setting]
        guard isOn != before else { return }
        choices[setting] = isOn
        Task {
            do {
                try await link.perform { try await $0.set(setting, isOn) }
                let saved = choices.reduce(into: [:]) { $0[$1.key.rawValue] = $1.value }
                UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.key)
            } catch {
                if choices[setting] == isOn { choices[setting] = before }
                hasFailed = true
            }
        }
    }

    // MARK: - Alarms

    var nextAlarm: Date? { alarms?.compactMap { $0.next(after: Date()) }.min() }

    func loadAlarms() async {
        guard link.capabilities?.hasAlarms == true, alarmTask == nil,
              let read = try? await link.perform({ try await $0.alarms() }), alarmTask == nil else { return }
        alarms = read.byTime
    }

    func add(_ alarm: BandAlarm) {
        change { list in
            guard let place = list.freePlace else { return }
            var new = alarm
            new.id = place
            list.append(new)
        }
    }

    func update(_ alarm: BandAlarm) {
        change { list in
            if let i = list.firstIndex(where: { $0.id == alarm.id }) { list[i] = alarm }
        }
    }

    func remove(_ alarm: BandAlarm) { change { $0.removeAll { $0.id == alarm.id } } }

    // The whole list is written, so the band's own comes first: an alarm may have been changed on its screen
    private func change(_ edit: @escaping (inout [BandAlarm]) -> Void) {
        let previous = alarmTask
        var shown = alarms ?? []
        edit(&shown)
        alarms = shown.byTime
        let id = UUID()
        lastChange = id
        alarmTask = Task {
            await previous?.value
            do {
                let saved = try await link.perform { session in
                    var list = try await session.alarms()
                    edit(&list)
                    try await session.set(list)
                    return try await session.alarms()
                }
                if lastChange == id { alarms = saved.byTime }
            } catch {
                hasFailed = true
                if lastChange == id, let read = try? await link.perform({ try await $0.alarms() }) { alarms = read.byTime }
            }
            if lastChange == id { alarmTask = nil }
        }
    }

    // MARK: - Finding

    func find(_ isOn: Bool) {
        findTask?.cancel()
        isFinding = isOn
        link.tell { $0.findBand(isOn) }
        guard isOn else { return }
        findTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.find(false)
        }
    }

    private func call(_ isOn: Bool) {
        guard isOn else { return stopRinging() }
        guard !isCalled else { return }
        isCalled = true
        ringer.start()
        callTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.found()
        }
    }

    // The person has the phone in their hand
    func found() {
        guard isCalled else { return }
        stopRinging()
        link.tell { $0.stopFindingPhone() }
    }

    private func stopRinging() {
        callTask?.cancel()
        isCalled = false
        ringer.stop()
    }
}

extension BandCapabilities {
    var hasFaces: Bool { supports(WatchFaces.serviceId, 0x01) }
    var hasAlarms: Bool { supports(0x08, 0x01) && supports(0x08, 0x03) }
    var hasWeather: Bool { supports(BandWeather.serviceId, BandWeather.Command.current) }
    var settings: [BandSetting] { BandSetting.allCases.filter(supports) }

#if DEBUG
    static let demo: BandCapabilities = {
        var result = BandCapabilities(commands: [0x01: [0x04, 0x09], 0x07: [0x16, 0x17, 0x24], 0x08: [0x01, 0x03], 0x0F: [0x01], 0x27: [0x01]])
        result.expanded = [UInt8](repeating: 0xFF, count: 32)
        return result
    }()
#endif
}
