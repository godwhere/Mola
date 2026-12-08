import Foundation

struct ManagedAssessmentDraft: Sendable {
    enum Kind: String, Codable, Sendable {
        case writing, speaking

        var title: String { self == .writing ? "作文原稿" : "已保存的口语文字" }
    }

    let kind: Kind
    let attemptID: UUID
    let contentID: String
    let contentVersion: Int
    let revisionID: UUID?
    let prompt: String
    let text: String

    var hash: String {
        var bytes = Data("MOLA-ASSESSMENT-TEXT-1\n".utf8)
        for field in [kind.rawValue, attemptID.uuidString.lowercased(), contentID, String(contentVersion),
                      revisionID?.uuidString.lowercased() ?? "", prompt, text] {
            bytes.append(contentsOf: "\(field.utf8.count):".utf8)
            bytes.append(contentsOf: field.utf8)
        }
        return ManagedDigest.hex(bytes)
    }

    init(writing: WritingAttempt) {
        kind = .writing
        attemptID = writing.id
        contentID = writing.task.id
        contentVersion = writing.task.version
        revisionID = writing.isRevision ? writing.id : nil
        prompt = [writing.task.situation, writing.task.instruction].joined(separator: "\n\n")
        text = writing.input.essay
    }

    init(speaking: SpeakingAttempt, revision: TranscriptRevision) {
        kind = .speaking
        attemptID = speaking.id
        contentID = speaking.cue.id
        contentVersion = speaking.cue.version
        revisionID = revision.id
        prompt = ([speaking.cue.prompt] + speaking.cue.points).joined(separator: "\n")
        text = revision.text
    }
}

struct ManagedAssessmentOptions: Decodable, Sendable {
    let available: Bool
    let hasHistory: Bool?
    let options: [ManagedAssessmentOption]
}

struct ManagedAssessmentOption: Decodable, Sendable {
    struct Retention: Decodable, Sendable {
        let localInputHours: Int
        let recipient: String
    }

    let taskKind: ManagedAssessmentDraft.Kind
    let mode: String
    let recipientID: String
    let recipientName: String
    let purpose: String
    let fields: [String]
    let mediaKinds: [String]
    let retention: Retention
    let policyVersion: Int
    let routingFingerprint: String?
    let rubricVersion: Int
    let promptVersion: Int
    let serviceKind: String
    let units: Int
    let maxTextBytes: Int
    let maxPromptBytes: Int

    func permits(_ draft: ManagedAssessmentDraft) -> Bool {
        taskKind == draft.kind && mode == "textOnly" && fields == ["prompt", "text"] && mediaKinds.isEmpty
            && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.text.utf8.count <= maxTextBytes && draft.prompt.utf8.count <= maxPromptBytes
    }
}

struct ManagedAssessmentJob: Decodable, Identifiable, Sendable {
    struct Reservation: Decodable, Sendable { let serviceKind: String; let units: Int }
    struct Report: Decodable, Sendable {
        struct Note: Decodable, Sendable {
            let dimension: String
            let evidence: String
            let observation: String
            let nextAction: String
        }

        let mode: String
        let notes: [Note]
        let coverage: ManagedValue
        let provenance: ManagedValue
    }

    let jobID: UUID
    let attemptID: UUID
    let inputHash: String
    let taskKind: ManagedAssessmentDraft.Kind
    let policyVersion: Int
    let executionState: String
    let meteringState: String
    let reservation: Reservation
    let createdAt: Date
    let nextReviewAt: Date?
    let resolutionDeadline: Date?
    let errorCode: String?
    let report: Report?

    var id: UUID { jobID }
    var isActive: Bool { ["queued", "dispatching", "running", "outcomeUnknown"].contains(executionState) }

    var stateTitle: String {
        switch executionState {
        case "queued": "等待处理"
        case "dispatching", "running": "正在生成反馈"
        case "succeeded": "已收到反馈"
        case "outcomeUnknown": "等待核对结果"
        case "cancelled": "已取消"
        case "expired": "核对已过期"
        case "failed": "反馈生成失败"
        default: "正在核对状态"
        }
    }

    var meteringTitle: String {
        switch meteringState {
        case "reserved", "held": "已预占 \(reservation.units) 次"
        case "settled": "已使用 \(reservation.units) 次"
        case "released": "已返还 \(reservation.units) 次"
        default: "额度核对中"
        }
    }
}

struct ManagedUsage: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        let sourceKind: String
        let available: Int
        let reserved: Int
        let used: Int

        var title: String { Self.title(for: sourceKind) }

        static func title(for sourceKind: String) -> String {
            switch sourceKind {
            case "subscription": "Plus 周期额度"
            case "purchase": "独立 AI 次数包"
            case "starter": "体验额度"
            case "compensation": "补发额度"
            default: "其他额度"
            }
        }
    }

    struct Entry: Decodable, Identifiable, Sendable {
        let entryID: UUID
        let jobID: UUID?
        let kind: String
        let units: Int
        let createdAt: Date
        let sourceKind: String?
        let transactionSuffix: String?
        var id: UUID { entryID }

        var source: String? {
            guard let sourceKind else { return nil }
            let title = Source.title(for: sourceKind)
            if let transactionSuffix { return "\(title) · 交易尾号 \(transactionSuffix)" }
            return title
        }

        var title: String {
            switch kind {
            case "grant": "发放"
            case "reserve": "预占"
            case "consume", "settle": "结算"
            case "release": "返还"
            case "revoke": "撤回"
            case "restore": "撤销退款并恢复"
            case "periodBoundary": "订阅周期变化"
            case "expire": "到期"
            default: "额度变更"
            }
        }
    }

    let available: Int
    let reserved: Int
    let used: Int
    let nextRefreshAt: Date?
    let sources: [Source]
    let entries: [Entry]
    let nextEntryID: UUID?
}
