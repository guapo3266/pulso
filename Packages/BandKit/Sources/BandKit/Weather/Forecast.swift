import Foundation

// The weather as the band shows it: temperatures in whole Celsius degrees, times in Unix seconds
struct Forecast: Equatable, Codable {
    struct Hour: Equatable, Codable {
        var time: Int
        var sky: Sky
        var temperature: Int
    }

    struct Day: Equatable, Codable {
        var sky: Sky
        var high: Int
        var low: Int
        var sunrise: Int?
        var sunset: Int?
    }

    var place = ""
    var time: Int
    var sky: Sky
    var temperature: Int
    // km/h, and where it comes from in degrees
    var wind: Double
    var windDirection: Double
    var ultraviolet: Double
    var hours: [Hour]
    // Today first
    var days: [Day]
}

// Huawei's own weather codes (Gadgetbridge, AGPL-3.0: packets/Weather.java, iconToByte), the ones Open-Meteo can tell
enum Sky: UInt8, Codable, CaseIterable {
    case sunny = 0x00, cloudy, overcast, showers, thunder, thunderAndHail
    case lightRain = 0x07, rain, heavyRain, rainStorm
    case flurries = 0x0D, lightSnow, snow, heavySnow
    case fog = 0x12, freezingRain
    case unknown = 0x63

    // WMO weather interpretation codes, as in Open-Meteo's documentation
    init(wmo code: Int) {
        self = switch code {
        case 0, 1: .sunny
        case 2: .cloudy
        case 3: .overcast
        case 45, 48: .fog
        case 51, 53, 55, 61: .lightRain
        case 56, 57, 66, 67: .freezingRain
        case 63: .rain
        case 65: .heavyRain
        case 71, 85: .lightSnow
        case 73: .snow
        case 75, 86: .heavySnow
        case 77: .flurries
        case 80, 81: .showers
        case 82: .rainStorm
        case 95: .thunder
        case 96, 99: .thunderAndHail
        default: .unknown
        }
    }
}

// Open-Meteo (open-meteo.com, data under CC BY 4.0): no account and no key. It gets the place rounded to about a
// kilometre and nothing else.
enum OpenMeteo {
    static func url(latitude: Double, longitude: Double) -> URL {
        func rounded(_ degrees: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), degrees) }
        var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        url.queryItems = [
            URLQueryItem(name: "latitude", value: rounded(latitude)),
            URLQueryItem(name: "longitude", value: rounded(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,wind_speed_10m,wind_direction_10m,uv_index"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "8"),
            URLQueryItem(name: "forecast_hours", value: "24"),
        ]
        return url.url!
    }

    private struct Answer: Decodable {
        struct Current: Decodable {
            var temperature_2m: Double
            var weather_code: Int
            var wind_speed_10m: Double?
            var wind_direction_10m: Double?
            var uv_index: Double?
        }

        struct Hourly: Decodable {
            var time: [Int]
            var temperature_2m: [Double?]
            var weather_code: [Int?]
        }

        struct Daily: Decodable {
            var time: [Int]
            var weather_code: [Int?]
            var temperature_2m_max: [Double?]
            var temperature_2m_min: [Double?]
            var sunrise: [Int?]
            var sunset: [Int?]
        }

        var current: Current
        var hourly: Hourly
        var daily: Daily
    }

    static func forecast(from data: Data, now: Date) throws -> Forecast {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        func whole(_ degrees: Double) -> Int { Int(max(-99, min(99, degrees.rounded()))) }
        func at<T>(_ list: [T?], _ i: Int) -> T? { list.indices.contains(i) ? list[i] : nil }

        let hourly = answer.hourly, daily = answer.daily
        let hours = hourly.time.indices.compactMap { i -> Forecast.Hour? in
            guard let temperature = at(hourly.temperature_2m, i) else { return nil }
            return Forecast.Hour(time: hourly.time[i], sky: at(hourly.weather_code, i).map(Sky.init(wmo:)) ?? .unknown, temperature: whole(temperature))
        }
        // Without a gap: a day's place in the list says which one it is
        let days = daily.time.indices.map { i -> Forecast.Day? in
            guard let high = at(daily.temperature_2m_max, i), let low = at(daily.temperature_2m_min, i) else { return nil }
            // 0 where the sun does not rise or set
            return Forecast.Day(sky: at(daily.weather_code, i).map(Sky.init(wmo:)) ?? .unknown, high: whole(high), low: whole(low),
                                sunrise: at(daily.sunrise, i).flatMap { $0 > 0 ? $0 : nil }, sunset: at(daily.sunset, i).flatMap { $0 > 0 ? $0 : nil })
        }.prefix(while: { $0 != nil }).compactMap { $0 }
        return Forecast(time: Int(now.timeIntervalSince1970), sky: Sky(wmo: answer.current.weather_code), temperature: whole(answer.current.temperature_2m),
                        wind: answer.current.wind_speed_10m ?? 0, windDirection: answer.current.wind_direction_10m ?? 0,
                        ultraviolet: answer.current.uv_index ?? 0, hours: hours, days: days)
    }
}
