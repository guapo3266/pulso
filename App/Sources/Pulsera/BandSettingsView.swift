import SwiftUI

struct BandSettingsView: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls

    private var offered: [BandSetting] { link.capabilities?.settings ?? [] }

    var body: some View {
        List {
            section([.liftToWake, .clock24]) { EmptyView() }
            section([.heartRate, .oxygen, .sleep]) { Text("Medición continua") }
        }
        .disabled(link.state != .ready)
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func section(_ settings: [BandSetting], @ViewBuilder title: () -> some View) -> some View {
        let shown = settings.filter(offered.contains)
        if !shown.isEmpty {
            Section { ForEach(shown) { row($0) } } header: { title() }
        }
    }

    private func row(_ setting: BandSetting) -> some View {
        HStack(spacing: 12) {
            Label { Text(setting.name) } icon: { Image(systemName: setting.icon).foregroundStyle(setting.color) }
            Spacer(minLength: 8)
            control(setting)
        }
        .frame(minHeight: 36)
        .animation(.smooth, value: controls.choices[setting])
    }

    // Until something is chosen here there is nothing to show: the band does not tell
    @ViewBuilder private func control(_ setting: BandSetting) -> some View {
        let choice = controls.choices[setting]
        if setting == .clock24 {
            Picker(setting.name, selection: Binding { choice } set: { if let isOn = $0 { controls.choose(setting, isOn) } }) {
                Text("12 h").tag(Bool?.some(false))
                Text("24 h").tag(Bool?.some(true))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } else if let choice {
            Toggle(setting.name, isOn: Binding { choice } set: { controls.choose(setting, $0) })
                .labelsHidden()
                .fixedSize()
        } else {
            Menu {
                Button("Sí") { controls.choose(setting, true) }
                Button("No") { controls.choose(setting, false) }
            } label: {
                HStack(spacing: 4) {
                    Text("—")
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                // Not .secondary, which here would be that of the tint
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                .contentShape(.rect)
            }
            .accessibilityLabel(setting.name)
            .accessibilityValue("Sin elegir")
        }
    }
}

private extension BandSetting {
    var name: String {
        switch self {
        case .liftToWake: String(localized: "Encender al levantar la muñeca")
        case .clock24: String(localized: "Hora")
        case .heartRate: Metric.heartRate.name
        case .oxygen: Metric.oxygen.name
        case .sleep: String(localized: "Sueño")
        }
    }

    var icon: String {
        switch self {
        case .liftToWake: "sun.max.fill"
        case .clock24: "clock.fill"
        case .heartRate: Metric.heartRate.icon
        case .oxygen: Metric.oxygen.icon
        case .sleep: "bed.double.fill"
        }
    }

    var color: Color {
        switch self {
        case .liftToWake: .orange
        case .clock24: .gray
        case .heartRate: Metric.heartRate.color
        case .oxygen: Metric.oxygen.color
        case .sleep: .sleep
        }
    }
}
