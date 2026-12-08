import Foundation
import Observation

@MainActor
@Observable
final class ManagedAssessment {
    private struct Consent: Encodable, Sendable {
        let attemptID: UUID
        let taskKind: ManagedAssessmentDraft.Kind
        let inputHash: String
        let policyVersion: Int
        let recipientID: String
        let purpose: String
        let routingFingerprint: String
        var fields = ["prompt", "text"]
        var mediaIDs: [UUID] = []
    }

    private struct Input: Encodable, Sendable {
        let consentID: UUID
        let inputHash: String
        let taskKind: ManagedAssessmentDraft.Kind
        let policyVersion: Int
        let attemptID: UUID
        let contentID: String
        let contentVersion: Int
        let revisionID: UUID?
        let prompt: String
        let text: String
        var mediaIDs: [UUID] = []
    }

    private struct Job: Encodable, Sendable {
        let inputID: UUID
        let attemptID: UUID
        let inputHash: String
        let taskKind: ManagedAssessmentDraft.Kind
        let policyVersion: Int
        let consentID: UUID
    }

    private struct RevocableConsent: Decodable, Sendable {
        let consentID: UUID
        let jobID: UUID?
        let policyVersion: Int
        let recipientID: String
        let routingFingerprint: String?
    }

    private struct Jobs: Decodable, Sendable {
        let items: [ManagedAssessmentJob]
        let revocableConsents: [RevocableConsent]?
    }

    private struct Withdrawal: Decodable, Sendable {
        let consentID: UUID
        let revoked: Bool
        let job: ManagedAssessmentJob?
    }

    private struct ConsentReceipt: Decodable, Sendable { let consentID: UUID; let revoked: Bool? }
    private struct InputReceipt: Decodable, Sendable { let inputID: UUID; let inputHash: String }

    let draft: ManagedAssessmentDraft
    @ObservationIgnored private let client: ManagedClient

    private(set) var option: ManagedAssessmentOption?
    private(set) var usage: ManagedUsage?
    private(set) var jobs: [ManagedAssessmentJob] = []
    private var revocableConsents: [RevocableConsent] = []
    private(set) var loaded = false
    private(set) var working = false
    private(set) var withdrewConsent = false
    private(set) var issue: String?

    init(client: ManagedClient, draft: ManagedAssessmentDraft) {
        self.client = client
        self.draft = draft
    }

    var maySubmit: Bool {
        loaded && !working && option?.routingFingerprint != nil && option?.permits(draft) == true
            && !jobs.contains(where: { $0.isActive || $0.executionState == "succeeded" })
    }

    var canWithdraw: Bool { !revocableConsents.isEmpty }
    var hasUnfinishedSubmission: Bool { revocableConsents.contains { $0.jobID == nil } }

    func load() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            try await readJobs()
            try await readOptions()
            usage = try await client.request("/v1/usage")
            loaded = true
            issue = nil
        } catch { report(error) }
    }

    func submit(reviewed option: ManagedAssessmentOption) async {
        guard let routing = option.routingFingerprint, routing == self.option?.routingFingerprint else {
            report(ManagedError(status: 409, code: "consent_required"))
            return
        }
        guard maySubmit, let binding = client.binding else { return }
        working = true
        withdrewConsent = false
        defer { working = false }
        let receiptKey = intentKey(accountID: binding.accountID, policy: option.policyVersion,
                                   recipient: option.recipientID, routing: routing)
        let defaults = UserDefaults.standard
        do {
            try await readJobs()
            guard !jobs.contains(where: { $0.isActive || $0.executionState == "succeeded" }) else {
                defaults.removeObject(forKey: receiptKey)
                return
            }
            let intent = defaults.string(forKey: receiptKey) ?? UUID().uuidString.lowercased()
            defaults.set(intent, forKey: receiptKey)
            let consent: ConsentReceipt = try await client.request("/v1/consents", method: .post,
                body: Consent(attemptID: draft.attemptID, taskKind: draft.kind, inputHash: draft.hash,
                              policyVersion: option.policyVersion, recipientID: option.recipientID, purpose: option.purpose,
                              routingFingerprint: routing),
                headers: ["Idempotency-Key": intent + "-consent"])
            guard consent.revoked != true else { throw ManagedError(status: 409, code: "consent_required") }
            if !revocableConsents.contains(where: { $0.consentID == consent.consentID }) {
                revocableConsents.append(RevocableConsent(consentID: consent.consentID, jobID: nil,
                                                          policyVersion: option.policyVersion, recipientID: option.recipientID,
                                                          routingFingerprint: routing))
            }
            let input: InputReceipt = try await client.request("/v1/assessment-inputs", method: .post,
                body: Input(consentID: consent.consentID, inputHash: draft.hash, taskKind: draft.kind,
                            policyVersion: option.policyVersion, attemptID: draft.attemptID, contentID: draft.contentID,
                            contentVersion: draft.contentVersion, revisionID: draft.revisionID, prompt: draft.prompt, text: draft.text),
                headers: ["Idempotency-Key": intent + "-input"])
            guard input.inputHash == draft.hash else { throw ManagedError.changed }
            let job: ManagedAssessmentJob = try await client.request("/v1/assessment-jobs", method: .post,
                body: Job(inputID: input.inputID, attemptID: draft.attemptID, inputHash: draft.hash, taskKind: draft.kind,
                          policyVersion: option.policyVersion, consentID: consent.consentID),
                headers: ["Idempotency-Key": intent + "-job"])
            try record(job)
            defaults.removeObject(forKey: receiptKey)
            if let index = revocableConsents.firstIndex(where: { $0.consentID == consent.consentID }) {
                revocableConsents[index] = RevocableConsent(consentID: consent.consentID, jobID: job.id,
                                                             policyVersion: option.policyVersion, recipientID: option.recipientID,
                                                             routingFingerprint: routing)
            }
            issue = nil
            await refreshUsage()
        } catch {
            if let failure = error as? ManagedError, failure.status != nil {
                if ["consent_invalid", "consent_required", "input_expired", "input_invalid",
                    "input_not_ready", "policy_changed", "quota_exhausted"].contains(failure.code) {
                    defaults.removeObject(forKey: receiptKey)
                }
                try? await readJobs()
                if ["consent_required", "policy_changed"].contains(failure.code) {
                    self.option = nil
                    try? await readOptions()
                }
                if failure.code == "quota_exhausted" { await refreshUsage() }
            }
            report(error)
        }
    }

    func track() async {
        while jobs.contains(where: \.isActive) && !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(3))
                guard !working else { continue }
                working = true
                defer { working = false }
                try await readJobs(refreshTerminalUsage: true)
                issue = nil
            } catch {
                report(error)
                if error is CancellationError || (error as? ManagedError)?.retryable != true { return }
            }
        }
    }

    func cancel(_ job: ManagedAssessmentJob) async {
        guard !working, jobs.contains(where: { $0.id == job.id && $0.isActive }) else { return }
        working = true
        defer { working = false }
        do {
            let updated: ManagedAssessmentJob = try await client.request(
                "/v1/assessment-jobs/\(job.id.uuidString.lowercased())/cancel", method: .post
            )
            guard updated.id == job.id else { throw ManagedError.changed }
            try record(updated)
            await refreshUsage()
            issue = nil
        } catch { report(error) }
    }

    func withdraw() async {
        guard !working, canWithdraw, let binding = client.binding else { return }
        working = true
        defer { working = false }
        do {
            for consent in revocableConsents {
                let path = "/v1/consents/\(consent.consentID.uuidString.lowercased())/revoke"
                let receipt: Withdrawal = try await client.request(path, method: .post)
                guard receipt.consentID == consent.consentID, receipt.revoked else { throw ManagedError.changed }
                if let job = receipt.job { try record(job) }
                revocableConsents.removeAll { $0.consentID == consent.consentID }
                UserDefaults.standard.removeObject(forKey: intentKey(accountID: binding.accountID,
                                                                     policy: consent.policyVersion, recipient: consent.recipientID,
                                                                     routing: consent.routingFingerprint))
                UserDefaults.standard.removeObject(forKey: intentKey(accountID: binding.accountID,
                                                                     policy: consent.policyVersion, recipient: consent.recipientID,
                                                                     routing: nil))
            }
            withdrewConsent = true
            await refreshUsage()
            issue = nil
        } catch { report(error) }
    }

    private func intentKey(accountID: UUID, policy: Int, recipient: String, routing: String?) -> String {
        var parts = [client.transport.configuration.baseURL.absoluteString, accountID.uuidString, draft.hash, String(policy), recipient]
        if let routing { parts.append(routing) }
        return "mola.assessment." + ManagedDigest.recordID(parts).uuidString
    }

    private func readOptions() async throws {
        let options: ManagedAssessmentOptions = try await client.request("/v1/assessment-options")
        option = options.available ? options.options.first { $0.taskKind == draft.kind } : nil
    }

    private func readJobs(refreshTerminalUsage: Bool = false) async throws {
        let query = "attemptID=\(draft.attemptID.uuidString.lowercased())&inputHash=\(draft.hash)"
        let history: Jobs = try await client.request("/v1/assessment-jobs?\(query)")
        let latest = history.items.filter(matchesDraft)
        if refreshTerminalUsage && !latest.contains(where: \.isActive) { await refreshUsage() }
        jobs = latest
        revocableConsents = history.revocableConsents ?? []
    }

    private func matchesDraft(_ job: ManagedAssessmentJob) -> Bool {
        job.attemptID == draft.attemptID && job.inputHash == draft.hash && job.taskKind == draft.kind
    }

    private func record(_ job: ManagedAssessmentJob) throws {
        guard matchesDraft(job) else { throw ManagedError.changed }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
            jobs.sort { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
        }
    }

    private func refreshUsage() async {
        if let balance: ManagedUsage = try? await client.request("/v1/usage") { usage = balance }
    }

    private func report(_ error: Error) {
        if !(error is CancellationError) { issue = error.localizedDescription }
    }
}
