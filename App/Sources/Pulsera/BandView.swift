import SwiftUI

struct BandView: View {
    @Environment(BandLink.self) private var link
    @State private var isForgetting = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 24) {
                    BandDrawing(face: link.state.face(battery: link.battery, isSyncing: link.isSyncing, progress: link.syncProgress))
                    switch link.state {
                    case .ready: ready
                    case .connecting: searching
                    default: BandRecovery()
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                NavigationLink("Registro técnico") { TechnicalLogView() }
            }
            Section {
                Button("Olvidar pulsera", role: .destructive) { isForgetting = true }
                    .confirmationDialog("Habrá que emparejarla otra vez. El historial no se borra.", isPresented: $isForgetting, titleVisibility: .visible) {
                        Button("Olvidar pulsera", role: .destructive) { link.forgetBand() }
                    }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle(link.info?.name ?? "Pulsera")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: link.state) { old, new in old != new && new == .ready }
    }

    private var ready: some View {
        VStack(spacing: 24) {
            if link.accountRejected {
                VStack(spacing: 12) {
                    Text("La pulsera no aceptó el ID de cuenta").font(.headline).multilineTextAlignment(.center)
                    Button("Corregir") { link.chooseAgain() }.buttonStyle(.glass)
                }
            } else if let problem = link.syncProblem {
                Label("No se pudo leer: \(problem.lowercased())", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .multilineTextAlignment(.center)
            } else {
                lastSync
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(spacing: 12) { actions }
            }
        }
    }

    // Pulso takes the band as soon as it is near: this is the way to leave it to Huawei Health before that
    private var searching: some View {
        VStack(spacing: 24) {
            lastSync
            release
        }
    }

    @ViewBuilder private var lastSync: some View {
        if let lastSync = link.lastSync {
            TimelineView(.everyMinute) { _ in LastSync(date: lastSync) }
        }
    }

    @ViewBuilder private var actions: some View {
        Button { link.sync() } label: { Text("Sincronizar").frame(minWidth: 110) }
            .mainAction()
            .disabled(link.isSyncing)
        release
    }

    private var release: some View {
        Button { link.release() } label: { Text("Liberar").frame(minWidth: 110) }
            .buttonStyle(.glass)
            .controlSize(.large)
            .fontWeight(.semibold)
    }
}

private struct LastSync: View {
    let date: Date

    private var ago: String {
        Date().timeIntervalSince(date) < 60 ? "ahora" : date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.2.circlepath").imageScale(.small)
            Text(ago)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sincronizada \(ago)")
    }
}
