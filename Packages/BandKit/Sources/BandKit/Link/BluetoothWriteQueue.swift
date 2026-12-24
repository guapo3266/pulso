import Foundation

// Chunks waiting to be written to the watch. iOS may drop a write without response while its buffer is full
// (CBPeripheral.canSendWriteWithoutResponse), and the watch then waits for the missing piece until the transfer times
// out. So the chunks wait here for room instead.
struct BluetoothWriteQueue {
    private var chunks: [Data] = []
    private var sent = 0
    // canSendWriteWithoutResponse is often still false before the first write of a connection (Nordic's DFU library
    // works around the same thing), so the first chunk doesn't ask
    private var isFirst = true

    var waiting: Int { chunks.count - sent }

    mutating func add(_ frame: [UInt8], limit: Int) {
        guard limit > 0 else { return }
        for start in stride(from: 0, to: frame.count, by: limit) {
            chunks.append(Data(frame[start..<min(start + limit, frame.count)]))
        }
    }

    // Writes in order for as long as there is room; the rest stays for the next call
    mutating func flush(while hasRoom: () -> Bool, write: (Data) -> Void) {
        while sent < chunks.count, isFirst || hasRoom() {
            isFirst = false
            write(chunks[sent])
            sent += 1
        }
        if sent == chunks.count {
            chunks.removeAll(keepingCapacity: true)
            sent = 0
        }
    }
}
