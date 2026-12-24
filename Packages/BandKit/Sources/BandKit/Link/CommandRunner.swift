import Foundation

// Runs one watch command at a time. When the connection drops, cancel() frees the place at once: a command that is
// still waiting for the watch would otherwise keep it, and the automatic pairing after the reconnect would be skipped.
@MainActor
final class CommandRunner {
    private(set) var current: String? { didSet { onChange(current) } }
    private let onChange: (String?) -> Void
    private var task: Task<Void, Never>?

    init(onChange: @escaping (String?) -> Void) {
        self.onChange = onChange
    }

    // False when another command is still running
    @discardableResult
    func run(_ label: String, _ work: @escaping () async throws -> Void, failed: @escaping (Error) -> Void) -> Bool {
        guard current == nil else { return false }
        current = label
        task = Task {
            do {
                try await work()
            } catch {
                failed(error)
            }
            // After cancel() the place may already belong to another command
            guard !Task.isCancelled else { return }
            current = nil
        }
        return true
    }

    func cancel() {
        task?.cancel()
        task = nil
        if current != nil { current = nil }
    }

    // A wait inside a command; ends with "connection lost" as soon as the command is cancelled
    static func pause(_ duration: Duration) async throws {
        do {
            try await Task.sleep(for: duration)
        } catch {
            throw HuaweiSessionError.disconnected
        }
    }
}
