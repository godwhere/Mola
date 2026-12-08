import Foundation

enum ManagedMethod: String, Sendable {
    case get = "GET", post = "POST", put = "PUT", delete = "DELETE"
}

struct ManagedConfiguration: Equatable, Sendable {
    let baseURL: URL
    let developerSignIn: Bool

    init?(baseURL: URL, allowsLoopback: Bool) {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { return nil }
        let local = host == "127.0.0.1" || host == "localhost" || host == "::1"
        guard baseURL.scheme == "https" || (allowsLoopback && local && baseURL.scheme == "http") else { return nil }
        self.baseURL = baseURL
        developerSignIn = local && allowsLoopback
    }

    static var current: ManagedConfiguration? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-mola-server-url"), args.indices.contains(index + 1),
           let url = URL(string: args[index + 1]) {
            return ManagedConfiguration(baseURL: url, allowsLoopback: true)
        }
        if AppServices.uiTestSession != nil { return nil }
        #endif
        guard let value = Bundle.main.object(forInfoDictionaryKey: "MolaManagedServiceURL") as? String,
              let url = URL(string: value), !value.isEmpty else { return nil }
        #if DEBUG
        return ManagedConfiguration(baseURL: url, allowsLoopback: true)
        #else
        return ManagedConfiguration(baseURL: url, allowsLoopback: false)
        #endif
    }
}

struct ManagedCapabilities: Decodable, Sendable {
    let apiVersion: Int
    let environment: String
    let identity: Bool
    let sync: Bool
    let syncWrites: Bool?
    let cloudRecordRemoval: Bool?
    let media: Bool
    let assessment: Bool
    let commerce: Bool
    let packs: Bool
    let appleSignIn: Bool?
    let developerSignIn: Bool?
    let registration: Bool?
}

enum ManagedAuthenticationPurpose: String, Encodable, Sendable { case signIn, reauthenticate, link }

struct ManagedChallengeRequest: Encodable, Sendable {
    let purpose: ManagedAuthenticationPurpose
}

struct ManagedChallenge: Decodable, Sendable {
    let challengeID: UUID
    let nonce: String
    let state: String
    let expiresAt: Date
}

struct ManagedAppleExchange: Encodable, Sendable {
    let challengeID: UUID
    let identityToken: String
    let authorizationCode: String
    let state: String
}

struct ManagedSessionResponse: Decodable, Sendable {
    let accountID: UUID
    let authEpoch: Int
    let sessionID: UUID
    let accessToken: String
    let refreshToken: String
    let accessExpiresAt: Date
    let authenticatedAt: Date
    var archiveStatusTicket: String? = nil
}

struct ManagedArchiveStatus: Decodable, Sendable {
    enum Status: String, Decodable, Sendable { case active, deleting, deleted }

    let status: Status
    let sessionActive: Bool?
    let deletion: ManagedDeletionAcceptance?
}

struct ManagedIdentityStatus: Decodable, Sendable {
    let accountID: UUID
    let archiveStatusTicket: String?
}

struct ManagedAccountBinding: Equatable, Hashable, Sendable {
    let accountID: UUID
    let generation: UUID
}

struct ManagedError: LocalizedError, Sendable {
    let status: Int?
    let code: String
    var requestID: String? = nil
    var retryable = false

    var representsAccountDeletion: Bool {
        status == 410 && ["ACCOUNT_DELETING", "ACCOUNT_DELETED"].contains(code.uppercased())
    }

    var errorDescription: String? {
        switch code.lowercased() {
        case "owner_changed", "owner_mismatch": "档案已切换。请回到原账号后重试。"
        case "auth_required", "reauth_required", "http_401", "session_required", "session_invalid", "refresh_reused": "请重新验证账号。"
        case "local_sign_in_invalid": "联调密钥不匹配。"
        case "registration_paused": "暂缓创建新账号。已有账号仍可登录。"
        case "keychain_unavailable": "设备的安全存储暂不可用，请解锁后重试。"
        case "network": "暂时连不上云服务。已保存的本机内容可继续使用。"
        case "service_unavailable", "database_unavailable", "http_503": "云服务暂不可用，请稍后重试。"
        case "quota_exhausted": "可用 AI 次数不足，可查看额度明细。"
        case "usage_entry_cursor_invalid": "额度明细的位置已失效，请刷新额度。"
        case "consent_required": "请核对当前的发送范围并重新授权。"
        case "input_not_ready": "暂存作品已失效或尚未就绪，请核对后重新提交。"
        case "assessment_in_progress": "已有一项反馈正在处理，请在原作答页查看进度。"
        case "sync_busy": "正在处理同步，请稍后再试。"
        case "sync_upload_disabled": "云端上传暂缓。本机内容仍可保存。"
        case "snapshot_unavailable": "这次云端快照已不可用，请重试。"
        case "snapshot_limit": "云端记录超过单次处理上限。"
        case "cloud_record_not_found": "找不到这项云端记录，可刷新列表。"
        case "cloud_record_cursor_invalid": "列表位置已失效，请刷新云端记录。"
        case "import_already_bound": "此本机档案已有迁移账号。请切回原账号查看。"
        case "import_source_read_only": "此档案已保留为恢复副本。可在云账号档案或新本机档案学习。"
        case "import_empty": "所选范围还没有记录。"
        case "import_record_too_large", "import_too_large": "所选记录超出了单次迁移的大小上限。迁移前的本机档案可继续使用。"
        case "media_too_large": "这份原件超过云端单个文件的大小上限。本机文件可继续使用。"
        case "media_quota_exceeded": "云端剩余空间不足以备份这份原件。本机文件可继续使用。"
        case "media_format_mismatch", "media_content_mismatch", "media_content_type_mismatch",
             "media_resource_metadata_mismatch", "media_resource_part_invalid", "media_attempt_hash_mismatch",
             "media_attempt_type_invalid": "无法核对原件的格式或内容，请检查文件。"
        case "media_not_ready", "media_attempt_missing": "原件仍待同步，稍后再试。"
        case "media_deleted", "media_resource_deleted": "云端原件已删除。"
        case "account_deleting", "account_deleted": "此账号的注销已受理，本机将清理该账号档案。"
        case "conflict", "entity_conflict": "云端与本机有不同版本，请查看冲突。"
        case "unsupported_response", "invalid_url": "服务返回的数据版本暂不可用。"
        case "invalid_apple_credential", "challenge_expired": "本次 Apple 授权已失效，请重新开始。"
        default: "本次请求未能完成。可在原页面重试。"
        }
    }

    static var authRequired: ManagedError { ManagedError(status: 401, code: "AUTH_REQUIRED") }
    static var changed: ManagedError { ManagedError(status: nil, code: "OWNER_CHANGED") }
}
