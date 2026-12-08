import Foundation
import Security

struct VocabularySignerAccess {
    let transport: ManagedTransport

    static let configured: Self? = {
        #if DEBUG
        if AppServices.uiTestSession != nil { return nil }
        #endif
        guard let address = Bundle.main.object(forInfoDictionaryKey: "MolaVocabularySignerURL") as? String,
              let url = URL(string: address),
              let configuration = ManagedConfiguration(baseURL: url, allowsLoopback: false) else { return nil }
        return Self(transport: ManagedTransport(configuration: configuration))
    }()

    private var query: [String: Any] {
        let configuredAccount = Bundle.main.object(forInfoDictionaryKey: "MolaVocabularyAuthorizationAccount") as? String
        let account = configuredAccount.flatMap { $0.isEmpty ? nil : $0 } ??
            transport.configuration.baseURL.absoluteString
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.yasimola.vocabulary.download",
            kSecAttrAccount as String: account
        ]
    }

    func accessCode() throws -> String? {
        #if DEBUG
        let enrollment = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appending(path: "tmp/MolaVocabularyAccessCode")
        if FileManager.default.fileExists(atPath: enrollment.path) {
            let code = try String(contentsOf: enrollment, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try save(code)
            try FileManager.default.removeItem(at: enrollment)
        }
        #endif
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data, let code = String(data: data, encoding: .utf8) else {
            throw VocabularyRemoteIssue.accessStorage
        }
        return code
    }

    func save(_ code: String) throws {
        guard code.utf8.count == 43, code.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { throw VocabularyRemoteIssue.invalidAccessCode }
        let attributes = [kSecValueData as String: Data(code.utf8)]
        let existing = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if existing == errSecSuccess { return }
        guard existing == errSecItemNotFound else { throw VocabularyRemoteIssue.accessStorage }
        var item = query
        item[kSecValueData as String] = Data(code.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw VocabularyRemoteIssue.accessStorage }
    }
}
