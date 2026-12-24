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
                .environment(model.controls)
        }
        .onChange(of: phase) {
            switch phase {
            case .active:
                model.link.appBecameActive()
                model.controls.appBecameActive()
                Task { await model.rereadSleep() }
            case .background:
                model.controls.appWentToBackground()
                model.link.appWentToBackground()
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
    @Environment(BandControls.self) private var controls
    @State private var section: Section

    init(_ section: Section = .today) { _section = State(initialValue: section) }

    var body: some View {
        @Bindable var controls = controls
        content
            .modifier(CallAlert(isSheet: false))
            .alert("La pulsera no guardó el cambio", isPresented: $controls.hasFailed) {}
            .onOpenURL { url in
                controls.faces.open(url)
                // iOS leaves a copy here for the app, and nobody else takes it away
                if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
            }
            .sheet(item: Binding { controls.faces.draft } set: { controls.faces.draft = $0 }) { FaceSheet(draft: $0) }
            .alert(controls.faces.problem ?? "", isPresented: Binding { controls.faces.draft == nil && controls.faces.problem != nil } set: { if !$0 { controls.faces.problem = nil } }) {}
    }

    @ViewBuilder private var content: some View {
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

// The band is looking for the phone. Nothing can show an alert from under a sheet, so the sheets bring it themselves.
struct CallAlert: ViewModifier {
    let isSheet: Bool
    @Environment(BandControls.self) private var controls

    func body(content: Content) -> some View {
        content
            .alert("Tu pulsera te busca", isPresented: Binding { controls.isCalled && (isSheet || controls.openSheets == 0) } set: { if !$0 { controls.found() } }) {
                Button("Parar") { controls.found() }
            }
            .onAppear { if isSheet { controls.openSheets += 1 } }
            .onDisappear { if isSheet { controls.openSheets -= 1 } }
    }
}
