import SwiftUI

@main
struct PulsoApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var phase

    init() {
#if DEBUG
        if let demo = Demo.requested {
            _model = State(initialValue: demo.model)
            return
        }
#endif
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            content
                .environment(model)
                .environment(model.link)
        }
        .onChange(of: phase) {
            switch phase {
            case .active:
                model.link.appBecameActive()
                Task { await model.rereadSleep() }
            case .background: model.link.appWentToBackground()
            default: break
            }
        }
    }

    @ViewBuilder private var content: some View {
#if DEBUG
        if let demo = Demo.requested { demo.screen } else { RootView() }
#else
        RootView()
#endif
    }
}

struct RootView: View {
    enum Section: Hashable { case today, sleep, band }

    @Environment(BandLink.self) private var link
    @State private var section: Section

    init(_ section: Section = .today) { _section = State(initialValue: section) }

    var body: some View {
        if link.hasPaired {
            TabView(selection: $section) {
                Tab("Hoy", systemImage: "heart.text.square", value: .today) { NavigationStack { TodayView() } }
                Tab("Sueño", systemImage: "bed.double", value: .sleep) { NavigationStack { SleepView() } }
                Tab("Pulsera", systemImage: "applewatch.side.right", value: .band) { NavigationStack { BandView() } }
            }
        } else {
            PairingView()
        }
    }
}
