import AnalysisKit
import Foundation

/// What Kotlin can ask for, by name. Each takes and returns JSON.
enum Bridge {
    static func call(_ method: String, _ input: Data) -> Data {
        do {
            let arg = input.isEmpty ? JSON.null : try JSON.parse(String(decoding: input, as: UTF8.self))
            let res: JSON
            switch method {
            case "version": res = .object([("bridge", .int(1))])
            case "selfTest": res = try SelfTest.run(arg)
            case "modelCheck": res = try ModelCheck.run(arg)
            default: throw BridgeError("unknown method \(method)")
            }
            return Data(res.serialized(indent: nil).utf8)
        } catch {
            return Data(JSON.object([("error", .string("\(error)"))]).serialized(indent: nil).utf8)
        }
    }
}

struct BridgeError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}
