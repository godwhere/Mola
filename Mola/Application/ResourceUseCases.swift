import Foundation

func performResourceIO<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    let task = Task.detached(priority: .userInitiated) { try work() }
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}

@MainActor
enum ResourceUseCases {
    @MainActor struct ProfileSnapshot: Sendable {
        let ownerID: UUID
        let replacementCount: Int

        init(_ store: StudyStore) {
            ownerID = store.state.profile.id
            replacementCount = store.replacementCount
        }

        func validate(against store: StudyStore) throws {
            guard ownerID == store.state.profile.id, replacementCount == store.replacementCount else {
                throw ResourceFailure.profileChanged
            }
        }
    }

    static func confirmImport(
        _ prepared: PreparedResourceFiles,
        title: String,
        source: ResourceSource,
        transcriptSource: ResourceSource?,
        profile: ProfileSnapshot,
        in store: StudyStore
    ) async throws -> PersonalResource {
        try profile.validate(against: store)
        let resource = PersonalResource(
            id: prepared.id, ownerID: profile.ownerID, kind: prepared.kind, title: cleanedTitle(title),
            source: source, transcriptSource: transcriptSource, original: prepared.original,
            transcriptOriginal: prepared.transcriptOriginal, audio: prepared.audio, package: prepared.package, addedAt: .now
        )
        try ResourceFiles.validateMetadata(resource, ownerID: profile.ownerID)
        if let installed = try existingResource(like: resource, items: store.state.resources.items) {
            ResourceFiles.discardPrepared(id: resource.id, mediaDirectory: store.mediaDirectory)
            return installed
        }
        if let pending = try existingResource(like: resource, items: store.state.resources.pendingImports.map(\.resource)),
           pending.id != resource.id {
            let installed = try await finishImport(pending.id, in: store)
            ResourceFiles.discardPrepared(id: resource.id, mediaDirectory: store.mediaDirectory)
            return installed
        }

        if !store.state.resources.pendingImports.contains(where: { $0.id == resource.id }) {
            try store.update { $0.resources.pendingImports.append(PendingResourceImport(resource: resource)) }
        }
        return try await finishImport(resource.id, in: store)
    }

    static func finishImport(_ id: UUID, in store: StudyStore) async throws -> PersonalResource {
        if let installed = store.state.resources.items.first(where: { $0.id == id }) { return installed }
        let profile = ProfileSnapshot(store)
        guard let pending = store.state.resources.pendingImports.first(where: { $0.id == id }) else {
            throw ResourceFailure.profileChanged
        }
        let resource = pending.resource
        let directory = store.mediaDirectory
        try ResourceFiles.validateMetadata(resource, ownerID: profile.ownerID)
        try await performResourceIO { try ResourceFiles.verifyPending(resource, mediaDirectory: directory) }
        try profile.validate(against: store)
        if let installed = store.state.resources.items.first(where: { $0.id == id }) { return installed }
        guard store.state.resources.pendingImports.contains(where: { $0.id == id }) else {
            throw ResourceFailure.profileChanged
        }
        try ResourceFiles.promote(resource, mediaDirectory: directory)
        try store.update { state in
            state.resources.items.append(resource)
            state.resources.pendingImports.removeAll { $0.id == id }
        }
        return resource
    }

    static func discardFailedImport(_ id: UUID, in store: StudyStore) throws {
        guard store.state.resources.pendingImports.contains(where: { $0.id == id }) else { return }
        // Only an explicit discard may remove the surviving copy of a confirmed import.
        try ResourceFiles.removePendingFiles(id: id, mediaDirectory: store.mediaDirectory)
        try store.update { $0.resources.pendingImports.removeAll { $0.id == id } }
    }

    static func addLink(title: String, source: ResourceSource, in store: StudyStore) throws {
        try source.validate(requiresAddress: true)
        if let existing = store.state.resources.items.first(where: { $0.kind == .link && $0.source.url == source.url }) {
            try FavoriteUseCases.save([.resourceLink(existing)], in: store)
            return
        }
        let link = PersonalResource(
            id: UUID(), ownerID: store.state.profile.id, kind: .link, title: cleanedTitle(title), source: source,
            transcriptSource: nil, original: nil, transcriptOriginal: nil, audio: nil, package: nil, addedAt: .now
        )
        try ResourceFiles.validateMetadata(link, ownerID: store.state.profile.id)
        try store.update { $0.resources.items.append(link) }
    }

    static func saveTranscript(
        for resourceID: UUID,
        basedOn parentID: UUID?,
        text: String,
        segments: [ResourceTimeRange],
        in store: StudyStore
    ) throws -> ResourceTranscriptRevision {
        let resources = store.state.resources
        guard let resource = resources.items.first(where: { $0.id == resourceID }),
              resource.ownerID == store.state.profile.id,
              let original = resource.original, let audio = resource.audio else {
            throw ResourceFailure.missingMedia
        }
        let previous = resources.transcripts.last { $0.resourceID == resourceID }
        guard previous?.id == parentID else { throw ResourceFailure.transcriptConflict }
        let previousSegments = Set(previous?.segments.map(\.id) ?? [])
        let validForNewText = previous.map { $0.text != text } == true
            ? segments.filter { !previousSegments.contains($0.id) }
            : segments
        let ordered = validForNewText.sorted { $0.startMs < $1.startMs }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !ordered.isEmpty else {
            throw ResourceFailure.emptyTranscript
        }
        guard text.utf8.count <= ResourceFiles.maxTextBytes else { throw ResourceFailure.tooLarge }
        try ResourceTranscriptRevision.validate(ordered, durationMs: audio.durationMs)
        let revision = ResourceTranscriptRevision(id: UUID(), resourceID: resourceID, parentID: parentID,
                                                  audioSHA256: original.sha256, text: text, segments: ordered, savedAt: .now)
        try store.update { $0.resources.transcripts.append(revision) }
        return revision
    }

    static func createBackup(
        from store: StudyStore,
        includeRecordings: Bool
    ) async throws -> MolaBackupExport {
        let state = store.state
        let media = store.mediaDirectory
        return try await performResourceIO {
            try MolaBackupFile.write(state, includeRecordings: includeRecordings, mediaDirectory: media)
        }
    }

    static func restore(
        _ preview: PreparedBackupRestore,
        savedRevision: Int,
        in store: StudyStore
    ) throws {
        try checkCanReplace(store)
        guard savedRevision == store.revisionCount else { throw ResourceFailure.freshBackupRequired }
        var staged = preview.stagedMedia
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try staged.setResourceValues(values)
        try store.restore(preview.state, stagedMediaAt: staged)
    }

    static func checkCanReplace(_ store: StudyStore) throws {
        guard store.state.resources.pendingImports.isEmpty else { throw ResourceFailure.pendingImport }
        guard store.state.speaking.pendingRecording == nil, store.state.articles.pendingRecording == nil else {
            throw ResourceFailure.pendingRecording
        }
    }

    static func clearCache(in store: StudyStore) throws {
        let cache = store.cacheDirectory.standardizedFileURL
        let media = store.mediaDirectory.standardizedFileURL
        guard cache != media, !media.path.hasPrefix(cache.path + "/"), !cache.path.hasPrefix(media.path + "/")
        else { throw ResourceFailure.integrity }
        let files = FileManager.default
        guard files.fileExists(atPath: cache.path) else { return }
        for url in try files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try files.removeItem(at: url)
        }
    }

    private static func cleanedTitle(_ title: String) -> String {
        String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }

    private static func existingResource(like resource: PersonalResource, items: [PersonalResource]) throws -> PersonalResource? {
        for item in items where item.kind == resource.kind {
            if let package = item.package, let incoming = resource.package,
               package.id == incoming.id, package.version == incoming.version,
               item.original?.sha256 != resource.original?.sha256 {
                throw ResourceFailure.packageConflict
            }
            if item.original?.sha256 == resource.original?.sha256 &&
                item.transcriptOriginal?.sha256 == resource.transcriptOriginal?.sha256 {
                return item
            }
        }
        return nil
    }
}
