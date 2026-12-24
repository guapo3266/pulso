import Foundation

enum LogKind: String, Codable { case info, sent, received, success, error }

// The technical log. Everything is masked when it is written, so what is stored, shown, copied and shared is the same
// text: no keys (nobody logs them), no account ID, MAC, serial number, UDID or phone identity.
struct TechnicalLog {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        let time: Date
        let kind: LogKind
        var text: String
    }

    static let mask = "••••"

    private(set) var entries: [Entry]
    private var secrets: [String] = []
    private let limit: Int

    init(entries: [Entry] = [], limit: Int = 1500) {
        self.entries = entries
        self.limit = limit
    }

    // From now on, and in what is already written, `value` is masked: as text and as the bytes of its text in hex.
    // MAC addresses are masked with and without separators.
    mutating func hide(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 4 else { return }
        let bare = value.filter { $0.isLetter || $0.isNumber }
        var forms: [String] = []
        for form in Set([value, bare]) where form.count >= 4 {
            let bytes = Array(form.utf8)
            forms += [form, bytes.hexCompact, bytes.hex]
        }
        if bare.allSatisfy(\.isHexDigit), bare.count.isMultiple(of: 2), let bytes = [UInt8](hex: bare) {
            forms += [bytes.hex, bytes.map { String(format: "%02X", $0) }.joined(separator: ":"),
                      Array(bytes.reversed()).hexCompact]
        }
        if bare.allSatisfy(\.isNumber) { forms.append(AccountID.group(bare)) }
        secrets = Array(Set(secrets + forms)).sorted { $0.count > $1.count }
        for i in entries.indices { entries[i].text = masked(entries[i].text) }
    }

    mutating func append(_ kind: LogKind, _ text: String, at time: Date = Date()) {
        entries.append(Entry(time: time, kind: kind, text: masked(text)))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    mutating func clear() { entries.removeAll() }

    // MAC addresses are masked even before anyone says which one is ours
    private static let mac = try! NSRegularExpression(pattern: "\\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\\b")

    private func masked(_ text: String) -> String {
        var result = text
        for secret in secrets { result = result.replacingOccurrences(of: secret, with: Self.mask, options: .caseInsensitive) }
        return Self.mac.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: Self.mask)
    }

    var text: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return entries.map { "\(format.string(from: $0.time)) \($0.text)" }.joined(separator: "\n")
    }
}
