import Foundation

// The screen of a band or a watch, in pixels
struct BandScreen: Codable, Hashable {
    var width: Int
    var height: Int

    static let band10 = BandScreen(width: 194, height: 368)

    // What a watch face calls the screen it is made for. Where a size has several names the first one is ours.
    // From Gadgetbridge (AGPL-3.0, HuaweiWatchfaceManager.Resolution); HNHD05 from HuaSideload (AGPL-3.0).
    static let known: KeyValuePairs<String, BandScreen> = [
        "HWHD01": BandScreen(width: 390, height: 390), "HWHD02": BandScreen(width: 454, height: 454), "HWHD03": BandScreen(width: 120, height: 240),
        "HWHD04": BandScreen(width: 80, height: 160), "HWHD05": BandScreen(width: 188, height: 460), "HWHD06": BandScreen(width: 280, height: 456),
        "HWHD07": band10, "HWHD08": BandScreen(width: 320, height: 320), "HWHD09": BandScreen(width: 466, height: 466),
        "HWHD10": BandScreen(width: 320, height: 360), "HWHD11": BandScreen(width: 336, height: 480), "HWHD12": BandScreen(width: 240, height: 240),
        "HWHD13": BandScreen(width: 408, height: 480), "HWHD14": BandScreen(width: 286, height: 482),
        "HNHD01": BandScreen(width: 466, height: 466), "HNHD02": band10, "HNHD03": BandScreen(width: 390, height: 450),
        "HNHD04": BandScreen(width: 454, height: 454), "QXHD01": BandScreen(width: 256, height: 402), "QXHD02": BandScreen(width: 410, height: 502),
        "HNHD05": BandScreen(width: 256, height: 402),
    ]

    static func named(_ code: String) -> BandScreen? { known.first { $0.key == code }?.value }

    var code: String? { Self.known.first { $0.value == self }?.key }
    // The ones with equal sides are
    var isRound: Bool { width == height }
    // The time over a photo needs some room, and the file the name of the screen
    var takesPhotos: Bool { width >= 180 && code != nil }
}
