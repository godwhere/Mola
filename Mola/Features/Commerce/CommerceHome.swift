import StoreKit
import SwiftUI
import UIKit

struct CommerceHome: View {
    let store: CommerceStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var chosenProduct: CommerceProduct?
    @State private var presentPurchase = false
    @State private var confirmClearingApproval = false
    @State private var managementIssue: String?

    var body: some View {
        MolaScreen(title: "Plus 与 AI 次数包", subtitle: "用当前雅思魔啦账号查看订阅或购买", section: .account) {
            membership
            if let catalog = store.catalog {
                if catalog.enabled {
                    let plans = catalog.products.filter { $0.plan != .credits }
                    let extras = catalog.products.filter { $0.plan == .credits }
                    if !plans.isEmpty {
                        heading("Plus 订阅")
                        ForEach(plans) { product in productCard(product) }
                    }
                    if !extras.isEmpty {
                        heading("独立 AI 次数包")
                        ForEach(extras) { product in productCard(product) }
                    }
                } else {
                    MolaCard {
                        Text("当前没有开放购买的商品。")
                            .font(.subheadline).foregroundStyle(MolaTheme.muted)
                    }
                }
            }
            if let message = store.purchaseState.message {
                MolaCard(tint: MolaTheme.pale) {
                    Text(message).font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                }
            }
            if let message = store.statusMessage ?? managementIssue {
                Label(message, systemImage: "info.circle").font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            controls
            policies
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await store.refreshAccountStatus()
            while !Task.isCancelled {
                await store.resumeReconciliationIfDue()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .refreshable { await store.reload() }
        .confirmationDialog("确认购买账号", isPresented: $presentPurchase, titleVisibility: .visible) {
            if let selected = chosenProduct, let price = store.products[selected.id]?.displayPrice, store.canBuy(selected.id) {
                Button("前往 App Store 购买 · \(price)") {
                    Task { await store.purchase(selected.id) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let selected = chosenProduct {
                Text("\(selected.plan.title) 将交付给账号 \(accountSuffix)。金额与续订条款以 App Store 确认页为准。")
            }
        }
        .confirmationDialog("清除购买等待提示？", isPresented: $confirmClearingApproval, titleVisibility: .visible) {
            Button("清除等待提示") { store.clearPendingApproval() }
            Button("返回", role: .cancel) {}
        } message: {
            Text("请在确认 Apple 已拒绝或取消这笔申请后清除提示。App Store 之后送达的交易仍会核验。")
        }
    }

    private var membership: some View {
        MolaCard(tint: MolaTheme.pale) {
            VStack(alignment: .leading, spacing: 8) {
                Label(store.entitlementsNeedVerification ? "会员状态待核验" : store.entitlements?.status.title ?? "当前会员状态",
                      systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline).foregroundStyle(MolaTheme.primaryText)
                Text("雅思魔啦账号 \(accountSuffix)")
                    .font(.footnote).foregroundStyle(MolaTheme.muted)
                if let message = store.reconciliationStatus.message {
                    Text(message).font(.footnote).foregroundStyle(MolaTheme.muted)
                }
                if let balance = store.reconciledCredits {
                    Text("可用 AI 次数 \(balance)").font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                }
                if let entitlement = store.entitlements {
                    if let expiration = entitlement.expiresDate {
                        let title = store.entitlementsNeedVerification ? "上次记录的服务截止" : "服务截止"
                        Text("\(title) \(expiration.formatted(date: .abbreviated, time: .shortened))")
                            .font(.subheadline).foregroundStyle(MolaTheme.primaryText)
                    }
                    if !store.entitlementsNeedVerification, entitlement.status == .active, let renewed = entitlement.willAutoRenew {
                        Text(renewed ? "自动续订已开启" : "自动续订已关闭，已付服务期继续有效")
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                    }
                    if store.entitlementsNeedVerification {
                        if let date = entitlement.verificationDate {
                            Text("上次核验 \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(MolaTheme.muted)
                        } else if let date = store.entitlementsReadAt {
                            Text("上次读取 \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(MolaTheme.muted)
                        }
                    }
                } else if store.loading {
                    ProgressView("正在读取")
                        .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func productCard(_ contract: CommerceProduct) -> some View {
        MolaCard {
            VStack(alignment: .leading, spacing: 9) {
                if let product = store.products[contract.id] {
                    Text(product.displayName).font(.headline).foregroundStyle(MolaTheme.primaryText)
                    Text(product.displayPrice).font(.title2.bold()).foregroundStyle(MolaTheme.primaryText)
                } else {
                    Text(contract.plan.title).font(.headline).foregroundStyle(MolaTheme.primaryText)
                }
                Text(contract.plan.billingDescription)
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                Text(contract.plan == .credits ? "\(contract.includedCredits) 次文字评估"
                     : "每个服务月 \(contract.includedCredits) 次文字评估")
                    .font(.subheadline).foregroundStyle(MolaTheme.muted)
                if store.products[contract.id] != nil {
                    MolaButton("选择\(contract.plan.title)") {
                        chosenProduct = contract
                        presentPurchase = true
                    }
                    .disabled(!store.canBuy(contract.id))
                } else {
                    Text("当前商店没有返回可售价格")
                        .font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            MolaSecondaryButton(store.restoring ? "正在核对购买" : "恢复购买", icon: "arrow.clockwise") {
                Task { await store.restore() }
            }
            .disabled(store.restoring || store.purchaseState == .purchasing || store.catalog?.environment == nil)

            MolaSecondaryButton("管理 App Store 订阅", icon: "gearshape") {
                Task { await manageSubscriptions() }
            }

            if store.purchaseState == .awaitingDelivery || store.purchaseState == .unverified {
                MolaSecondaryButton("重试交易核验", icon: "checkmark.shield") {
                    Task { await store.retryDelivery() }
                }
            }
            if store.purchaseState == .pending {
                MolaSecondaryButton("结束本机等待提示") { confirmClearingApproval = true }
            }
            MolaSecondaryButton("刷新会员与商品", icon: "arrow.clockwise") {
                Task { await store.reload() }
            }
            .disabled(store.loading)
        }
    }

    @ViewBuilder
    private var policies: some View {
        if let terms = store.catalog?.termsURL, let privacy = store.catalog?.privacyURL {
            HStack(spacing: 20) {
                Link("使用条款", destination: terms)
                Link("隐私政策", destination: privacy)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(MolaTheme.link)
            .frame(minHeight: 44)
        }
    }

    private var accountSuffix: String { String(store.accountID.uuidString.suffix(8)) }

    private func heading(_ text: String) -> some View {
        Text(text).font(.headline).foregroundStyle(MolaTheme.primaryText).accessibilityAddTraits(.isHeader)
    }

    private func manageSubscriptions() async {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else {
            managementIssue = "暂时无法打开 App Store 订阅管理。"
            return
        }
        do {
            try await AppStore.showManageSubscriptions(in: scene)
            managementIssue = nil
        } catch {
            managementIssue = "暂时无法打开 App Store 订阅管理。"
        }
    }
}
