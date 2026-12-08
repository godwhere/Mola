import Foundation
import Testing
@testable import Mola

@MainActor
struct StudyStorageTests {
    @Test func usesSameProfileAndActivityOnReopen() throws {
        let place = try TestStorage()
        defer { place.remove() }
        let store = try place.open()
        let id = store.state.profile.id
        let attempt = StudyActivity(kind: .listening, title: "复盘", detail: "一题")
        try store.update {
            $0.profile.dailyMinutes = 20
            $0.profile.isConfigured = true
            $0.activity.append(attempt)
        }

        let reopened = try place.open()
        #expect(reopened.state.profile.id == id)
        #expect(reopened.state.profile.dailyMinutes == 20)
        #expect(reopened.state.activity.map(\.id) == [attempt.id])
    }

    @Test func failedCommitRollsBackMediaAndLeavesSavedProfileUnchanged() throws {
        let place = try TestStorage()
        defer { place.remove() }
        let memory = MemoryStudyRepository()
        let store = try StudyStore(repository: memory, files: place.files)
        let original = store.state.profile.id
        try Data("old".utf8).write(to: store.mediaDirectory.appending(path: "old.m4a"))
        let stage = try place.files.makeEmptyMediaStaging()
        try Data("new".utf8).write(to: stage.appending(path: "new.m4a"))
        memory.rejectSave = true

        #expect(throws: TestFailure.write) { try store.restore(StudyState(), stagedMediaAt: stage) }

        #expect(store.state.profile.id == original)
        #expect(store.replacementCount == 0)
        #expect(store.revisionCount == 0)
        #expect(place.mediaNames() == ["old.m4a"])
        #expect(!FileManager.default.fileExists(atPath: stage.path))
    }

    @Test func reopensOldMediaAfterInterruptionBeforeDatabaseCommit() throws {
        let place = try TestStorage()
        defer { place.remove() }
        let store = try place.open()
        let original = store.state.profile.id
        try Data("old".utf8).write(to: store.mediaDirectory.appending(path: "old.m4a"))
        let stage = try place.files.makeEmptyMediaStaging()
        try Data("new".utf8).write(to: stage.appending(path: "new.m4a"))

        try place.files.stageReplacement(with: stage, transactionID: UUID())

        let reopened = try place.open()
        #expect(reopened.state.profile.id == original)
        #expect(place.mediaNames() == ["old.m4a"])
    }

    @Test func keepsNewMediaAfterInterruptionAfterDatabaseCommit() throws {
        let place = try TestStorage()
        defer { place.remove() }
        let store = try place.open()
        try Data("old".utf8).write(to: store.mediaDirectory.appending(path: "old.m4a"))
        let stage = try place.files.makeEmptyMediaStaging()
        try Data("new".utf8).write(to: stage.appending(path: "new.m4a"))
        let transaction = UUID()
        let restored = StudyState()

        try place.files.stageReplacement(with: stage, transactionID: transaction)
        let repository = try place.repository()
        try repository.save(restored, mediaTransactionID: transaction)

        let reopened = try place.open()
        #expect(reopened.state.profile.id == restored.profile.id)
        #expect(place.mediaNames() == ["new.m4a"])
    }

    @Test func clearingDataKeepsRebuildableCacheAndRemovesPrivateMedia() throws {
        let place = try TestStorage()
        defer { place.remove() }
        let store = try place.open()
        let originalID = store.state.profile.id
        try Data("private".utf8).write(to: store.mediaDirectory.appending(path: "private.m4a"))
        try Data("cache".utf8).write(to: store.cacheDirectory.appending(path: "waveform.data"))

        try store.reset()

        let reopened = try place.open()
        #expect(reopened.state.profile.id != originalID)
        #expect(!reopened.state.profile.isConfigured)
        #expect(place.mediaNames().isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.cacheDirectory.appending(path: "waveform.data").path))
    }

    @Test func scheduleChangeTakesEffectAtPriorTimeZoneMidnight() throws {
        var profile = StudyProfile()
        let original = profile.schedule
        let boundary = try #require(original.calendar.dateInterval(of: .day, for: .now)?.end)
        let changed = StudySchedule(timeZoneID: "Asia/Shanghai", days: [2, 4, 6])

        profile.changeSchedule(to: changed, at: boundary.addingTimeInterval(-120))
        #expect(profile.schedule(at: boundary.addingTimeInterval(-1)) == original)
        #expect(profile.schedule(at: boundary) == changed)
    }
}

@MainActor
private struct TestStorage {
    let root = FileManager.default.temporaryDirectory.appending(path: "Mola Storage Test-\(UUID())", directoryHint: .isDirectory)
    let files: StudyMediaFiles

    init() throws {
        files = try StudyMediaFiles(root: root, cacheDirectory: root.appending(path: "cache"))
    }

    func open() throws -> StudyStore {
        try StudyStore(repository: repository(), files: files)
    }

    func repository() throws -> SwiftDataStudyRepository {
        try SwiftDataStudyRepository(url: root.appending(path: "Personal.store"))
    }

    func mediaNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: files.mediaDirectory.path))?.sorted() ?? []
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private enum TestFailure: Error { case write }

@MainActor
private final class MemoryStudyRepository: StudyRepository {
    var rejectSave = false
    private var storage = StoredStudy(state: StudyState())

    func load() -> StoredStudy { storage }

    func save(_ state: StudyState, mediaTransactionID: UUID?) throws {
        if rejectSave { throw TestFailure.write }
        storage = StoredStudy(state: state, mediaTransactionID: mediaTransactionID ?? storage.mediaTransactionID)
    }
}
