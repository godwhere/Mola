import Foundation

@MainActor
enum ManagedMedia {
    struct Attachment: Identifiable, Sendable {
        enum Source: Equatable, Sendable {
            case recording(UUID)
            case articleRecording(UUID)
            case resource(UUID, part: String, filename: String)
        }

        let id: UUID
        let source: Source
        let label: String
        let relativePath: String
        let contentType: String?
        let byteCount: Int64?
        let sha256: String

        var recordKey: ManagedRecordKey {
            switch source {
            case let .recording(id), let .articleRecording(id): ManagedRecordKey(type: "attempt", id: id)
            case let .resource(id, _, _): ManagedRecordKey(type: "resource", id: id)
            }
        }

        var maximumBytes: Int64 {
            if ["text/plain", "application/json"].contains(contentType) { return 2 * 1_024 * 1_024 }
            return 32 * 1_024 * 1_024
        }

        var downloadedFile: ManagedDownloadedMedia { ManagedDownloadedMedia(relativePath: relativePath, sha256: sha256) }

        func matchesOriginal(_ other: Attachment) -> Bool {
            id == other.id && source == other.source && relativePath == other.relativePath &&
                contentType == other.contentType && byteCount == other.byteCount && sha256 == other.sha256
        }
    }

    private struct Upload: Encodable, Sendable {
        let mediaID: UUID
        var attemptID: UUID?
        var resourceID: UUID?
        var resourcePart: String?
        var filename: String?
        let contentType: String
        let byteCount: Int64
        let sha256: String
    }

    private struct Metadata: Decodable, Sendable {
        let mediaID: UUID
        let attemptID: UUID?
        let resourceID: UUID?
        let resourcePart: String?
        let filename: String?
        let contentType: String
        let byteCount: Int64
        let sha256: String
        let status: String
        let uploadPath: String?
    }

    private struct DownloadTicket: Decodable, Sendable { let downloadPath: String }
    private struct DeletionReceipt: Decodable, Sendable {
        let mediaID: UUID
        let status: String
    }

    static func recording(_ attempt: SpeakingAttempt) -> Attachment {
        Attachment(id: ManagedDigest.recordID(["recording-media", attempt.id.uuidString]),
                   source: .recording(attempt.id), label: attempt.cue.title, relativePath: attempt.relativeAudioPath,
                   contentType: "audio/mp4", byteCount: nil, sha256: attempt.sha256)
    }

    static func articleRecording(_ recording: ArticleRecording) -> Attachment {
        Attachment(id: ManagedDigest.recordID(["article-recording-media", recording.id.uuidString]),
                   source: .articleRecording(recording.id), label: recording.article.title,
                   relativePath: recording.relativeAudioPath, contentType: "audio/mp4", byteCount: nil,
                   sha256: recording.sha256)
    }

    static func attachments(in state: StudyState, selection: ManagedSyncSelection) -> [Attachment] {
        var assets: [Attachment] = []
        if selection.recordings, selection.records {
            assets += state.speaking.attempts.map(recording)
            assets += state.articles.recordings.map(articleRecording)
        }
        if selection.privateResources {
            let contentTypes = ["m4a": "audio/mp4", "mp3": "audio/mpeg", "wav": "audio/wav",
                                "txt": "text/plain", "json": "application/json"]
            for resource in state.resources.items {
                let originals = [("original", resource.original), ("transcript", resource.transcriptOriginal)]
                for (part, original) in originals {
                    guard let original, original.hasValidIdentity else { continue }
                    let ext = (original.filename as NSString).pathExtension
                    assets.append(Attachment(
                        id: ManagedDigest.recordID(["resource-media", resource.id.uuidString, part]),
                        source: .resource(resource.id, part: part, filename: original.filename),
                        label: part == "original" ? resource.title : "\(resource.title) · 稿件",
                        relativePath: original.mediaPath(resourceID: resource.id), contentType: contentTypes[ext],
                        byteCount: original.byteCount, sha256: original.sha256))
                }
            }
        }
        return assets
    }

    static func localExists(_ asset: Attachment, in store: StudyStore) -> Bool {
        (try? ResourceFiles.safeFile(in: store.mediaDirectory, relativePath: asset.relativePath)) != nil
    }

    static func uploadSelected(_ asset: Attachment, selection: ManagedSyncSelection?) -> Bool {
        guard let selection else { return false }
        switch asset.source {
        case .recording, .articleRecording: return selection.records && selection.recordings
        case .resource: return selection.privateResources
        }
    }

    static func cloudReady(_ asset: Attachment, in store: StudyStore) -> Bool {
        guard let archive = store.state.managedSync, archive.confirmedDeletedMediaIDs?.contains(asset.id) != true,
              let meta = archive.baseline[ManagedRecordKey(type: "mediaAsset", id: asset.id)] else {
            return false
        }
        return !meta.isDeleted && meta.payload?["status"]?.text == "ready" && meta.payload?["sha256"]?.text == asset.sha256
    }

    static func cloudDeleted(_ asset: Attachment, in store: StudyStore) -> Bool {
        let archive = store.state.managedSync
        return archive?.confirmedDeletedMediaIDs?.contains(asset.id) == true ||
            archive?.baseline[ManagedRecordKey(type: "mediaAsset", id: asset.id)]?.isDeleted == true
    }

    static func copyLocal(_ asset: Attachment, from source: URL, to destination: URL) throws {
        if (try? ResourceFiles.safeFile(in: destination, relativePath: asset.relativePath)) != nil { return }
        let data = try exportBytes(asset, in: source)
        try write(data, asset: asset, in: destination)
    }

    static func isFileUploadIssue(_ error: Error) -> Bool {
        if let failure = error as? ResourceFailure, case .integrity = failure { return true }
        let status = (error as? ManagedError)?.status
        return status == 413 || status == 422
    }

    static func upload(_ asset: Attachment, client: ManagedClient, store: StudyStore) async throws {
        guard let binding = client.binding, let contentType = asset.contentType,
              let state = store.state.managedSync, state.enabled, state.accountID == binding.accountID,
              state.baseline[asset.recordKey]?.isDeleted == false else { throw ManagedError.changed }
        let data = try exportBytes(asset, in: store.mediaDirectory)
        var request = Upload(mediaID: asset.id, contentType: contentType, byteCount: Int64(data.count), sha256: asset.sha256)
        switch asset.source {
        case let .recording(id), let .articleRecording(id):
            guard state.selection.records, state.selection.recordings else { throw ManagedError.changed }
            request.attemptID = id
        case let .resource(id, part, filename):
            guard state.selection.privateResources else { throw ManagedError.changed }
            request.resourceID = id
            request.resourcePart = part
            request.filename = filename
        }
        let permission: Metadata = try await client.request("/v1/media/uploads", method: .post, body: request)
        try verify(permission, asset: asset, size: Int64(data.count))
        if permission.status != "ready" {
            guard let path = permission.uploadPath, path.hasPrefix("/v1/media/object-upload/") else {
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            // A retry may be resuming an upload whose body arrived before the connection closed.
            if permission.status == "uploadPending" {
                _ = try await client.transport.send(path, method: .put, payload: data, headers: ["Content-Type": contentType])
            }
            let completed: Metadata = try await client.request(route(asset) + "/complete", method: .post)
            try verify(completed, asset: asset, size: Int64(data.count))
            guard completed.status == "ready" else { throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE") }
        }
    }

    static func download(_ asset: Attachment, client: ManagedClient, store: StudyStore) async throws {
        guard let binding = client.binding, store.managedAccountID == binding.accountID else { throw ManagedError.changed }
        let generation = store.mediaDownloadGeneration
        let revision = store.replacementCount
        guard cloudReady(asset, in: store) else { throw ManagedError(status: nil, code: "MEDIA_NOT_READY") }
        do {
            let meta: Metadata = try await client.request(route(asset))
            try verify(meta, asset: asset, size: asset.byteCount)
            guard meta.status == "ready", meta.byteCount > 0, meta.byteCount <= asset.maximumBytes else {
                throw ManagedError(status: nil, code: "MEDIA_NOT_READY")
            }
            let ticket: DownloadTicket = try await client.request(route(asset) + "/download")
            guard ticket.downloadPath.hasPrefix("/v1/media/object-download/") else {
                throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
            }
            let data = try await client.transport.send(ticket.downloadPath, method: .get)
            guard data.count == meta.byteCount, ManagedDigest.hex(data) == asset.sha256 else { throw ResourceFailure.integrity }
            // A ticket can finish delivering bytes while a peer deletes the original.
            let current: Metadata = try await client.request(route(asset))
            try verify(current, asset: asset, size: meta.byteCount)
            try Task.checkCancellation()
            let assets = attachments(in: store.state, selection: ManagedSyncSelection(recordings: true, privateResources: true))
            guard generation == store.mediaDownloadGeneration, revision == store.replacementCount,
                  assets.contains(where: asset.matchesOriginal) else { throw ManagedError.changed }
            guard current.status == "ready", cloudReady(asset, in: store) else {
                throw ManagedError(status: nil, code: "MEDIA_NOT_READY")
            }
            if !localExists(asset, in: store) {
                try store.applyManagedChanges { state in
                    var files = state.managedSync?.downloadedMediaFiles ?? [:]
                    files[asset.id] = asset.downloadedFile
                    state.managedSync?.downloadedMediaFiles = files
                    state.managedSync?.downloadedMediaIDs?.remove(asset.id)
                }
                // The cache is tracked even if the process stops between the rename and the next save.
                try write(data, asset: asset, in: store.mediaDirectory)
            } else {
                _ = try exportBytes(asset, in: store.mediaDirectory)
            }
            if case let .recording(id) = asset.source, store.state.speaking.recordingOmittedFromBackup.contains(id) {
                try store.applyManagedChanges { $0.speaking.recordingOmittedFromBackup.remove(id) }
            }
            if case let .articleRecording(id) = asset.source, store.state.articles.omittedRecordingIDs.contains(id) {
                try store.applyManagedChanges { $0.articles.omittedRecordingIDs.remove(id) }
            }
        } catch let error as ManagedError where error.status == 410 && error.code == "MEDIA_DELETED" {
            try await client.credentials.check(binding)
            guard revision == store.replacementCount else { throw ManagedError.changed }
            try rememberCloudDeletion(asset, in: store)
            throw error
        }
    }

    static func clearDownloads(in store: StudyStore) throws {
        store.invalidateMediaDownloads()
        let archive = store.state.managedSync
        let legacy = archive?.downloadedMediaIDs ?? []
        var files = archive?.downloadedMediaFiles ?? [:]
        let allMedia = ManagedSyncSelection(recordings: true, privateResources: true)
        for asset in attachments(in: store.state, selection: allMedia) where legacy.contains(asset.id) && files[asset.id] == nil {
            files[asset.id] = asset.downloadedFile
        }
        for file in files.values {
            guard let url = try? ResourceFiles.safeFile(in: store.mediaDirectory, relativePath: file.relativePath) else { continue }
            let size = try ResourceFiles.existingFileSize(url)
            guard size <= 32 * 1_024 * 1_024, ManagedDigest.hex(try Data(contentsOf: url, options: .mappedIfSafe)) == file.sha256 else {
                continue
            }
            try FileManager.default.removeItem(at: url)
        }
        try store.applyManagedChanges { state in
            state.managedSync?.downloadedMediaIDs = nil
            state.managedSync?.downloadedMediaFiles = nil
            state.speaking.recordingOmittedFromBackup = omittedRecordings(state, media: store.mediaDirectory)
            state.articles.omittedRecordingIDs = omittedArticleRecordings(state, media: store.mediaDirectory)
        }
    }

    static func deleteFromCloud(_ asset: Attachment, client: ManagedClient, store: StudyStore) async throws {
        guard let binding = client.binding, store.managedAccountID == binding.accountID else { throw ManagedError.changed }
        let revision = store.replacementCount
        let receipt: DeletionReceipt = try await client.request(route(asset), method: .delete)
        guard revision == store.replacementCount else { throw ManagedError.changed }
        guard receipt.mediaID == asset.id, ["deleting", "deleted"].contains(receipt.status) else {
            throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
        }
        try rememberCloudDeletion(asset, in: store)
    }

    private static func rememberCloudDeletion(_ asset: Attachment, in store: StudyStore) throws {
        guard store.state.managedSync?.confirmedDeletedMediaIDs?.contains(asset.id) != true else { return }
        try store.applyManagedChanges { state in
            var confirmed = state.managedSync?.confirmedDeletedMediaIDs ?? []
            confirmed.insert(asset.id)
            state.managedSync?.confirmedDeletedMediaIDs = confirmed
        }
    }

    static func omittedRecordings(_ state: StudyState, media: URL) -> Set<UUID> {
        Set(state.speaking.attempts.filter {
            (try? ResourceFiles.safeFile(in: media, relativePath: $0.relativeAudioPath)) == nil
        }.map(\.id))
    }

    static func omittedArticleRecordings(_ state: StudyState, media: URL) -> Set<UUID> {
        Set(state.articles.recordings.filter {
            (try? ResourceFiles.safeFile(in: media, relativePath: $0.relativeAudioPath)) == nil
        }.map(\.id))
    }

    private static func route(_ asset: Attachment) -> String {
        "/v1/media/\(asset.id.uuidString.lowercased())"
    }

    private static func verify(_ meta: Metadata, asset: Attachment, size: Int64?) throws {
        guard meta.mediaID == asset.id, meta.contentType == asset.contentType, meta.sha256 == asset.sha256,
              size == nil || meta.byteCount == size else { throw ResourceFailure.integrity }
        switch asset.source {
        case let .recording(id), let .articleRecording(id):
            guard meta.attemptID == id else { throw ResourceFailure.integrity }
        case let .resource(id, part, filename):
            guard meta.resourceID == id, meta.resourcePart == part, meta.filename == filename else { throw ResourceFailure.integrity }
        }
    }

    private static func exportBytes(_ asset: Attachment, in root: URL) throws -> Data {
        let url = try ResourceFiles.safeFile(in: root, relativePath: asset.relativePath)
        let size = try ResourceFiles.existingFileSize(url)
        guard size <= asset.maximumBytes else {
            throw ManagedError(status: 413, code: "MEDIA_TOO_LARGE")
        }
        guard size > 0, asset.byteCount == nil || asset.byteCount == size else { throw ResourceFailure.integrity }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count == size, ManagedDigest.hex(bytes) == asset.sha256 else { throw ResourceFailure.integrity }
        return bytes
    }

    private static func write(_ bytes: Data, asset: Attachment, in root: URL) throws {
        guard ResourceFiles.acceptsMediaPath(asset.relativePath) else { throw ResourceFailure.integrity }
        let names = asset.relativePath.split(separator: "/").map(String.init)
        var current = root
        for segment in names.dropLast() {
            current = current.appending(path: segment, directoryHint: .isDirectory)
            if !FileManager.default.fileExists(atPath: current.path) {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            }
            let values = try current.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else { throw ResourceFailure.integrity }
        }
        guard let filename = names.last else { throw ResourceFailure.integrity }
        try bytes.write(to: current.appending(path: filename), options: [.atomic, .completeFileProtection])
    }
}
