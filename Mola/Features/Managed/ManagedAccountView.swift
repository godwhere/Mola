import AuthenticationServices
import SwiftUI

struct ManagedAccountView: View {
    let workplace: ManagedWorkspace
    let personal: StudyStore

    @State private var confirmations = false

    var body: some View {
        MolaScreen(title: "账号与云服务", subtitle: "保留本机学习档案，可选用账号服务。", section: .account) {
            if let binding = workplace.binding, let cloud = workplace.cloudStore {
                MolaCard(tint: MolaTheme.pale) {
                    Label("已登录", systemImage: "checkmark.circle")
                        .font(.headline)
                    Text("账号 \(binding.accountID.uuidString.prefix(8))")
                        .font(.subheadline)
                    if let environment = workplace.capabilities?.environment, environment != "production" {
                        Text(environment == "local" ? "本机联调环境" : "内部验证环境")
                            .font(.footnote).foregroundStyle(MolaTheme.muted)
                    }
                }
                MolaButton(workplace.usingCloud ? "回到本机档案" : "使用云账号档案", icon: "person.crop.rectangle") {
                    workplace.selectCloud(!workplace.usingCloud)
                }
                .accessibilityIdentifier("managed.selectArchive")
                if workplace.capabilities?.sync == true {
                    NavigationLink {
                        ManagedSyncStatusView(workplace: workplace, personal: personal, store: cloud)
                    } label: {
                        MolaRow("云同步与迁移", subtitle: "选择范围、查看待同步和冲突", icon: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityIdentifier("managed.sync")
                }
                if workplace.showsAssessment, let client = workplace.accountClient {
                    NavigationLink {
                        ManagedUsageView(client: client)
                    } label: {
                        MolaRow("AI 服务额度", subtitle: "可用、处理中与已使用", icon: "sparkles")
                    }
                    .accessibilityIdentifier("managed.usage")
                }
                if let commerce = workplace.commerce {
                    NavigationLink {
                        CommerceHome(store: commerce)
                    } label: {
                        MolaRow("Plus 与订阅管理", icon: "creditcard")
                    }
                    .accessibilityIdentifier("managed.commerce")
                }
                NavigationLink {
                    ManagedAccountDataView(workplace: workplace, store: cloud, personal: personal)
                } label: {
                    MolaRow("云端数据与账号注销", icon: "lock.shield")
                }
                .accessibilityIdentifier("managed.accountData")

                if confirmations {
                    MolaCard(tint: MolaTheme.peach) {
                        let queued = cloud.state.managedSync?.queue.count ?? 0
                        Text("退出后该账号在本机的档案仍可在重新登录时访问。")
                            .font(.subheadline)
                        if queued > 0 {
                            Text("还有 \(queued) 项待同步。 可先同步再退出。").font(.footnote)
                        }
                        MolaSecondaryButton("确认退出") { Task { await workplace.signOut() } }
                        Button("返回") { confirmations = false }
                    }
                } else {
                    MolaSecondaryButton("退出当前账号") { confirmations = true }
                }
            } else if workplace.capabilities?.identity == true,
                      workplace.capabilities?.appleSignIn == true || workplace.hasLocalSignIn {
                if workplace.capabilities?.appleSignIn == true {
                    MolaCard {
                        Text("使用 Apple 账号登录").font(.headline)
                        Text("登录后可在下一步选择同步范围。").font(.subheadline)
                        ManagedAppleSignInButton(workplace: workplace, purpose: .signIn)
                    }
                }
                if workplace.hasLocalSignIn { ManagedLocalSignInForm(workplace: workplace) }
                if workplace.capabilities?.registration == false {
                    Text("当前可登录已有账号。新账号注册暂缓。")
                        .font(.footnote).foregroundStyle(MolaTheme.muted)
                }
            } else {
                MolaCard {
                    Text("账号服务暂不可用").font(.headline)
                    Text("可继续使用本机档案。").font(.subheadline)
                }
                MolaSecondaryButton("重新检查服务") { Task { await workplace.open() } }
            }
            if let receipt = workplace.deletionReceipt {
                NavigationLink {
                    ManagedDeletionReceiptView(workplace: workplace, receipt: receipt)
                } label: {
                    MolaRow("查看注销进度", icon: "checkmark.shield")
                }
                .accessibilityIdentifier("managed.deletionReceipt")
            }
            if let notice = workplace.notice { Text(notice).font(.footnote).foregroundStyle(MolaTheme.link) }
            LearningInlineIssue(error: workplace.issue)
        }
        .buttonStyle(.plain)
        .task {
            workplace.loadDeletionReceipt(personal: personal)
            if workplace.capabilities == nil { await workplace.open() }
        }
    }
}

struct ManagedLocalSignInForm: View {
    private enum Field: Hashable { case subject, key }

    let workplace: ManagedWorkspace
    var reauthenticate = false
    @State private var subject = ""
    @State private var key = ""
    @FocusState private var field: Field?

    var body: some View {
        MolaCard(tint: MolaTheme.blue) {
            Text(reauthenticate ? "重新验证本机联调账号" : "本机联调账号").font(.headline)
            TextField("测试账号名称", text: $subject).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("managed.localSubject")
                .focused($field, equals: .subject)
                .submitLabel(.next)
                .onSubmit { field = .key }
            SecureField("联调密钥", text: $key)
                .accessibilityIdentifier("managed.localKey")
                .focused($field, equals: .key)
                .submitLabel(.go)
                .onSubmit(submit)
            MolaSecondaryButton(reauthenticate ? "重新验证" : "登录联调账号", action: submit)
            .accessibilityIdentifier("managed.localSignIn")
            .disabled(!canSubmit)
        }
    }

    private var canSubmit: Bool {
        !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !key.isEmpty && !workplace.working
    }

    private func submit() {
        guard canSubmit else { return }
        let name = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = key
        key = ""
        field = nil
        Task { await workplace.signInLocally(subject: name, key: secret, reauthenticate: reauthenticate) }
    }
}

struct ManagedAppleSignInButton: View {
    let workplace: ManagedWorkspace
    let purpose: ManagedAuthenticationPurpose
    @Environment(\.colorScheme) private var colors
    @State private var challenge: ManagedChallenge?
    @State private var preparing = false
    @State private var error: String?

    var body: some View {
        if let challenge, challenge.expiresAt > .now {
            SignInWithAppleButton(.signIn) { request in
                request.nonce = challenge.nonce
                request.state = challenge.state
            } onCompletion: { result in
                receive(result, from: challenge)
            }
            .signInWithAppleButtonStyle(colors == .dark ? .white : .black)
            .frame(height: 49)
            .disabled(workplace.working)
        } else {
            MolaSecondaryButton(preparing ? "正在准备" : "准备 Apple 登录") { Task { await prepare() } }
                .disabled(preparing)
        }
        LearningInlineIssue(error: error)
    }

    private func prepare() async {
        preparing = true
        defer { preparing = false }
        do {
            challenge = try await workplace.challenge(for: purpose)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func receive(_ result: Result<ASAuthorization, Error>, from request: ManagedChallenge) {
        challenge = nil
        do {
            guard let credential = try result.get().credential as? ASAuthorizationAppleIDCredential,
                  request.expiresAt > .now, credential.state == request.state,
                  let rawToken = credential.identityToken, let token = String(data: rawToken, encoding: .utf8),
                  let rawCode = credential.authorizationCode, let code = String(data: rawCode, encoding: .utf8) else {
                throw ManagedError(status: nil, code: "INVALID_APPLE_CREDENTIAL")
            }
            let exchange = ManagedAppleExchange(
                challengeID: request.challengeID, identityToken: token, authorizationCode: code, state: request.state
            )
            Task { await workplace.exchange(exchange, for: purpose) }
        } catch let cancelled as ASAuthorizationError where cancelled.code == .canceled {
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
