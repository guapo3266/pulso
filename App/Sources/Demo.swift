#if DEBUG
import SwiftUI

// Made-up data for the screenshots: Pulso -demo -pantalla <name>. Nothing of this is in the published app.
@MainActor
struct Demo {
    static let requested: Demo? = {
        let defaults = UserDefaults.standard
        guard ProcessInfo.processInfo.arguments.contains("-demo") else { return nil }
        useEvening()
        return Demo(name: defaults.string(forKey: "pantalla") ?? "hoy")
    }()

    let name: String
    let model: AppModel

    // A day that is almost complete whatever the time where this runs: the time zone in which it is 9 in the evening
    private static func useEvening() {
        let hour = Int(Date().timeIntervalSince1970) / 3600 % 24
        let ahead = (21 - hour + 36) % 24 - 12
        // Etc/GMT names count the other way round
        setenv("TZ", "Etc/GMT" + (ahead == 0 ? "" : String(format: "%+d", -ahead)), 1)
        NSTimeZone.resetSystemTimeZone()
    }

    private init(name: String) {
        self.name = name
        let folder = URL.temporaryDirectory.appending(path: "demo-" + UUID().uuidString)
        let store = HistoryStore(folder: folder)
        let bands = [BandLink.Found(id: UUID(), name: "HUAWEI Band 10-1A2", rssi: -48)]
        let link = switch name {
        case "pulsera-liberada": BandLink(store: store, demo: .released)
        case "emparejar": BandLink(store: store, demo: .noBand) { $0.demoFound(bands, account: nil) }
        case "emparejar-cuenta": BandLink(store: store, demo: .noBand) { $0.demoFound(bands, account: "12345678901234567") }
        case "emparejar-fallo": BandLink(store: store, demo: .failed(.other("La pulsera no respondió"))) {
            $0.demoFirstTime()
            $0.demoLog([(.info, "Conectada"), (.error, "La pulsera no respondió")])
        }
        case "error": BandLink(store: store, demo: .failed(.pairingReplaced))
        case "en-vivo": BandLink(store: store, demo: .ready) { $0.demoHeartRate((0..<90).map { 68 + Int(6 * sin(Double($0) / 7)) + $0 % 3 }) }
        case "registro": BandLink(store: store, demo: .ready) {
            $0.demoLog([(.info, "Conectada"), (.info, "Canal abierto, hasta 512 B"), (.sent, "→ 01/01 Enlace: 01:0 02:0 03:0 04:0"),
                        (.received, "← 01/01 (sin cifrar) 01:1 02:2 03:2 05:18 07:1"), (.success, "Conexión cifrada"),
                        (.error, "Estado de uso: la pulsera no respondió"), (.success, "sequence_data: 2184 B"), (.success, "Sincronizada")])
        }
        default: BandLink(store: store, demo: .ready)
        }
        model = AppModel(store: store, link: link)
        if name != "ajustes-nuevos" {
            model.controls.demo(choices: [.liftToWake: true, .clock24: false, .heartRate: true, .sleep: false],
                                alarms: name == "alarmas-vacia" ? [] : Self.alarms, forecast: Self.forecast, isFinding: name == "pulsera-sonando")
        }
        if name != "vacio" { DemoData.fill(folder) }
    }

    private static let alarms = [
        BandAlarm(id: 1, hour: 6, minute: 45, days: 0x1F, name: "Escuela"),
        BandAlarm(id: 2, isOn: false, hour: 9, minute: 30, days: 0x60),
        BandAlarm(id: 3, hour: 22, minute: 15, name: "Pastilla"),
    ]

    private static let forecast = Forecast(place: "Oaxaca", time: Int(Date().timeIntervalSince1970), sky: .cloudy, temperature: 19, wind: 8, windDirection: 90,
                                           ultraviolet: 3, hours: [], days: [])

    @ViewBuilder var screen: some View {
        switch name {
        case "sueno": RootView(.sleep)
        case "sueno-abajo": RootView(.sleep).defaultScrollAnchor(.bottom)
        case "hoy-abajo": RootView(.today).defaultScrollAnchor(.bottom)
        case "pulsera", "pulsera-liberada", "pulsera-sonando": RootView(.band)
        case "pulsera-abajo": RootView(.band).defaultScrollAnchor(.bottom)
        case "ajustes", "ajustes-nuevos": NavigationStack { BandSettingsView() }
        case "alarmas", "alarmas-vacia": NavigationStack { AlarmsView() }
        case "alarma": AlarmEditor(alarm: Self.alarms[0])
        case "registro": NavigationStack { TechnicalLogView() }
        case "pasos": NavigationStack { MetricDetailView(metric: .steps) }
        case "pasos-mes": NavigationStack { MetricDetailView(metric: .steps, range: .month) }
        case "pulso": NavigationStack { MetricDetailView(metric: .heartRate) }
        case "pulso-semana": NavigationStack { MetricDetailView(metric: .heartRate, range: .week) }
        case "en-vivo": NavigationStack { LiveHeartRateView() }
        case "oxigeno": NavigationStack { MetricDetailView(metric: .oxygen) }
        case "hrv": NavigationStack { MetricDetailView(metric: .hrv, range: .week) }
        case "estres": NavigationStack { MetricDetailView(metric: .stress) }
        default: RootView()
        }
    }
}
#endif
