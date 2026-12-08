import Foundation

struct ManagedDeletionRequest: Encodable, Sendable {
    let expectedAccountID: UUID
    let confirm = true
}

struct ManagedDeletionAcceptance: Decodable, Sendable {
    let receipt: String
    let status: String
}

struct ManagedDeletionProgress: Decodable, Sendable {
    let status: String
    let appleRevocationPending: Bool
}
