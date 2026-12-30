import SwiftUI

// The colours of the data. Text never wears them: they mark icons, lines and bars.
// Checked for colour blindness and contrast on white and on #1C1C1E.
extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension SleepStage {
    var color: Color {
        switch self {
        case .awake: Color(light: 0xF2A600, dark: 0xE76624)
        case .rem: Color(light: 0x00B894, dark: 0x00A888)
        case .light, .nap: Color(light: 0x519CED, dark: 0x338CED)
        case .deep: Color(light: 0x5A35D6, dark: 0x6A4CE2)
        }
    }

    var name: String {
        switch self {
        case .awake: String(localized: "Despierto")
        case .rem: String(localized: "REM")
        case .light: String(localized: "Ligero")
        case .deep: String(localized: "Profundo")
        case .nap: String(localized: "Siesta")
        }
    }
}

// What a card shows and a detail screen charts
enum Metric: String, CaseIterable, Identifiable, Hashable {
    case steps, heartRate, oxygen, hrv, stress

    var id: Self { self }

    var name: String {
        switch self {
        case .steps: String(localized: "Pasos")
        case .heartRate: String(localized: "Pulso")
        case .oxygen: String(localized: "Oxígeno")
        case .hrv: String(localized: "HRV")
        case .stress: String(localized: "Estrés")
        }
    }

    var icon: String {
        switch self {
        case .steps: "figure.walk"
        case .heartRate: "heart.fill"
        case .oxygen: "lungs.fill"
        case .hrv: "waveform.path.ecg"
        case .stress: "brain.head.profile"
        }
    }

    var color: Color {
        switch self {
        case .steps: Color(light: 0xF47230, dark: 0xE76624)
        case .heartRate: Color(light: 0xEC4647, dark: 0xEB6263)
        case .oxygen: Color(light: 0x257DE0, dark: 0x338CED)
        case .hrv: Color(light: 0xEE7FAC, dark: 0xE24D8B)
        case .stress: Color(light: 0xF2A600, dark: 0xD28E05)
        }
    }

    // After the number, small. Empty when the number says it all.
    var unit: String {
        switch self {
        case .steps, .stress: ""
        case .heartRate: String(localized: "lpm")
        case .oxygen: "%"
        case .hrv: String(localized: "ms")
        }
    }
}

extension Color {
    static let sleep = Color(light: 0x6A4CE2, dark: 0x9887EF)
    // White text on it reads well in both looks
    static let action = Color(light: 0xDE2C4E, dark: 0xE03A59)
    static let breathing = Color(light: 0x0E8FA8, dark: 0x2FA9C2)
}
