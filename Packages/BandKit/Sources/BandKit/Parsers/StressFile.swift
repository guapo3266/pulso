import Foundation

// rrisqi_data.bin, version 3. Ported from Gadgetbridge (AGPL-3.0): HuaweiStressParser.java
enum StressFile {
    static func parse(_ file: [UInt8]) -> [StressReading] {
        var reader = ByteReader(file)
        // Header of 48 bytes: size (8), bitmap (2), version (2), reserved
        guard reader.skip(10), reader.uint(2) == 3, reader.skip(36) else { return [] }
        var readings: [StressReading] = []
        // 66 bytes each: start, end, algorithm, score, level, four flags, twelve floats
        while let start = reader.uint(4), let end = reader.uint(4), reader.skip(4), let score = reader.uint(1), reader.skip(53) {
            guard start > 0, end >= start, (1...100).contains(score) else { continue }
            readings.append(StressReading(start: start, end: end, score: score))
        }
        return readings
    }
}
