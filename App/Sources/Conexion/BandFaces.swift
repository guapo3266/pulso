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
        let screen: BandScreen
        // The one in the band it will be the picture of, when it is not to be installed
        var pictured: BandFace?
    }

    // nil until the band has told them
    private(set) var faces: [BandFace]?
    // How much of the one being installed is there
    private(set) var progress: Double?
    var draft: Draft?
    var problem: String?

    @ObservationIgnored private unowned let link: BandLink
    // The band does not send pictures (Huawei Health has them from its store): these are of the ones that went from here,
    // or were chosen here
    private var covers: [String: UIImage] = [:]
    private static let folder = URL.applicationSupportDirectory.appending(path: "caratulas")
    // By the model of the band, so that one never gets another's. Kept, for the pictures to have their shape from the start.
    private var screens: [String: BandScreen] = [:]
    private static let screensKey = "faceScreens"

    init(link: BandLink) {
        self.link = link
        screens = UserDefaults.standard.data(forKey: Self.screensKey).flatMap { try? JSONDecoder().decode([String: BandScreen].self, from: $0) } ?? [:]
    }

#if DEBUG
    func demo(_ faces: [BandFace], covers: [String: UIImage], screen: BandScreen) {
        self.faces = faces
        self.covers = covers
        if let model = link.info?.model { screens[model] = screen }
    }

    func demoProgress(_ progress: Double) { self.progress = progress }
#endif

    // nil when it is not known: nothing goes there
    var screen: BandScreen? {
        guard let band = link.info else { return nil }
        return band.model.flatMap { screens[$0] } ?? (band.isBand10 ? .band10 : nil)
    }

    // What to draw even so
    var shape: BandScreen { screen ?? .band10 }

    private func askScreen(_ session: HuaweiSession) async {
        guard let model = link.info?.model, screens[model] == nil, let told = try? await session.faceScreen() else { return }
        screens[model] = told
        UserDefaults.standard.set(try? JSONEncoder().encode(screens), forKey: Self.screensKey)
    }

    func load() async {
        guard progress == nil, let read = try? await link.perform({ session in
            await askScreen(session)
            return try await session.watchFaces()
        }) else { return }
        for face in read where covers[face.id] == nil {
            covers[face.id] = UIImage(contentsOfFile: Self.folder.appending(path: face.id + ".jpg").path)
        }
        faces = read
    }

    func cover(_ face: BandFace) -> UIImage? { covers[face.id] }

    // The chosen part of a photo, as big as it will be shown
    func setCover(_ photo: CGImage, area: CGRect, for face: BandFace) {
        guard let part = photo.cropping(to: area) else { return }
        let scale = 2 * shape.detail
        let size = CGSize(width: (CGFloat(shape.width) * scale).rounded(), height: (CGFloat(shape.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        keep(UIGraphicsImageRenderer(size: size, format: format).image { _ in UIImage(cgImage: part).draw(in: CGRect(origin: .zero, size: size)) }, for: face.id)
    }

    func use(_ face: BandFace) {
        guard !face.isCurrent else { return }
        change { try await $0.perform(.use, on: face) }
    }

    func delete(_ face: BandFace) {
        change { [self] session in
            try await session.perform(.delete, on: face)
            keep(nil, for: face.id)
        }
    }

    private func change(_ work: @escaping (HuaweiSession) async throws -> Void) {
        Task {
            do { try await link.perform(work) } catch { problem = String(localized: "La pulsera no guardó el cambio") }
            await load()
        }
    }

    // True when the band has it
    func install(_ face: [UInt8], for screen: BandScreen, cover: UIImage?, over old: BandFace?) async -> Bool {
        guard progress == nil else { return false }
        progress = 0
        // Sending stops with the app asleep
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            progress = nil
        }
        do {
            let new = try await link.performAlone("Carátula") { [self] session in
                // A file can be opened before the band has told which screen it has
                await askScreen(session)
                guard let mine = self.screen else { throw HuaweiSessionError.unsupported("pantalla desconocida") }
                guard mine == screen else { throw FacePackage.Problem.forAnotherScreen }
                let sent: (Double) -> Void = { [weak self] in self?.progress = $0 }
                if let old { return try await session.replace(old, with: face, progress: sent) }
                return try await session.install(face: face, progress: sent)
            }
            // Without a picture, not that of the one that was there either
            keep(cover, for: new.id)
        } catch FacePackage.Problem.forAnotherScreen {
            problem = Self.anotherScreen
            return false
        } catch let error as FileUpload.Problem {
            problem = "\(error)"
            return false
        } catch {
            problem = String(localized: "No se pudo instalar")
            return false
        }
        // Afterwards, and not before the sheet closes: it has it already
        Task { await load() }
        return true
    }

    private func keep(_ cover: UIImage?, for id: String) {
        covers[id] = cover
        let file = Self.folder.appending(path: id + ".jpg")
        guard let cover else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? cover.jpegData(compressionQuality: 0.85)?.write(to: file, options: .atomic)
    }

    private static var anotherScreen: String { String(localized: "Es para otra pantalla") }

    // MARK: - What to install, or the picture of one that already is

    // `isCopy`: nobody else takes it away
    func open(_ url: URL, for face: BandFace? = nil, isCopy: Bool = false) {
        Task {
            do {
                let package = try await Task.detached {
                    let isOutside = url.startAccessingSecurityScopedResource()
                    defer {
                        if isOutside { url.stopAccessingSecurityScopedResource() }
                        if isCopy { try? FileManager.default.removeItem(at: url) }
                    }
                    return try FacePackage(Data(contentsOf: url, atMost: FacePackage.largestFile))
                }.value
                guard progress == nil else { return }
                // Without knowing the band's it is looked at again before it goes there
                if let screen, screen != package.screen { throw FacePackage.Problem.forAnotherScreen }
                if let face {
                    if let cover = Self.cover(package) { keep(cover, for: face.id) } else { problem = String(localized: "No trae imagen") }
                } else {
                    draft = Draft(content: .package(package), screen: package.screen)
                }
            } catch FacePackage.Problem.forAnotherScreen {
                problem = Self.anotherScreen
            } catch is FacePackage.Problem, is Data.TooBig {
                problem = String(localized: "No es una carátula")
            } catch {
                problem = String(localized: "No se pudo abrir el archivo")
            }
        }
    }

    func open(photo data: Data, for face: BandFace? = nil) {
        // Of a screenshot with many faces only a small part is used
        guard let image = Self.picture(data, largest: face == nil ? 1800 : 3000) else {
            problem = String(localized: "No se pudo abrir la foto")
            return
        }
        draft = Draft(content: .photo(image), screen: shape, pictured: face)
    }

    static func cover(_ package: FacePackage) -> UIImage? { package.cover.flatMap { picture($0, largest: 960) }.map(UIImage.init(cgImage:)) }

    // Upright, and no bigger than the screen can use with some zoom
    private static func picture(_ data: Data, largest: Int) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: largest] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
    }
}

extension BandScreen {
    // For a picture of it with as many pixels as one of a Band 10
    var detail: CGFloat { (CGFloat(Self.band10.width * Self.band10.height) / CGFloat(width * height)).squareRoot() }
}

extension Data {
    struct TooBig: Error {}

    // Any file can be picked, also one that does not fit in the memory. One in iCloud comes down first, so this may take a
    // while: not on the main thread.
    init(contentsOf url: URL, atMost limit: Int) throws {
        var refusal: NSError?
        var data: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, error: &refusal) { url in
            data = Result {
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else { throw TooBig() }
                return try Data(contentsOf: url)
            }
        }
        guard let data else { throw (refusal as Error?) ?? CocoaError(.fileReadUnknown) }
        self = try data.get()
    }
}
