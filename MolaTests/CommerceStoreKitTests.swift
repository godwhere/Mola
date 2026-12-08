import Foundation
import StoreKit
import StoreKitTest
import XCTest
@testable import Mola

final class CommerceStoreKitTests: XCTestCase {
    func testDeliveryIdempotencyKeyIdentifiesExactSignedObservation() {
        let first = AppleCommerce.idempotencyKey(for: 42, signed: "A.B.C")
        XCTAssertEqual(first, AppleCommerce.idempotencyKey(for: 42, signed: "A.B.C"))
        XCTAssertNotEqual(first, AppleCommerce.idempotencyKey(for: 42, signed: "A.B.D"))
        XCTAssertNotEqual(first, AppleCommerce.idempotencyKey(for: 43, signed: "A.B.C"))
    }

    func testHistoricalAndMismatchedReceiptsKeepCurrentPurchasePending() {
        let owner = UUID()
        var progress = CommerceDeliveryProgress()
        progress.track(100)
        progress.track(200)

        func receipt(id: String, account: UUID, environment: String = "sandbox", committed: Bool = true) -> CommerceDeliveryReceipt {
            CommerceDeliveryReceipt(accountID: account, environment: environment, transactionID: id,
                                    deliveryReceipt: UUID(), state: "purchased", committed: committed)
        }

        XCTAssertTrue(progress.accept(receipt(id: "100", account: owner), transactionID: 100, accountID: owner, environment: "sandbox"))
        XCTAssertFalse(progress.accept(receipt(id: "200", account: UUID()), transactionID: 200, accountID: owner, environment: "sandbox"))
        XCTAssertFalse(progress.accept(receipt(id: "200", account: owner, environment: "production"),
                                      transactionID: 200, accountID: owner, environment: "sandbox"))
        XCTAssertFalse(progress.accept(receipt(id: "200", account: owner, committed: false),
                                      transactionID: 200, accountID: owner, environment: "sandbox"))
        XCTAssertEqual(progress.state(for: .delivered), .awaitingDelivery)
        XCTAssertTrue(progress.accept(receipt(id: "200", account: owner), transactionID: 200, accountID: owner, environment: "sandbox"))
        XCTAssertEqual(progress.state(for: .delivered), .delivered)
        XCTAssertEqual(progress.state(for: .pending), .pending)
    }

    @MainActor
    func testLocalProductsMatchCatalogAndLocalTransactionsCannotEnterPaidEnvironment() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: fixture)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }

        let contracts: [CommerceProduct] = [
            .init(id: "test.mola.plus.month", plan: .monthly, includedCredits: 8, policyVersion: 1, subscriptionGroup: "7001"),
            .init(id: "test.mola.plus.year", plan: .annual, includedCredits: 8, policyVersion: 1, subscriptionGroup: "7001"),
            .init(id: "test.mola.ai.pack", plan: .credits, includedCredits: 12, policyVersion: 1, subscriptionGroup: nil),
        ]
        let products = try await Product.products(for: contracts.map(\.id))
        for contract in contracts {
            let product = try XCTUnwrap(products.first { $0.id == contract.id })
            XCTAssertTrue(AppleCommerce.matches(product, contract: contract), contract.id)
            XCTAssertFalse(product.displayPrice.isEmpty)
        }

        let monthly = try XCTUnwrap(products.first { $0.id == contracts[0].id })
        let annual = try XCTUnwrap(products.first { $0.id == contracts[1].id })
        XCTAssertEqual(monthly.subscription?.groupLevel, annual.subscription?.groupLevel)
        XCTAssertFalse(AppleCommerce.matches(monthly, contract: contracts[1]))
        let token = UUID()
        let transaction = try await session.buyProduct(identifier: contracts[2].id, options: [.appAccountToken(token)])
        XCTAssertEqual(transaction.appAccountToken, token)
        XCTAssertEqual(transaction.environment, .xcode)
        XCTAssertNil(AppleCommerce.environment(for: transaction))
    }

    @MainActor
    func testStoreShowsCancelledAndPendingWithoutDeliveryAndPreservesLastMembershipRead() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let appStore = try SKTestSession(contentsOf: fixture)
        appStore.clearTransactions()
        appStore.resetToDefaultState()
        appStore.disableDialogs = true
        defer {
            appStore.clearTransactions()
            appStore.resetToDefaultState()
        }

        CommerceFixtureProtocol.reset()
        let client = try await Self.fixtureClient()
        let binding = try XCTUnwrap(client.binding)
        let sku = "test.mola.ai.pack"
        var requests = 0
        let store = CommerceStore(client: client, archive: try Self.archive(for: client), askAppStore: { product, token in
            XCTAssertEqual(product.id, sku)
            XCTAssertEqual(token.uuidString, "98272577-F596-4778-8324-17503B302E5C")
            requests += 1
            if requests == 1 { throw StoreKitError.userCancelled }
            return .pending
        })
        await store.reload()
        XCTAssertEqual(store.entitlements?.status, .active)
        XCTAssertTrue(store.canBuy(sku))

        await store.purchase(sku)
        XCTAssertEqual(store.purchaseState, .cancelled)

        CommerceFixtureProtocol.allowSales(false)
        await store.purchase(sku)
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(store.canBuy(sku))
        CommerceFixtureProtocol.allowSales(true)
        await store.reload()

        await store.purchase(sku)
        XCTAssertEqual(store.purchaseState, .pending)
        XCTAssertFalse(store.canBuy(sku))
        await store.purchase(sku)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(CommerceFixtureProtocol.deliveries, 0)

        let lastRead = store.entitlementsReadAt
        await store.reload()
        XCTAssertTrue(store.entitlementsNeedVerification)
        XCTAssertEqual(store.entitlementsReadAt, lastRead)
        XCTAssertEqual(store.entitlements?.status, .active)
        XCTAssertEqual(store.purchaseState, .pending)
        store.stop()
        XCTAssertNil(store.entitlements)
        try await client.credentials.forget(binding)
    }

    @MainActor
    func testForegroundDeliveryRetriesAndFinishesOnlyAfterOwningReceipt() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let appStore = try SKTestSession(contentsOf: fixture)
        appStore.clearTransactions()
        appStore.resetToDefaultState()
        appStore.disableDialogs = true
        defer {
            appStore.clearTransactions()
            appStore.resetToDefaultState()
        }

        let client = try await Self.fixtureClient()
        let binding = try XCTUnwrap(client.binding)
        let token = try XCTUnwrap(UUID(uuidString: "98272577-F596-4778-8324-17503B302E5C"))
        _ = try await appStore.buyProduct(identifier: "test.mola.ai.pack", options: [.appAccountToken(token)])
        let opened = await AppleCommerce.unfinishedTransactions()
        guard case let .verified(local)? = opened.first else { return XCTFail("Missing unfinished Xcode purchase") }
        XCTAssertNil(local.environment)
        XCTAssertEqual(local.appAccountToken, token)

        // This mapping is confined to the test target and its URLProtocol fixture.
        let observation = AppleCommerce.Observation.verified(.init(
            id: local.id, productID: local.productID, purchaseDate: local.purchaseDate,
            appAccountToken: token, environment: "sandbox", revokedOrUpgraded: false, signed: local.signed, finish: local.finish
        ))
        let receiptID = UUID()
        func receipt(_ owner: UUID) -> String {
            """
            {"accountID":"\(owner)","environment":"sandbox","transactionID":"\(local.id)",
             "deliveryReceipt":"\(receiptID)","state":"purchased","committed":true}
            """
        }
        CommerceFixtureProtocol.reset()
        CommerceFixtureProtocol.restoreStatus(.noPurchases, membership: .none, available: 0)
        CommerceFixtureProtocol.replyToDeliveries([.disconnected, .receipt(receipt(UUID())), .receipt(receipt(binding.accountID))])
        let store = CommerceStore(client: client, archive: try Self.archive(for: client), readUnfinished: { [observation] })
        await store.reload()
        XCTAssertEqual(store.reconciliationStatus, .noPurchases)
        XCTAssertEqual(store.reconciledCredits, 0)

        await store.retryDelivery()
        let afterDisconnect = await AppleCommerce.unfinishedTransactions()
        XCTAssertEqual(afterDisconnect.count, 1)
        XCTAssertEqual(store.purchaseState, .awaitingDelivery)
        await store.resumeDeliveryIfDue()
        XCTAssertEqual(CommerceFixtureProtocol.deliveries, 1)

        await store.resumeDeliveryIfDue(now: .now.advanced(by: .seconds(30)))
        let afterWrongAccount = await AppleCommerce.unfinishedTransactions()
        XCTAssertEqual(afterWrongAccount.count, 1)
        XCTAssertEqual(store.purchaseState, .awaitingDelivery)
        XCTAssertEqual(store.reconciledCredits, 0)

        CommerceFixtureProtocol.restoreStatus(.noPurchases, membership: .none, available: 12)
        await store.resumeDeliveryIfDue(now: .now.advanced(by: .seconds(30)))
        let afterReceipt = await AppleCommerce.unfinishedTransactions()
        XCTAssertTrue(afterReceipt.isEmpty)
        XCTAssertEqual(store.purchaseState, .delivered)
        XCTAssertEqual(CommerceFixtureProtocol.deliveryKeys, Array(repeating: local.key, count: 3))
        XCTAssertNil(store.reconciledCredits)
        await store.resumeReconciliationIfDue()
        XCTAssertEqual(store.reconciledCredits, 12)
        XCTAssertEqual(CommerceFixtureProtocol.restores, 0)
        await store.resumeDeliveryIfDue(now: .now.advanced(by: .seconds(60)))
        XCTAssertEqual(CommerceFixtureProtocol.deliveries, 3)
        store.stop()
        try await client.credentials.forget(binding)
    }

    @MainActor
    func testRestoreUpdatesReopenedMembershipAndCreditsAfterServerVerification() async throws {
        CommerceFixtureProtocol.reset()
        CommerceFixtureProtocol.allowSales(false)
        CommerceFixtureProtocol.restoreStatus(.idle, membership: .expired, available: 0)
        let client = try await Self.fixtureClient()
        let binding = try XCTUnwrap(client.binding)
        var appleSyncs = 0
        let sync: @MainActor () async throws -> Void = {
            appleSyncs += 1
            if appleSyncs == 1 { throw StoreKitError.userCancelled }
        }
        let store = CommerceStore(client: client, archive: try Self.archive(for: client), readUnfinished: { [] }, syncAppStore: sync)
        await store.reload()
        XCTAssertEqual(appleSyncs, 0)
        await store.restore()
        XCTAssertEqual(store.statusMessage, "已取消恢复购买。")
        XCTAssertEqual(CommerceFixtureProtocol.restores, 0)

        await store.restore()
        XCTAssertEqual(store.reconciliationStatus, .scheduled)
        XCTAssertNil(store.reconciledCredits)
        XCTAssertEqual(CommerceFixtureProtocol.restores, 1)
        CommerceFixtureProtocol.restoreStatus(.retrying, membership: .expired, available: 0)
        await store.resumeReconciliationIfDue(now: .now.advanced(by: .seconds(5)))
        XCTAssertEqual(store.reconciliationStatus, .retrying)
        store.stop()

        let reopened = CommerceStore(client: client, archive: try Self.archive(for: client), readUnfinished: { [] }, syncAppStore: sync)
        await reopened.reload()
        XCTAssertEqual(reopened.reconciliationStatus, .retrying)
        XCTAssertEqual(reopened.entitlements?.status, .expired)
        CommerceFixtureProtocol.restoreStatus(.verified, membership: .active, available: 8)
        await reopened.resumeReconciliationIfDue(now: .now.advanced(by: .seconds(40)))
        XCTAssertEqual(reopened.reconciliationStatus, .verified)
        XCTAssertEqual(reopened.entitlements?.status, .active)
        XCTAssertEqual(reopened.reconciledCredits, 8)
        XCTAssertEqual(appleSyncs, 2)
        XCTAssertEqual(CommerceFixtureProtocol.restores, 1)
        reopened.stop()
        XCTAssertNil(reopened.reconciledCredits)
        try await client.credentials.forget(binding)
    }

    @MainActor
    func testPendingApprovalSurvivesReopeningAndDeliveryNeedsOwningReceipt() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let appStore = try SKTestSession(contentsOf: fixture)
        appStore.clearTransactions()
        appStore.resetToDefaultState()
        appStore.disableDialogs = true
        defer {
            appStore.clearTransactions()
            appStore.resetToDefaultState()
        }

        CommerceFixtureProtocol.reset()
        let client = try await Self.fixtureClient()
        let binding = try XCTUnwrap(client.binding)
        let sku = "test.mola.ai.pack"
        let request: @MainActor (Product, UUID) async throws -> Product.PurchaseResult = { _, _ in .pending }
        let submitted = CommerceStore(client: client, archive: try Self.archive(for: client), askAppStore: request)
        await submitted.reload()
        await submitted.purchase(sku)
        XCTAssertEqual(submitted.purchaseState, .pending)
        XCTAssertEqual(CommerceFixtureProtocol.deliveries, 0)
        submitted.stop()

        let reopened = CommerceStore(client: client, archive: try Self.archive(for: client), askAppStore: request)
        XCTAssertEqual(reopened.purchaseState, .pending)
        await reopened.reload()
        XCTAssertEqual(reopened.purchaseState, .pending)
        XCTAssertFalse(reopened.canBuy(sku))
        await reopened.retryDelivery()
        XCTAssertEqual(reopened.purchaseState, .pending)
        XCTAssertEqual(CommerceFixtureProtocol.deliveries, 0)
        reopened.clearPendingApproval()
        XCTAssertTrue(reopened.canBuy(sku))
        XCTAssertNil(try Self.archive(for: client).state.managedSync?.commercePendingApprovals)

        await reopened.purchase(sku)
        XCTAssertEqual(reopened.purchaseState, .pending)
        reopened.stop()
        let token = try XCTUnwrap(UUID(uuidString: "98272577-F596-4778-8324-17503B302E5C"))
        let approved = try await appStore.buyProduct(identifier: sku, options: [.appAccountToken(token)])
        let purchase = try await Self.waitForPurchase(approved.id)
        XCTAssertNil(purchase.environment)

        // Only this fixture maps a real Xcode transaction to a mocked API response.
        let observation = AppleCommerce.Observation.verified(.init(
            id: purchase.id, productID: purchase.productID, purchaseDate: purchase.purchaseDate,
            appAccountToken: purchase.appAccountToken, environment: "sandbox", revokedOrUpgraded: purchase.revokedOrUpgraded,
            signed: purchase.signed, finish: purchase.finish
        ))
        let receiptID = UUID()
        func receipt(for owner: UUID) -> String {
            """
            {"accountID":"\(owner)","environment":"sandbox","transactionID":"\(purchase.id)",
             "deliveryReceipt":"\(receiptID)","state":"purchased","committed":true}
            """
        }
        CommerceFixtureProtocol.replyToDeliveries([
            .disconnected, .receipt(receipt(for: UUID())), .receipt(receipt(for: binding.accountID))
        ])
        let awaiting = CommerceStore(client: client, archive: try Self.archive(for: client),
                                    readUnfinished: { [observation] })
        XCTAssertEqual(awaiting.purchaseState, .pending)
        await awaiting.retryDelivery()
        XCTAssertEqual(awaiting.purchaseState, .awaitingDelivery)
        XCTAssertNotNil(try Self.archive(for: client).state.managedSync?.commercePendingApprovals)
        let afterDisconnect = await AppleCommerce.unfinishedTransactions()
        XCTAssertEqual(afterDisconnect.count, 1)

        await awaiting.resumeDeliveryIfDue(now: .now.advanced(by: .seconds(40)))
        XCTAssertEqual(awaiting.purchaseState, .awaitingDelivery)
        XCTAssertNotNil(try Self.archive(for: client).state.managedSync?.commercePendingApprovals)
        let afterWrongOwner = await AppleCommerce.unfinishedTransactions()
        XCTAssertEqual(afterWrongOwner.count, 1)
        await awaiting.resumeDeliveryIfDue(now: .now.advanced(by: .seconds(80)))
        XCTAssertEqual(awaiting.purchaseState, .delivered)
        XCTAssertNil(try Self.archive(for: client).state.managedSync?.commercePendingApprovals)
        let afterReceipt = await AppleCommerce.unfinishedTransactions()
        XCTAssertTrue(afterReceipt.isEmpty)
        XCTAssertEqual(CommerceFixtureProtocol.deliveryKeys, Array(repeating: purchase.key, count: 3))
        awaiting.stop()
        try await client.credentials.forget(binding)
    }

    @MainActor
    func testLocalStoreKitDeliveryAndRestoreUseOnePostgresLedger() async throws {
        let (configuration, key) = try Self.postgresFixture()
        let subject = "storekit-delivery-\(UUID().uuidString.lowercased())"
        let packID = "test.mola.ai.pack"
        let plusID = "test.mola.plus.month"

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let appStore = try SKTestSession(contentsOf: fixture)
        appStore.clearTransactions()
        appStore.resetToDefaultState()
        appStore.disableDialogs = true
        defer {
            appStore.clearTransactions()
            appStore.resetToDefaultState()
        }

        func signIn(_ subject: String) async throws -> ManagedClient {
            try await Self.fixtureSignIn(subject: subject, configuration: configuration, key: key)
        }

        func receipt(for purchase: AppleCommerce.Purchase, using client: ManagedClient) async throws -> CommerceDeliveryReceipt {
            try await client.request(
                "/v1/commerce/transactions", method: .post, body: CommerceTransactionRequest(signedTransaction: purchase.signed),
                headers: ["Idempotency-Key": purchase.key]
            )
        }

        let firstClient = try await signIn(subject)
        let firstStore = try Self.postgresStore(for: firstClient, archive: Self.archive(for: firstClient))
        await firstStore.reload()
        XCTAssertTrue(firstStore.canBuy(packID))
        XCTAssertTrue(firstStore.canBuy(plusID))
        let token = try XCTUnwrap(firstStore.catalog?.appAccountToken)
        let pack = try await appStore.buyProduct(identifier: packID, options: [.appAccountToken(token)])
        let pending = try await Self.waitForPurchase(pack.id)
        XCTAssertNil(pending.environment)
        await firstStore.retryDelivery()
        XCTAssertEqual(firstStore.purchaseState, .awaitingDelivery)
        let afterDroppedReply = try await Self.waitForPurchase(pack.id)
        XCTAssertEqual(afterDroppedReply.id, pending.id)
        let committed: ManagedUsage = try await firstClient.request("/v1/usage")
        XCTAssertEqual(committed.available, 12)
        firstStore.stop()

        let otherAccount = try await signIn(subject + "-other")
        do {
            _ = try await receipt(for: pending, using: otherAccount)
            XCTFail("The other account received the original owner's transaction")
        } catch let error as ManagedError {
            XCTAssertEqual(error.status, 409)
            XCTAssertEqual(error.code, "APPLE_PURCHASE_OWNER_MISMATCH")
        }
        let otherUsage: ManagedUsage = try await otherAccount.request("/v1/usage")
        XCTAssertEqual(otherUsage.available, 0)

        let resumedClient = try await signIn(subject)
        XCTAssertEqual(resumedClient.binding?.accountID, firstClient.binding?.accountID)
        XCTAssertNotEqual(resumedClient.binding, firstClient.binding)
        let resumedArchive = try Self.archive(for: resumedClient)
        let resumedStore = Self.postgresStore(for: resumedClient, archive: resumedArchive)
        await resumedStore.retryDelivery()
        XCTAssertEqual(resumedStore.purchaseState, .delivered)
        let finishedPack = await AppleCommerce.unfinishedTransactions()
        XCTAssertTrue(finishedPack.isEmpty)
        XCTAssertEqual(resumedStore.entitlements?.status, CommerceEntitlements.Status.none)

        let task = try XCTUnwrap(WritingCatalog.tasks.first)
        let writingID = try WritingUseCases.open(task, in: resumedArchive)
        let essay = WritingInput(essay: "Libraries offer quiet places to study. Shared tables also help students work together.")
        try WritingUseCases.save(essay, id: writingID, editedAt: .now, in: resumedArchive)
        let attempt = try WritingUseCases.submit(id: writingID, in: resumedArchive)
        let assessment = ManagedAssessment(client: resumedClient, draft: ManagedAssessmentDraft(writing: attempt))
        await assessment.load()
        let option = try XCTUnwrap(assessment.option)
        await assessment.submit(reviewed: option)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while assessment.jobs.contains(where: \.isActive) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            await assessment.load()
        }
        let completed = try XCTUnwrap(assessment.jobs.first, assessment.issue ?? "Missing pack-funded feedback")
        XCTAssertEqual(completed.executionState, "succeeded")
        XCTAssertNotNil(completed.report)
        let spent: ManagedUsage = try await resumedClient.request("/v1/usage")
        XCTAssertEqual(spent.available, 11)
        XCTAssertEqual(spent.used, 1)

        let plus = try await appStore.buyProduct(identifier: plusID, options: [.appAccountToken(token)])
        _ = try await Self.waitForPurchase(plus.id)
        await resumedStore.retryDelivery()
        XCTAssertEqual(resumedStore.entitlements?.status, .active)
        let finishedPlus = await AppleCommerce.unfinishedTransactions()
        XCTAssertTrue(finishedPlus.isEmpty)
        resumedStore.stop()

        let restoredClient = try await signIn(subject)
        var refundObservation: AppleCommerce.Observation?
        let restoredStore = try Self.postgresStore(for: restoredClient, archive: Self.archive(for: restoredClient)) {
            refundObservation.map { [$0] } ?? []
        }
        await restoredStore.reload()
        await restoredStore.restore()
        XCTAssertEqual(restoredStore.reconciliationStatus, .scheduled)
        let evidence: [String: [String]] = try await restoredClient.request(
            "/fixture/finish-reconciliation", method: .post, headers: ["X-Mola-Test-Key": key]
        )
        await restoredStore.resumeReconciliationIfDue(now: .now.advanced(by: .seconds(4)))
        let deliveryKeys = try XCTUnwrap(evidence["deliveryKeys"])
        XCTAssertEqual(deliveryKeys.count, 3)
        XCTAssertEqual(deliveryKeys.filter { $0.hasPrefix("storekit-\(pack.id)-") }.count, 2)
        XCTAssertEqual(deliveryKeys.filter { $0.hasPrefix("storekit-\(plus.id)-") }.count, 1)
        XCTAssertEqual(restoredStore.reconciliationStatus, .verified)
        XCTAssertEqual(restoredStore.reconciledCredits, 19)
        XCTAssertEqual(restoredStore.entitlements?.status, .active)
        let recovered: ManagedUsage = try await restoredClient.request("/v1/usage")
        XCTAssertEqual(recovered.sources.first { $0.sourceKind == "purchase" }?.available, 11)
        XCTAssertEqual(recovered.sources.first { $0.sourceKind == "subscription" }?.available, 8)
        XCTAssertEqual(recovered.used, 1)
        XCTAssertEqual(recovered.entries.first { $0.jobID == completed.id && $0.kind == "settle" }?.sourceKind, "purchase")

        let purchased = try await receipt(for: pending, using: restoredClient)
        XCTAssertEqual(purchased.state, "purchased")
        let refund = try await Self.refundPurchase(pack, in: appStore)
        XCTAssertEqual(refund.id, pack.id)
        XCTAssertEqual(refund.appAccountToken, token)
        XCTAssertNotEqual(refund.key, pending.key)
        refundObservation = .verified(refund)
        await restoredStore.retryDelivery()
        refundObservation = nil
        XCTAssertNil(restoredStore.reconciledCredits, "A committed refund must invalidate the prior balance")
        await restoredStore.resumeReconciliationIfDue(now: .now.advanced(by: .seconds(4)))
        XCTAssertEqual(restoredStore.reconciledCredits, 8)
        XCTAssertEqual(restoredStore.entitlements?.status, .active)

        let afterRefund = try await signIn(subject)
        let replay = try await receipt(for: refund, using: afterRefund)
        let original = try await receipt(for: pending, using: afterRefund)
        XCTAssertEqual(replay.state, "revoked")
        XCTAssertEqual(original.state, "revoked")
        XCTAssertEqual(replay.deliveryReceipt, purchased.deliveryReceipt)
        XCTAssertEqual(original.deliveryReceipt, purchased.deliveryReceipt)
        let debited: ManagedUsage = try await afterRefund.request("/v1/usage")
        XCTAssertEqual(debited.available, 8)
        XCTAssertEqual(debited.used, 1)
        XCTAssertEqual(debited.entries.filter { $0.kind == "revoke" && $0.sourceKind == "purchase" }.map(\.units), [11])
        let settledReport: ManagedAssessmentJob = try await afterRefund.request("/v1/assessment-jobs/\(completed.id)")
        XCTAssertNotNil(settledReport.report)
        restoredStore.stop()
    }

    @MainActor
    func testDeliversIndependentPackForPeerFeedback() async throws {
        guard let subject = ProcessInfo.processInfo.environment["MOLA_TEST_STOREKIT_PEER_SUBJECT"] else {
            throw XCTSkip("Requires the peer simulator waiting for the same loopback account's first pack.")
        }
        let (configuration, key) = try Self.postgresFixture()
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MolaCommerce", withExtension: "storekit"))
        let appStore = try SKTestSession(contentsOf: fixture)
        appStore.clearTransactions()
        appStore.resetToDefaultState()
        appStore.disableDialogs = true
        defer {
            appStore.clearTransactions()
            appStore.resetToDefaultState()
        }

        let client = try await Self.fixtureSignIn(subject: subject, configuration: configuration, key: key)
        let store = try Self.postgresStore(for: client, archive: Self.archive(for: client))
        defer { store.stop() }
        let before: ManagedUsage = try await client.request("/v1/usage")
        XCTAssertEqual(before.available, 0)
        await store.reload()
        let productID = "test.mola.ai.pack"
        XCTAssertTrue(store.canBuy(productID))
        let token = try XCTUnwrap(store.catalog?.appAccountToken)
        let transaction = try await appStore.buyProduct(identifier: productID, options: [.appAccountToken(token)])
        _ = try await Self.waitForPurchase(transaction.id)
        await store.retryDelivery()
        XCTAssertEqual(store.purchaseState, .awaitingDelivery)
        await store.retryDelivery()
        XCTAssertEqual(store.purchaseState, .delivered)
        XCTAssertEqual(store.entitlements?.status, CommerceEntitlements.Status.none)
        let remaining = await AppleCommerce.unfinishedTransactions()
        XCTAssertTrue(remaining.isEmpty)
        let after: ManagedUsage = try await client.request("/v1/usage")
        let pack = try XCTUnwrap(after.sources.first { $0.sourceKind == "purchase" })
        XCTAssertEqual(pack.available + pack.reserved + pack.used, 12)
    }

    private static func postgresFixture() throws -> (ManagedConfiguration, String) {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOLA_TEST_STOREKIT_POSTGRES_URL"] else {
            throw XCTSkip("Requires a fresh loopback commerce test database on a dedicated simulator.")
        }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.host == "127.0.0.1", url.scheme == "http" else {
            XCTFail("The StoreKit database fixture requires a loopback HTTP origin")
            throw URLError(.unsupportedURL)
        }
        let configuration = try XCTUnwrap(ManagedConfiguration(baseURL: url, allowsLoopback: true))
        return (configuration, try XCTUnwrap(environment["MOLA_TEST_STOREKIT_POSTGRES_KEY"]))
    }

    private static func fixtureSignIn(subject: String, configuration: ManagedConfiguration, key: String) async throws -> ManagedClient {
        let transport = ManagedTransport(configuration: configuration)
        let credentials = ManagedSession(transport: transport)
        let anonymous = ManagedClient(transport: transport, credentials: credentials, binding: nil)
        let session: ManagedSessionResponse = try await anonymous.request(
            "/v1/auth/local", method: .post, body: ["subject": subject], headers: ["X-Mola-Test-Key": key]
        )
        let binding = try await credentials.connect(session)
        return ManagedClient(transport: transport, credentials: credentials, binding: binding)
    }

    @MainActor
    private static func postgresStore(
        for client: ManagedClient, archive: StudyStore,
        additionalObservations: @escaping @MainActor () -> [AppleCommerce.Observation] = { [] }
    ) -> CommerceStore {
        CommerceStore(client: client, archive: archive, readUnfinished: {
            // Only the test client maps Xcode observations into the fixture ledger.
            let observations = await AppleCommerce.unfinishedTransactions() + additionalObservations()
            return observations.map { observation in
                guard case let .verified(local) = observation, local.environment == nil else { return observation }
                return .verified(.init(id: local.id, productID: local.productID, purchaseDate: local.purchaseDate,
                                       appAccountToken: local.appAccountToken, environment: "sandbox",
                                       revokedOrUpgraded: local.revokedOrUpgraded, signed: local.signed, finish: local.finish))
            }
        }, syncAppStore: {})
    }

    private static func waitForPurchase(_ transactionID: UInt64) async throws -> AppleCommerce.Purchase {
        var observed: AppleCommerce.Purchase?
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            let purchases = await AppleCommerce.unfinishedTransactions()
            for case let .verified(candidate) in purchases where candidate.id == transactionID {
                observed = candidate
                break
            }
            if observed == nil { try await Task.sleep(for: .milliseconds(50)) }
        } while observed == nil && ContinuousClock.now < deadline
        return try XCTUnwrap(observed, "StoreKit did not publish the local purchase to the unfinished queue")
    }

    @MainActor
    private static func refundPurchase(_ purchase: StoreKit.Transaction, in appStore: SKTestSession) async throws -> AppleCommerce.Purchase {
        let identifier = try XCTUnwrap(appStore.allTransactions().first { $0.identifier == purchase.id }?.identifier)
        try appStore.refundTransaction(identifier: identifier)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        var observed: AppleCommerce.Purchase?
        repeat {
            if let result = await StoreKit.Transaction.latest(for: purchase.productID),
               case let .verified(refund) = AppleCommerce.Observation(result),
               refund.id == purchase.id, refund.revokedOrUpgraded {
                observed = refund
            } else {
                try await Task.sleep(for: .milliseconds(50))
            }
        } while observed == nil && ContinuousClock.now < deadline
        return try XCTUnwrap(observed, "For the Xcode refund check, enable SKIncludeConsumableInAppPurchaseHistory in the test app")
    }

    @MainActor
    private static func archive(for client: ManagedClient) throws -> StudyStore {
        let owner = try XCTUnwrap(client.binding?.accountID)
        return try AppServices.makeManagedStudyStore(accountID: owner, origin: client.transport.configuration.baseURL)
    }

    private static func fixtureClient() async throws -> ManagedClient {
        let url = try XCTUnwrap(URL(string: "https://\(UUID().uuidString.lowercased()).storekit.invalid"))
        let config = try XCTUnwrap(ManagedConfiguration(baseURL: url, allowsLoopback: false))
        let connection = URLSessionConfiguration.ephemeral
        connection.protocolClasses = [CommerceFixtureProtocol.self]
        let transport = ManagedTransport(configuration: config, session: URLSession(configuration: connection))
        let credentials = ManagedSession(transport: transport)
        let binding = try await credentials.connect(ManagedSessionResponse(
            accountID: UUID(), authEpoch: 1, sessionID: UUID(), accessToken: "fixture-access", refreshToken: "fixture-refresh",
            accessExpiresAt: .now.addingTimeInterval(600), authenticatedAt: .now
        ))
        return ManagedClient(transport: transport, credentials: credentials, binding: binding)
    }
}

private final class CommerceFixtureProtocol: URLProtocol, @unchecked Sendable {
    enum DeliveryReply { case disconnected, receipt(String) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entitlementReads = 0
    nonisolated(unsafe) private static var submissionKeys: [String] = []
    nonisolated(unsafe) private static var deliveryReplies: [DeliveryReply] = []
    nonisolated(unsafe) private static var salesEnabled = true
    nonisolated(unsafe) private static var restoreReads: (status: String, membership: String, available: Int)?
    nonisolated(unsafe) private static var restoreSubmissions = 0
    private static let reconciliationID = "7565F745-416D-463F-B46A-9CF6394F4DFC"

    static var deliveryKeys: [String] { lock.withLock { submissionKeys } }
    static var deliveries: Int { deliveryKeys.count }
    static var restores: Int { lock.withLock { restoreSubmissions } }

    static func allowSales(_ enabled: Bool) { lock.withLock { salesEnabled = enabled } }

    static func replyToDeliveries(_ replies: [DeliveryReply]) { lock.withLock { deliveryReplies = replies } }

    static func restoreStatus(_ status: CommerceReconcileResponse.Status, membership: CommerceEntitlements.Status, available: Int) {
        lock.withLock { restoreReads = (status.rawValue, membership.rawValue, available) }
    }

    static func reset() {
        lock.withLock {
            entitlementReads = 0
            submissionKeys = []
            deliveryReplies = []
            salesEnabled = true
            restoreReads = nil
            restoreSubmissions = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let status: Int
        let body: String
        switch url.path {
        case "/v1/commerce/catalog":
            let enabled = Self.lock.withLock { Self.salesEnabled }
            status = 200
            body = """
                {"enabled":\(enabled),"environment":"sandbox","appAccountToken":"98272577-F596-4778-8324-17503B302E5C",
                 "products":[{"id":"test.mola.ai.pack","plan":"credits","includedCredits":12,"policyVersion":1}]}
                """
        case "/v1/entitlements":
            if let sample = Self.lock.withLock({ Self.restoreReads }) {
                status = 200
                body = "{\"environment\":\"sandbox\",\"status\":\"\(sample.membership)\",\"verification\":\"verified\"}"
                break
            }
            let first = Self.lock.withLock {
                Self.entitlementReads += 1
                return Self.entitlementReads == 1
            }
            status = first ? 200 : 503
            body = first ? """
                {"environment":"sandbox","status":"active","verification":"verified","expiresAt":1800000000000,
                 "verifiedAt":1790000000000,"willAutoRenew":true}
                """ : "{}"
        case "/v1/commerce/reconcile":
            let progress = Self.lock.withLock { () -> String? in
                if request.httpMethod == "POST", Self.restoreReads != nil {
                    Self.restoreSubmissions += 1
                    Self.restoreReads?.status = "scheduled"
                }
                return Self.restoreReads?.status
            }
            status = progress == nil ? 404 : (request.httpMethod == "POST" ? 202 : 200)
            body = progress.map { "{\"status\":\"\($0)\",\"reconciliationID\":\"\(Self.reconciliationID)\"}" } ?? "{}"
        case "/v1/usage":
            let count = Self.lock.withLock { Self.restoreReads?.available ?? 0 }
            status = 200
            body = "{\"available\":\(count),\"reserved\":0,\"used\":4,\"sources\":[],\"entries\":[]}"
        case "/v1/commerce/transactions":
            let reply: DeliveryReply? = Self.lock.withLock {
                Self.submissionKeys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
                return Self.deliveryReplies.isEmpty ? nil : Self.deliveryReplies.removeFirst()
            }
            switch reply {
            case .disconnected:
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            case let .receipt(receipt):
                status = 200
                body = receipt
            case nil:
                status = 500
                body = "{}"
            }
        default:
            status = 500
            body = "{}"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
