import Foundation

/// Turns a captured request body into something readable. Called only when the
/// user opens a request's payload, never while capturing.
enum BodyDecoder {
    struct Result: Sendable {
        /// The body as captured (pretty-printed when it's JSON).
        var raw: String
        /// A readable version, when decoding found one.
        var decoded: String?
        /// How `decoded` was produced, e.g. "Base64 → gzip → JSON".
        var note: String?
    }

    static func decode(_ body: WireBody) -> Result {
        if let text = body.text {
            let raw = prettyJSON(text) ?? text
            if looksLikeBase64(text), let data = base64Data(text), let (readable, steps) = readable(from: data) {
                return Result(raw: raw, decoded: readable, note: (["Base64"] + steps).joined(separator: " → "))
            }
            return Result(raw: raw)
        }
        if let base64 = body.base64, let data = Data(base64Encoded: base64) {
            if let (readable, steps) = readable(from: data) {
                return Result(raw: base64, decoded: readable, note: (["Binary"] + steps).joined(separator: " → "))
            }
            return Result(raw: base64, decoded: hexDump(data), note: "Binary · \(data.count.formatted()) bytes, hex preview")
        }
        return Result(raw: "")
    }

    // MARK: - Steps

    /// Text, or text after gzip/zlib inflation. Returns the steps taken.
    private static func readable(from data: Data) -> (String, [String])? {
        if let text = text(from: data) {
            return prettyJSON(text).map { ($0, ["JSON"]) } ?? (text, ["text"])
        }
        for (name, inflate) in [("gzip", gunzip), ("zlib", zlibInflate)] {
            if let inflated = inflate(data), let text = text(from: inflated) {
                return prettyJSON(text).map { ($0, [name, "JSON"]) } ?? (text, [name, "text"])
            }
        }
        return nil
    }

    private static func text(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let string: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            string = String(data: data, encoding: .utf16)
        } else {
            string = String(data: data, encoding: .utf8)
        }
        guard let string, isMostlyPrintable(string) else { return nil }
        return string
    }

    private static func isMostlyPrintable(_ string: String) -> Bool {
        var control = 0
        var total = 0
        for scalar in string.unicodeScalars.prefix(4096) {
            total += 1
            if scalar.value == 0 { return false }
            if scalar.value < 0x20 && !"\n\r\t".unicodeScalars.contains(scalar) { control += 1 }
        }
        return total > 0 && Double(control) / Double(total) < 0.02
    }

    static func looksLikeBase64(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16, trimmed.count <= 2_000_000 else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_")
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        // Plain words and numbers are valid Base64 too; require some mix.
        let hasUpper = trimmed.contains { $0.isUppercase }
        let hasLower = trimmed.contains { $0.isLowercase }
        let hasDigit = trimmed.contains { $0.isNumber }
        return [hasUpper, hasLower, hasDigit].filter { $0 }.count >= 2
    }

    private static func base64Data(_ text: String) -> Data? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    private static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard bytes.count > index + 2 else { return nil }
            index += 2 + Int(bytes[index]) + Int(bytes[index + 1]) << 8
        }
        if flags & 0x08 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 } // FNAME
        if flags & 0x10 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 } // FCOMMENT
        if flags & 0x02 != 0 { index += 2 } // FHCRC
        guard index < bytes.count - 8 else { return nil }
        return rawInflate(Data(bytes[index..<(bytes.count - 8)]))
    }

    private static func zlibInflate(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 6, bytes[0] & 0x0F == 8, (UInt16(bytes[0]) << 8 | UInt16(bytes[1])) % 31 == 0 else { return nil }
        return rawInflate(Data(bytes[2..<(bytes.count - 4)]))
    }

    private static func rawInflate(_ data: Data) -> Data? {
        // Foundation's "zlib" algorithm is raw DEFLATE (no header/trailer).
        try? (data as NSData).decompressed(using: .zlib) as Data
    }

    static func prettyJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: pretty, encoding: .utf8)
    }

    private static func hexDump(_ data: Data, limit: Int = 4096) -> String {
        let bytes = [UInt8](data.prefix(limit))
        var lines: [String] = []
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let row = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = row.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(row.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%06x  ", offset) + hex.padding(toLength: 48, withPad: " ", startingAt: 0) + "  " + ascii)
        }
        if data.count > limit { lines.append("… \(data.count - limit) more bytes") }
        return lines.joined(separator: "\n")
    }
}
