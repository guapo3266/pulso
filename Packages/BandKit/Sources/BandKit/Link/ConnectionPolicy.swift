import Foundation

// Whether Pulso may connect to the band by itself. "Released" means Huawei Health needs it: it is written down before
// the connection is cut and holds across launches, iOS bringing the app back, and Bluetooth going off and on, until the
// person takes the band back.
struct ConnectionPolicy {
    enum Trigger: CaseIterable {
        case person             // tapped connect
        case launch
        case bluetoothOn
        case restored           // iOS relaunched the app for its Bluetooth events
        case connectionLost
        case connectFailed
        case background
    }

    private enum Key {
        static let band = "band"
        static let released = "released"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var band: UUID? { defaults.string(forKey: Key.band).flatMap(UUID.init(uuidString:)) }
    var isReleased: Bool { defaults.bool(forKey: Key.released) }

    func mayConnect(_ trigger: Trigger) -> Bool {
        trigger == .person || (band != nil && !isReleased)
    }

    func use(_ band: UUID) {
        defaults.set(band.uuidString, forKey: Key.band)
        defaults.set(false, forKey: Key.released)
    }

    func release() { defaults.set(true, forKey: Key.released) }

    func forget() {
        defaults.removeObject(forKey: Key.band)
        defaults.removeObject(forKey: Key.released)
    }
}
