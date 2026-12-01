import CoreFoundation
import Foundation

extension MCPServer {
    static func transcriptPage(path: String, offset: Any) -> (String, Bool) {
        guard CFGetTypeID(offset as CFTypeRef) != CFBooleanGetTypeID(),
              let integer = offset as? Int, let start = UInt64(exactly: integer) else {
            return ("offset_bytes must be a nonnegative integer", true)
        }
        do {
            let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? file.close() }
            let size = try file.seekToEnd()
            guard start <= size else { return ("offset_bytes exceeds the transcript size", true) }
            try file.seek(toOffset: start)
            let limit = 8192
            let bytes = try file.read(upToCount: limit + 1) ?? Data()
            var count = min(limit, bytes.count)
            while count > 0, count < bytes.count, bytes[count] & 0xC0 == 0x80 { count -= 1 }
            guard let text = String(data: bytes.prefix(count), encoding: .utf8), count > 0 || start == size else {
                return ("Invalid UTF-8 offset or transcript", true)
            }
            var page: [String: Any] = ["text": text]
            let next = start + UInt64(count)
            if next < size { page["next_offset_bytes"] = next }
            return (jsonText(page), false)
        } catch {
            return ("Cannot read the transcript: \(error.localizedDescription)", true)
        }
    }
}
