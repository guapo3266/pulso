import Foundation

// A watch face as Huawei Theme Studio exports it (.hwt): a zip with description.xml, preview/cover.jpg and
// com.huawei.watchface, which is the face itself or another zip around it. Only the face goes to the band.
// From HuaSideload (AGPL-3.0, WatchFacePackage.swift).
struct FacePackage {
    enum Problem: Error { case notAFace, forAnotherScreen }

    // The Band 10's screen, 194 x 368 (Gadgetbridge HuaweiWatchfaceManager.Resolution)
    static let screens: Set<String> = ["HWHD07", "HNHD02"]

    // Far more than any has
    static let largestFile = 64 << 20
    private static let largestFace = 32 << 20

    let title: String
    let cover: Data?
    let face: [UInt8]

    init(_ data: Data) throws {
        guard let zip = try? ZipArchive([UInt8](data)), let xml = zip.file("description.xml", atMost: 1 << 20),
              let inner = zip.file("com.huawei.watchface", atMost: Self.largestFace) ?? zip.file("com.honor.watchface", atMost: Self.largestFace) else { throw Problem.notAFace }
        let text = String(decoding: xml, as: UTF8.self)
        guard let screen = Self.tag("screen", in: text), Self.screens.contains(screen) else { throw Problem.forAnotherScreen }
        title = Self.tag("title", in: text) ?? ""
        cover = zip.file("preview/cover.jpg", atMost: 16 << 20).map { Data($0) }
        face = (try? ZipArchive(inner))?.file("watchface.bin", atMost: Self.largestFace) ?? inner
        guard !face.isEmpty else { throw Problem.notAFace }
    }

    private static func tag(_ name: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(name)>"), let end = xml.range(of: "</\(name)>", range: start.upperBound..<xml.endIndex) else { return nil }
        return String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
