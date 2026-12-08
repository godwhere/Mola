import SwiftUI

struct AISettingsView: View {
    @Environment(\.managedWorkspace) private var workplace
    private enum Mode: String {
        case local, personal
    }

    private struct ConnectionTest: Identifiable {
        var id: UUID { credential.bindingID }
        let profileID: UUID
        let credential: PersonalProviderCredential
    }

    let store: StudyStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var mode = Mode.local
    @State private var name = ""
    @State private var baseURL = ""
    @State private var model = ""
    @State private var key = ""
    @State private var retention = ""
    @State private var reminder = ""
    @State private var hasSavedKey = false
    @State private var isEnabled = false
    @State private var confirmClear = false
    @State private var pendingTest: ConnectionTest?
    @State private var activeTestID: UUID?
    @State private var testTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    var body: some View {
        MolaScreen(title: "AI 接入与控制", subtitle: "个人服务可按需启用", section: .account) {
            MolaCard(tint: isEnabled ? MolaTheme.pale : MolaTheme.surface) {
                Label(isEnabled ? "个人服务已启用" : "仅使用本地反馈",
                      systemImage: isEnabled ? "checkmark.circle" : "internaldrive")
                    .font(.headline)
                Text("本月口语反馈请求 \(SpeakingAssessmentModel.requestsThisMonth(in: store)) 次")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.muted)
            }
            Picker("接入方式", selection: $mode) {
                Text("仅本地反馈").tag(Mode.local)
                Text("个人配置服务").tag(Mode.personal)
            }
            .pickerStyle(.segmented)
            .disabled(activeTestID != nil)

            if mode == .personal {
                configurationForm
                MolaCard(tint: MolaTheme.pale) {
                    Label("口语文本反馈", systemImage: "text.bubble")
                        .font(.headline)
                    Text("提交前逐次确认题卡和文本的接收方。录音与密钥保存在本机。")
                        .font(.subheadline)
                        .foregroundStyle(MolaTheme.muted)
                }
                if activeTestID == nil {
                    MolaButton("测试并保存", icon: "checkmark") { prepareTest() }
                } else {
                    ProgressView("正在测试接入")
                    MolaSecondaryButton("取消测试") { cancelTest() }
                }
            } else if isEnabled {
                MolaButton("停用个人服务") { disable() }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.error)
            } else if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(MolaTheme.link)
            }

            if hasSavedKey {
                Button("清除个人配置与密钥", role: .destructive) { confirmClear = true }
                    .frame(minHeight: 44)
                    .disabled(activeTestID != nil)
            }
            if let workplace, workplace.showsAssessment, let client = workplace.accountClient {
                NavigationLink {
                    ManagedUsageView(client: client)
                } label: {
                    MolaRow("托管服务额度", subtitle: "在口语或写作结果中选择单次提交", icon: "sparkles")
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: store.replacementCount) { loadConfiguration() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, activeTestID != nil { cancelTest() }
        }
        .onDisappear {
            if activeTestID != nil { cancelTest() }
        }
        .sheet(item: $pendingTest) { test in
            connectionConsentSheet(test)
        }
        .confirmationDialog("清除个人配置与密钥？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除配置与密钥", role: .destructive) { clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("之后可重新配置服务。学习记录仍可在本机查看。")
        }
    }

    private var configurationForm: some View {
        MolaCard {
            Text("Chat Completions 兼容服务").font(.headline)
            configField("服务名称") {
                TextField("例如 我的口语反馈服务", text: $name)
            }
            configField("模型名称") {
                TextField("填写支持 JSON 输出的模型", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            configField("HTTPS Base URL") {
                TextField("https://api.example.com/v1", text: $baseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            configField("API Key") {
                SecureField(hasSavedKey ? "••••••••  已存储" : "输入你的密钥", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            configField("服务的数据保留方式（选填）") {
                TextField("按服务的数据政策填写", text: $retention, axis: .vertical)
                    .lineLimit(1...4)
            }
            configField("每月请求提醒（选填）") {
                TextField("例如 20", text: $reminder).keyboardType(.numberPad)
            }
            Text("用量提醒按本机提交次数计算。实际用量以服务方为准。")
                .font(.footnote)
                .foregroundStyle(MolaTheme.muted)
        }
        .disabled(activeTestID != nil)
    }

    private func configField<Field: View>(_ title: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MolaTheme.muted)
                .accessibilityHidden(true)
            field()
                .font(.body)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(MolaTheme.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(MolaTheme.line).allowsHitTesting(false)
                }
                .accessibilityLabel(title)
        }
    }

    private func connectionConsentSheet(_ test: ConnectionTest) -> some View {
        ProviderConnectionConfirmation(configuration: test.credential.configuration) {
            pendingTest = nil
            startTest(test)
        }
    }

    private func loadConfiguration() {
        do {
            try SpeakingUseCases.recoverInterruptedAssessments(in: store)
            if let stored = try PersonalProviderKeychain.load(profileID: store.state.profile.id) {
                let config = stored.configuration
                name = config.name
                baseURL = config.baseURL.absoluteString
                model = config.model
                retention = config.retentionDescription
                reminder = config.monthlyRequestReminder.map(String.init) ?? ""
                isEnabled = stored.isEnabled
                hasSavedKey = true
                mode = isEnabled ? .personal : .local
                key = ""
            } else {
                resetForm()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func prepareTest() {
        errorMessage = nil
        statusMessage = nil
        let profileID = store.state.profile.id
        do {
            let reminderText = reminder.trimmingCharacters(in: .whitespacesAndNewlines)
            let reminderLimit = Int(reminderText)
            guard reminderText.isEmpty || reminderLimit != nil else { throw PersonalProviderError.invalidConfiguration }
            let configuration = try PersonalProviderConfiguration(
                name: name, baseAddress: baseURL, model: model, retention: retention, monthlyReminder: reminderLimit
            )
            let supplied = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let apiKey: String
            if supplied.isEmpty {
                guard let stored = try PersonalProviderKeychain.load(profileID: profileID),
                      stored.configuration.endpoint == configuration.endpoint else { throw PersonalProviderError.missingKey }
                apiKey = stored.apiKey
            } else {
                apiKey = supplied
            }
            pendingTest = ConnectionTest(
                profileID: profileID,
                credential: PersonalProviderCredential(bindingID: UUID(), configuration: configuration,
                                                        apiKey: apiKey, isEnabled: true)
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startTest(_ test: ConnectionTest) {
        guard activeTestID == nil, test.profileID == store.state.profile.id else { return }
        activeTestID = test.id
        SpeakingWorkRegistry.shared.register(id: test.id, isAssessment: true) { cancelTest() }
        testTask = Task { @MainActor in
            defer {
                if activeTestID == test.id { endTest() }
            }
            do {
                try await ChatCompletionsAssessmentProvider().testConnection(credential: test.credential)
                try Task.checkCancellation()
                guard store.state.profile.id == test.profileID, activeTestID == test.id else { return }
                SpeakingWorkRegistry.shared.unregister(test.id)
                SpeakingWorkRegistry.shared.cancelAssessments()
                try PersonalProviderKeychain.save(test.credential, profileID: test.profileID)
                hasSavedKey = true
                isEnabled = true
                key = ""
                statusMessage = "测试通过，个人服务已保存"
            } catch is CancellationError {
                return
            } catch AssessmentTransportError.outcomeUnknown {
                errorMessage = "测试结果未知，配置尚未保存。可查看服务用量后再试。"
            } catch let AssessmentTransportError.failed(reason) {
                errorMessage = reason.message
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func endTest() {
        if let activeTestID { SpeakingWorkRegistry.shared.unregister(activeTestID) }
        activeTestID = nil
        testTask = nil
    }

    private func cancelTest() {
        testTask?.cancel()
        endTest()
        statusMessage = nil
        errorMessage = "已取消测试。服务可能已计入用量。"
    }

    private func disable() {
        errorMessage = nil
        statusMessage = nil
        do {
            let profileID = store.state.profile.id
            if var stored = try PersonalProviderKeychain.load(profileID: profileID) {
                SpeakingWorkRegistry.shared.cancelAssessments()
                stored.isEnabled = false
                try PersonalProviderKeychain.save(stored, profileID: profileID)
            }
            isEnabled = false
            mode = .local
            key = ""
            statusMessage = "已停用个人服务"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clear() {
        errorMessage = nil
        statusMessage = nil
        do {
            SpeakingWorkRegistry.shared.cancelAssessments()
            try PersonalProviderKeychain.clear(profileID: store.state.profile.id)
            resetForm()
            statusMessage = "已清除本机配置与密钥"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetForm() {
        mode = .local
        name = ""
        baseURL = ""
        model = ""
        retention = ""
        reminder = ""
        key = ""
        hasSavedKey = false
        isEnabled = false
    }
}

struct ProviderConnectionConfirmation: View {
    let configuration: PersonalProviderConfiguration
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MolaScreen(title: "确认测试接入", section: .account) {
                MolaCard {
                    Text(configuration.name).font(.headline)
                    Text(verbatim: configuration.endpoint.absoluteString)
                        .font(.footnote)
                        .textSelection(.enabled)
                    Text("发送固定测试文本「Connectivity test for Mola.」，验证模型能返回 JSON。测试可能产生少量 API 用量。")
                        .font(.subheadline)
                    Text(configuration.retention)
                        .font(.footnote)
                        .foregroundStyle(MolaTheme.muted)
                }
                MolaButton("发送测试并保存配置") {
                    confirm()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

}
