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
    // Sheets over everything else: an alert has to come from them
    var openSheets = 0

    let weather: WeatherFeed
    let faces: BandFaces

    @ObservationIgnored private let link: BandLink
    @ObservationIgnored private let ringer = Ringer()
    @ObservationIgnored private var findTask: Task<Void, Never>?
    @ObservationIgnored private var callTask: Task<Void, Never>?
    @ObservationIgnored private var alarmTask: Task<Void, Never>?
    @ObservationIgnored private var lastChange: UUID?
    @ObservationIgnored private var settingTask: Task<Void, Never>?
    // The choices the band took, and its alarms as it last told them
    @ObservationIgnored private var taken: [BandSetting: Bool] = [:]
    @ObservationIgnored private var told: [BandAlarm]? {
        didSet { alarmsAreGoodUntil = told.map { min(Date().addingTimeInterval(300), $0.nextTime ?? .distantFuture) } ?? .distantPast }
    }
    // Until the band says that they changed, or one of them rings and turns itself off. A while, in case it does not say it.
    @ObservationIgnored private var alarmsAreGoodUntil = Date.distantPast
    // It rings and could not be told to stop
    @ObservationIgnored private var mustHush = false

    // `resend`: Huawei Health had the band and may have changed the settings
    private enum Key { static let settings = "bandSettings", resend = "bandSettingsResend" }

    init(link: BandLink) {
        self.link = link
        weather = WeatherFeed(link: link)
        faces = BandFaces(link: link)
        load()
        link.onUnlock = { [weak self] in
            self?.load()
            self?.weather.load()
        }
        link.onConnect = { [weak self] in self?.connected(isNew: $0) }
        link.onIdle = { [weak self] in
            self?.resendSettings()
            self?.weather.refresh()
        }
        link.onRelease = { [weak self] in self?.hush() ?? false }
        link.onFindPhone = { [weak self] in self?.call($0) }
        link.onWeatherWanted = { [weak self] in self?.weather.wanted() }
        link.onAlarmsChanged = { [weak self] in self?.alarmsChanged() }
    }

#if DEBUG
    func demo(choices: [BandSetting: Bool], alarms: [BandAlarm], forecast: Forecast?, isFinding: Bool = false) {
        self.choices = choices
        self.alarms = alarms
        self.isFinding = isFinding
        weather.demo(forecast)
    }
#endif

    // Before the first unlock after a restart there is nothing to read, and iOS may already have opened the app
    private func load() {
        guard taken.isEmpty, choices.isEmpty, let data = UserDefaults.standard.data(forKey: Key.settings),
              let saved = try? JSONDecoder().decode([String: Bool].self, from: data) else { return }
        taken = saved.reduce(into: [:]) { result, item in BandSetting(rawValue: item.key).map { result[$0] = item.value } }
        choices = taken
    }

    // At once, before anything is read
    private func connected(isNew: Bool) {
        if isFinding || mustHush { find(false) }
        guard isNew else { return }
        UserDefaults.standard.set(true, forKey: Key.resend)
        alarms = nil
        told = nil
    }

    func appBecameActive() {
        weather.refresh()
        if alarms != nil { Task { await refreshAlarms() } }
    }

    func appWentToBackground() {
        // Nobody would be left to stop it
        if isFinding { find(false) }
    }

    // MARK: - Settings

    func choose(_ setting: BandSetting, _ isOn: Bool) {
        guard isOn != choices[setting] else { return }
        choices[setting] = isOn
        afterTheOtherSettings { [self] in
            do {
                try await link.perform { try await $0.set(setting, isOn) }
                taken[setting] = isOn
                let saved = taken.reduce(into: [:]) { $0[$1.key.rawValue] = $1.value }
                UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Key.settings)
            } catch {
                // Unless it was changed again meanwhile
                if choices[setting] == isOn { choices[setting] = taken[setting] }
                hasFailed = true
            }
        }
    }

    // Until the band has taken them all
    private func resendSettings() {
        guard link.state == .ready, let can = link.capabilities, UserDefaults.standard.bool(forKey: Key.resend) else { return }
        afterTheOtherSettings { [self] in
            for setting in can.settings {
                guard let isOn = taken[setting] else { continue }
                do { try await link.perform { try await $0.set(setting, isOn) } } catch { return }
            }
            UserDefaults.standard.removeObject(forKey: Key.resend)
        }
    }

    // One by one, or the answers could be taken for each other's
    private func afterTheOtherSettings(_ work: @escaping () async -> Void) {
        let previous = settingTask
        settingTask = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: - Alarms

    private struct ChangedOnTheBand: Error {}

    var nextAlarm: Date? { alarms?.nextTime }

    // Not at every look at the app: iOS makes it active after each notification too
    func refreshAlarms() async {
        if Date() >= alarmsAreGoodUntil { await loadAlarms() }
    }

    func loadAlarms() async {
        guard link.capabilities?.hasAlarms == true, alarmTask == nil,
              let read = try? await link.perform({ try await $0.alarms() }), alarmTask == nil else { return }
        show(read)
    }

    // Only what is already on the screen is read again at once. A change from here ends by reading them.
    private func alarmsChanged() {
        alarmsAreGoodUntil = .distantPast
        if alarms != nil, alarmTask == nil { Task { await refreshAlarms() } }
    }

    private func show(_ read: [BandAlarm]) {
        told = read.byTime
        alarms = told
    }

    func add(_ alarm: BandAlarm) {
        change { list in
            guard let place = list.freePlace else { throw ChangedOnTheBand() }
            var new = alarm
            new.id = place
            list.append(new)
        }
    }

    func update(_ alarm: BandAlarm, to new: BandAlarm) {
        change { list in
            let i = try Self.place(of: alarm, in: list)
            list[i] = new
        }
    }

    func turn(_ alarm: BandAlarm, _ isOn: Bool) {
        change { list in
            let i = try Self.place(of: alarm, in: list)
            list[i].isOn = isOn
        }
    }

    func remove(_ alarm: BandAlarm) {
        change { list in
            let i = try Self.place(of: alarm, in: list)
            list.remove(at: i)
        }
    }

    // The same alarm the person saw, and not another that has its number now. One that has rung turns itself off, and the
    // band names the ones without a name.
    private static func place(of alarm: BandAlarm, in list: [BandAlarm]) throws -> Int {
        let place = list.firstIndex { there in
            (there.id, there.hour, there.minute, there.days) == (alarm.id, alarm.hour, alarm.minute, alarm.days)
                && (there.name == alarm.name || !there.hasOwnName && !alarm.hasOwnName)
        }
        guard let place else { throw ChangedOnTheBand() }
        return place
    }

    // The whole list is written, so the band's own comes first: an alarm may have been changed on its screen
    private func change(_ edit: @escaping (inout [BandAlarm]) throws -> Void) {
        let previous = alarmTask
        var shown = alarms ?? []
        try? edit(&shown)
        alarms = shown.byTime
        let id = UUID()
        lastChange = id
        alarmTask = Task {
            await previous?.value
            do {
                let saved = try await link.perform { session in
                    var list = try await session.alarms()
                    try edit(&list)
                    try await session.set(list)
                    // It has them now, whether or not it tells
                    return (try? await session.alarms()) ?? list
                }
                told = saved.byTime
                if lastChange == id { alarms = told }
            } catch {
                hasFailed = true
                if lastChange == id {
                    alarms = told
                    if let read = try? await link.perform({ try await $0.alarms() }), lastChange == id { show(read) }
                }
            }
            if lastChange == id { alarmTask = nil }
        }
    }

    // MARK: - Finding

    func find(_ isOn: Bool) {
        findTask?.cancel()
        isFinding = isOn
        // Out of reach it goes on ringing: it is told as soon as it is back
        mustHush = !isOn && link.state != .ready
        link.tell { $0.findBand(isOn) }
        guard isOn else { return }
        findTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.find(false)
        }
    }

    // The last thing said before the band is left to Huawei Health. True when there was something to say.
    private func hush() -> Bool {
        guard isFinding else { return false }
        find(false)
        return true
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

private extension [BandAlarm] {
    var nextTime: Date? { compactMap { $0.next(after: Date()) }.min() }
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
