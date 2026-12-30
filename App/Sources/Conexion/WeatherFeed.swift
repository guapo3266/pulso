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
    private(set) var isWorking = false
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
        // A fresh one: nothing to look for
        sentAt = Date()
    }
#endif

    func turn(_ isOn: Bool) {
        self.isOn = isOn
        UserDefaults.standard.set(isOn, forKey: Key.isOn)
        guard !isOn else { return refresh(ifOlderThan: 0) }
        task?.cancel()
        task = nil
        isWorking = false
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
        problem = nil
        isWorking = true
        task = Task {
            let time = BackgroundTime("Clima")
            await push()
            time.end()
            guard !Task.isCancelled else { return }
            task = nil
            isWorking = false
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
            link.note(.info, "Clima: pronóstico leído")
        } catch {
            guard !Task.isCancelled else { return }
            problem = String(localized: "Sin conexión")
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
        problem = sent == nil && link.state == .ready ? String(localized: "La pulsera no lo aceptó") : nil
    }

    // With the app out of sight iOS does not tell where it is: the last place goes on being good
    private func updatePlace() async {
        guard UIApplication.shared.applicationState == .active else { return }
        let location = await locator.locate()
        guard !Task.isCancelled else { return }
        // Never where it is: only how it went
        if location == nil { link.note(.error, "Clima: sin ubicación (\(locator.reason))") }
        if locator.isDenied {
            isDenied = true
            turn(false)
            return
        }
        guard let coordinate = location?.coordinate else {
            if place == nil { problem = String(localized: "Sin ubicación") }
            return
        }
        if let place, place.isAt(coordinate), !place.name.isEmpty { return }
        let latitude = Place.rounded(coordinate.latitude), longitude = Place.rounded(coordinate.longitude)
        // The band shows the city, but the weather does not wait for it
        let name = await within(5) {
            let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude))
            return try? await request?.mapItems.first?.addressRepresentations?.cityName
        }
        guard !Task.isCancelled else { return }
        if name == nil { link.note(.info, "Clima: sin el nombre de la ciudad") }
        place = Place(latitude: latitude, longitude: longitude, name: name ?? "")
        UserDefaults.standard.set(try? JSONEncoder().encode(place), forKey: Key.place)
    }
}

// nil when it takes longer. It is left behind and not waited for, as it may never notice that it was cancelled.
@MainActor
private func within<T>(_ seconds: Double, _ work: @escaping @MainActor () async -> T?) async -> T? {
    await withCheckedContinuation { continuation in
        var waiting: CheckedContinuation<T?, Never>? = continuation
        func finish(_ result: T?) {
            waiting?.resume(returning: result)
            waiting = nil
        }
        let task = Task { @MainActor in finish(await work()) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            task.cancel()
            finish(nil)
        }
    }
}

// One reading of where the phone is, asking the person the first time
@MainActor
private final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation?, Never>?
    private var timeout: Task<Void, Never>?
    private var problem: CLError.Code?

    // For the log
    var reason: String { "permiso \(manager.authorizationStatus.rawValue), error \(problem.map { "\($0.rawValue)" } ?? "ninguno")" }

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.delegate = self
    }

    var isDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func locate() async -> CLLocation? {
        guard waiting == nil, !isDenied else { return nil }
        problem = nil
        return await withCheckedContinuation {
            waiting = $0
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { request() }
        }
    }

    // The person may take their time to answer, iOS may not. The last place it knew is near enough.
    private func request() {
        manager.requestLocation()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self else { return }
            finish(manager.location)
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ location: CLLocation?) {
        timeout?.cancel()
        waiting?.resume(returning: location)
        waiting = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waiting != nil, manager.authorizationStatus != .notDetermined else { return }
        if isDenied { finish(nil) } else { request() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { finish(locations.last) }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        problem = (error as? CLError)?.code
        finish(manager.location)
    }
}
