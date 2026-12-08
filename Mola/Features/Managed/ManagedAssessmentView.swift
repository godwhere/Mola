import SwiftUI

struct ManagedAssessmentLink: View {
    @Environment(\.managedWorkspace) private var workplace
    let draft: ManagedAssessmentDraft
    var isEarlierVersion = false

    var body: some View {
        if let workplace, workplace.showsAssessment, let client = workplace.accountClient {
            NavigationLink {
                ManagedAssessmentView(client: client, draft: draft)
                    .id(draft.hash)
            } label: {
                MolaRow(isEarlierVersion ? "此版本的托管 AI 文本反馈" : "托管 AI 文本反馈",
                        subtitle: workplace.capabilities?.assessment == true ? "先核对本次作品、接收方和次数" : "查看已有反馈与任务状态",
                        icon: "sparkles")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(isEarlierVersion ? "managed.earlierAssessment" : "managed.assessment")
        }
    }
}

struct ManagedAssessmentView: View {
    @Environment(\.managedWorkspace) private var workplace
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ManagedAssessment
    @State private var confirmSend = false
    @State private var reviewedOption: ManagedAssessmentOption?
    @State private var confirmWithdrawal = false
    @State private var cancelJob: ManagedAssessmentJob?

    init(client: ManagedClient, draft: ManagedAssessmentDraft) {
        _model = State(initialValue: ManagedAssessment(client: client, draft: draft))
    }

    var body: some View {
        MolaScreen(title: "托管 AI 文本反馈", subtitle: model.draft.kind.title, section: .account) {
            if let job = model.jobs.first {
                jobStatus(job)
            }
            if model.canWithdraw { consentControls }
            if model.withdrewConsent {
                Label("已撤回本次授权", systemImage: "checkmark.circle").font(.subheadline)
            }
            if let job = model.jobs.first, let report = job.report {
                feedback(report, job: job)
            }
            if model.loaded, model.option == nil, model.jobs.isEmpty {
                LearningEmptyCard(title: "暂时无法提交", message: "当前账号可继续使用本机复盘。")
            } else if let option = model.option, model.jobs.first?.isActive != true,
                      model.jobs.first?.executionState != "succeeded" {
                disclosure(option)
                if model.usage?.available == 0, let commerce = workplace?.commerce {
                    NavigationLink {
                        CommerceHome(store: commerce)
                    } label: {
                        MolaRow("查看 Plus 与次数包", icon: "creditcard")
                    }
                    .buttonStyle(.plain)
                }
                MolaButton("核对并提交反馈", icon: "arrow.up.circle") {
                    reviewedOption = option
                    confirmSend = true
                }
                    .disabled(!model.maySubmit || model.usage?.available == 0)
                    .accessibilityIdentifier("managed.preflightAssessment")
            } else if !model.loaded, model.issue == nil {
                ProgressView("正在读取反馈与额度")
            }
            LearningInlineIssue(error: model.issue)
            if model.issue != nil {
                MolaSecondaryButton("刷新状态") { Task { await model.load() } }.disabled(model.working)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.load()
        }
        .task(id: model.jobs.first(where: \.isActive)?.id) { await model.track() }
        .alert("同意发送这次作品？", isPresented: $confirmSend, presenting: reviewedOption) { option in
            Button("同意并发送") { Task { await model.submit(reviewed: option) } }
            Button("取消发送", role: .cancel) {}
        } message: { option in
            Text("题目与作品文字将发送给 \(option.recipientName)，预计使用 \(option.units) 次。此提交独立于云同步。")
        }
        .confirmationDialog("取消本次反馈？", isPresented: Binding(get: { cancelJob != nil }, set: {
            if !$0 { cancelJob = nil }
        })) {
            Button("确认取消", role: .destructive) {
                if let cancelJob { Task { await model.cancel(cancelJob) } }
            }
            Button("返回", role: .cancel) {}
        } message: {
            Text("额度以服务端核对结果为准。")
        }
    }

    private var consentControls: some View {
        MolaCard {
            if model.hasUnfinishedSubmission {
                Label("提交尚未完成", systemImage: "clock")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("managed.assessmentPendingConsent")
            }
            let active = model.jobs.contains(where: \.isActive)
            MolaSecondaryButton(active ? "取消任务并撤回授权" : "撤回本次授权") { confirmWithdrawal = true }
                .disabled(model.working)
                .accessibilityIdentifier("managed.revokeAssessmentConsent")
        }
        .confirmationDialog("撤回这次作品授权？", isPresented: $confirmWithdrawal, titleVisibility: .visible) {
            Button("确认撤回", role: .destructive) { Task { await model.withdraw() } }
            Button("返回", role: .cancel) {}
        } message: {
            Text("撤回会清除平台暂存的原文，并取消尚未完成的任务。已交付反馈按已用次数计。接收方已收到的内容适用其保留政策。")
        }
    }

    private func disclosure(_ option: ManagedAssessmentOption) -> some View {
        MolaCard(tint: MolaTheme.pale) {
            Label("本次发送范围", systemImage: "hand.raised").font(.headline)
            LabeledContent("接收方", value: option.recipientName)
            LabeledContent("用途", value: model.draft.kind == .writing ? "写作复盘" : "口语文本复盘")
            LabeledContent("预计使用", value: "\(option.units) 次")
            if let available = model.usage?.available { LabeledContent("可用", value: "\(available) 次") }
            Text("发送题目和已保存的作答文字。口语仅评估文本中的表达。")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
            Text("平台临时输入保留最多 \(option.retention.localInputHours) 小时。\(option.retention.recipient)")
                .font(.footnote).foregroundStyle(MolaTheme.muted)
            if option.routingFingerprint == nil {
                Text("云服务需要更新后才能提交新反馈。").font(.footnote).foregroundStyle(MolaTheme.warning)
            }
            if !option.permits(model.draft) {
                Text("本次文本超出了服务可处理范围。").font(.footnote).foregroundStyle(MolaTheme.warning)
            }
            DisclosureGroup("查看题目与作答原文") {
                Text(model.draft.prompt).textSelection(.enabled)
                Divider()
                Text(model.draft.text).textSelection(.enabled)
            }
        }
        .font(.subheadline)
    }

    private func jobStatus(_ job: ManagedAssessmentJob) -> some View {
        MolaCard(tint: job.isActive ? MolaTheme.pale : MolaTheme.surface) {
            Label(job.stateTitle, systemImage: job.isActive ? "clock" : "text.bubble").font(.headline)
                .accessibilityIdentifier("managed.assessmentState")
            Text(job.meteringTitle).font(.subheadline)
            if let nextReview = job.nextReviewAt {
                LabeledContent("下次核对", value: nextReview.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote)
            }
            if let deadline = job.resolutionDeadline {
                LabeledContent("核对期限", value: deadline.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote)
            }
            if job.isActive && !model.canWithdraw {
                MolaSecondaryButton("取消这次任务") { cancelJob = job }.disabled(model.working)
            }
        }
    }

    private func feedback(_ report: ManagedAssessmentJob.Report, job: ManagedAssessmentJob) -> some View {
        MolaCard {
            Label("文本反馈", systemImage: "doc.text.magnifyingglass").font(.headline)
            if report.provenance["providerID"]?.text == "mola-fixture" || report.provenance["source"]?.text == "fixture" {
                Text("本机联调示例").font(.footnote).foregroundStyle(MolaTheme.muted)
            }
            if job.taskKind == .speaking {
                Text("覆盖组织、用词与语法。发音与流利度请在回听时自评。").font(.footnote)
            }
            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                Divider()
                Text(dimensionTitle(note.dimension)).font(.subheadline.weight(.semibold))
                Text(note.evidence).font(.footnote).foregroundStyle(MolaTheme.muted).textSelection(.enabled)
                Text(note.observation).font(.subheadline)
                Text(note.nextAction).font(.subheadline)
            }
        }
    }

    private func dimensionTitle(_ dimension: String) -> String {
        switch dimension {
        case "taskResponse", "response": "任务回应"
        case "coherence", "cohesion": "连贯与衔接"
        case "organization": "表达组织"
        case "vocabulary": "词汇"
        case "grammar": "语法"
        default: "复盘建议"
        }
    }
}

struct ManagedUsageView: View {
    let client: ManagedClient
    @State private var usage: ManagedUsage?
    @State private var entries: [ManagedUsage.Entry] = []
    @State private var issue: String?
    @State private var loading = false

    var body: some View {
        MolaScreen(title: "AI 服务额度", subtitle: "查看当前账号的次数和使用明细。", section: .account) {
            if let usage {
                HStack(spacing: 8) {
                    MolaMetric(value: String(usage.available), title: "可用")
                    MolaMetric(value: String(usage.reserved), title: "处理中")
                    MolaMetric(value: String(usage.used), title: "已用")
                }
                if let next = usage.nextRefreshAt {
                    MolaCard {
                        LabeledContent("下次订阅周期变化", value: next.formatted(date: .abbreviated, time: .shortened))
                    }
                    .font(.subheadline)
                }
                ForEach(usage.sources, id: \.sourceKind) { source in
                    MolaCard {
                        Text(source.title).font(.headline)
                        LabeledContent("可用", value: "\(source.available) 次")
                        LabeledContent("处理中", value: "\(source.reserved) 次")
                        LabeledContent("已用", value: "\(source.used) 次")
                    }
                    .font(.subheadline)
                }
                if !entries.isEmpty {
                    MolaCard {
                        Text("使用明细").font(.headline)
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent(entry.title, value: "\(entry.units) 次")
                                if let source = entry.source { Text(source) }
                                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                                if let jobID = entry.jobID { Text("任务 \(jobID.uuidString.prefix(8))") }
                            }
                            .font(.footnote)
                            Divider()
                        }
                        if let before = usage.nextEntryID {
                            MolaSecondaryButton("加载较早明细") { Task { await load(before: before) } }
                                .disabled(loading)
                                .accessibilityIdentifier("managed.usageMore")
                        }
                    }
                }
            } else if issue == nil { ProgressView("正在读取额度") }
            LearningInlineIssue(error: issue)
            MolaSecondaryButton("刷新额度") { Task { await load() } }
                .disabled(loading)
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load(before: UUID? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var path = "/v1/usage?entryLimit=25"
        if let before { path += "&beforeEntryID=\(before.uuidString.lowercased())" }
        do {
            let result: ManagedUsage = try await client.request(path)
            if before == nil { entries = result.entries }
            else { entries.append(contentsOf: result.entries) }
            usage = result
            issue = nil
        } catch is CancellationError {
        } catch { issue = error.localizedDescription }
    }
}
