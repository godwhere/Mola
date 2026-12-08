import Foundation

enum CommercePlan: String, Decodable, Equatable, Sendable {
    case monthly, annual, credits

    var title: String {
        switch self {
        case .monthly: "Plus 月付"
        case .annual: "Plus 年付"
        case .credits: "AI 次数包"
        }
    }

    var billingDescription: String {
        switch self {
        case .monthly: "按月自动续订"
        case .annual: "按年自动续订，包含次数按服务月提供"
        case .credits: "一次购买，按账号保留可用次数"
        }
    }
}

struct CommerceProduct: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let plan: CommercePlan
    let includedCredits: Int
    let policyVersion: Int
    let subscriptionGroup: String?
}

struct CommerceCatalog: Decodable, Sendable {
    let enabled: Bool
    let products: [CommerceProduct]
    let appAccountToken: UUID?
    let environment: String?
    let termsURL: URL?
    let privacyURL: URL?
}

struct CommerceEntitlements: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case unavailable, none, active, billingRetry, expired, refunded, revoked

        var title: String {
            switch self {
            case .unavailable: "会员服务暂不可用"
            case .none: "当前没有 Plus 订阅"
            case .active: "Plus 已生效"
            case .billingRetry: "续费由 App Store 处理中"
            case .expired: "订阅服务期已结束"
            case .refunded: "订阅已退款"
            case .revoked: "订阅已撤销"
            }
        }
    }

    let environment: String?
    let status: Status
    let verification: String?
    let verifiedAt: Int64?
    let productID: String?
    let expiresAt: Int64?
    let willAutoRenew: Bool?
    let policyVersion: Int?

    var expiresDate: Date? { expiresAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    var verificationDate: Date? { verifiedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

struct CommerceDeliveryReceipt: Decodable, Sendable {
    let accountID: UUID
    let environment: String
    let transactionID: String
    let deliveryReceipt: UUID
    let state: String
    let committed: Bool
}

struct CommerceTransactionRequest: Encodable, Sendable {
    let signedTransaction: String
}

struct CommercePendingApproval: Codable, Equatable, Sendable {
    let productID: String
    let appAccountToken: UUID
    let environment: String
    let requestedAt: Date
}

struct CommerceReconcileResponse: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case idle, scheduled, retrying, verified, noPurchases

        var message: String? {
            switch self {
            case .idle: nil
            case .scheduled: "正在核对当前账号的购买记录。"
            case .retrying: "购买记录暂待 App Store 核对。后台会继续重试。"
            case .verified: "购买记录已核对。"
            case .noPurchases: "上次核对时，此账号没有已登记的购买记录。"
            }
        }
    }

    let status: Status
    let reconciliationID: UUID?
}

enum CommercePurchaseState: Equatable {
    case idle, purchasing, pending, cancelled, unverified, awaitingDelivery, delivered, ownerMismatch
    case failed(String)

    var message: String? {
        switch self {
        case .idle: nil
        case .purchasing: "正在等待 App Store 确认。"
        case .pending: "购买需要 App Store 进一步批准。可以稍后回来查看。"
        case .cancelled: "已取消这次购买。"
        case .unverified: "App Store 的交易尚未通过验证。"
        case .awaitingDelivery: "交易正在核验。连接恢复后会继续交付。"
        case .delivered: "交易已核验并保存。"
        case .ownerMismatch: "这笔交易需要原购买时使用的雅思魔啦账号。"
        case let .failed(message): message
        }
    }
}

struct CommerceDeliveryProgress {
    private var awaiting = Set<UInt64>()

    mutating func track(_ transactionID: UInt64) {
        awaiting.insert(transactionID)
    }

    mutating func accept(_ receipt: CommerceDeliveryReceipt, transactionID: UInt64, accountID: UUID, environment: String) -> Bool {
        guard receipt.committed, receipt.accountID == accountID, receipt.environment == environment,
              receipt.transactionID == String(transactionID) else { return false }
        awaiting.remove(transactionID)
        return true
    }

    func state(for currentPurchase: CommercePurchaseState) -> CommercePurchaseState {
        if currentPurchase == .pending || currentPurchase == .purchasing || awaiting.isEmpty { return currentPurchase }
        return .awaitingDelivery
    }
}
