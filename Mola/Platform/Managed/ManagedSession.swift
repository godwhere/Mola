import CryptoKit
import Foundation
import Security

actor ManagedSession {
    private struct Refresh: Encodable {
        let refreshToken: String
        let expectedAccountID: UUID
    }

    private struct DeletionIntent: Codable {
        let key: UUID
        let token: String
    }

    private struct ArchiveCredential: Codable {
        var ticket: String?
        var revoked = false
    }

    private struct ArchiveStatusRequest: Encodable, Sendable {
        let ticket: String
        let expectedAccountID: UUID
        let deletionKey: UUID?
    }

    private struct Active {
        let binding: ManagedAccountBinding
        let envelope: ManagedSessionResponse?
    }

    private struct InFlight {
        let id: UUID
        let task: Task<ManagedSessionResponse, Error>
    }

    let transport: ManagedTransport
    private let credentials: ManagedKeychain
    private var active: Active?
    private var pending: InFlight?

    init(transport: ManagedTransport) {
        self.transport = transport
        credentials = ManagedKeychain(origin: transport.configuration.baseURL)
    }

    func connect(_ envelope: ManagedSessionResponse, preserving binding: ManagedAccountBinding? = nil) throws -> ManagedAccountBinding {
        if let binding {
            try check(binding)
            guard envelope.accountID == binding.accountID else { throw ManagedError.changed }
            try install(envelope, under: binding)
            pending?.task.cancel()
            pending = nil
            return binding
        }
        let replacement = ManagedAccountBinding(accountID: envelope.accountID, generation: UUID())
        try install(envelope, under: replacement)
        pending?.task.cancel()
        pending = nil
        return replacement
    }

    func recover() throws -> ManagedAccountBinding? {
        if let active { return active.binding }
        guard let owner = credentials.lastAccount else { return nil }
        let archive = try archiveCredential(owner)
        guard archive?.revoked != true, try credentials.read(owner) != nil || archive?.ticket != nil else { return nil }
        let binding = ManagedAccountBinding(accountID: owner, generation: UUID())
        active = Active(binding: binding, envelope: nil)
        return binding
    }

    func accessToken(for binding: ManagedAccountBinding, rejected: String? = nil) async throws -> String {
        guard let before = active, before.binding == binding else { throw ManagedError.changed }
        if let envelope = before.envelope, envelope.accessExpiresAt.timeIntervalSinceNow > 25, rejected != envelope.accessToken {
            return envelope.accessToken
        }

        let operation: InFlight
        if let pending {
            operation = pending
        } else {
            guard let secret = try credentials.read(binding.accountID) else { throw ManagedError.authRequired }
            operation = InFlight(id: UUID(), task: Task {
                try await refresh(accountID: binding.accountID, secret: secret)
            })
            pending = operation
        }
        do {
            let renewed = try await operation.task.value
            try check(binding)
            if pending?.id == operation.id {
                guard renewed.accountID == binding.accountID else { throw ManagedError.changed }
                try install(renewed, under: binding)
                pending = nil
            }
            guard let current = active, current.binding == binding, let envelope = current.envelope else {
                throw ManagedError.changed
            }
            return envelope.accessToken
        } catch {
            if active?.binding == binding, pending?.id == operation.id {
                pending = nil
                if let failure = error as? ManagedError {
                    if failure.representsAccountDeletion {
                        try noteRemoteDeletion(binding.accountID)
                    } else if failure.status == 401 {
                        try credentials.remove(binding.accountID, keepAccountHint: true)
                        active = Active(binding: binding, envelope: nil)
                    }
                }
            }
            throw error
        }
    }

    func check(_ binding: ManagedAccountBinding) throws {
        guard active?.binding == binding else { throw ManagedError.changed }
    }

    func signOut(_ expected: ManagedAccountBinding) async throws {
        guard let active, active.binding == expected else { throw ManagedError.changed }
        invalidate()
        let refresh = (try? credentials.read(expected.accountID)) ?? active.envelope?.refreshToken
        try credentials.remove(expected.accountID)
        let token = active.envelope?.accessToken
        guard refresh != nil || token != nil else { throw ManagedError.authRequired }
        let payload = try refresh.map { secret in
            try JSONEncoder().encode(Refresh(refreshToken: secret, expectedAccountID: expected.accountID))
        }
        _ = try await transport.send("/v1/auth/logout", method: .post, payload: payload, token: token)
    }

    func forget(_ expected: ManagedAccountBinding) throws {
        try check(expected)
        invalidate()
        try credentials.remove(expected.accountID)
        try credentials.remove(expected.accountID, slot: .deletion)
        try credentials.remove(expected.accountID, slot: .archive)
    }

    func hasPendingDeletion(_ expected: ManagedAccountBinding) throws -> Bool {
        try check(expected)
        return try credentials.read(expected.accountID, slot: .deletion) != nil
    }

    func archiveStatus(for accountID: UUID) async throws -> (reply: ManagedArchiveStatus, ticket: String)? {
        guard let archive = try archiveCredential(accountID), !archive.revoked, let ticket = archive.ticket else { return nil }
        let intent = try deletionIntent(for: accountID)
        let payload = try JSONEncoder().encode(ArchiveStatusRequest(ticket: ticket, expectedAccountID: accountID,
                                                                    deletionKey: intent?.key))
        do {
            let result = try await transport.send("/v1/auth/archive-status", method: .post, payload: payload)
            let reply = try ManagedTransport.decoder().decode(ManagedArchiveStatus.self, from: result)
            return (reply, ticket)
        } catch let error as ManagedError where error.status == 404 {
            return nil
        }
    }

    func discardEndedSession(_ expected: ManagedAccountBinding, archiveTicket: String) throws -> Bool {
        guard active?.binding == expected, try archiveCredential(expected.accountID)?.ticket == archiveTicket else { return false }
        try credentials.remove(expected.accountID)
        invalidate()
        return true
    }

    func rememberArchiveTicket(_ ticket: String?, for expected: ManagedAccountBinding) throws {
        try check(expected)
        if let ticket { try saveArchiveTicket(ticket, accountID: expected.accountID) }
    }

    func noteRemoteDeletion(_ accountID: UUID) throws {
        if try credentials.read(accountID, slot: .deletion) == nil { try confirmArchiveRevocation(accountID) }
    }

    func confirmArchiveRevocation(_ accountID: UUID) throws {
        var archive = try archiveCredential(accountID) ?? ArchiveCredential()
        if !archive.revoked {
            archive.revoked = true
            try saveArchiveCredential(archive, accountID: accountID)
        }
        if active?.binding.accountID == accountID { invalidate() }
    }

    func archivesToRemove() throws -> [UUID] {
        try trackedArchives().filter { try archiveCredential($0)?.revoked == true }
    }

    func trackedArchives() throws -> [UUID] {
        try credentials.accounts(with: .archive)
    }

    func finishArchiveRemoval(_ accountID: UUID) throws {
        guard try archiveCredential(accountID)?.revoked == true else { return }
        try credentials.remove(accountID)
        try credentials.remove(accountID, slot: .deletion)
        try credentials.remove(accountID, slot: .archive)
    }

    func deleteAccount(_ expected: ManagedAccountBinding) async throws -> ManagedDeletionAcceptance {
        try check(expected)
        let intent: DeletionIntent
        if let existing = try deletionIntent(for: expected.accountID) {
            intent = existing
        } else {
            let token = try await accessToken(for: expected)
            intent = DeletionIntent(key: UUID(), token: token)
            let encoded = try JSONEncoder().encode(intent)
            try credentials.save(String(decoding: encoded, as: UTF8.self), for: expected.accountID, slot: .deletion)
        }
        do {
            let response = try await transport.send("/v1/me", method: .delete,
                payload: try JSONEncoder().encode(ManagedDeletionRequest(expectedAccountID: expected.accountID)),
                headers: ["Idempotency-Key": intent.key.uuidString.lowercased()], token: intent.token)
            try check(expected)
            return try ManagedTransport.decoder().decode(ManagedDeletionAcceptance.self, from: response)
        } catch let error as ManagedError where error.status == 401 || error.status == 403 || error.status == 410 {
            if error.status != 403, let archive = try await archiveStatus(for: expected.accountID) {
                try check(expected)
                let status = archive.reply
                if let receipt = status.deletion { return receipt }
                if status.status != .active {
                    try confirmArchiveRevocation(expected.accountID)
                    throw ManagedError(status: 410, code: status.status == .deleted ? "ACCOUNT_DELETED" : "ACCOUNT_DELETING")
                }
            }
            if error.status != 410 { try credentials.remove(expected.accountID, slot: .deletion) }
            if error.status == 403 { throw ManagedError(status: 403, code: "REAUTH_REQUIRED") }
            throw error
        }
    }

    private func invalidate() {
        active = nil
        pending?.task.cancel()
        pending = nil
    }

    private func install(_ envelope: ManagedSessionResponse, under binding: ManagedAccountBinding) throws {
        guard envelope.accountID == binding.accountID, !envelope.accessToken.isEmpty, !envelope.refreshToken.isEmpty else {
            throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
        }
        if try archiveCredential(binding.accountID)?.revoked == true {
            throw ManagedError(status: 410, code: "ACCOUNT_DELETED")
        }
        if let ticket = envelope.archiveStatusTicket { try saveArchiveTicket(ticket, accountID: binding.accountID) }
        try credentials.save(envelope.refreshToken, for: envelope.accountID)
        active = Active(binding: binding, envelope: envelope)
    }

    private func archiveCredential(_ accountID: UUID) throws -> ArchiveCredential? {
        guard let json = try credentials.read(accountID, slot: .archive) else { return nil }
        return try JSONDecoder().decode(ArchiveCredential.self, from: Data(json.utf8))
    }

    private func deletionIntent(for accountID: UUID) throws -> DeletionIntent? {
        guard let json = try credentials.read(accountID, slot: .deletion) else { return nil }
        return try JSONDecoder().decode(DeletionIntent.self, from: Data(json.utf8))
    }

    private func saveArchiveCredential(_ value: ArchiveCredential, accountID: UUID) throws {
        let json = try JSONEncoder().encode(value)
        try credentials.save(String(decoding: json, as: UTF8.self), for: accountID, slot: .archive)
    }

    private func saveArchiveTicket(_ ticket: String, accountID: UUID) throws {
        let existing = try archiveCredential(accountID)
        if existing?.revoked != true, existing?.ticket != ticket, !ticket.isEmpty, ticket.utf8.count <= 2_048 {
            try saveArchiveCredential(ArchiveCredential(ticket: ticket), accountID: accountID)
        }
    }

    private func refresh(accountID: UUID, secret: String) async throws -> ManagedSessionResponse {
        let body = try JSONEncoder().encode(Refresh(refreshToken: secret, expectedAccountID: accountID))
        let reply = try await transport.send("/v1/auth/refresh", method: .post, payload: body)
        return try ManagedTransport.decoder().decode(ManagedSessionResponse.self, from: reply)
    }
}

private struct ManagedKeychain {
    enum Slot: String { case session = "", deletion = ".pending-deletion", archive = ".archive-status" }

    let service: String

    init(origin: URL) {
        let scope = [origin.absoluteString, AppServices.uiTestSession?.uuidString].compactMap { $0 }.joined(separator: "/")
        let digest = SHA256.hash(data: Data(scope.utf8))
        service = "com.yasimola.managed." + digest.map { String(format: "%02x", $0) }.joined()
    }

    var lastAccount: UUID? {
        UserDefaults.standard.string(forKey: service).flatMap(UUID.init(uuidString:))
    }

    func read(_ id: UUID, slot: Slot = .session) throws -> String? {
        var query = key(id, slot: slot)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let decoded = String(data: data, encoding: .utf8) else { throw error() }
        return decoded
    }

    func save(_ token: String, for id: UUID, slot: Slot = .session) throws {
        let fields = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(key(id, slot: slot) as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var item = key(id, slot: slot)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = Data(token.utf8)
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw error() }
        } else if status != errSecSuccess {
            throw error()
        }
        if slot == .session { UserDefaults.standard.set(id.uuidString, forKey: service) }
    }

    func remove(_ id: UUID, keepAccountHint: Bool = false, slot: Slot = .session) throws {
        if slot == .session, !keepAccountHint, lastAccount == id { UserDefaults.standard.removeObject(forKey: service) }
        let status = SecItemDelete(key(id, slot: slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error() }
    }

    func accounts(with slot: Slot) throws -> [UUID] {
        var query = namespace(slot)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw error() }
        return items.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) }
    }

    private func key(_ id: UUID, slot: Slot) -> [String: Any] {
        var query = namespace(slot)
        query[kSecAttrAccount as String] = id.uuidString.lowercased()
        return query
    }

    private func namespace(_ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + slot.rawValue,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func error() -> ManagedError { ManagedError(status: nil, code: "KEYCHAIN_UNAVAILABLE") }
}
