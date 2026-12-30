import SwiftUI

// What the band can be told. What it cannot do is not here.
struct BandRows: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls

    private var isReady: Bool { link.state == .ready }

    var body: some View {
        if let can = link.capabilities, can.hasFaces || can.hasAlarms || can.hasWeather || can.canBeFound || !can.settings.isEmpty {
            VStack(spacing: 0) {
                Group(subviews: rows(can)) { rows in
                    ForEach(rows) { row in
                        row
                        if row.id != rows.last?.id { Divider().padding(.leading, 54) }
                    }
                }
            }
            .card(padding: 0)
            .task(id: isReady) { if isReady { await controls.refreshAlarms() } }
        }
    }

    @ViewBuilder private func rows(_ can: BandCapabilities) -> some View {
        if can.hasFaces {
            NavigationLink { FacesView() } label: { BandRow("Carátulas", icon: "applewatch.case.inset.filled", color: .sleep, isLink: true) {} }
                .needsBand(isReady)
        }
        if can.hasAlarms {
            NavigationLink { AlarmsView() } label: {
                BandRow("Alarmas", icon: "alarm.fill", color: .orange, isLink: true) {
                    if let next = controls.nextAlarm { Text(next, format: .dateTime.hour().minute()) }
                }
            }
            .needsBand(isReady)
        }
        if can.hasWeather { WeatherRow() }
        if !can.settings.isEmpty {
            NavigationLink { BandSettingsView() } label: { BandRow("Ajustes", icon: "gearshape.fill", color: .gray, isLink: true) {} }
                .needsBand(isReady)
        }
        if can.canBeFound {
            Button { controls.find(!controls.isFinding) } label: {
                BandRow(controls.isFinding ? "Parar" : "Hacer sonar", icon: "bell.and.waves.left.and.right.fill", color: .action, isLink: false) {}
            }
            .needsBand(isReady)
        }
    }
}

private extension View {
    func needsBand(_ isReady: Bool) -> some View {
        buttonStyle(BandRowStyle()).disabled(!isReady).opacity(isReady ? 1 : 0.4)
    }
}

private struct BandRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? Color.primary.opacity(0.08) : .clear)
    }
}

private struct BandRow<Detail: View>: View {
    let name: LocalizedStringKey
    let icon: String
    let color: Color
    let isLink: Bool
    @ViewBuilder let detail: Detail
    @ScaledMetric private var iconWidth: CGFloat = 26

    init(_ name: LocalizedStringKey, icon: String, color: Color, isLink: Bool, @ViewBuilder detail: () -> Detail) {
        self.name = name
        self.icon = icon
        self.color = color
        self.isLink = isLink
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).frame(width: iconWidth)
            // One under the other where large text leaves no room for both
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(name)
                    Spacer(minLength: 0)
                    detail.foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    detail.foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isLink {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .contentShape(.rect)
    }
}

private struct WeatherRow: View {
    @Environment(BandControls.self) private var controls
    @Environment(\.openURL) private var openURL
    @ScaledMetric private var iconWidth: CGFloat = 26

    private var weather: WeatherFeed { controls.weather }

    var body: some View {
        @Bindable var weather = weather
        VStack(alignment: .leading, spacing: 8) {
            toggle
            if weather.isOn, let problem = weather.problem {
                HStack {
                    Text(problem).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Reintentar") { weather.refresh(ifOlderThan: 0) }.fontWeight(.semibold)
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .padding(.leading, iconWidth + 12)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .animation(.smooth, value: weather.forecast)
        .animation(.smooth, value: weather.problem)
        .alert("Pulso no puede ver tu ubicación", isPresented: $weather.isDenied) {
            Button("Abrir Ajustes") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private var toggle: some View {
        Toggle(isOn: Binding { weather.isOn } set: { weather.turn($0) }) {
            HStack(spacing: 12) {
                let sky = weather.forecast?.sky ?? .cloudy
                Group {
                    if weather.isWorking, weather.forecast == nil {
                        ProgressView()
                    } else {
                        Image(systemName: sky.icon)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(sky.colors.0, sky.colors.1, sky.colors.2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: iconWidth)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clima")
                    if let now {
                        Text(now).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var now: String? {
        guard weather.isOn, let forecast = weather.forecast else { return nil }
        let degrees = Measurement(value: Double(forecast.temperature), unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
        return forecast.place.isEmpty ? degrees : degrees + " · " + forecast.place
    }
}

extension Sky {
    // Of the cloud and what goes with it. The symbols' own cloud is white, and is lost on a white card.
    var colors: (Color, Color, Color) {
        switch self {
        case .sunny: (.yellow, .yellow, .yellow)
        case .cloudy, .unknown, .showers, .thunder: (.gray, .yellow, .cyan)
        default: (.gray, .cyan, .cyan)
        }
    }

    var icon: String {
        switch self {
        case .sunny: "sun.max.fill"
        case .cloudy, .unknown: "cloud.sun.fill"
        case .overcast: "cloud.fill"
        case .showers: "cloud.sun.rain.fill"
        case .thunder: "cloud.bolt.rain.fill"
        case .thunderAndHail: "cloud.hail.fill"
        case .lightRain: "cloud.drizzle.fill"
        case .rain: "cloud.rain.fill"
        case .heavyRain, .rainStorm: "cloud.heavyrain.fill"
        case .flurries, .lightSnow, .snow, .heavySnow: "cloud.snow.fill"
        case .fog: "cloud.fog.fill"
        case .freezingRain: "cloud.sleet.fill"
        }
    }
}
