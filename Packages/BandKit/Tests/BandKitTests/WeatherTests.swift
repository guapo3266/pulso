import XCTest
@testable import BandKit

@MainActor
final class WeatherTests: XCTestCase {
    // A real answer for Madrid, cut to three hours and three days
    private let answer = Data("""
    {"latitude":40.39599,"longitude":-3.6793447,"utc_offset_seconds":3600,"timezone":"Europe/Madrid","elevation":667.0,
     "current":{"time":1798097400,"interval":900,"temperature_2m":1.5,"weather_code":45,"wind_speed_10m":4.7,"wind_direction_10m":360,"uv_index":0.00},
     "hourly":{"time":[1798095600,1798099200,1798102800],"temperature_2m":[1.4,-1.6,null],"weather_code":[45,1,0]},
     "daily":{"time":[1798066800,1798153200,1798239600],"weather_code":[45,1,63],"temperature_2m_max":[12.8,13.8,13.4],
     "temperature_2m_min":[1.4,-0.9,1.4],"sunrise":[1798097735,1798184159,0],"sunset":[1798131186,1798217621,0]}}
    """.utf8)
    private let now = Date(timeIntervalSince1970: 1_798_097_500)

    private func forecast() throws -> Forecast {
        var forecast = try OpenMeteo.forecast(from: answer, now: now)
        forecast.place = "Madrid"
        return forecast
    }

    func testReadingOpenMeteo() throws {
        let forecast = try self.forecast()
        XCTAssertEqual(forecast.time, 1_798_097_500)
        XCTAssertEqual(forecast.sky, .fog)
        XCTAssertEqual(forecast.temperature, 2)
        XCTAssertEqual(forecast.hours, [.init(time: 1_798_095_600, sky: .fog, temperature: 1), .init(time: 1_798_099_200, sky: .sunny, temperature: -2)])
        XCTAssertEqual(forecast.days, [.init(sky: .fog, high: 13, low: 1, sunrise: 1_798_097_735, sunset: 1_798_131_186),
                                       .init(sky: .sunny, high: 14, low: -1, sunrise: 1_798_184_159, sunset: 1_798_217_621),
                                       .init(sky: .rain, high: 13, low: 1)])
    }

    func testAnErrorIsNotWeather() {
        XCTAssertThrowsError(try OpenMeteo.forecast(from: Data(#"{"error":true,"reason":"Limit exceeded"}"#.utf8), now: now))
        XCTAssertThrowsError(try OpenMeteo.forecast(from: Data("<html>".utf8), now: now))
    }

    func testThePlaceIsRounded() {
        let address = OpenMeteo.url(latitude: 19.432608, longitude: -99.133209).absoluteString
        XCTAssertTrue(address.hasPrefix("https://api.open-meteo.com/v1/forecast?latitude=19.43&longitude=-99.13&"))
        XCTAssertFalse(address.contains("19.432"))
    }

    func testTheWholeConversation() async throws {
        let band = try await makePairedBand()
        let capabilities = try await band.session.capabilities()
        band.forgetMessages()
        try await band.session.send(forecast(), capabilities: capabilities, fahrenheit: false)
        XCTAssertEqual(band.received.map(\.id), [[0x0F, 9], [0x0F, 5], [0x0F, 2], [0x0F, 6], [0x0F, 0x0A], [0x0F, 1], [0x0F, 8]])
        XCTAssertEqual(band.received.map(\.isEncrypted), [Bool](repeating: true, count: 7))

        let now = try XCTUnwrap(band.messages(0x0F, 1).first?.tags)
        XCTAssertEqual(now.inside(0x81)?[0x02], [0x12])
        // From the north, 1 Beaufort
        XCTAssertEqual(now.inside(0x81)?[0x03], [8, 1])
        XCTAssertEqual(now.inside(0x85)?[0x06], [1])
        XCTAssertEqual(now.inside(0x85)?[0x07], [13])
        XCTAssertEqual(now.text(0x08), "Madrid")
        XCTAssertEqual(now[0x09], [2])
        XCTAssertEqual(now[0x0A], [0])
        XCTAssertEqual(now.number(0x0C), 1_798_097_500)
        XCTAssertEqual(now.text(0x0E), "Open-Meteo")

        let later = try XCTUnwrap(band.messages(0x0F, 8).first?.tags)
        let hours = (later.inside(0x81)?.items ?? []).compactMap { Tags($0.value) }
        XCTAssertEqual(hours.map { $0.number(0x03) }, [1_798_095_600, 1_798_099_200])
        // Below zero in one signed byte
        XCTAssertEqual(hours.map { $0[0x05] }, [[1], [0xFE]])
        let days = (later.inside(0x90)?.items ?? []).compactMap { Tags($0.value) }
        XCTAssertEqual(days.map { $0.number(0x12) }, [1_798_097_500, 1_798_183_900, 1_798_270_300])
        XCTAssertEqual(days.map { $0[0x13] }, [[0x12], [0x00], [0x08]])
        XCTAssertEqual(days.map { $0.number(0x16) }, [1_798_097_735, 1_798_184_159, nil])
        // Full moon on 24 December 2026
        XCTAssertEqual(days.map { $0[0x1E] }, [[5], [6], [6]])
        XCTAssertEqual(band.complaints, [])
    }

    func testOnlyWhatTheBandShowsIsSent() throws {
        var support = BandWeather.Support()
        XCTAssertEqual(BandWeather.current(try forecast(), support, fahrenheit: false).serialize(), [])
        support.read(basic: 0x20)
        XCTAssertEqual(BandWeather.current(try forecast(), support, fahrenheit: false).serialize(), [0x09, 1, 2])
        XCTAssertEqual(BandWeather.days(try forecast(), BandWeather.Support()).nested(0x90)?.all(0x91).map(\.description), ["12:4", "12:4", "12:4"])
    }

    func testABandThatDoesNotAnswerTheStart() async throws {
        let band = try await makePairedBand(timeScale: 0.05)
        let capabilities = try await band.session.capabilities()
        band.silent = [[0x0F, 0x09]]
        try await band.session.send(forecast(), capabilities: capabilities, fahrenheit: true)
        XCTAssertEqual(band.messages(0x0F, 5).first?.tags[0x01], [1])
        XCTAssertEqual(band.messages(0x0F, 8).count, 1)
    }

    func testTheBandAsksForIt() async throws {
        let band = try await makePairedBand()
        var asked = 0
        band.session.onWeatherWanted = { asked += 1 }
        band.send(0x0F, 0x04, Wire.tlv([0x01: [1], 0x02: [1]]))
        await band.settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(band.messages(0x0F, 4).map { $0.tags.number(0x7F) }, [0x186A0])
        XCTAssertEqual(band.messages(0x0F, 4).map(\.isEncrypted), [true])
        // An answer is not a request, whatever it says
        band.send(0x0F, 0x04, Wire.tlv([0x7F: Wire.be(0x186AA, 4)]))
        await band.settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(band.messages(0x0F, 4).count, 1)
        XCTAssertEqual(band.complaints, [])
    }

    func testTheHoursOfTheSunAreLeftOutWhenItRefusesThem() async throws {
        let band = try await makePairedBand()
        let capabilities = try await band.session.capabilities()
        band.refusesSun = true
        try await band.session.send(forecast(), capabilities: capabilities, fahrenheit: false)
        let days = band.messages(0x0F, 8).map { ($0.tags.inside(0x90)?.items ?? []).compactMap { Tags($0.value)?.number(0x16) }.count }
        XCTAssertEqual(days, [2, 0])
    }

    func testNotWanted() async throws {
        let band = try await makePairedBand()
        var capabilities = try await band.session.capabilities()
        band.session.refuseWeather(capabilities)
        XCTAssertEqual(band.messages(0x0F, 7).count, 0)
        band.commands[0x0F]?.append(7)
        capabilities = try await band.session.capabilities()
        band.session.refuseWeather(capabilities)
        XCTAssertEqual(band.messages(0x0F, 7).map { $0.tags[0x01] }, [[2]])
        band.commands[0x0F]?.append(0x0C)
        capabilities = try await band.session.capabilities()
        band.session.refuseWeather(capabilities)
        XCTAssertEqual(band.messages(0x0F, 7).count, 1)
        XCTAssertEqual(band.messages(0x0F, 0x0C).map { $0.tags.inside(0x81)?[0x02] }, [[2]])
    }

    // The band shows no weather at all with one of another day
    func testTheSunOfAnotherDayIsLeftOut() throws {
        var support = BandWeather.Support()
        support.sun = true
        func sent(_ sunset: String, in zone: String) throws -> Int? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            var forecast = try self.forecast()
            forecast.time = unix("2026-06-24T12:00:00Z")
            forecast.days = [.init(sky: .sunny, high: 13, low: 8, sunset: unix(sunset))]
            return BandWeather.days(forecast, support, calendar: calendar).nested(0x90)?.nested(0x91)?.int(0x17)
        }
        XCTAssertNil(try sent("2026-06-25T00:03:00Z", in: "Atlantic/Reykjavik"))
        XCTAssertEqual(try sent("2026-06-24T23:58:00Z", in: "Atlantic/Reykjavik"), unix("2026-06-24T23:58:00Z"))
        // Already tomorrow in Greenwich, but not there
        XCTAssertEqual(try sent("2026-06-25T01:15:00Z", in: "America/Mexico_City"), unix("2026-06-25T01:15:00Z"))
    }

    func testWind() {
        XCTAssertEqual([0, 22, 23, 90, 180, 270, 337, 338, 360].map(BandWeather.windDirection), [8, 8, 1, 2, 4, 6, 7, 8, 8])
        XCTAssertEqual(BandWeather.windDirection(-1), 0)
        XCTAssertEqual([0, 1, 5.9, 6, 19.9, 117.9, 118, 300].map(BandWeather.beaufort), [0, 1, 1, 2, 3, 11, 12, 12])
    }

    func testMoon() {
        // From published dates of 2026: new 9 December, first quarter 17, full 24, third quarter 30
        XCTAssertEqual(["2026-12-09T01:00:00Z", "2026-12-13T00:00:00Z", "2026-12-17T06:00:00Z", "2026-12-20T00:00:00Z", "2026-12-24T01:00:00Z",
                        "2026-12-27T06:00:00Z", "2026-12-31T06:00:00Z", "2027-01-03T12:00:00Z"].map { BandWeather.moonPhase(unix($0)) }, [1, 2, 3, 4, 5, 6, 7, 8])
    }
}
