import Foundation
import Observation

struct VocabularyRemoteOrigin: Sendable {
    let url: URL

    init?(url: URL, allowsLoopback: Bool = false) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { return nil }
        let cos = host.range(of: #"^[a-z0-9][a-z0-9-]*-[0-9]+\.cos\.[a-z0-9-]+\.myqcloud\.com$"#,
                             options: .regularExpression) != nil
        let worker = host.range(of: #"^[a-z0-9][a-z0-9-]*\.[a-z0-9][a-z0-9-]*\.workers\.dev$"#,
                                options: .regularExpression) != nil
        let hosted = parts.scheme == "https" && parts.port == nil && (cos || worker)
        let loopback = allowsLoopback && parts.scheme == "http" && host == "127.0.0.1"
        guard hosted || loopback else { return nil }
        self.url = url
    }

    static var configured: Self? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let position = arguments.firstIndex(of: "-mola-vocab-test-origin"),
           arguments.indices.contains(position + 1), AppServices.uiTestSession != nil,
           let url = URL(string: arguments[position + 1]) {
            return Self(url: url, allowsLoopback: true)
        }
        if AppServices.uiTestSession != nil { return nil }
        #endif
        let mediaHost = Bundle.main.object(forInfoDictionaryKey: "MolaVocabularyMediaHost") as? String
        let cosHost = Bundle.main.object(forInfoDictionaryKey: "MolaVocabularyCOSHost") as? String
        let configuredHost = mediaHost.flatMap { $0.isEmpty ? nil : $0 } ?? cosHost
        guard let host = configuredHost,
              !host.isEmpty, let url = URL(string: "https://\(host)"), url.host == host else { return nil }
        return Self(url: url)
    }

    func accepts(_ target: URL?, version: String, object: String) -> Bool {
        guard let target, let parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return false }
        return parts.host == url.host && parts.scheme == url.scheme && parts.port == url.port &&
            parts.user == nil && parts.password == nil && parts.fragment == nil &&
            parts.percentEncodedPath == "/vocab/\(version)/\(object)"
    }
}

private struct VocabularyLinkRequest: Encodable, Sendable {
    let version: String
    let objects: [String]
}

private struct VocabularyLinkResponse: Decodable, Sendable {
    let version: String
    let links: [String: URL]
}

@MainActor
@Observable
final class VocabularyRemoteDownloads {
    struct BookStatus {
        let remainingBytes: Int
        let progress: Double
        let isReady: Bool
        let canRemove: Bool
        let isDownloading: Bool
    }

    static let current: VocabularyRemoteDownloads? = {
        let uiTestSession = AppServices.uiTestSession
        guard let origin = VocabularyRemoteOrigin.configured,
              let index = try? VocabularyRemoteIndex.bundled(pilot: uiTestSession != nil),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = uiTestSession.map { "MolaVocabulary-UITests/\($0.uuidString)" } ?? "MolaVocabulary"
        let files = VocabularyRemoteFiles(cache: caches.appending(path: folder), offline: support.appending(path: folder))
        let identifier = "com.yasimola.vocab.\(index.version)\(uiTestSession.map { ".\($0)" } ?? "")"
        return VocabularyRemoteDownloads(index: index, origin: origin, files: files, identifier: identifier)
    }()

    let index: VocabularyRemoteIndex
    private let origin: VocabularyRemoteOrigin
    private let files: VocabularyRemoteFiles
    private let identifier: String
    private var selected: Set<String>
    private(set) var runningBook: String?
    private(set) var issue: String?
    private(set) var isRestoring = true
    private var bytesReceived: [String: Int] = [:]
    private var filesRevision = 0

    @ObservationIgnored private let foreground: URLSession
    @ObservationIgnored private var requests: [String: Task<Data, Error>] = [:]
    @ObservationIgnored private var signing: Task<Void, Never>?
    @ObservationIgnored private var packTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var restoreStarted = false
    @ObservationIgnored private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var job = UUID()

    @ObservationIgnored private lazy var background: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.httpShouldSetCookies = false
        let delegate = VocabularyPackDelegate(index: index, origin: origin, files: files,
            progress: { [weak self] id, task, bytes in self?.received(id, task: task, bytes: bytes) },
            completion: { [weak self] id, task, stage, issue in self?.finished(id, task: task, stage: stage, issue: issue) },
            backgroundFinished: { [weak self] in self?.deliverBackgroundCompletion() }
        )
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()

    init(index: VocabularyRemoteIndex, origin: VocabularyRemoteOrigin, files: VocabularyRemoteFiles, identifier: String) {
        self.index = index
        self.origin = origin
        self.files = files
        self.identifier = identifier
        let saved = UserDefaults.standard.stringArray(forKey: "\(identifier).books") ?? []
        let selectedBooks = Set(saved).intersection(index.books.keys)
        selected = selectedBooks
        if let savedJob = UserDefaults.standard.string(forKey: "\(identifier).running"), selectedBooks.contains(savedJob) {
            runningBook = savedJob
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        foreground = URLSession(configuration: config)
    }

    func handles(_ clip: VocabularyAudioClip, contentVersion: String) -> Bool {
        index.contentVersion == contentVersion && index.clips[clip.fileName] != nil
    }

    func data(for filename: String, using workspace: ManagedWorkspace?) async throws -> Data {
        guard let clip = index.clips[filename], let pack = index.packs[clip.packID] else {
            throw VocabularyRemoteIssue.invalidIndex
        }
        let hadPack = files.hasPack(pack)
        let local = try files.localAudio(clip, in: pack)
        if hadPack && !files.hasPack(pack) { filesRevision += 1 }
        if let local { return local }
        if let existing = requests[filename] { return try await existing.value }

        let object = VocabularyRemoteIndex.clipObject(filename)
        let request = Task { [self] in
            let links = try await signedLinks([object], using: workspace)
            guard let url = links[object] else { throw VocabularyRemoteIssue.invalidLink }
            let (temporary, response) = try await foreground.download(from: url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  origin.accepts(http.url, version: index.version, object: object) else {
                throw VocabularyRemoteIssue.unavailable
            }
            return try files.cacheAudio(at: temporary, artifact: clip.artifact)
        }
        requests[filename] = request
        defer { requests.removeValue(forKey: filename) }
        return try await request.value
    }

    func status(for book: String) -> BookStatus? {
        guard let ids = index.books[book] else { return nil }
        _ = filesRevision
        var remaining = 0
        var total = 0
        var received = 0
        for id in ids {
            guard let pack = index.packs[id] else { continue }
            total += pack.bytes
            if files.hasPack(pack) { received += pack.bytes }
            else {
                remaining += pack.bytes
                received += min(pack.bytes, bytesReceived[id] ?? 0)
            }
        }
        return BookStatus(remainingBytes: remaining, progress: Double(received) / Double(max(total, 1)),
                          isReady: remaining == 0, canRemove: selected.contains(book),
                          isDownloading: runningBook == book)
    }

    func restore() async {
        guard !restoreStarted else { return }
        restoreStarted = true
        let tasks = await background.allTasks
        let wanted = Set(runningBook.flatMap { index.books[$0] } ?? [])
        for case let task as URLSessionDownloadTask in tasks {
            guard let id = packID(task, index: index, origin: origin), wanted.contains(id),
                  let pack = index.packs[id], !files.hasPack(pack),
                  task.state == .running || task.state == .suspended else {
                task.cancel()
                continue
            }
            packTasks[id] = task
            if task.state == .suspended { task.resume() }
        }
        isRestoring = false
        finishIfIdle()
    }

    func download(_ book: String, using workspace: ManagedWorkspace?) {
        guard !isRestoring, runningBook == nil, let ids = index.books[book] else { return }
        issue = nil
        let missing = ids.filter { id in index.packs[id].map { !files.hasPack($0) } ?? false }
        let sizes = missing.compactMap { index.packs[$0]?.bytes }
        let required = sizes.reduce(0, +) + (sizes.max() ?? 0)
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if let available = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage, available < Int64(required) {
            issue = VocabularyRemoteIssue.diskSpace.localizedDescription
            return
        }
        selected.insert(book)
        saveState()
        guard !missing.isEmpty else { return }
        runningBook = book
        saveState()
        let requestedJob = job
        signing = Task { [weak self] in
            guard let self else { return }
            do {
                let objects = missing.map(VocabularyRemoteIndex.packObject)
                let links = try await signedLinks(objects, using: workspace)
                guard job == requestedJob, !Task.isCancelled else { return }
                for (id, object) in zip(missing, objects) {
                    guard let url = links[object] else { continue }
                    let task = background.downloadTask(with: url)
                    packTasks[id] = task
                    task.resume()
                }
                signing = nil
                finishIfIdle()
            } catch {
                guard job == requestedJob, !Task.isCancelled else { return }
                issue = VocabularyRemoteIssue.message(for: error)
                signing = nil
                finishIfIdle()
            }
        }
    }

    func pause(_ book: String) {
        guard runningBook == book else { return }
        job = UUID()
        signing?.cancel()
        signing = nil
        for task in packTasks.values { task.cancel() }
        packTasks.removeAll()
        bytesReceived.removeAll()
        runningBook = nil
        saveState()
    }

    func remove(_ book: String) {
        guard selected.contains(book), let ids = index.books[book] else { return }
        pause(book)
        let otherPacks = Set(selected.subtracting([book]).flatMap { index.books[$0] ?? [] })
        do {
            for id in ids where !otherPacks.contains(id) {
                if let pack = index.packs[id] { try files.removePack(pack) }
            }
            selected.remove(book)
            issue = nil
            saveState()
        } catch {
            issue = "暂时无法删除离线音频，请重试。"
        }
        filesRevision += 1
    }

    func receiveBackgroundEvents(identifier: String, completion: @escaping () -> Void) -> Bool {
        guard self.identifier == identifier else { return false }
        backgroundCompletion = completion
        _ = background
        return true
    }

    private func signedLinks(_ objects: [String], using workspace: ManagedWorkspace?) async throws -> [String: URL] {
        let path = "/v1/vocabulary/media-links"
        let body = VocabularyLinkRequest(version: index.version, objects: objects)
        let response: VocabularyLinkResponse
        if let signer = VocabularySignerAccess.configured {
            guard let code = try signer.accessCode() else { throw VocabularyRemoteIssue.accessRequired }
            do {
                let data = try await signer.transport.send(path, method: .post, payload: JSONEncoder().encode(body), token: code)
                response = try JSONDecoder().decode(VocabularyLinkResponse.self, from: data)
            } catch let error as ManagedError where error.status == 401 || error.status == 403 {
                throw VocabularyRemoteIssue.accessRequired
            }
        } else {
            guard let client = workspace?.accountClient else { throw VocabularyRemoteIssue.signInRequired }
            response = try await client.request(path, method: .post, body: body)
        }
        guard response.version == index.version, Set(response.links.keys) == Set(objects),
              response.links.allSatisfy({ origin.accepts($0.value, version: index.version, object: $0.key) }) else {
            throw VocabularyRemoteIssue.invalidLink
        }
        return response.links
    }

    private func received(_ id: String, task: Int, bytes: Int) {
        guard packTasks[id]?.taskIdentifier == task else { return }
        bytesReceived[id] = bytes
    }

    private func finished(_ id: String, task: Int, stage: URL?, issue: String?) {
        defer { if let stage { try? FileManager.default.removeItem(at: stage) } }
        guard let book = runningBook, index.books[book]?.contains(id) == true,
              packTasks[id]?.taskIdentifier == task || (isRestoring && packTasks[id] == nil) else { return }
        packTasks.removeValue(forKey: id)
        bytesReceived.removeValue(forKey: id)
        if let stage, let pack = index.packs[id] {
            do {
                try files.installPack(staged: stage, artifact: pack)
                filesRevision += 1
            } catch {
                self.issue = VocabularyRemoteIssue.message(for: error)
            }
        } else {
            self.issue = issue ?? VocabularyRemoteIssue.unavailable.localizedDescription
        }
        finishIfIdle()
    }

    private func finishIfIdle() {
        if runningBook != nil, signing == nil, packTasks.isEmpty, !isRestoring {
            runningBook = nil
            saveState()
        }
    }

    private func saveState() {
        UserDefaults.standard.set(Array(selected).sorted(), forKey: "\(identifier).books")
        UserDefaults.standard.set(runningBook, forKey: "\(identifier).running")
    }

    private func deliverBackgroundCompletion() {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        completion?()
    }
}

private func packID(_ task: URLSessionTask, index: VocabularyRemoteIndex, origin: VocabularyRemoteOrigin) -> String? {
    guard let url = task.originalRequest?.url, url.pathExtension == "zip" else { return nil }
    let id = url.deletingPathExtension().lastPathComponent
    guard index.packs[id] != nil,
          origin.accepts(url, version: index.version, object: VocabularyRemoteIndex.packObject(id)) else { return nil }
    return id
}

private final class VocabularyPackDelegate: NSObject, URLSessionDownloadDelegate {
    private let index: VocabularyRemoteIndex
    private let origin: VocabularyRemoteOrigin
    private let files: VocabularyRemoteFiles
    private let progress: @MainActor @Sendable (String, Int, Int) -> Void
    private let completion: @MainActor @Sendable (String, Int, URL?, String?) -> Void
    private let backgroundFinished: @MainActor @Sendable () -> Void

    init(index: VocabularyRemoteIndex, origin: VocabularyRemoteOrigin, files: VocabularyRemoteFiles,
         progress: @escaping @MainActor @Sendable (String, Int, Int) -> Void,
         completion: @escaping @MainActor @Sendable (String, Int, URL?, String?) -> Void,
         backgroundFinished: @escaping @MainActor @Sendable () -> Void) {
        self.index = index
        self.origin = origin
        self.files = files
        self.progress = progress
        self.completion = completion
        self.backgroundFinished = backgroundFinished
    }

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = packID(task, index: index, origin: origin) else { return }
        let taskID = task.taskIdentifier
        DispatchQueue.main.async { self.progress(id, taskID, Int(clamping: totalBytesWritten)) }
    }

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = packID(task, index: index, origin: origin), let pack = index.packs[id] else { return }
        let taskID = task.taskIdentifier
        do {
            guard let response = task.response as? HTTPURLResponse, [200, 206].contains(response.statusCode),
                  origin.accepts(response.url, version: index.version, object: VocabularyRemoteIndex.packObject(id)) else {
                throw VocabularyRemoteIssue.unavailable
            }
            let stage = try files.stagePack(at: location, artifact: pack)
            DispatchQueue.main.async { self.completion(id, taskID, stage, nil) }
        } catch {
            let message = VocabularyRemoteIssue.message(for: error)
            DispatchQueue.main.async { self.completion(id, taskID, nil, message) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = packID(task, index: index, origin: origin) else { return }
        let taskID = task.taskIdentifier
        let message = VocabularyRemoteIssue.message(for: error)
        DispatchQueue.main.async { self.completion(id, taskID, nil, message) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { self.backgroundFinished() }
    }
}
