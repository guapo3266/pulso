import SwiftUI

// What the band's state needs said, and the way out of it. Nothing when there is nothing to do.
struct BandRecovery: View {
    @Environment(BandLink.self) private var link

    var body: some View {
        VStack(spacing: 20) {
            if let phrase {
                Text(phrase)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 12) {
                switch link.state {
                case .released:
                    main("Conectar") { link.takeBack() }
                case .bluetoothOff:
                    main("Abrir Ajustes", action: Self.openBluetooth)
                case .bluetoothDenied:
                    main("Abrir Ajustes", action: Self.openPulso)
                case .failed(.pairingReplaced):
                    main("Emparejar otra vez") { link.pairAgain() }
                case .failed(.removedByBand):
                    main("Abrir Ajustes", action: Self.openBluetooth)
                    Button("Reintentar") { link.pairAgain() }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .fontWeight(.semibold)
                case .failed(.other):
                    main("Reintentar") { link.pairAgain() }
                case .noBand, .connecting, .pairing, .ready:
                    EmptyView()
                }
            }
        }
    }

    private var phrase: String? {
        switch link.state {
        case .released: String(localized: "En Huawei Health")
        case .bluetoothOff: String(localized: "Bluetooth está apagado")
        case .bluetoothDenied: String(localized: "Pulso no puede usar Bluetooth")
        case .pairing(.confirmOnBand): String(localized: "Acepta en la pulsera")
        case .failed(.pairingReplaced): String(localized: "La pulsera ya no reconoce este iPhone")
        case .failed(.removedByBand): String(localized: "Olvida la pulsera en los ajustes de Bluetooth")
        case .failed(.other(let reason)): reason
        case .noBand, .connecting, .pairing, .ready: nil
        }
    }

    private func main(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(minWidth: 140) }
            .mainAction()
    }

    private static func openPulso() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // The Bluetooth page has no public address; without it, Pulso's own page is one step away
    private static func openBluetooth() {
        guard let url = URL(string: "App-prefs:Bluetooth") else { return }
        UIApplication.shared.open(url) { opened in if !opened { openPulso() } }
    }
}
