import Foundation

// The binary of a watch face: a description (protobuf) and its images, numbered from "001".
// The format is the one FORMAT.md describes in band9-watchface-generator (MIT, © its authors) for a Band 9 or 10. The faces of
// round watches have the same.
enum FaceFile {
    // Opaque pixels as they are on the screen: red, green, blue, alpha
    struct Picture: Equatable {
        var width: Int
        var height: Int
        var pixels: [UInt8]
    }

    // When a layer shows
    enum Mode: Int { case normal = 0, alwaysOn = 1 }

    // What the band puts in a layer
    enum Value {
        static let day = 17, weekday = 52
        // Tens and ones of the hour, tens and ones of the minutes
        static let time = [59, 60, 61, 62]
    }

    // Protobuf, only what is needed of it
    struct Message {
        private(set) var bytes: [UInt8] = []

        func with(_ field: Int, _ value: Int) -> Message { adding(varint(field << 3) + varint(value)) }
        func with(_ field: Int, _ value: [UInt8]) -> Message { adding(varint(field << 3 | 2) + varint(value.count) + value) }
        func with(_ field: Int, _ value: String) -> Message { with(field, Array(value.utf8)) }
        func with(_ field: Int, _ value: Message) -> Message { with(field, value.bytes) }

        private func adding(_ more: [UInt8]) -> Message {
            var copy = self
            copy.bytes += more
            return copy
        }

        private func varint(_ value: Int) -> [UInt8] {
            var value = value, out: [UInt8] = []
            while value > 0x7F {
                out.append(UInt8(value & 0x7F) | 0x80)
                value >>= 7
            }
            return out + [UInt8(value)]
        }
    }

    static func name(_ index: Int) -> String { String(format: "%03d", index) }

    private static func point(_ x: Int, _ y: Int) -> Message { Message().with(1, x).with(2, y) }
    private static func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Message { point(x, y).with(3, width).with(4, height) }

    // One image that is always the same
    static func still(_ index: Int, _ picture: Int, mode: Mode) -> Message {
        Message().with(1, index).with(2, 1).with(4, Message().with(1, name(picture)).with(2, point(0, 0)).with(5, mode.rawValue))
    }

    // The image that goes with a value
    static func choice(_ index: Int, _ pictures: [Int], x: Int, y: Int, value: Int, mode: Mode) -> Message {
        let body = pictures.reduce(Message()) { $0.with(1, name($1)) }.with(2, point(x, y)).with(3, value).with(6, mode.rawValue)
        return Message().with(1, index).with(2, 2).with(5, body)
    }

    // A value the band writes with one of its own fonts. `align`: 0 from the left, 1 in the middle.
    static func text(_ index: Int, x: Int, y: Int, width: Int, height: Int, font: Int, align: Int, value: Int, color: [UInt8], mode: Mode) -> Message {
        let paint = (color + [255]).enumerated().reduce(Message()) { $0.with($1.offset + 1, Int($1.element)) }
        let body = Message().with(1, box(x, y, width, height)).with(2, paint).with(3, font).with(4, align).with(5, value).with(7, mode.rawValue)
        return Message().with(1, index).with(2, 0).with(3, body)
    }

    static func container(_ index: Int, x: Int, y: Int, width: Int, height: Int, layers: [Message], kind: Int) -> Message {
        layers.reduce(Message().with(1, index).with(2, 0).with(5, box(x, y, width, height))) { $0.with(6, $1) }.with(7, [UInt8]()).with(8, kind)
    }

    static func element(_ label: Int, layers: [Message] = [], containers: [Message] = []) -> Message {
        containers.reduce(layers.reduce(Message().with(1, label).with(2, 0)) { $0.with(5, $1) }) { $0.with(8, $1) }
    }

    static func make(title: String, screen: String, elements: [Message], pictures: [Picture]) -> [UInt8] {
        let description = elements.reduce(Message()) { $0.with(1, $1) }.with(2, title).with(3, title).with(4, screen).bytes
        var body: [UInt8] = [0x55, 0x55, 0x55, 0x55, 1, 0, 0, 1], table: [UInt8] = []
        for picture in pictures {
            let packed = pack(picture)
            table += little(body.count, 4) + little(packed.count, 4)
            body += packed
        }
        return little(2, 2) + little(description.count, 2) + little(table.count, 2) + little(0, 2) + little(body.count, 4) + little(0, 4)
            + description + table + body
    }

    private static func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }

    // Four or more equal pixels in a row are written once, with how many they are. An opaque pixel cannot be taken for the
    // mark before them, which ends in 23.
    static func pack(_ picture: Picture) -> [UInt8] {
        var out: [UInt8] = [0x45, 0x23, 0x88, 0x88] + little(picture.width, 2) + little(picture.height, 2)
        out.reserveCapacity(picture.pixels.count + 8)
        picture.pixels.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                var end = i + 4
                while end < p.count, p[end] == p[i], p[end + 1] == p[i + 1], p[end + 2] == p[i + 2] { end += 4 }
                let run = (end - i) / 4
                let pixel = [p[i + 2], p[i + 1], p[i], 255]
                if run > 3 {
                    out += [0x89, 0x67, 0x45, 0x23] + pixel + little(run, 4)
                } else {
                    for _ in 0..<run { out += pixel }
                }
                i = end
            }
        }
        return out
    }
}
