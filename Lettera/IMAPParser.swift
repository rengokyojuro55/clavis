import Foundation

/// Un valore in una risposta IMAP.
enum IMAPValue {
    case atom(String)
    case string(Data)
    case list([IMAPValue])

    var text: String {
        switch self {
        case .atom(let value): return value
        case .string(let data): return String(decoding: data, as: UTF8.self)
        case .list: return ""
        }
    }

    var data: Data? {
        if case .string(let data) = self { return data }
        return nil
    }

    var items: [IMAPValue] {
        if case .list(let values) = self { return values }
        return []
    }
}

/// Legge i valori di una risposta completa, con i letterali {n} già inclusi nei byte.
struct IMAPParser {
    private let bytes: [UInt8]
    private var position = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    static func parse(_ data: Data) -> [IMAPValue] {
        var parser = IMAPParser(data)
        return parser.values()
    }

    private mutating func values() -> [IMAPValue] {
        var result: [IMAPValue] = []
        while position < bytes.count {
            switch bytes[position] {
            case 32, 13, 10:
                position += 1
            case 40: // (
                position += 1
                result.append(.list(values()))
            case 41: // )
                position += 1
                return result
            case 34: // "
                result.append(.string(quoted()))
            case 123: // {
                result.append(literal())
            default:
                result.append(.atom(atom()))
            }
        }
        return result
    }

    private mutating func quoted() -> Data {
        position += 1
        var out = Data()
        while position < bytes.count, bytes[position] != 34 {
            if bytes[position] == 92, position + 1 < bytes.count {
                position += 1
            }
            out.append(bytes[position])
            position += 1
        }
        position += 1
        return out
    }

    private mutating func literal() -> IMAPValue {
        var count = 0
        position += 1
        while position < bytes.count, bytes[position] >= 48, bytes[position] <= 57 {
            count = count * 10 + Int(bytes[position] - 48)
            position += 1
        }
        position += 3 // }, CR, LF
        let start = min(position, bytes.count)
        let end = min(start + count, bytes.count)
        position = end
        return .string(Data(bytes[start..<end]))
    }

    /// Un atomo; le parentesi dentro [ ] ne fanno parte, come in BODY[HEADER.FIELDS (FROM)].
    private mutating func atom() -> String {
        let start = position
        var depth = 0
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 91 { depth += 1 }
            if byte == 93 { depth = max(0, depth - 1) }
            if depth == 0, byte == 32 || byte == 40 || byte == 41 || byte == 13 || byte == 10 { break }
            position += 1
        }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }
}
