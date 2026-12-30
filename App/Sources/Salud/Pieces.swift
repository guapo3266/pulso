import SwiftUI
import UIKit

extension Color {
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let backdrop = Color(uiColor: .systemGroupedBackground)
}

extension View {
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: .rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
    }

    // Keeps `today` right when midnight goes by, with the app open or away
    func followsToday(_ today: Binding<Date>) -> some View { modifier(FollowsToday(today: today)) }

    func dayTitle(_ day: Date) -> some View { modifier(DayTitle(day: day)) }
}

// The day as the large title, with the weekday in short where a whole week of them would not fit
private struct DayTitle: ViewModifier {
    let day: Date

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .navigationTitle(day.dayTitle(short: typeSize.isAccessibilitySize || !fits))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var fits: Bool {
        guard let width else { return true }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let size = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: traits).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: .bold)
        return (0..<7).allSatisfy { back in
            let title = (Calendar.current.date(byAdding: .day, value: -back, to: day) ?? day).dayTitle()
            // 16 on each side
            return (title as NSString).size(withAttributes: [.font: font]).width <= width - 32
        }
    }
}

private struct FollowsToday: ViewModifier {
    @Binding var today: Date
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in update() }
            .onChange(of: phase) { if phase == .active { update() } }
    }

    private func update() {
        let now = Calendar.current.startOfDay(for: Date())
        if now != today { today = now }
    }
}

struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

struct CardTitle: View {
    let name: String
    let icon: String
    let color: Color
    // Only when it is not today's
    var day: Date?

    // Symbols differ in size: a fixed one keeps the names and the cards of a row aligned
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 22

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: iconSize, height: iconSize)
            Text(name)
            Spacer(minLength: 0)
            if let day {
                Text(day.fromToday)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

// Big numbers with small units: 7 h 24 min, 72 lpm
struct Quantity: Equatable {
    var value: String
    var unit = ""

    static func duration(minutes: Int) -> [Quantity] {
        let hours = Quantity(value: "\(minutes / 60)", unit: String(localized: "h"))
        let rest = Quantity(value: "\(minutes % 60)", unit: String(localized: "min"))
        if minutes < 60 { return [rest] }
        return minutes % 60 == 0 ? [hours] : [hours, rest]
    }
}

struct Figure: View {
    let quantities: [Quantity]
    var style = Font.TextStyle.title
    var unitStyle = Font.TextStyle.subheadline

    init(_ quantities: [Quantity], style: Font.TextStyle = .title, unitStyle: Font.TextStyle = .subheadline) {
        self.quantities = quantities
        self.style = style
        self.unitStyle = unitStyle
    }

    init(_ value: String, _ unit: String, style: Font.TextStyle = .title, unitStyle: Font.TextStyle = .subheadline) {
        self.init([Quantity(value: value, unit: unit)], style: style, unitStyle: unitStyle)
    }

    var body: some View { Text(text).lineLimit(1).minimumScaleFactor(0.6) }

    private var text: AttributedString {
        var result = AttributedString()
        for (i, quantity) in quantities.enumerated() {
            var value = AttributedString((i > 0 ? " " : "") + quantity.value)
            value.font = .system(style, design: .rounded, weight: .semibold).monospacedDigit()
            result += value
            guard !quantity.unit.isEmpty else { continue }
            // A narrow space, so the unit belongs to its number
            var unit = AttributedString("\u{202F}" + quantity.unit)
            unit.font = .system(unitStyle, design: .rounded, weight: .semibold)
            unit.foregroundColor = .secondary
            result += unit
        }
        return result
    }
}

extension View {
    // The one thing to do on a screen
    func mainAction() -> some View {
        buttonStyle(.glassProminent).controlSize(.large).tint(.action).fontWeight(.semibold)
    }
}

extension DateInterval {
    // "23:17 – 5:02", without the dates even past midnight
    var hours: String {
        "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}

extension Int {
    // "7 horas y 24 minutos"
    var spokenMinutes: String {
        Duration.seconds(self * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}

extension Date {
    // "ayer", "hace 3 días"
    var fromToday: String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: Date())).day ?? 0
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter.localizedString(from: DateComponents(day: -days))
    }
}
