import SwiftUI
import UniformTypeIdentifiers

// The history, to a file and back
struct BackupRow: View {
    @Environment(AppModel.self) private var model
    @State private var exported: BackupFile?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var isWorking = false
    @State private var isDone = false
    @State private var problem: String?

    var body: some View {
        Menu {
            Button("Exportar todo", systemImage: "square.and.arrow.up") { export(.json) }
            Button("Exportar tablas", systemImage: "tablecells") { export(.zip) }
            Button("Importar", systemImage: "square.and.arrow.down") { isImporting = true }
        } label: {
            HStack {
                Text("Respaldo")
                Spacer(minLength: 8)
                if isWorking {
                    ProgressView()
                } else {
                    Image(systemName: isDone ? "checkmark" : "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(minHeight: 24)
            .card(padding: 14)
        }
        .menuStyle(.button)
        .buttonStyle(CardButtonStyle())
        .foregroundStyle(.primary)
        .disabled(isWorking)
        .sensoryFeedback(trigger: isDone) { _, isDone in isDone ? .success : nil }
        .fileExporter(isPresented: $isExporting, document: exported, contentType: exported?.type ?? .json,
                      defaultFilename: "Pulso \(HistoryStore.dayName(Date(), .current))") { result in
            exported = nil
            if case .success = result { finish() } else { problem = String(localized: "No se pudo guardar") }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json, .zip]) { result in
            if case .success(let url) = result { restore(url) }
        }
        .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {}
    }

    private func export(_ type: UTType) {
        work {
            let backup = try await model.store.backup()
            exported = BackupFile(type: type, data: try await Task.detached { try type == .json ? backup.json : backup.tables }.value)
            isExporting = true
        } failure: { _ in String(localized: "No se pudo exportar") }
    }

    private func restore(_ url: URL) {
        work {
            let backup = try await Task.detached {
                let isOutside = url.startAccessingSecurityScopedResource()
                defer { if isOutside { url.stopAccessingSecurityScopedResource() } }
                return try Backup(file: Data(contentsOf: url, atMost: 2 * ZipArchive.largest))
            }.value
            try await model.restore(backup)
            finish()
        } failure: { error in
            switch error {
            case Backup.Problem.notABackup, is Data.TooBig: String(localized: "No es un respaldo de Pulso")
            case Backup.Problem.fromANewerPulso: String(localized: "Es de una versión más nueva de Pulso")
            default: String(localized: "No se pudo importar")
            }
        }
    }

    private func work(_ work: @escaping () async throws -> Void, failure: @escaping (Error) -> String) {
        isWorking = true
        Task {
            do { try await work() } catch { problem = failure(error) }
            isWorking = false
        }
    }

    private func finish() {
        Task {
            withAnimation { isDone = true }
            try? await Task.sleep(for: .seconds(3))
            withAnimation { isDone = false }
        }
    }
}

struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .zip]

    let type: UTType
    let data: Data

    init(type: UTType, data: Data) {
        self.type = type
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        type = configuration.contentType
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
