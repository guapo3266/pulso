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
        case "emparejar-fallo": BandLink(store: store, demo: .failed(.other(String(localized: "La pulsera no respondió")))) {
            $0.demoFirstTime()
            $0.demoLog([(.info, "Conectada"), (.error, "La pulsera no respondió")])
        }
        case "emparejar-mac": BandLink(store: store, demo: .failed(.needsMAC(isWrong: false))) { $0.demoFirstTime() }
        case "pulsera-leyendo": BandLink(store: store, demo: .ready) { $0.demoReading() }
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
        if name.hasPrefix("caratula") { showFaces() }
    }

    // Of a watch, or of the band
    private var shape: BandScreen { name.contains("redonda") ? BandScreen(width: 466, height: 466) : .band10 }

    private func showFaces() {
        let width = 900 * shape.width / shape.height
        let drawn = PhotoFace.Layout.allCases.enumerated().map { i, layout in
            let area = CGRect(x: min(100 + i * 120, 1000 - width), y: 0, width: width, height: 900)
            let face = PhotoFace(photo: Self.photo, screen: shape, area: area, layout: layout, weekdays: Weekday.fromMonday)
            return (BandFace(id: "20000000\(i)", version: "1.0.0", type: i == 0 ? 5 : 4), UIImage(cgImage: face.preview(scale: 2 * shape.detail)))
        }
        model.controls.faces.demo(drawn.map(\.0) + [BandFace(id: "1001", version: "1.0.0", type: 2, name: "Aurora"), BandFace(id: "1002", version: "1.0.0", type: 2)],
                                  covers: Dictionary(uniqueKeysWithValues: drawn.map { ($0.0.id, $0.1) }), screen: shape)
        if name == "caratula-instalando" { model.controls.faces.demoProgress(0.62) }
    }

    // Dunes at dusk
    private static let photo: CGImage = {
        let size = CGSize(width: 1000, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let sky = [UIColor(red: 0.16, green: 0.20, blue: 0.45, alpha: 1), UIColor(red: 0.93, green: 0.50, blue: 0.42, alpha: 1), UIColor(red: 1, green: 0.80, blue: 0.55, alpha: 1)]
            let gradient = CGGradient(colorsSpace: nil, colors: sky.map(\.cgColor) as CFArray, locations: [0, 0.55, 0.75])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 900), options: .drawsAfterEndLocation)
            UIColor(red: 1, green: 0.93, blue: 0.80, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 420, y: 480, width: 130, height: 130))
            for (i, shade) in [0.42, 0.30, 0.18].enumerated() {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: 900))
                for x in stride(from: 0.0, through: 1000, by: 10) {
                    path.addLine(to: CGPoint(x: x, y: 600 + Double(i) * 90 + 45 * sin(x / (130 + Double(i) * 40) + Double(i) * 2)))
                }
                path.addLine(to: CGPoint(x: 1000, y: 900))
                UIColor(red: shade * 1.5, green: shade * 0.7, blue: shade * 1.1, alpha: 1).setFill()
                path.fill()
            }
        }.cgImage!
    }()

    private static let alarms = [
        BandAlarm(id: 1, hour: 6, minute: 45, days: 0x1F, name: Sport.all[6]!.title),
        BandAlarm(id: 2, isOn: false, hour: 9, minute: 30, days: 0x60),
        BandAlarm(id: 3, hour: 22, minute: 15, name: Sport.all[137]!.title),
    ]

    private static let forecast = Forecast(place: "Oaxaca", time: Int(Date().timeIntervalSince1970), sky: .cloudy, temperature: 19, wind: 8, windDirection: 90,
                                           ultraviolet: 3, hours: [], days: [])

    @ViewBuilder var screen: some View {
        switch name {
        case "sueno": RootView(.sleep)
        case "sueno-abajo": RootView(.sleep).defaultScrollAnchor(.bottom)
        case "hoy-abajo": RootView(.today).defaultScrollAnchor(.bottom)
        case "pulsera", "pulsera-liberada", "pulsera-sonando", "pulsera-leyendo": RootView(.band)
        case "pulsera-abajo": RootView(.band).defaultScrollAnchor(.bottom)
        case "ajustes", "ajustes-nuevos": NavigationStack { BandSettingsView() }
        case "alarmas", "alarmas-vacia": NavigationStack { AlarmsView() }
        case "alarma": AlarmEditor(alarm: Self.alarms[0])
        case "caratulas", "caratulas-redondas": NavigationStack { FacesView() }
        case "caratula-foto", "caratula-redonda", "caratula-instalando": FaceSheet(draft: .init(content: .photo(Self.photo), screen: shape))
        case "caratula-vista": FaceSheet(draft: .init(content: .photo(Self.photo), screen: shape, pictured: BandFace(id: "1002", version: "1.0.0", type: 2)))
        case "caratula-reemplazar": NavigationStack { ReplaceView { _ in } }
        case "entrenamientos": NavigationStack { WorkoutsView() }
        case "entrenamiento": NavigationStack { WorkoutView(workout: DemoData.workouts()[0]) }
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
