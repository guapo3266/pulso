import AVFoundation

// The sound of a phone being looked for. It plays with the ringer off too.
@MainActor
final class Ringer {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil else { return }
        // Only a sound that mixes with others may begin while the app is in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: Self.sound)
        player?.numberOfLoops = -1
        player?.play()
    }

    func stop() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // One second as a WAV file: three rising notes and a rest
    private static let sound: Data = {
        let rate = 22_050
        let notes = [1047.0, 1319, 1568]
        let length = 0.16
        let samples = (0..<rate).map { i -> Int16 in
            let time = Double(i) / Double(rate)
            let note = Int(time / length)
            guard note < notes.count else { return 0 }
            let inNote = time - Double(note) * length
            let volume = min(1, inNote / 0.005) * exp(-inNote * 9)
            return Int16(sin(2 * .pi * notes[note] * inNote) * volume * 30_000)
        }
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let body = samples.reduce(into: Data(capacity: rate * 2)) { $0.append(little($1)) }
        var file = Data("RIFF".utf8) + little(UInt32(36 + body.count)) + Data("WAVEfmt ".utf8)
        file += little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1)) + little(UInt32(rate)) + little(UInt32(rate * 2))
        file += little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(UInt32(body.count)) + body
        return file
    }()
}
