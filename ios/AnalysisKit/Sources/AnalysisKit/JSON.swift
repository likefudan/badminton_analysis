// An ordered JSON value, written the way Python's json.dumps(..., ensure_ascii=False, indent=N)
// writes it, so that result files from the phone look like the ones from the Mac.
import Foundation

public indirect enum JSON: Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([(String, JSON)])

    public static func == (l: JSON, r: JSON) -> Bool {
        switch (l, r) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.double(a), .double(b)): return a == b || (a.isNaN && b.isNaN)
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)): return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    public subscript(key: String) -> JSON? {
        if case let .object(o) = self { return o.first { $0.0 == key }?.1 }
        return nil
    }

    /// Python's float repr: shortest round-trip digits, "1.0" for whole numbers, "1e-05" style exponents.
    static func pyFloat(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
        var s = "\(d)"  // Swift's description is also shortest round-trip
        if let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            var mant = String(s[..<e]), exp = String(s[s.index(after: e)...])
            if mant.hasSuffix(".0") { mant.removeLast(2) }
            var sign = "+"
            if exp.hasPrefix("-") { sign = "-"; exp.removeFirst() } else if exp.hasPrefix("+") { exp.removeFirst() }
            if exp.count < 2 { exp = "0" + exp }
            s = "\(mant)e\(sign)\(exp)"
        }
        return s
    }

    static func pyString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    /// json.dumps(value, ensure_ascii=False, indent=indent); indent nil = compact with ", " and ": ".
    public func serialized(indent: Int? = 1) -> String {
        var out = ""
        write(&out, indent: indent, level: 0)
        return out
    }

    func write(_ out: inout String, indent: Int?, level: Int) {
        switch self {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .int(i): out += String(i)
        case let .double(d): out += JSON.pyFloat(d)
        case let .string(s): out += JSON.pyString(s)
        case let .array(a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (k, v) in a.enumerated() {
                if k > 0 { out += indent == nil ? ", " : "," }
                if let n = indent { out += "\n" + String(repeating: " ", count: n * (level + 1)) }
                v.write(&out, indent: indent, level: level + 1)
            }
            if let n = indent { out += "\n" + String(repeating: " ", count: n * level) }
            out += "]"
        case let .object(o):
            if o.isEmpty { out += "{}"; return }
            out += "{"
            for (k, kv) in o.enumerated() {
                if k > 0 { out += indent == nil ? ", " : "," }
                if let n = indent { out += "\n" + String(repeating: " ", count: n * (level + 1)) }
                out += JSON.pyString(kv.0) + ": "
                kv.1.write(&out, indent: indent, level: level + 1)
            }
            if let n = indent { out += "\n" + String(repeating: " ", count: n * level) }
            out += "}"
        }
    }

    /// Parse JSON text (NaN / Infinity accepted, as Python writes them).
    public static func parse(_ text: String) throws -> JSON {
        var p = Parser(Array(text.utf8))
        let v = try p.value()
        p.skip()
        guard p.i == p.b.count else { throw p.error("trailing text") }
        return v
    }

    struct Parser {
        let b: [UInt8]; var i = 0
        init(_ b: [UInt8]) { self.b = b }
        func error(_ m: String) -> CalibrationError { CalibrationError(description: "JSON: \(m) at \(i)") }
        mutating func skip() { while i < b.count, [9, 10, 13, 32].contains(b[i]) { i += 1 } }
        mutating func lit(_ s: String) -> Bool {
            let u = Array(s.utf8)
            if i + u.count <= b.count, Array(b[i..<i + u.count]) == u { i += u.count; return true }
            return false
        }
        mutating func value() throws -> JSON {
            skip()
            guard i < b.count else { throw error("end of input") }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1; var o: [(String, JSON)] = []
                skip(); if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                while true {
                    skip(); guard case let .string(k) = try value() else { throw error("key") }
                    skip(); guard i < b.count, b[i] == UInt8(ascii: ":") else { throw error(":") }
                    i += 1; o.append((k, try value())); skip()
                    guard i < b.count else { throw error("}") }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                    throw error("object")
                }
            case UInt8(ascii: "["):
                i += 1; var a: [JSON] = []
                skip(); if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                while true {
                    a.append(try value()); skip()
                    guard i < b.count else { throw error("]") }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    throw error("array")
                }
            case UInt8(ascii: "\""):
                i += 1; var bytes: [UInt8] = []
                while i < b.count, b[i] != UInt8(ascii: "\"") {
                    if b[i] == UInt8(ascii: "\\") {
                        i += 1
                        switch b[i] {
                        case UInt8(ascii: "n"): bytes.append(10)
                        case UInt8(ascii: "t"): bytes.append(9)
                        case UInt8(ascii: "r"): bytes.append(13)
                        case UInt8(ascii: "b"): bytes.append(8)
                        case UInt8(ascii: "f"): bytes.append(12)
                        case UInt8(ascii: "u"):
                            var code = UInt32(String(decoding: b[i + 1...i + 4], as: UTF8.self), radix: 16) ?? 63
                            i += 4
                            if (0xD800..<0xDC00).contains(code), i + 6 < b.count, b[i + 1] == UInt8(ascii: "\\") {
                                let lo = UInt32(String(decoding: b[i + 3...i + 6], as: UTF8.self), radix: 16) ?? 0
                                code = 0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00); i += 6
                            }
                            bytes += Array(String(UnicodeScalar(code).map(Character.init) ?? "?").utf8)
                        default: bytes.append(b[i])
                        }
                        i += 1
                    } else { bytes.append(b[i]); i += 1 }
                }
                i += 1
                return .string(String(decoding: bytes, as: UTF8.self))
            default:
                if lit("null") { return .null }
                if lit("true") { return .bool(true) }
                if lit("false") { return .bool(false) }
                if lit("NaN") { return .double(.nan) }
                if lit("Infinity") { return .double(.infinity) }
                if lit("-Infinity") { return .double(-.infinity) }
                let s = i
                while i < b.count, "+-0123456789.eE".utf8.contains(b[i]) { i += 1 }
                let t = String(decoding: b[s..<i], as: UTF8.self)
                if !t.contains(where: { ".eE".contains($0) }), let n = Int(t) { return .int(n) }
                guard let d = Double(t) else { throw error("number '\(t)'") }
                return .double(d)
            }
        }
    }

    // convenient accessors
    public var double: Double? {
        switch self { case let .double(d): return d; case let .int(i): return Double(i); case .null: return .nan; default: return nil }
    }
    public var int: Int? { if case let .int(i) = self { return i }; if case let .double(d) = self, d == d.rounded() { return Int(d) }; return nil }
    public var bool: Bool? { if case let .bool(b) = self { return b }; if case let .int(i) = self { return i != 0 }; return nil }
    public var string: String? { if case let .string(s) = self { return s }; return nil }
    public var array: [JSON]? { if case let .array(a) = self { return a }; return nil }
}

extension JSON {
    static func r2(_ x: Double) -> JSON { .double(PyMath.round(x, 2)) }
    static func r1(_ x: Double) -> JSON { .double(PyMath.round(x, 1)) }
    static func doubles(_ v: [Double]) -> JSON { .array(v.map { .double($0) }) }
    static func ints(_ v: [Int]) -> JSON { .array(v.map { .int($0) }) }
}
