import Foundation

// A watch face as Huawei Theme Studio exports it (.hwt): a zip with description.xml, preview/cover.jpg and
// com.huawei.watchface, which is the face itself or another zip around it.
// From HuaSideload (AGPL-3.0, WatchFacePackage.swift).
struct FacePackage {
    enum Problem: Error { case notAFace, forAnotherScreen }

    // Far more than any has
    static let largestFile = 64 << 20
    private static let largestFace = 32 << 20

    let title: String
    let cover: Data?
    let screen: BandScreen
    // The face, and com.huawei.watchface as it came
    private let face: [UInt8]
    private let whole: [UInt8]

    init(_ data: Data) throws {
        guard let zip = try? ZipArchive([UInt8](data)), let xml = zip.file("description.xml", atMost: 1 << 20),
              let inner = zip.file("com.huawei.watchface", atMost: Self.largestFace) ?? zip.file("com.honor.watchface", atMost: Self.largestFace) else { throw Problem.notAFace }
        let text = String(decoding: xml, as: UTF8.self)
        guard let screen = Self.tag("screen", in: text).flatMap(BandScreen.named) else { throw Problem.forAnotherScreen }
        self.screen = screen
        title = Self.tag("title", in: text) ?? ""
        cover = zip.file("preview/cover.jpg", atMost: 16 << 20).map { Data($0) }
        whole = inner
        face = (try? ZipArchive(inner))?.file("watchface.bin", atMost: Self.largestFace) ?? inner
        guard !face.isEmpty else { throw Problem.notAFace }
    }

    // What this one installs
    func file(for band: BandInfo?) -> [UInt8] { band?.takesWholeFaces == true ? whole : face }

    private static func tag(_ name: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(name)>"), let end = xml.range(of: "</\(name)>", range: start.upperBound..<xml.endIndex) else { return nil }
        return String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
