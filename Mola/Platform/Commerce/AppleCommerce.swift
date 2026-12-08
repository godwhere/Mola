import CryptoKit
import Foundation
import StoreKit

enum AppleCommerce {
    struct Purchase: Sendable {
        let id: UInt64
        let productID: String
        let purchaseDate: Date
        let appAccountToken: UUID?
        let environment: String?
        let revokedOrUpgraded: Bool
        let signed: String
        let finish: @Sendable () async -> Void

        var key: String { AppleCommerce.idempotencyKey(for: id, signed: signed) }
    }

    enum Observation: Sendable {
        case verified(Purchase)
        case unverified

        init(_ result: VerificationResult<StoreKit.Transaction>) {
            guard case let .verified(transaction) = result else {
                self = .unverified
                return
            }
            self = .verified(Purchase(
                id: transaction.id, productID: transaction.productID, purchaseDate: transaction.purchaseDate,
                appAccountToken: transaction.appAccountToken, environment: AppleCommerce.environment(for: transaction),
                revokedOrUpgraded: transaction.revocationDate != nil || transaction.isUpgraded,
                signed: result.jwsRepresentation, finish: { await transaction.finish() }
            ))
        }
    }

    static func unfinishedTransactions() async -> [Observation] {
        var observations: [Observation] = []
        for await result in StoreKit.Transaction.unfinished {
            if Task.isCancelled { break }
            observations.append(Observation(result))
        }
        return observations
    }

    static func matches(_ product: Product, contract: CommerceProduct) -> Bool {
        guard product.id == contract.id else { return false }
        switch contract.plan {
        case .credits:
            return product.type == .consumable && contract.subscriptionGroup == nil
        case .monthly, .annual:
            guard product.type == .autoRenewable, let subscription = product.subscription,
                  subscription.subscriptionGroupID == contract.subscriptionGroup,
                  subscription.subscriptionPeriod.value == 1 else { return false }
            return subscription.subscriptionPeriod.unit == (contract.plan == .monthly ? .month : .year)
        }
    }

    static func idempotencyKey(for transactionID: UInt64, signed: String) -> String {
        let digest = SHA256.hash(data: Data(signed.utf8)).map { String(format: "%02x", $0) }.joined()
        return "storekit-\(transactionID)-\(digest)"
    }

    static func environment(for transaction: StoreKit.Transaction) -> String? {
        switch transaction.environment {
        case .sandbox: "sandbox"
        case .production: "production"
        default: nil
        }
    }
}
