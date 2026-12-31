import SwiftUI

struct PairingView: View {
    @Environment(BandLink.self) private var link
    @State private var typed = ""
    @State private var chosen: BandLink.Found?
    @State private var needsAccount = 0
    @ScaledMetric private var iconWidth: CGFloat = 26
    @FocusState private var isWriting: Bool

    private var account: AccountID? { AccountID(typed) }

    private static func digits(_ text: String) -> String { String(text.filter { $0.isASCII && $0.isNumber }.prefix(32)) }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 32) {
                        BandDrawing(face: link.state.face(battery: nil, isSyncing: false, progress: nil), height: 270)
                        if link.state == .noBand {
                            VStack(spacing: 12) {
                                field
                                ForEach(link.found) { row($0) }
                            }
                            .transition(.opacity)
                        } else {
                            BandRecovery().transition(.opacity)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .animation(.smooth, value: link.state)
                    .animation(.smooth, value: link.found)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Color.backdrop)
            .toolbar {
                if canCancel {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar", role: .cancel) { link.chooseAgain() } }
                }
                // The other way to it is in the tabs, which only come once a pairing has worked
                if !link.log.entries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { TechnicalLogView() } label: { Label("Registro técnico", systemImage: "doc.text") }
                    }
                }
                // The number pad has no key to leave it
                if link.state == .noBand {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Listo", systemImage: "checkmark") { isWriting = false }
                    }
                }
            }
        }
        .onAppear { if typed.isEmpty, let known = link.account { typed = known.grouped } }
        // Only while there is something to choose
        .onChange(of: link.state == .noBand, initial: true) { _, isChoosing in
            if isChoosing { link.startSearch() } else { link.stopSearch() }
        }
        .onDisappear { link.stopSearch() }
        .alert(account?.grouped ?? "", isPresented: Binding { chosen != nil } set: { if !$0 { chosen = nil } }, presenting: chosen) { band in
            Button("Cancelar", role: .cancel) {}
            Button("Emparejar") { if let account { link.pair(band, account: account) } }
        } message: { _ in
            Text("Un ID que no sea el de tu cuenta puede hacer que la pulsera pida restablecerse.")
        }
        .sensoryFeedback(.error, trigger: needsAccount)
    }

    // One that failed has its own way back to the list
    private var canCancel: Bool {
        switch link.state {
        case .connecting, .pairing, .failed(.needsMAC): true
        default: false
        }
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle")
                .foregroundStyle(.secondary)
                .imageScale(.large)
                .frame(width: iconWidth)
            TextField("ID de cuenta de Huawei", text: $typed, axis: .vertical)
                .font(.body.monospacedDigit())
                .keyboardType(.numberPad)
                .focused($isWriting)
                .onChange(of: typed) { old, new in
                    // Not while a digit in the middle is being corrected: writing the text again sends the cursor to the end
                    let before = Self.digits(old), now = Self.digits(new)
                    let isClean = new.filter { !$0.isWhitespace } == now
                    guard !isClean || (before != now && (now.hasPrefix(before) || before.hasPrefix(now))) else { return }
                    let grouped = AccountID.group(now)
                    if grouped != new { typed = grouped }
                }
                .onChange(of: isWriting) { if !isWriting { typed = AccountID.group(Self.digits(typed)) } }
            if typed.isEmpty {
                PasteButton(payloadType: String.self) { texts in
                    Task { @MainActor in typed = texts.first ?? "" }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
            } else if account != nil {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Válido")
            }
        }
        .frame(minHeight: 32)
        .card(padding: 14)
        .phaseAnimator([0, -8, 8, -4, 0], trigger: needsAccount) { $0.offset(x: $1) } animation: { _ in .linear(duration: 0.07) }
        .onTapGesture { isWriting = true }
    }

    private func row(_ band: BandLink.Found) -> some View {
        Button {
            if account == nil {
                needsAccount += 1
                isWriting = true
            } else {
                isWriting = false
                chosen = band
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "applewatch")
                    .imageScale(.large)
                    .foregroundStyle(.tint)
                    .frame(width: iconWidth)
                Text(band.name)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 32)
            .opacity(account == nil ? 0.45 : 1)
            .card(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityHint(account == nil ? "Antes hace falta el ID de cuenta" : "")
    }
}
