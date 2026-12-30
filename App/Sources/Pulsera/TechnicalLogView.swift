import SwiftUI

struct TechnicalLogView: View {
    @Environment(BandLink.self) private var link
    @State private var isClearing = false
    @State private var copies = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(link.log.entries) { LogLine(entry: $0) }
            }
            .padding(16)
        }
        // Opens at the newest and stays there while more come
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .navigationTitle("Registro")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: copies)
        .toolbar {
            if !link.log.entries.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Copiar", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = link.log.text
                        copies += 1
                    }
                    ShareLink(item: SharedLog(log: link.log), preview: SharePreview("Registro técnico"))
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Vaciar", systemImage: "trash") { isClearing = true }
                        .confirmationDialog("Vaciar", isPresented: $isClearing) {
                            Button("Vaciar", role: .destructive) { link.clearLog() }
                        }
                }
            }
        }
    }
}

// Written out only when it is really shared
private struct SharedLog: Transferable {
    let log: TechnicalLog

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.log.text)
    }
}

private struct LogLine: View {
    let entry: TechnicalLog.Entry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            // Of 24 hours in every country, as when it is copied
            Text(entry.time, format: .verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                                               timeZone: .current, calendar: .current))
                .foregroundStyle(.secondary)
                .fixedSize()
            Text(entry.text)
                .textSelection(.enabled)
                .padding(.leading, 11)
                .overlay(alignment: .leading) { Capsule().fill(entry.kind.color).frame(width: 3) }
        }
        .font(.caption.monospaced())
        .accessibilityElement(children: .combine)
    }
}

private extension LogKind {
    var color: Color {
        switch self {
        case .info: Color(uiColor: .systemGray3)
        case .sent: .blue
        case .received: .teal
        case .success: .green
        case .error: .red
        }
    }
}
