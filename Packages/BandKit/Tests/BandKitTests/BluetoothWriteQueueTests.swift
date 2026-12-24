import XCTest
@testable import BandKit

// Like iOS: holds a few writes; whatever arrives while it is full is lost
private final class FakeRadio {
    private let room: Int
    private var buffer: [Data] = []
    private(set) var received: [UInt8] = []
    private(set) var dropped = 0

    init(room: Int) { self.room = room }

    var hasRoom: Bool { buffer.count < room }

    func write(_ data: Data) {
        if hasRoom { buffer.append(data) } else { dropped += 1 }
    }

    func transmit() {
        buffer.forEach { received += [UInt8]($0) }
        buffer.removeAll()
    }
}

final class BluetoothWriteQueueTests: XCTestCase {
    private let frames = (0..<40).map { n in (0..<300).map { UInt8(truncatingIfNeeded: n &* 31 &+ $0) } }

    func testWritingWithoutWaitingLosesData() {
        let radio = FakeRadio(room: 20)
        for frame in frames {
            for start in stride(from: 0, to: frame.count, by: 244) {
                radio.write(Data(frame[start..<min(start + 244, frame.count)]))
            }
        }
        radio.transmit()
        XCTAssertGreaterThan(radio.dropped, 0)
        XCTAssertNotEqual(radio.received, Array(frames.joined()))
    }

    func testQueueKeepsEveryByteInOrder() {
        let radio = FakeRadio(room: 20)
        var queue = BluetoothWriteQueue()
        for frame in frames {
            queue.add(frame, limit: 244)
            queue.flush(while: { radio.hasRoom }, write: radio.write)
        }
        while queue.waiting > 0 {
            radio.transmit()
            queue.flush(while: { radio.hasRoom }, write: radio.write)
        }
        radio.transmit()
        XCTAssertEqual(radio.dropped, 0)
        XCTAssertEqual(radio.received, Array(frames.joined()))
    }

    func testOnlyTheFirstWriteGoesOutWithoutAsking() {
        var queue = BluetoothWriteQueue()
        var written: [Data] = []
        queue.add([1, 2, 3], limit: 2)
        queue.flush(while: { false }, write: { written.append($0) })
        XCTAssertEqual(written, [Data([1, 2])])
        XCTAssertEqual(queue.waiting, 1)
        queue.flush(while: { false }, write: { written.append($0) })
        XCTAssertEqual(written.count, 1)
        queue.flush(while: { true }, write: { written.append($0) })
        XCTAssertEqual(written, [Data([1, 2]), Data([3])])
        XCTAssertEqual(queue.waiting, 0)
    }
}
