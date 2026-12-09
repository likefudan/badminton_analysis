import Foundation

/// `GET /api/v1/me` and the login answers (cloud/README.md 「iPhone App 接口」).
struct Me: Codable, Equatable {
    var email: String?
    var name: String?
    var picture: String?
    var role: String?        // viewer | annotator | admin
    var status: String?      // pending | active | disabled
    var via: String?         // google | apple
    var owner: Bool?
    var canAnalyze: Bool?
    /// Server: every approved account may analyse on its own iPhone (results go to its own account).
    var deviceAnalysis: Bool?
    var partSize: Int?
    var review: Bool?

    var isActive: Bool { status == "active" }
    var isOwner: Bool { isActive && role == "admin" && owner == true }
    var isAdmin: Bool { isActive && role == "admin" }
    var isViewer: Bool { isActive && role == "viewer" }
    /// 「能用 Mac 分析」：upload own videos to the owner's Mac (owner can always upload).
    var isAnalyst: Bool { isActive && !isOwner && canAnalyze == true }
    var canUpload: Bool { isOwner || isAnalyst }
    /// 「分析录像」 at all: on this iPhone (every approved account; the models are downloaded first) or on the Mac (canUpload).
    /// Since 2026-12-09 also accounts still waiting for approval (they see only their own clips).
    var canAnalyzeOnPhone: Bool { isOwner || (status != "disabled" && deviceAnalysis == true) }
    var isPending: Bool { status == "pending" }
    var canStartAnalysis: Bool { canUpload || canAnalyzeOnPhone }
    /// A clip this account may manage (rename, delete, AI report): its own upload.
    func owns(_ v: Video) -> Bool {
        guard status != "disabled", let e = email, !e.isEmpty, v.uploader == e else { return false }
        return isAnalyst || v.source == "device"
    }

    /// Same words as the website's account menu (project memory site-roles).
    var roleLabel: String {
        if status == "pending" { return "等管理员批准" }
        if status == "disabled" { return "已停用" }
        if owner == true { return "超级管理员" }
        switch role {
        case "admin": return "管理员"
        case "annotator": return "标注员"
        default: return "普通用户"
        }
    }
}

struct LoginAnswer: Decodable {
    var token: String
    var expiresAt: String?
}

struct VideoList: Decodable {
    var videos: [Video]
    var node: Node?
    var now: String?
}

struct Node: Decodable, Equatable {
    var name: String
    var seenAt: String
}

struct ResultFile: Codable, Equatable, Hashable {
    var name: String
    var size: Int?
    var contentType: String?
}

struct Step: Codable, Equatable, Hashable {
    var label: String
    var status: String       // done | running | pending | skipped | failed
    var percent: Double?
    var seconds: Double?
    var etaSeconds: Double?
    var estimateSeconds: Double?
    var detail: String?
}

struct JobProgress: Codable, Equatable {
    var steps: [Step]?
    var elapsedSeconds: Double?
    var etaSeconds: Double?
    var videoSeconds: Double?
}

struct Job: Codable, Equatable {
    var status: String?      // queued | processing | done | failed | archived
    var stage: String?
    var error: String?
    var node: String?
    var updatedAt: String?
    var startedAt: String?
    var progress: JobProgress?
    var ahead: Int?
}

struct AIUsage: Codable, Equatable {
    var kind: String?
    var model: String?
    var inputTokens: Int?
    var outputTokens: Int?
    var costUsd: Double?
    var createdAt: String?
}

/// Rally winners set by hand: how many, when they last changed, up to when the results follow them.
struct RallyLabelsInfo: Codable, Equatable {
    var count: Int?
    var changedAt: String?
    var syncedAt: String?
}

struct Video: Codable, Identifiable, Equatable {
    var id: String
    var title: String?
    var filename: String
    var size: Int
    var status: String              // uploading | uploaded
    var partSize: Int?
    var partCount: Int?
    var uploadedBytes: Int?
    var meta: JSONValue?
    var options: JSONValue?   // { mode: singles|doubles, region?, … }
    var createdAt: String
    var completedAt: String?
    var uploader: String?
    var source: String?
    var job: Job?
    var results: [ResultFile]
    var playerNames: [String: String]?
    var playerNamesWas: [String: [String]]?
    var rallyLabels: RallyLabelsInfo?
    var ai: [AIUsage]?
    var originalDeleted: Bool?

    var displayTitle: String { (title?.isEmpty == false ? title! : filename) }
    var isDoubles: Bool { options?["mode"].string == "doubles" }
    var isUploaded: Bool { status == "uploaded" }
    var jobStatus: String? { job?.status }
    var isBusy: Bool { isUploaded && (jobStatus == "queued" || jobStatus == "processing") }
    var isDone: Bool { isUploaded && jobStatus == "done" }
    var isFailed: Bool { isUploaded && jobStatus == "failed" }
    func has(_ name: String) -> Bool { results.contains { $0.name == name } }
    func result(_ name: String) -> ResultFile? { results.first { $0.name == name } }

    /// When the clip was shot: the file's date the uploader sent, else when it was uploaded.
    var shotAt: Date {
        if let ms = meta?["lastModified"].double { return Date(timeIntervalSince1970: ms / 1000) }
        return Fmt.date(createdAt) ?? Date()
    }

    /// Cover picture, same order as the website.
    var coverName: String? {
        ["cover.jpg", "players.jpg", "court.jpg", "court.rejected.jpg"].first { has($0) }
    }

    /// Whole-job progress 0…1 drawn under the cover.
    var overallProgress: Double? {
        if !isUploaded { return size > 0 ? Double(uploadedBytes ?? 0) / Double(size) : 0 }
        guard jobStatus == "processing", let steps = job?.progress?.steps, !steps.isEmpty else { return nil }
        let done = steps.filter { $0.status == "done" || $0.status == "skipped" }.count
        let running = steps.first { $0.status == "running" }
        return (Double(done) + (running?.percent ?? 0) / 100) / Double(steps.count)
    }
}

struct AIInfo: Decodable {
    struct Model: Decodable { var id: String; var label: String }
    struct Quota: Decodable {
        struct Count: Decodable { var used: Int; var limit: Int }
        var reports: Count
        var asks: Count
    }
    var available: Bool
    var models: [Model]?
    var defaultModel: String?
    var quota: Quota?
}

struct AuthConfig: Decodable {
    var apple: Bool?
    var googleNative: Bool?
    var googleIosClientId: String?
}
