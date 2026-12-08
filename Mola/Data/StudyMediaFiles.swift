import Foundation

@MainActor
final class StudyMediaFiles: StudyFileRepository {
    private struct Replacement: Codable {
        let id: UUID
        let stage: String
    }

    let mediaDirectory: URL
    let cacheDirectory: URL

    private let fm: FileManager
    private let root: URL
    private let journal: URL
    private let scratchNames = ["ResourceImports", "SpeakingRecovery", "ArticleRecovery"]

    init(root: URL, cacheDirectory: URL, fileManager: FileManager = .default) throws {
        self.root = root.standardizedFileURL
        self.cacheDirectory = cacheDirectory
        fm = fileManager
        mediaDirectory = self.root.appending(path: "Media", directoryHint: .isDirectory)
        journal = self.root.appending(path: "MediaTransaction.json")
        try fm.createDirectory(at: self.root, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func makeEmptyMediaStaging() throws -> URL {
        let url = root.appending(path: "MediaStaged-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    func stageReplacement(with staged: URL, transactionID: UUID) throws {
        let stage = staged.standardizedFileURL
        let values = try stage.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard !exists(journal), stage.deletingLastPathComponent().path == root.path,
              isStagingName(stage.lastPathComponent), values.isDirectory == true,
              values.isSymbolicLink == false, exists(mediaDirectory) else {
            throw StudyStorageError.invalidMediaStaging
        }

        let replacement = Replacement(id: transactionID, stage: stage.lastPathComponent)
        let data = try JSONEncoder().encode(replacement)
        try data.write(to: journal, options: [.atomic, .completeFileProtection])
        try fm.moveItem(at: mediaDirectory, to: previousMedia(for: replacement))
        try fm.moveItem(at: stage, to: mediaDirectory)
    }

    func recover(mediaTransactionID: UUID?) throws {
        guard exists(journal) else {
            try fm.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
            return
        }

        let replacement = try JSONDecoder().decode(Replacement.self, from: Data(contentsOf: journal))
        guard isStagingName(replacement.stage) else { throw StudyStorageError.invalidMediaStaging }
        let stage = root.appending(path: replacement.stage, directoryHint: .isDirectory)
        let previous = previousMedia(for: replacement)
        if mediaTransactionID == replacement.id {
            guard exists(mediaDirectory) else { throw StudyStorageError.missingMediaDuringRecovery }
            try removeIfPresent(previous)
            for name in scratchNames {
                try removeIfPresent(root.appending(path: name, directoryHint: .isDirectory))
            }
        } else {
            if exists(previous) {
                try removeIfPresent(mediaDirectory)
                try fm.moveItem(at: previous, to: mediaDirectory)
            }
            guard exists(mediaDirectory) else { throw StudyStorageError.missingMediaDuringRecovery }
        }

        try removeIfPresent(stage)
        try fm.removeItem(at: journal)
    }

    private func isStagingName(_ name: String) -> Bool {
        let prefix = "MediaStaged-"
        guard name.hasPrefix(prefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private func previousMedia(for replacement: Replacement) -> URL {
        root.appending(path: "MediaPrevious-\(replacement.id)", directoryHint: .isDirectory)
    }

    private func exists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    private func removeIfPresent(_ url: URL) throws {
        if exists(url) { try fm.removeItem(at: url) }
    }
}
