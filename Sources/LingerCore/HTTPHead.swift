import Foundation

/// The first lines of a request from the phone: what it wants and how. A body, when there is one, is read by whoever asked.
public struct HTTPHead: Sendable, Equatable {
    public enum Failure: Error, Equatable { case malformed, tooLarge }
    /// More than this before the empty line is not a request anyone here would send.
    public static let limit = 16 * 1024

    public var method: String, path: String, query: String?
    /// Names in lower case.
    public var fields: [String: String]

    public subscript(_ name: String) -> String? { fields[name.lowercased()] }

    /// The head, and how many bytes it took up to and with the empty line. Nil while it hasn't all come yet.
    public static func read(_ bytes: [UInt8]) throws -> (HTTPHead, Int)? {
        guard let end = emptyLine(in: bytes) else {
            if bytes.count > limit { throw Failure.tooLarge }
            return nil
        }
        guard end <= limit else { throw Failure.tooLarge }
        let text = String(decoding: bytes[..<end], as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/"), !first[0].isEmpty, first[0].allSatisfy({ $0.isASCII && $0.isUppercase }) else { throw Failure.malformed }
        var fields: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw Failure.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { throw Failure.malformed }
            fields[name] = fields[name].map { $0 + ", " + value } ?? value
        }
        let target = first[1], mark = target.firstIndex(of: "?")
        return (HTTPHead(method: String(first[0]), path: String(target[..<(mark ?? target.endIndex)]), query: mark.map { String(target[target.index(after: $0)...]) }, fields: fields), end + 4)
    }

    private static func emptyLine(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for i in 0...(bytes.count - 4) where bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10 { return i }
        return nil
    }

    /// A whole answer. The length is added, except where the standard forbids one.
    public static func answer(_ status: Int, _ headers: [String: String] = [:], body: [UInt8] = []) -> [UInt8] {
        var lines = ["HTTP/1.1 \(status) \(reason(status))"]
        var headers = headers
        if !(100..<200).contains(status), status != 204, status != 304 { headers["Content-Length"] = String(body.count) }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { lines.append("\(name): \(value)") }
        return Array((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    public static func reason(_ status: Int) -> String {
        switch status {
        case 101: "Switching Protocols"
        case 200: "OK"
        case 204: "No Content"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Content Too Large"
        case 429: "Too Many Requests"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
