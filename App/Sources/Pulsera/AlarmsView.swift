import SwiftUI

struct AlarmsView: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls
    @State private var edited: BandAlarm?
    @State private var isLoading = true

    private var isReady: Bool { link.state == .ready }
    private var alarms: [BandAlarm] { controls.alarms ?? [] }

    var body: some View {
        List {
            ForEach(alarms) { row($0) }
                .onDelete { places in places.map { alarms[$0] }.forEach(controls.remove) }
        }
        .disabled(!isReady)
        .scrollContentBackground(.hidden)
        .background(Color.backdrop)
        .overlay {
            if controls.alarms == nil {
                if isLoading { ProgressView() } else { Button("Reintentar") { Task { await load() } }.mainAction().disabled(!isReady) }
            } else if alarms.isEmpty {
                VStack(spacing: 24) {
                    Image(systemName: "alarm").font(.system(size: 64)).foregroundStyle(.tertiary)
                    Button("Añadir alarma", action: add).mainAction().disabled(!isReady)
                }
            }
        }
        .animation(.smooth, value: alarms)
        .navigationTitle("Alarmas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !alarms.isEmpty, alarms.freePlace != nil {
                Button("Añadir alarma", systemImage: "plus", action: add).disabled(!isReady)
            }
        }
        .sheet(item: $edited) { AlarmEditor(alarm: $0) }
        .task(id: isReady) { await load() }
    }

    private func load() async {
        isLoading = true
        if isReady { await controls.loadAlarms() }
        isLoading = false
    }

    private func add() { edited = .new }

    private func row(_ alarm: BandAlarm) -> some View {
        HStack(spacing: 12) {
            Button { edited = alarm } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(alarm.time, format: .dateTime.hour().minute())
                        .font(.system(.largeTitle, design: .rounded, weight: .medium).monospacedDigit())
                    if alarm.days != 0 || alarm.hasOwnName {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { details(alarm) }
                            VStack(alignment: .leading, spacing: 2) { details(alarm) }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .opacity(alarm.isOn ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            Toggle(alarm.time.formatted(date: .omitted, time: .shortened), isOn: Binding { alarm.isOn } set: { controls.turn(alarm, $0) })
            .labelsHidden()
        }
        .padding(.vertical, 4)
    }
}

private extension AlarmsView {
    @ViewBuilder func details(_ alarm: BandAlarm) -> some View {
        if alarm.days != 0 { AlarmDays(days: alarm.days).fixedSize() }
        if alarm.hasOwnName { Text(alarm.name).lineLimit(1) }
    }
}

// L M X J V S D, with the ones that ring standing out
private struct AlarmDays: View {
    let days: UInt8

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Weekday.ordered) { day in
                Text(day.letter)
                    .fontWeight(day.isIn(days) ? .bold : .regular)
                    .foregroundStyle(day.isIn(days) ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(days == BandAlarm.everyDay ? String(localized: "Todos los días") : Weekday.ordered.filter { $0.isIn(days) }.map(\.name).joined(separator: ", "))
    }
}

struct Weekday: Identifiable {
    // As in Calendar: 1 is Sunday
    let id: Int

    var letter: String { Calendar.current.veryShortStandaloneWeekdaySymbols[id - 1] }
    var name: String { Calendar.current.standaloneWeekdaySymbols[id - 1] }
    var bit: UInt8 { BandAlarm.bit(weekday: id) }
    func isIn(_ days: UInt8) -> Bool { days & bit != 0 }

    // From the day the week begins here
    static var ordered: [Weekday] { (0..<7).map { Weekday(id: (Calendar.current.firstWeekday - 1 + $0) % 7 + 1) } }
}

struct AlarmEditor: View {
    @Environment(BandControls.self) private var controls
    @Environment(\.dismiss) private var dismiss
    @State private var alarm: BandAlarm

    private let original: BandAlarm
    private var isNew: Bool { original.id == BandAlarm.new.id }

    init(alarm: BandAlarm) {
        original = alarm
        var shown = alarm
        if !alarm.hasOwnName { shown.name = "" }
        _alarm = State(initialValue: shown)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Hora", selection: Binding { alarm.time } set: { alarm.set($0) }, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    HStack(spacing: 0) {
                        ForEach(Weekday.ordered) { day($0) }
                    }
                    .buttonStyle(.plain)
                    TextField("Nombre", text: $alarm.name)
                        .onChange(of: alarm.name) { if alarm.name.count > 20 { alarm.name = String(alarm.name.prefix(20)) } }
                }
                if !isNew {
                    Button("Eliminar alarma", role: .destructive) {
                        controls.remove(original)
                        dismiss()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", systemImage: "checkmark") {
                        alarm.isOn = true
                        if isNew { controls.add(alarm) } else { controls.update(original, to: alarm) }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .modifier(CallAlert(isSheet: true))
    }

    private func day(_ day: Weekday) -> some View {
        let isIn = day.isIn(alarm.days)
        return Button { alarm.days ^= day.bit } label: {
            Text(day.letter)
                .fontWeight(.semibold)
                .foregroundStyle(isIn ? .white : .primary)
                .frame(width: 38, height: 38)
                .background(isIn ? Color.action : Color(uiColor: .tertiarySystemFill), in: .circle)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(day.name)
        .accessibilityAddTraits(isIn ? .isSelected : [])
    }
}

extension BandAlarm {
    static let new = BandAlarm(id: 0, hour: 7, minute: 0)

    // The band gives a name to the ones that have none, and so does Pulso: in the language it had then
    var hasOwnName: Bool { !name.isEmpty && !Self.givenNames.contains(name) }

    private static let givenNames = Set(Bundle.main.localizations.compactMap {
        Bundle.main.path(forResource: $0, ofType: "lproj").flatMap(Bundle.init(path:))?.localizedString(forKey: "Alarma", value: nil, table: nil)
    } + ["Alarma", "Alarm"])

    // Today at that time, only to show it.
    var time: Date { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }

    mutating func set(_ date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        hour = parts.hour ?? 0
        minute = parts.minute ?? 0
    }
}
