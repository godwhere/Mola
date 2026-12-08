import Foundation

struct StoredStudy: Sendable {
    var state: StudyState
    var mediaTransactionID: UUID?
}

@MainActor
protocol StudyRepository: AnyObject {
    func load() throws -> StoredStudy
    func save(_ state: StudyState, mediaTransactionID: UUID?) throws
}

@MainActor
protocol StudyFileRepository: AnyObject {
    var mediaDirectory: URL { get }
    var cacheDirectory: URL { get }

    func recover(mediaTransactionID: UUID?) throws
    func makeEmptyMediaStaging() throws -> URL
    func stageReplacement(with staged: URL, transactionID: UUID) throws
}

enum StudyStorageError: LocalizedError {
    case invalidSnapshot
    case invalidMediaStaging
    case missingMediaDuringRecovery
    case recoveryRequired

    var errorDescription: String? {
        switch self {
        case .invalidSnapshot: "学习档案无法读取。原文件已保留。"
        case .invalidMediaStaging: "备份媒体暂存位置无效，请重新选择备份。"
        case .missingMediaDuringRecovery: "学习媒体无法访问。请解锁设备后重试。"
        case .recoveryRequired: "学习数据写入尚未恢复。请重新打开 App 后再试。"
        }
    }
}
