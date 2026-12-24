import ImageIO
import Observation
import UIKit

// The watch faces in the band and the one about to go there
@MainActor @Observable
final class BandFaces {
    // Something to install: a photo to be placed, or a ready-made package
    struct Draft: Identifiable {
        enum Content {
            case photo(CGImage)
            case package(FacePackage)
        }

        let id = UUID()
        let content: Content
    }

    // nil until the band has told them
    private(set) var faces: [BandFace]?
    // How much of the one being installed is there
    private(set) var progress: Double?
    var draft: Draft?
    var problem: String?

    @ObservationIgnored private unowned let link: BandLink
    // The band does not send pictures: these are of the ones that went from here
    @ObservationIgnored private var covers: [String: UIImage] = [:]
    private static let folder = URL.applicationSupportDirectory.appending(path: "caratulas")

    init(link: BandLink) { self.link = link }

#if DEBUG
    func demo(_ faces: [BandFace], covers: [String: UIImage]) {
        self.faces = faces
        self.covers = covers
    }

    func demoProgress(_ progress: Double) { self.progress = progress }
#endif

    func load() async {
        guard progress == nil, let read = try? await link.perform({ try await $0.watchFaces() }) else { return }
        faces = read
    }

    func cover(_ face: BandFace) -> UIImage? {
        if let known = covers[face.id] { return known }
        guard !face.isBuiltIn, let image = UIImage(contentsOfFile: Self.folder.appending(path: face.id + ".jpg").path) else { return nil }
        covers[face.id] = image
        return image
    }

    func use(_ face: BandFace) {
        guard !face.isCurrent else { return }
        change { try await $0.perform(.use, on: face) }
    }

    func delete(_ face: BandFace) {
        change { [self] session in
            try await session.perform(.delete, on: face)
            covers[face.id] = nil
            try? FileManager.default.removeItem(at: Self.folder.appending(path: face.id + ".jpg"))
        }
    }

    private func change(_ work: @escaping (HuaweiSession) async throws -> Void) {
        Task {
            do { try await link.perform(work) } catch { problem = "La pulsera no guardó el cambio" }
            await load()
        }
    }

    // True when the band has it
    func install(_ face: [UInt8], cover: UIImage?) async -> Bool {
        guard progress == nil else { return false }
        progress = 0
        // Sending stops with the app asleep
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            progress = nil
        }
        do {
            let new = try await link.performAlone("Carátula") { session in
                try await session.install(face: face) { [weak self] in self?.progress = $0 }
            }
            if let cover { keep(cover, for: new.id) }
        } catch let error as FileUpload.Problem {
            problem = "\(error)"
            return false
        } catch {
            problem = "No se pudo instalar"
            return false
        }
        // Afterwards, and not before the sheet closes: it has it already
        Task { await load() }
        return true
    }

    private func keep(_ cover: UIImage, for id: String) {
        covers[id] = cover
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? cover.jpegData(compressionQuality: 0.85)?.write(to: Self.folder.appending(path: id + ".jpg"), options: .atomic)
    }

    // MARK: - What to install

    func open(_ url: URL) {
        guard progress == nil else { return }
        let isOutside = url.startAccessingSecurityScopedResource()
        defer { if isOutside { url.stopAccessingSecurityScopedResource() } }
        do {
            draft = Draft(content: .package(try FacePackage(Data(contentsOf: url, atMost: FacePackage.largestFile))))
        } catch FacePackage.Problem.forAnotherScreen {
            problem = "Es para otra pantalla"
        } catch {
            problem = "No es una carátula"
        }
    }

    func open(photo data: Data) {
        guard let image = Self.picture(data, largest: 1800) else {
            problem = "No se pudo abrir la foto"
            return
        }
        draft = Draft(content: .photo(image))
    }

    static func cover(_ package: FacePackage) -> UIImage? { package.cover.flatMap { picture($0, largest: 960) }.map(UIImage.init(cgImage:)) }

    // Upright, and no bigger than the screen can use with some zoom
    private static func picture(_ data: Data, largest: Int) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: largest] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
    }
}

extension Data {
    struct TooBig: Error {}

    // Any file can be picked, also one that does not fit in the memory
    init(contentsOf url: URL, atMost limit: Int) throws {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else { throw TooBig() }
        try self.init(contentsOf: url)
    }
}
