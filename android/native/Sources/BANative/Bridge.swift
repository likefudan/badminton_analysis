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
            case "decodeCheck": res = try DecodeCheck.run(arg)
            case "analysisRun": res = try Jobs.run(arg)
            case "analysisRefinish": res = try Jobs.refinish(arg)
            case "analysisProgress": res = Jobs.progress(arg)
            case "analysisStop": res = Jobs.stop(arg)
            case "analysisDone": res = try Jobs.done(arg)
            case "courtSave": res = try Jobs.saveCourt(arg)
            case "courtMarkers": res = Jobs.courtMarkers()
            case "courtFit": res = try Jobs.courtFit(arg)
            case "videoPlan": res = try VideoPlan.make(arg)
            case "coachDocument":  // the coach report in the app's language, also for older results (CoachReport.document)
                let dir = arg["dir"]?.string ?? "", stem = arg["stem"]?.string ?? ""
                let lang = CoachLanguage(rawValue: arg["lang"]?.string ?? "") ?? .zhHans
                res = CoachReport.document(load: { n in
                    for p in ["\(dir)/\(stem).\(n)", "\(dir)/\(n)"] {
                        if let d = FileManager.default.contents(atPath: p) { return try? JSON.parse(String(decoding: d, as: UTF8.self)) }
                    }
                    return nil
                }, lang: lang) ?? .object([])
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
