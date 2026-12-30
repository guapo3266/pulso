import SwiftUI

struct BandView: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls
    @State private var isForgetting = false

    private var name: String { link.info?.title ?? String(localized: "Pulsera") }
    private var isReady: Bool { link.state == .ready }

    var body: some View {
        ScrollView { content }
            .frame(maxWidth: .infinity)
            .background(Color.backdrop)
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(trigger: isReady) { _, isReady in isReady ? .success : nil }
    }

    private var content: some View {
        VStack(spacing: 12) {
            band.padding(.vertical, 24)
            BandRows()
            BackupRow()
            logRow
            forgetRow
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
        .animation(.smooth, value: link.state)
    }

    private var band: some View {
        VStack(spacing: 24) {
            BandDrawing(face: controls.isFinding && isReady ? .ringing : link.state.face(battery: link.battery, isSyncing: link.isSyncing, progress: link.syncProgress))
            switch link.state {
            case .ready: ready
            case .connecting: searching
            // Often because Huawei Health has it: the way to leave it there
            case .failed, .pairing:
                BandRecovery()
                release
            default: BandRecovery()
            }
        }
    }

    private var logRow: some View {
        NavigationLink {
            TechnicalLogView()
        } label: {
            HStack {
                Text("Registro técnico")
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 24)
            .card(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
    }

    private var forgetRow: some View {
        Button(role: .destructive) { isForgetting = true } label: {
            Text("Olvidar pulsera")
                .foregroundStyle(.red)
                .frame(minHeight: 24)
                .card(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
        .confirmationDialog("Habrá que emparejarla otra vez. El historial no se borra.", isPresented: $isForgetting, titleVisibility: .visible) {
            Button("Olvidar pulsera", role: .destructive) { link.forgetBand() }
            Button("Olvidar también mi ID", role: .destructive) { link.forgetBand(andAccount: true) }
        }
    }

    private var ready: some View {
        VStack(spacing: 24) {
            if link.accountRejected || link.syncProblem != nil { BandProblem() } else { lastSync }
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

// What went wrong with a band that is connected
struct BandProblem: View {
    @Environment(BandLink.self) private var link
    @State private var isCorrecting = false

    var body: some View {
        if link.accountRejected {
            VStack(spacing: 12) {
                Text("La pulsera no aceptó el ID de cuenta").font(.headline).multilineTextAlignment(.center)
                Button("Corregir") { isCorrecting = true }.buttonStyle(.glass).controlSize(.large).fontWeight(.semibold)
            }
            .confirmationDialog("Habrá que emparejarla otra vez. El historial no se borra.", isPresented: $isCorrecting, titleVisibility: .visible) {
                Button("Corregir", role: .destructive) { link.chooseAgain() }
            }
        } else if let problem = link.syncProblem {
            Label("No se pudo leer: \(problem)", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.subheadline)
                .multilineTextAlignment(.center)
        }
    }
}

private struct LastSync: View {
    let date: Date

    private var ago: String {
        Date().timeIntervalSince(date) < 60 ? String(localized: "ahora") : date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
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
