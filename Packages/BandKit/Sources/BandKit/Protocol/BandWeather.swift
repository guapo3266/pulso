import Foundation

// The weather for the band. Ported from Gadgetbridge (AGPL-3.0): packets/Weather.java and HuaweiWeatherManager.java
enum BandWeather {
    static let serviceId: UInt8 = 0x0F

    enum Command {
        static let current: UInt8 = 0x01
        static let support: UInt8 = 0x02
        static let request: UInt8 = 0x04
        static let unit: UInt8 = 0x05
        static let moreSupport: UInt8 = 0x06
        static let problem: UInt8 = 0x07
        static let forecast: UInt8 = 0x08
        static let start: UInt8 = 0x09
        static let sunSupport: UInt8 = 0x0A
        static let newProblem: UInt8 = 0x0C
    }

    // In tag 7F of 0F/04: the band wants the weather. A Band 10 says so with one byte in tag 01, as in Huawei Health's own
    // table of messages (serviceId_15.json).
    static let wanted = 0x186AA
    static func isRequest(_ tlv: HuaweiTLV) -> Bool { tlv.int(0x7F) == wanted || tlv.value(0x01)?.count == 1 }
    // What the phone says to anything else in it
    static var heard: HuaweiTLV { HuaweiTLV().with(0x01, .bigEndian(UInt32(HuaweiPacket.resultSuccess))) }

    // What this band shows. Nothing else is sent.
    struct Support: Equatable {
        var wind = false, highAndLow = false, place = false, temperature = false, unit = false
        var time = false, source = false, sky = false
        var sun = false, moon = false
        var ultraviolet = false

        mutating func read(basic: Int) {
            wind = basic & 0x02 != 0
            highAndLow = basic & 0x08 != 0
            place = basic & 0x10 != 0
            temperature = basic & 0x20 != 0
            unit = basic & 0x40 != 0
        }

        mutating func read(more: Int) {
            time = more & 0x01 != 0
            source = more & 0x02 != 0
            sky = more & 0x04 != 0
        }

        mutating func read(sun bits: Int) {
            sun = bits & 0x01 != 0
            moon = bits & 0x02 != 0
        }
    }

    // One signed byte
    private static func degrees(_ value: Int) -> [UInt8] { [UInt8(bitPattern: Int8(clamping: value))] }
    private static func time(_ value: Int) -> [UInt8] { .bigEndian(UInt32(clamping: value)) }

    static func current(_ forecast: Forecast, _ support: Support, fahrenheit: Bool) -> HuaweiTLV {
        var outside = HuaweiTLV()
        if support.sky { outside = outside.with(0x02, [forecast.sky.rawValue]) }
        if support.wind { outside = outside.with(0x03, [windDirection(forecast.windDirection), beaufort(forecast.wind)]) }

        var tlv = HuaweiTLV()
        if !outside.items.isEmpty { tlv = tlv.with(0x81, outside.serialize()) }
        if support.highAndLow, let today = forecast.days.first {
            tlv = tlv.with(0x85, HuaweiTLV().with(0x06, degrees(today.low)).with(0x07, degrees(today.high)).serialize())
        }
        if support.place, !forecast.place.isEmpty { tlv = tlv.with(0x08, Array(forecast.place.prefix(20).utf8)) }
        if support.temperature { tlv = tlv.with(0x09, degrees(forecast.temperature)) }
        if support.unit { tlv = tlv.with(0x0A, [fahrenheit ? 1 : 0]) }
        if support.time { tlv = tlv.with(0x0C, time(forecast.time)) }
        if support.source { tlv = tlv.with(0x0E, Array("Open-Meteo".utf8)) }
        if support.ultraviolet { tlv = tlv.with(0x0F, [UInt8(clamping: Int(forecast.ultraviolet.rounded()))]) }
        return tlv
    }

    // Every day goes with the time of the reading plus whole days: a Band 10 refuses midnights (FINDINGS.md in Huawhoop)
    static func days(_ forecast: Forecast, _ support: Support, calendar: Calendar = .current) -> HuaweiTLV {
        var hours = HuaweiTLV()
        for hour in forecast.hours.filter({ $0.time > forecast.time - 3600 }).prefix(24) {
            var item = HuaweiTLV().with(0x03, time(hour.time))
            if support.sky { item = item.with(0x04, [hour.sky.rawValue]) }
            if support.highAndLow || support.temperature { item = item.with(0x05, degrees(hour.temperature)) }
            hours = hours.with(0x82, item.serialize())
        }
        var days = HuaweiTLV()
        for (i, day) in forecast.days.prefix(8).enumerated() {
            let date = forecast.time + i * 86400
            func isThatDay(_ time: Int) -> Bool {
                calendar.isDate(Date(timeIntervalSince1970: TimeInterval(time)), inSameDayAs: Date(timeIntervalSince1970: TimeInterval(date)))
            }
            var item = HuaweiTLV().with(0x12, time(date))
            if support.sky { item = item.with(0x13, [(i == 0 ? forecast.sky : day.sky).rawValue]) }
            if support.highAndLow { item = item.with(0x14, degrees(day.high)).with(0x15, degrees(day.low)) }
            if support.sun {
                // One of another day would leave the band without any weather at all (HuaweiWeatherManager.fixupWeather)
                if let sunrise = day.sunrise, isThatDay(sunrise) { item = item.with(0x16, time(sunrise)) }
                if let sunset = day.sunset, isThatDay(sunset) { item = item.with(0x17, time(sunset)) }
            }
            if support.moon { item = item.with(0x1E, [moonPhase(date)]) }
            days = days.with(0x91, item.serialize())
        }
        var tlv = HuaweiTLV()
        if !hours.items.isEmpty { tlv = tlv.with(0x81, hours.serialize()) }
        if !days.items.isEmpty { tlv = tlv.with(0x90, days.serialize()) }
        return tlv
    }

    // 1 north-east, 2 east ... 8 north
    static func windDirection(_ degrees: Double) -> UInt8 {
        guard (0...360).contains(degrees) else { return 0 }
        let eighth = Int(degrees / 45 + 0.5) % 8
        return eighth == 0 ? 8 : UInt8(eighth)
    }

    // WMO's upper bounds in km/h
    static func beaufort(_ speed: Double) -> UInt8 {
        UInt8([1, 6, 12, 20, 29, 39, 50, 62, 75, 89, 103, 118].firstIndex { speed < $0 } ?? 12)
    }

    // 1 new, 3 first quarter, 5 full, 7 third quarter, the even ones in between, from the new moon of 6 January 2000.
    // 1/60 of a turn to either side of the four, like Gadgetbridge's 6 degrees.
    static func moonPhase(_ time: Int) -> UInt8 {
        let month = 29.530588853 * 86400
        let turns = Double(time - 947_182_440) / month
        let eighths = (turns - turns.rounded(.down)) * 8
        let quarter = (eighths / 2).rounded()
        if abs(eighths / 2 - quarter) <= 4.0 / 60 { return UInt8(Int(quarter) % 4 * 2 + 1) }
        return UInt8(Int(eighths / 2) * 2 + 2)
    }
}

extension HuaweiSession {
    func send(_ forecast: Forecast, capabilities: BandCapabilities?, fahrenheit: Bool) async throws {
        let service = BandWeather.serviceId
        func has(_ command: UInt8) -> Bool { capabilities?.supports(service, command) == true }

        // It answers 0x186A3 as well as success, or nothing
        _ = try await ifAnswered { try await request(service, BandWeather.Command.start, HuaweiTLV().with(0x01, [0x03]), label: "Clima", timeout: 3) }
        if has(BandWeather.Command.unit) {
            _ = try await ifAnswered { try await request(service, BandWeather.Command.unit, HuaweiTLV().with(0x01, [fahrenheit ? 1 : 0]), label: "Clima, unidad", timeout: 5) }
        }

        func bits(_ command: UInt8) async throws -> Int {
            try await request(service, command, HuaweiTLV().with(0x01), label: "Clima, qué muestra").tlv?.int(0x01) ?? 0
        }
        var support = BandWeather.Support()
        support.ultraviolet = capabilities?.has(BandCapabilities.Bit.ultraviolet) == true
        support.read(basic: try await bits(BandWeather.Command.support))
        if has(BandWeather.Command.moreSupport) { support.read(more: try await bits(BandWeather.Command.moreSupport)) }
        if has(BandWeather.Command.sunSupport) { support.read(sun: try await bits(BandWeather.Command.sunSupport)) }

        try await command(service, BandWeather.Command.current, BandWeather.current(forecast, support, fahrenheit: fahrenheit), label: "Clima de ahora")
        if has(BandWeather.Command.forecast) {
            do {
                try await command(service, BandWeather.Command.forecast, BandWeather.days(forecast, support), label: "Pronóstico")
            } catch HuaweiAuthError.watchError where support.sun {
                // It is particular about the hours of the sun: rather without them than without a forecast
                support.sun = false
                try await command(service, BandWeather.Command.forecast, BandWeather.days(forecast, support), label: "Pronóstico sin sol")
            }
        }
    }

    // The person does not want the weather there
    func refuseWeather(_ capabilities: BandCapabilities?) {
        func has(_ command: UInt8) -> Bool { capabilities?.supports(BandWeather.serviceId, command) == true }
        if has(BandWeather.Command.newProblem) {
            send(BandWeather.serviceId, BandWeather.Command.newProblem, HuaweiTLV().with(0x81, HuaweiTLV().with(0x02, [0x02]).serialize()))
        } else if has(BandWeather.Command.problem) {
            send(BandWeather.serviceId, BandWeather.Command.problem, HuaweiTLV().with(0x01, [0x02]))
        }
    }

    // A step whose answer does not matter. Losing the connection does.
    private func ifAnswered<T>(_ work: () async throws -> T) async throws -> T? {
        do {
            return try await work()
        } catch HuaweiSessionError.timeout {
            return nil
        }
    }
}
