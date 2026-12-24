import CoreLocation
import MapKit
import Observation
import UIKit

// Brings the weather to the band: when it asks for it, and when it connects or the app opens with an old one
@MainActor @Observable
final class WeatherFeed {
    private(set) var isOn = false
    private(set) var forecast: Forecast?
    // Why the band has none, or an old one
    private(set) var problem: String?
    // Location is off for Pulso
    var isDenied = false

    // About a kilometre: neither the forecast nor the city's name needs more
    private struct Place: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var name: String

        func isAt(_ other: CLLocationCoordinate2D) -> Bool { latitude == Self.rounded(other.latitude) && longitude == Self.rounded(other.longitude) }
        static func rounded(_ degrees: Double) -> Double { (degrees * 100).rounded() / 100 }
    }

    @ObservationIgnored private unowned let link: BandLink
    @ObservationIgnored private let locator = Locator()
    @ObservationIgnored private var place: Place?
    @ObservationIgnored private var sentAt: Date?
    // Sent or not
    @ObservationIgnored private var triedAt: Date?
    @ObservationIgnored private var task: Task<Void, Never>?
    // No cache: the address holds the place, and it would stay on the disk
    @ObservationIgnored private let web: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    private enum Key { static let isOn = "weather", place = "weatherPlace" }

    init(link: BandLink) {
        self.link = link
        load()
    }

    func load() {
        isOn = UserDefaults.standard.bool(forKey: Key.isOn)
        place = UserDefaults.standard.data(forKey: Key.place).flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
    }

#if DEBUG
    func demo(_ forecast: Forecast?) {
        self.forecast = forecast
        isOn = forecast != nil
    }
#endif

    func turn(_ isOn: Bool) {
        self.isOn = isOn
        UserDefaults.standard.set(isOn, forKey: Key.isOn)
        guard !isOn else { return refresh(ifOlderThan: 0) }
        task?.cancel()
        task = nil
        locator.cancel()
        forecast = nil
        problem = nil
        place = nil
        sentAt = nil
        UserDefaults.standard.removeObject(forKey: Key.place)
    }

    // The band asks for it. Not at every request: without a connection, or with an answer it does not like, it could go on
    // asking without end.
    func wanted() {
        guard isOn else { return link.tell { $0.refuseWeather(link.capabilities) } }
        if Self.isPast(triedAt, 60) { refresh(ifOlderThan: 60) }
    }

    private static func isPast(_ date: Date?, _ age: TimeInterval) -> Bool { date.map { abs(Date().timeIntervalSince($0)) >= age } ?? true }

    func refresh(ifOlderThan age: TimeInterval = 1800) {
        guard isOn, task == nil, Self.isPast(sentAt, age) else { return }
        task = Task {
            let time = BackgroundTime("Clima")
            await push()
            time.end()
            if !Task.isCancelled { task = nil }
        }
    }

    private func push() async {
        await updatePlace()
        guard !Task.isCancelled, let place, link.state == .ready, link.capabilities?.hasWeather == true else { return }
        triedAt = Date()
        do {
            let (data, response) = try await web.data(from: OpenMeteo.url(latitude: place.latitude, longitude: place.longitude))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            var forecast = try OpenMeteo.forecast(from: data, now: Date())
            forecast.place = place.name
            guard !Task.isCancelled else { return }
            self.forecast = forecast
        } catch {
            guard !Task.isCancelled else { return }
            problem = "Sin conexión"
            // Without the error itself: it holds the address, and so the place
            link.note(.error, "Clima: sin respuesta de Open-Meteo")
            return
        }
        guard let forecast else { return }
        let sent: Void? = try? await link.perform {
            try await $0.send(forecast, capabilities: link.capabilities, fahrenheit: UnitTemperature(forLocale: .current) == .fahrenheit)
        }
        guard !Task.isCancelled else { return }
        if sent != nil { sentAt = Date() }
        problem = sent == nil && link.state == .ready ? "La pulsera no lo aceptó" : nil
    }

    // With the app out of sight iOS does not tell where it is: the last place goes on being good
    private func updatePlace() async {
        guard UIApplication.shared.applicationState == .active else { return }
        let location = await locator.locate()
        guard !Task.isCancelled else { return }
        if locator.isDenied {
            isDenied = true
            turn(false)
            return
        }
        guard let coordinate = location?.coordinate else {
            if place == nil { problem = "Sin ubicación" }
            return
        }
        if let place, place.isAt(coordinate), !place.name.isEmpty { return }
        let latitude = Place.rounded(coordinate.latitude), longitude = Place.rounded(coordinate.longitude)
        let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude))
        let name = try? await request?.mapItems.first?.addressRepresentations?.cityName
        guard !Task.isCancelled else { return }
        place = Place(latitude: latitude, longitude: longitude, name: name ?? "")
        UserDefaults.standard.set(try? JSONEncoder().encode(place), forKey: Key.place)
    }
}

// One reading of where the phone is, asking the person the first time
@MainActor
private final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.delegate = self
    }

    var isDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func locate() async -> CLLocation? {
        guard waiting == nil, !isDenied else { return nil }
        return await withCheckedContinuation {
            waiting = $0
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ location: CLLocation?) {
        waiting?.resume(returning: location)
        waiting = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waiting != nil, manager.authorizationStatus != .notDetermined else { return }
        if isDenied { finish(nil) } else { manager.requestLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { finish(locations.last) }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish(nil) }
}
