import Foundation

@MainActor
enum AppServices {
    nonisolated static var uiTestSession: UUID? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let flag = args.firstIndex(of: "-mola-ui-test-session"), args.indices.contains(flag + 1) {
            return UUID(uuidString: args[flag + 1])
        }
        #endif
        return nil
    }

    static func makeStudyStore() throws -> StudyStore {
        try openStudyStore()
    }

    static func makeManagedStudyStore(accountID: UUID, origin: URL) throws -> StudyStore {
        let service = ManagedDigest.recordID([origin.absoluteString])
        return try openStudyStore(managedAccountID: accountID, service: service)
    }

    static func removeManagedStudyStore(accountID: UUID, origin: URL) throws {
        let service = ManagedDigest.recordID([origin.absoluteString])
        let (root, cache) = try studyLocations(managedAccountID: accountID, service: service)
        try StudyStore.removeManagedFiles(root: root, cache: cache, accountID: accountID)
    }

    private static func openStudyStore(managedAccountID: UUID? = nil, service: UUID? = nil) throws -> StudyStore {
        let (root, cache) = try studyLocations(managedAccountID: managedAccountID, service: service)
        let files = try StudyMediaFiles(root: root, cacheDirectory: cache)
        let repository = try SwiftDataStudyRepository(url: root.appending(path: "Personal.store"))

        return try StudyStore(repository: repository, files: files, managedAccountID: managedAccountID) {
            try SpeakingWorkRegistry.shared.quiesceForDataReplacement()
        }
    }

    private static func studyLocations(managedAccountID: UUID?, service: UUID?) throws -> (URL, URL) {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)

        var folder = "YasiMola"
        if let session = uiTestSession {
            folder = "YasiMola-UITests/\(session.uuidString)"
        }
        if let accountID = managedAccountID, let service {
            folder += "/Managed/\(service.uuidString)/\(accountID.uuidString)"
        }
        let root = support.appending(path: folder, directoryHint: .isDirectory)
        let cache = caches.appending(path: folder, directoryHint: .isDirectory)
        return (root, cache)
    }
}
