import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class CommerceStore {
    private(set) var catalog: CommerceCatalog?
    private(set) var products: [String: Product] = [:]
    private var lastEntitlements: CommerceEntitlements?
    private(set) var entitlementsNeedVerification = false
    private(set) var entitlementsReadAt: Date?
    private var purchaseFeedback = CommercePurchaseState.idle
    private var deliveryProgress = CommerceDeliveryProgress()
    private(set) var statusMessage: String?
    private(set) var loading = false
    private(set) var restoring = false
    private(set) var reconciliationStatus: CommerceReconcileResponse.Status = .idle
    private(set) var reconciledCredits: Int?
    private var scanning = false
    private var pendingApprovals: [String: CommercePendingApproval]
    private var approvedPurchase: CommercePendingApproval?
    let accountID: UUID

    @ObservationIgnored private let client: ManagedClient
    @ObservationIgnored private let archive: StudyStore
    @ObservationIgnored private let askAppStore: @MainActor (Product, UUID) async throws -> Product.PurchaseResult
    @ObservationIgnored private let readUnfinished: @MainActor () async -> [AppleCommerce.Observation]
    @ObservationIgnored private let syncAppStore: @MainActor () async throws -> Void
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var initial: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var pendingDeliveries = Set<String>()
    @ObservationIgnored private var nextDeliveryRetry: ContinuousClock.Instant?
    @ObservationIgnored private var nextReconciliationRead: ContinuousClock.Instant?
    @ObservationIgnored private var checkingReconciliation = false
    @ObservationIgnored private var restoreGeneration = UUID()
    @ObservationIgnored private var confirmingPurchase: (request: CommercePendingApproval, committed: Bool)?
    @ObservationIgnored private var currentDeliveryID: UInt64?

    init(
        client: ManagedClient, archive: StudyStore,
        readUnfinished: @escaping @MainActor () async -> [AppleCommerce.Observation] = { await AppleCommerce.unfinishedTransactions() },
        syncAppStore: @escaping @MainActor () async throws -> Void = { try await AppStore.sync() },
        askAppStore: @escaping @MainActor (Product, UUID) async throws -> Product.PurchaseResult = { product, token in
            try await product.purchase(options: [.appAccountToken(token)])
        }
    ) {
        self.client = client
        self.archive = archive
        accountID = archive.state.profile.id
        pendingApprovals = archive.state.managedSync?.commercePendingApprovals ?? [:]
        self.readUnfinished = readUnfinished
        self.syncAppStore = syncAppStore
        self.askAppStore = askAppStore
    }

    var purchaseState: CommercePurchaseState {
        if let approval = activeApproval { return approvedPurchase == approval ? .awaitingDelivery : .pending }
        return deliveryProgress.state(for: purchaseFeedback)
    }

    private var activeApproval: CommercePendingApproval? {
        if let environment = catalog?.environment { return pendingApprovals[environment] }
        return pendingApprovals.count == 1 ? pendingApprovals.values.first : nil
    }

    var entitlements: CommerceEntitlements? {
        if entitlementsNeedVerification, let readAt = entitlementsReadAt, Date.now.timeIntervalSince(readAt) >= 86_400 {
            return nil
        }
        return lastEntitlements
    }

    func start() {
        guard monitor == nil else { return }
        let session = generation
        monitor = Task { [weak self] in
            for await transaction in StoreKit.Transaction.updates {
                guard let self, current(session) else { return }
                await deliver(.init(transaction), session: session)
            }
        }
        initial = Task { [weak self] in
            guard let self else { return }
            await scanPending(session: session, includeCurrentEntitlements: true)
            guard current(session) else { return }
            await reload()
        }
    }

    func stop() {
        generation = UUID()
        monitor?.cancel()
        initial?.cancel()
        monitor = nil
        initial = nil
        pendingDeliveries.removeAll()
        nextDeliveryRetry = nil
        nextReconciliationRead = nil
        checkingReconciliation = false
        reconciliationStatus = .idle
        reconciledCredits = nil
        deliveryProgress = CommerceDeliveryProgress()
        pendingApprovals.removeAll()
        approvedPurchase = nil
        confirmingPurchase = nil
        currentDeliveryID = nil
        lastEntitlements = nil
        entitlementsNeedVerification = false
        entitlementsReadAt = nil
        products = [:]
        catalog = nil
        purchaseFeedback = .idle
        statusMessage = nil
        loading = false
        restoring = false
        scanning = false
    }

    func reload() async {
        let session = generation
        guard !loading else { return }
        loading = true
        defer { if session == generation { loading = false } }
        statusMessage = nil
        do {
            let fetched = try await fetchCatalog(session: session)
            let available: [Product]
            if fetched.enabled, !fetched.products.isEmpty, fetched.appAccountToken != nil {
                available = try await Product.products(for: fetched.products.map(\.id))
            } else {
                available = []
            }
            guard current(session) else { return }
            var matches = available.filter { product in
                fetched.products.first { $0.id == product.id }.map { AppleCommerce.matches(product, contract: $0) } ?? false
            }
            if Set(matches.compactMap { $0.subscription?.groupLevel }).count > 1 {
                matches.removeAll { $0.type == .autoRenewable }
                statusMessage = "Plus 月付和年付的 App Store 等级待核对。"
            }
            products = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if fetched.enabled && products.isEmpty && statusMessage == nil {
                statusMessage = "当前 App Store 商店暂无可购买商品。"
            }
        } catch {
            guard current(session) else { return }
            products = [:]
            statusMessage = "商品暂时无法读取，可以重试。"
        }
        await refreshAccountStatus()
    }

    func refreshAccountStatus() async {
        let session = generation
        guard current(session) else { return }
        let membershipRead = await refreshEntitlements(session: session)
        if !restoring { await refreshReconciliation(session: session, refreshMembership: !membershipRead) }
    }

    func purchase(_ id: String) async {
        let session = generation
        guard current(session), canBuy(id), let displayed = catalog, let token = displayed.appAccountToken,
              let environment = displayed.environment,
              let contract = displayed.products.first(where: { $0.id == id }), let product = products[id] else { return }
        purchaseFeedback = .purchasing
        defer { if session == generation { confirmingPurchase = nil } }
        do {
            let live = try await fetchCatalog(session: session)
            guard live.enabled, live.appAccountToken == token, live.environment == displayed.environment,
                  live.products.contains(contract) else {
                purchaseFeedback = .failed("商品或权益已更新。查看最新商品后再确认。")
                return
            }
            let request = CommercePendingApproval(
                productID: id, appAccountToken: token, environment: environment, requestedAt: .now
            )
            confirmingPurchase = (request, false)
            let result = try await askAppStore(product, token)
            guard current(session) else { return }
            switch result {
            case let .success(verification):
                purchaseFeedback = .awaitingDelivery
                await deliver(.init(verification), session: session, fromPurchase: true)
            case .pending:
                if confirmingPurchase?.committed == true {
                    purchaseFeedback = .delivered
                    return
                }
                purchaseFeedback = .idle
                pendingApprovals[environment] = request
                do { try saveApprovals(pendingApprovals) }
                catch { statusMessage = "设备暂时无法保存购买等待状态。可稍后核对 Apple 的购买结果。" }
            case .userCancelled:
                purchaseFeedback = .cancelled
            @unknown default:
                purchaseFeedback = .awaitingDelivery
            }
        } catch StoreKitError.userCancelled {
            guard current(session) else { return }
            purchaseFeedback = .cancelled
        } catch {
            guard current(session) else { return }
            purchaseFeedback = .failed("App Store 暂时没有返回购买结果，可先核对交易状态。")
        }
    }

    func clearPendingApproval() {
        guard let approval = activeApproval, purchaseState == .pending else { return }
        do {
            try removeApproval(approval)
            statusMessage = nil
        } catch { statusMessage = "本机暂时无法更新购买等待状态。" }
    }

    private func saveApprovals(_ approvals: [String: CommercePendingApproval]) throws {
        try archive.applyManagedChanges { state in
            state.managedSync?.commercePendingApprovals = approvals.isEmpty ? nil : approvals
        }
        pendingApprovals = approvals
    }

    private func removeApproval(_ approval: CommercePendingApproval) throws {
        guard pendingApprovals[approval.environment] == approval else { return }
        var retained = pendingApprovals
        retained.removeValue(forKey: approval.environment)
        try saveApprovals(retained)
        if approvedPurchase == approval { approvedPurchase = nil }
    }

    private func matchesApproval(_ approval: CommercePendingApproval, transaction: AppleCommerce.Purchase) -> Bool {
        approval.productID == transaction.productID && approval.appAccountToken == transaction.appAccountToken
            && approval.environment == transaction.environment && transaction.purchaseDate >= approval.requestedAt
            && !transaction.revokedOrUpgraded
    }

    func restore() async {
        let session = generation
        guard current(session), !restoring, !scanning,
              purchaseState != .purchasing, catalog?.environment != nil else { return }
        restoring = true
        restoreGeneration = UUID()
        statusMessage = nil
        defer { if session == generation { restoring = false } }
        do {
            try await syncAppStore()
            guard current(session) else { return }
            await scanPending(session: session, includeCurrentEntitlements: true)
            guard current(session) else { return }
            let reply: CommerceReconcileResponse = try await client.request("/v1/commerce/reconcile", method: .post)
            guard current(session) else { return }
            guard reply.status == .scheduled else { throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE") }
            if reply.reconciliationID != nil {
                reconciliationStatus = .scheduled
                reconciledCredits = nil
                nextReconciliationRead = .now
                await refreshReconciliation(session: session, refreshMembership: true)
            } else {
                statusMessage = "已请求核对已知交易。稍后刷新即可查看处理结果。"
                await refreshEntitlements(session: session)
            }
        } catch StoreKitError.userCancelled {
            guard current(session) else { return }
            statusMessage = "已取消恢复购买。"
        } catch {
            guard current(session) else { return }
            statusMessage = "暂时无法核对购买记录，可以稍后重试。"
        }
    }

    func resumeReconciliationIfDue(now: ContinuousClock.Instant = .now) async {
        guard !restoring, let nextReconciliationRead, nextReconciliationRead <= now else { return }
        await refreshReconciliation(session: generation, refreshMembership: true, now: now)
    }

    private func refreshReconciliation(session: UUID, refreshMembership: Bool, now: ContinuousClock.Instant = .now) async {
        guard current(session), !checkingReconciliation, catalog?.environment != nil else { return }
        checkingReconciliation = true
        let request = restoreGeneration
        defer { if session == generation { checkingReconciliation = false } }
        do {
            let reply: CommerceReconcileResponse = try await client.request("/v1/commerce/reconcile")
            guard current(session), request == restoreGeneration else { return }
            reconciliationStatus = reply.status
            reconciledCredits = nil
            switch reply.status {
            case .idle:
                nextReconciliationRead = nil
            case .scheduled:
                nextReconciliationRead = now.advanced(by: .seconds(2))
            case .retrying:
                nextReconciliationRead = now.advanced(by: .seconds(30))
            case .verified, .noPurchases:
                nextReconciliationRead = now.advanced(by: .seconds(15))
                let membershipRead = refreshMembership ? await refreshEntitlements(session: session) : true
                guard current(session), request == restoreGeneration else { return }
                let usage: ManagedUsage = try await client.request("/v1/usage")
                guard current(session), request == restoreGeneration else { return }
                reconciledCredits = usage.available
                if membershipRead { nextReconciliationRead = nil }
            }
        } catch {
            guard current(session), request == restoreGeneration else { return }
            if nextReconciliationRead != nil { nextReconciliationRead = now.advanced(by: .seconds(15)) }
        }
    }

    func retryDelivery() async {
        let session = generation
        guard !restoring, await scanPending(session: session, includeCurrentEntitlements: true) else { return }
        await refreshEntitlements(session: session)
    }

    func resumeDeliveryIfDue(now: ContinuousClock.Instant = .now) async {
        guard !restoring, let nextDeliveryRetry, nextDeliveryRetry <= now else { return }
        let session = generation
        if await scanPending(session: session, includeCurrentEntitlements: false), current(session),
           self.nextDeliveryRetry == nil, products.isEmpty {
            await reload()
        }
    }

    func canBuy(_ productID: String) -> Bool {
        catalog?.enabled == true && catalog?.appAccountToken != nil && catalog?.environment != nil && products[productID] != nil &&
            purchaseState != .purchasing && purchaseState != .awaitingDelivery && purchaseState != .pending && !restoring && !scanning
    }

    private func current(_ session: UUID) -> Bool {
        session == generation && client.binding?.accountID == accountID && !Task.isCancelled
    }

    private func fetchCatalog(session: UUID) async throws -> CommerceCatalog {
        let response: CommerceCatalog = try await client.request("/v1/commerce/catalog")
        guard current(session) else { throw CancellationError() }
        catalog = response
        return response
    }

    @discardableResult
    private func refreshEntitlements(session: UUID) async -> Bool {
        do {
            let response: CommerceEntitlements = try await client.request("/v1/entitlements")
            guard current(session) else { return false }
            entitlementsNeedVerification = response.verification == "temporarilyUnverified" || response.status == .unavailable
            if response.status != .unavailable {
                lastEntitlements = response
                entitlementsReadAt = .now
                return true
            }
        } catch {
            guard current(session) else { return false }
            entitlementsNeedVerification = true
            if statusMessage == nil { statusMessage = "会员状态暂时无法读取。" }
        }
        return false
    }

    @discardableResult
    private func scanPending(session: UUID, includeCurrentEntitlements: Bool) async -> Bool {
        guard current(session), !scanning, purchaseFeedback != .purchasing else { return false }
        scanning = true
        nextDeliveryRetry = nil
        defer {
            if session == generation {
                scanning = false
                if Task.isCancelled { nextDeliveryRetry = .now }
            }
        }
        var attempted = Set<String>()
        for observation in await readUnfinished() {
            guard current(session) else { return false }
            if case let .verified(purchase) = observation { attempted.insert(purchase.key) }
            await deliver(observation, session: session)
        }
        if includeCurrentEntitlements {
            for await result in StoreKit.Transaction.currentEntitlements {
                guard current(session) else { return false }
                let observation = AppleCommerce.Observation(result)
                if case let .verified(purchase) = observation, attempted.contains(purchase.key) { continue }
                await deliver(observation, session: session, showsStatus: false)
            }
        }
        return current(session)
    }

    private func deliver(
        _ result: AppleCommerce.Observation, session: UUID, showsStatus: Bool = true, fromPurchase: Bool = false
    ) async {
        guard current(session) else { return }
        guard case let .verified(transaction) = result else {
            reportDelivery(.unverified, shouldShow: showsStatus)
            return
        }
        if fromPurchase { currentDeliveryID = transaction.id }
        let key = transaction.key
        guard pendingDeliveries.insert(key).inserted else { return }
        defer { if session == generation { pendingDeliveries.remove(key) } }
        do {
            let configuration: CommerceCatalog
            if let catalog, catalog.appAccountToken != nil, catalog.environment != nil { configuration = catalog }
            else { configuration = try await fetchCatalog(session: session) }
            guard let token = configuration.appAccountToken,
                  let environment = configuration.environment else {
                reportDelivery(.awaitingDelivery, shouldShow: showsStatus, transactionID: transaction.id)
                return
            }
            guard transaction.appAccountToken == token else {
                reportDelivery(.ownerMismatch, shouldShow: showsStatus, transactionID: transaction.id)
                return
            }
            guard transaction.environment == environment else {
                reportDelivery(.unverified, shouldShow: showsStatus, transactionID: transaction.id)
                return
            }
            if let approval = pendingApprovals[environment], matchesApproval(approval, transaction: transaction) {
                approvedPurchase = approval
                currentDeliveryID = transaction.id
                purchaseFeedback = .awaitingDelivery
            }
            if showsStatus || currentDeliveryID == transaction.id { deliveryProgress.track(transaction.id) }
            let response: CommerceDeliveryReceipt = try await client.request(
                "/v1/commerce/transactions", method: .post,
                body: CommerceTransactionRequest(signedTransaction: transaction.signed), headers: ["Idempotency-Key": key]
            )
            guard current(session) else { return }
            guard deliveryProgress.accept(response, transactionID: transaction.id, accountID: accountID, environment: environment) else {
                reportDelivery(.awaitingDelivery, shouldShow: showsStatus, transactionID: transaction.id)
                return
            }
            if reconciliationStatus == .verified || reconciliationStatus == .noPurchases {
                restoreGeneration = UUID()
                reconciledCredits = nil
                nextReconciliationRead = .now
            }
            if let approval = pendingApprovals[environment], matchesApproval(approval, transaction: transaction) {
                try removeApproval(approval)
            }
            if let request = confirmingPurchase?.request, matchesApproval(request, transaction: transaction) {
                confirmingPurchase?.committed = true
            }
            await transaction.finish()
            guard current(session) else { return }
            reportDelivery(.delivered, shouldShow: showsStatus, transactionID: transaction.id)
            await refreshEntitlements(session: session)
        } catch let failure as ManagedError {
            guard current(session) else { return }
            let status: CommercePurchaseState
            if ["APPLE_PURCHASE_OWNER_UNVERIFIED", "APPLE_PURCHASE_OWNER_MISMATCH"].contains(failure.code) {
                status = .ownerMismatch
            } else if failure.code == "APPLE_SIGNED_DATA_INVALID" || failure.code == "APPLE_TRANSACTION_DOMAIN_MISMATCH" {
                status = .unverified
            } else {
                status = .awaitingDelivery
            }
            reportDelivery(status, shouldShow: showsStatus, transactionID: transaction.id)
        } catch {
            guard current(session) else { return }
            reportDelivery(.awaitingDelivery, shouldShow: showsStatus, transactionID: transaction.id)
        }
    }

    private func reportDelivery(_ state: CommercePurchaseState, shouldShow: Bool, transactionID: UInt64? = nil) {
        let ownsPurchase = transactionID != nil && transactionID == currentDeliveryID
        guard shouldShow || ownsPurchase else { return }
        if state == .awaitingDelivery && nextDeliveryRetry == nil {
            nextDeliveryRetry = .now.advanced(by: .seconds(25))
        }
        guard purchaseFeedback != .purchasing, activeApproval == nil else { return }
        if ownsPurchase, state == .awaitingDelivery, let transactionID { deliveryProgress.track(transactionID) }
        purchaseFeedback = state
        if ownsPurchase, state == .delivered { currentDeliveryID = nil }
    }
}
