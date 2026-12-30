import Foundation

// The alarms in the band. Ported from Gadgetbridge (AGPL-3.0): packets/Alarms.java
struct BandAlarm: Equatable, Identifiable, Hashable {
    static let places = 1...5
    static let everyDay: UInt8 = 0x7F

    // Its place in the band, 1 to 5
    var id: Int
    var isOn = true
    var hour: Int
    var minute: Int
    // One bit per day, Monday first. None: it rings once.
    var days: UInt8 = 0
    var name = ""

    // `weekday` as in Calendar: 1 is Sunday
    static func bit(weekday: Int) -> UInt8 { 1 << UInt8((weekday + 5) % 7) }

    func rings(on weekday: Int) -> Bool { days & Self.bit(weekday: weekday) != 0 }

    init(id: Int, isOn: Bool = true, hour: Int, minute: Int, days: UInt8 = 0, name: String = "") {
        self.id = id
        self.isOn = isOn
        self.hour = hour
        self.minute = minute
        self.days = days
        self.name = name
    }

    // An empty place has no time
    init?(_ tlv: HuaweiTLV) {
        guard let id = tlv.int(0x03), let time = tlv.value(0x05), time.count == 2, time[0] < 24, time[1] < 60 else { return nil }
        self.init(id: id, isOn: tlv.int(0x04) == 1, hour: Int(time[0]), minute: Int(time[1]),
                  days: (tlv.value(0x06)?.first ?? 0) & Self.everyDay, name: tlv.text(0x07) ?? "")
    }

    var tlv: HuaweiTLV {
        HuaweiTLV()
            .with(0x03, [UInt8(id)])
            .with(0x04, [isOn ? 1 : 0])
            .with(0x05, [UInt8(hour), UInt8(minute)])
            .with(0x06, [days])
            .with(0x07, Array((name.isEmpty ? String(localized: "Alarma") : name).utf8))
    }

    // When it rings next, for the ones that are on
    func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard isOn else { return nil }
        let time = DateComponents(hour: hour, minute: minute)
        guard days != 0 else { return calendar.nextDate(after: date, matching: time, matchingPolicy: .nextTime) }
        return (1...7).filter { rings(on: $0) }.compactMap {
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, weekday: $0), matchingPolicy: .nextTime)
        }.min()
    }
}

extension Array where Element == BandAlarm {
    var freePlace: Int? { BandAlarm.places.first { place in !contains { $0.id == place } } }

    var byTime: [BandAlarm] { sorted { ($0.hour, $0.minute, $0.id) < ($1.hour, $1.minute, $1.id) } }

    // The whole list travels every time: what is not in it is gone from the band
    var message: HuaweiTLV {
        let list = isEmpty ? HuaweiTLV().with(0x82, HuaweiTLV().with(0x03, [0x01]).serialize())
            : sorted { $0.id < $1.id }.reduce(HuaweiTLV()) { $0.with(0x82, $1.tlv.serialize()) }
        return HuaweiTLV().with(0x81, list.serialize())
    }
}

extension HuaweiSession {
    func alarms() async throws -> [BandAlarm] {
        let response = try await command(0x08, 0x03, HuaweiTLV().with(0x01), label: "Alarmas")
        guard let list = response.nested(0x81) else { throw HuaweiAuthError.unexpected("alarmas") }
        // A real Band 10 tells three bytes more than Gadgetbridge knows of
        let known = 0x03...0x07 as ClosedRange<UInt8>
        let unknown = list.items.filter { $0.tag != 0x82 } + list.all(0x82).flatMap(\.items).filter { !known.contains($0.tag) }
        if !unknown.isEmpty {
            noteOnce("Alarmas, sin conocer: " + Set(unknown.map { String(format: "%02X:%d", $0.tag, $0.value.count) }).sorted().joined(separator: " "))
        }
        return list.all(0x82).compactMap(BandAlarm.init)
    }

    func set(_ alarms: [BandAlarm]) async throws {
        try await command(0x08, 0x01, alarms.message, label: "Alarmas")
    }
}
