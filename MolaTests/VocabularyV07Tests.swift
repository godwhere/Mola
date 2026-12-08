import AVFoundation
import Foundation
import Testing
@testable import Mola

@MainActor
struct VocabularyV07Tests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func catalogKeepsLegacyIDsAndLinksPronunciationToSenseAndForm() throws {
        let imported = try ImportedLearningCatalog.load()
        let legacyIDs = Set(VocabularyCatalog.groups.flatMap(\.entries).map(\.id))
        #expect(legacyIDs.count == 25)
        #expect(VocabularyCatalog.learningEntries.count == legacyIDs.count + imported.vocabulary.count)
        #expect(VocabularyCatalog.groups.allSatisfy { $0.isValid })
        #expect(VocabularyCatalog.learningEntries.allSatisfy { $0.lexical?.isValid == true })
        let read = try #require(VocabularyCatalog.entry(id: "read"))
        let lexical = try #require(read.lexical)
        #expect(lexical.usages.count == 2)
        #expect(lexical.exercise.usageID == "past")
        for accent in VocabularyAccent.allCases {
            #expect(lexical.pronunciation(accent: accent, usageID: "default")?.ipa == "riːd")
            #expect(lexical.pronunciation(accent: accent, usageID: "past")?.ipa == "red")
            let word = try VocabularyAudioRequest.make(entry: read, usageID: "past", accent: accent, kind: .word)
            let example = try VocabularyAudioRequest.make(entry: read, usageID: "past", accent: accent, kind: .example)
            #expect(word.text == "read")
            #expect(word.ipa == "red")
            #expect(example.text == "I read the whole article yesterday.")
            #expect(example.ipa == "red")
            #expect(word.key != example.key)
        }
        let noun = try #require(VocabularyCatalog.entry(id: "record-noun")?.lexical)
        let verb = try #require(VocabularyCatalog.entry(id: "record-verb")?.lexical)
        #expect(noun.lemmaID == verb.lemmaID)
        #expect(noun.pronunciation(accent: .british, usageID: "default")?.ipa == "ˈrek.ɔːd")
        #expect(verb.pronunciation(accent: .british, usageID: "default")?.ipa == "rɪˈkɔːd")
        #expect(VocabularyCatalog.entry(id: "lead-metal")?.lexical?.pronunciation(accent: .american, usageID: "default")?.ipa == "led")
        #expect(VocabularyCatalog.entry(id: "lead-guide")?.lexical?.pronunciation(accent: .american, usageID: "default")?.ipa == "liːd")
    }

    @Test func referenceSearchKeepsWordbookScopeAndDistinctMeanings() {
        let all = VocabularyCatalog.referenceEntries(bookID: nil, matching: " ")
        #expect(all.count == VocabularyCatalog.learningEntries.count)
        let foundation = "ielts-foundation"
        #expect(VocabularyCatalog.referenceEntries(bookID: foundation, matching: "").count == 25)
        let records = VocabularyCatalog.referenceEntries(bookID: foundation, matching: "  RECORD\n")
        #expect(records.map(\.id) == ["record-noun", "record-verb"])
        #expect(VocabularyCatalog.referenceEntries(bookID: foundation, matching: "含铅").isEmpty)
        #expect(VocabularyCatalog.referenceEntries(bookID: foundation, matching: "铅").map(\.id) == ["lead-metal"])
        #expect(VocabularyCatalog.referenceEntries(bookID: "ielts-core-1000", matching: "铅").allSatisfy { $0.id != "lead-metal" })
        let read = VocabularyCatalog.referenceEntries(bookID: nil, matching: "read")
        #expect(read.first?.text.lowercased() == "read")
    }

    @Test func referenceGroupsWordsAndPhrasesAndUsesRealExamplesAndForms() throws {
        let words = VocabularyCatalog.referenceEntries(bookID: nil, matching: "vehicle", kind: .word)
        let vehicle = try #require(words.first)
        #expect(vehicle.id == "br-vocab-ox-vehicle")
        #expect(words.allSatisfy { !$0.text.contains(" ") })
        let phrases = VocabularyCatalog.referenceEntries(bookID: nil, matching: "vehicle", kind: .phrase)
        #expect(phrases.contains { $0.text == "electric vehicle" })
        #expect(VocabularyReferenceCatalog.relatedPhrases(to: vehicle).contains { $0.id == "br-trn-electric-vehicle" })
        let supplement = try #require(VocabularyReferenceCatalog.supplement(for: vehicle))
        let definitions = supplement.definitions(for: vehicle, source: .wordnet)
        let examples = supplement.additionalExamples(for: vehicle)
        #expect(definitions.count >= 2)
        #expect(examples.count >= 2 && examples.contains { $0.source == .bandReady })
        #expect(!examples.contains { $0.text == vehicle.example })
        #expect(examples.first { $0.text == "No vehicles are allowed in the square." }?.translation == "广场内禁止车辆通行。")
        let allExamples = VocabularyCatalog.learningEntries.flatMap {
            VocabularyReferenceCatalog.supplement(for: $0)?.examples ?? []
        }
        #expect(allExamples.allSatisfy { $0.translation?.isEmpty == false })
        #expect(VocabularyReferenceCatalog.wordForms(for: vehicle).map(\.text) == ["vehicles"])

        let go = try #require(VocabularyCatalog.entry(id: "br-vocab-ox-go"))
        #expect(Set(VocabularyReferenceCatalog.wordForms(for: go).map(\.text)) == ["went", "gone", "going", "goes", "will go"])
        let read = try #require(VocabularyCatalog.entry(id: "read"))
        #expect(VocabularyReferenceCatalog.wordForms(for: read).first(where: { $0.label == "过去式" })?.usageID == "past")
    }

    @Test func referenceFavoritesPersistPerEntryAndRetainIndependentPersonalExpressions() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let noun = try #require(VocabularyCatalog.entry(id: "record-noun"))
        let verb = try #require(VocabularyCatalog.entry(id: "record-verb"))
        let phrase = try #require(VocabularyCatalog.entry(id: "br-trn-electric-vehicle"))
        try store.update {
            try $0.learning.saveExpression(text: noun.text, note: "个人笔记", sourceTitle: "手记", sourceActivityID: nil, at: start)
        }
        try VocabularyUseCases.favorite(noun, in: store, at: start)
        try VocabularyUseCases.favorite(noun, in: store, at: start)
        try VocabularyUseCases.toggleFavorite(verb, in: store)
        try VocabularyUseCases.toggleFavorite(phrase, in: store)
        let reopened = try fixture.reopen()
        let favorites = VocabularyUseCases.favoriteIDs(in: reopened)
        #expect(favorites == [noun.id, verb.id, phrase.id])
        #expect(reopened.state.learning.expressions.count == 4)
        #expect(VocabularyCatalog.referenceEntries(bookID: nil, matching: "", kind: .phrase,
                                                   favoriteIDs: favorites).map(\.id) == [phrase.id])
        try VocabularyUseCases.toggleFavorite(noun, in: reopened)
        let saved = try fixture.reopen()
        #expect(VocabularyUseCases.favoriteIDs(in: saved) == [verb.id, phrase.id])
        #expect(saved.state.learning.expressions.contains { $0.note == "个人笔记" })
    }

    @Test func firstEntryRestoresCardAndAnswerThenCommitsEachSenseOnlyOnce() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let id = try #require(try VocabularyUseCases.openDaily(in: store, at: start))
        let first = try #require(store.state.vocabulary.activeSession?.currentCard)
        #expect(first.phase == .study)
        #expect(store.state.vocabulary.activeSession?.cards.count == 5)
        try VocabularyUseCases.startRecall(sessionID: id, cardID: first.id, in: store)
        try VocabularyUseCases.selectDaily("correct", sessionID: id, cardID: first.id, in: store)
        let reopened = try fixture.reopen()
        #expect(try VocabularyUseCases.openDaily(in: reopened, at: start) == id)
        #expect(reopened.state.vocabulary.activeSession?.currentCard?.selectedChoiceID == "correct")
        try VocabularyUseCases.revealDaily(sessionID: id, cardID: first.id, in: reopened)
        let revealed = try fixture.reopen()
        #expect(revealed.state.vocabulary.activeSession?.currentCard?.phase == .feedback)
        try VocabularyUseCases.rateDaily(.remembered, sessionID: id, cardID: first.id, in: revealed, at: start)
        let revision = revealed.revisionCount
        try VocabularyUseCases.rateDaily(.easy, sessionID: id, cardID: first.id, in: revealed, at: start)
        #expect(revealed.revisionCount == revision)
        try finishActive(in: revealed, at: start)
        #expect(revealed.state.vocabulary.memories.count == 5)
        #expect(revealed.state.vocabulary.reviewLog.count == 5)
        #expect(revealed.state.activity.filter { $0.id == id }.count == 1)
        #expect(revealed.state.vocabulary.memories.values.allSatisfy { $0.reviewCount == 1 && $0.dueAt > start })
        #expect(try VocabularyUseCases.openDaily(in: revealed, at: start) == nil)
        #expect(try VocabularyUseCases.openDaily(in: revealed, at: start, allowExtraNew: true) != nil)
        try revealed.state.validateForRestore()
    }

    @Test func wrongAnswerAndHintCannotBeOverwrittenByEasyRating() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let id = try #require(try VocabularyUseCases.openDaily(in: store, at: start))
        let first = try #require(store.state.vocabulary.activeSession?.currentCard)
        try VocabularyUseCases.startRecall(sessionID: id, cardID: first.id, in: store)
        let exercise = try #require(first.entry.lexical?.exercise)
        let wrongID = try #require(exercise.choices.first { $0.id != exercise.answerID }?.id)
        try VocabularyUseCases.selectDaily(wrongID, sessionID: id, cardID: first.id, in: store)
        try VocabularyUseCases.revealDaily(sessionID: id, cardID: first.id, in: store)
        try VocabularyUseCases.rateDaily(.easy, sessionID: id, cardID: first.id, in: store, at: start)
        let firstEvent = try #require(store.state.vocabulary.reviewLog.first)
        #expect(firstEvent.firstAnswerID == wrongID)
        #expect(firstEvent.requestedQuality == .easy)
        #expect(firstEvent.effectiveQuality == .forgot)
        #expect(firstEvent.nextReviewAt == start.addingTimeInterval(600))
        let second = try #require(store.state.vocabulary.activeSession?.currentCard)
        try VocabularyUseCases.startRecall(sessionID: id, cardID: second.id, in: store)
        try VocabularyUseCases.revealDaily(sessionID: id, cardID: second.id, usingHint: true, in: store)
        try VocabularyUseCases.rateDaily(.easy, sessionID: id, cardID: second.id, in: store, at: start)
        #expect(store.state.vocabulary.reviewLog.last?.usedHint == true)
        #expect(store.state.vocabulary.reviewLog.last?.effectiveQuality == .forgot)
        try store.state.validateForRestore()
    }

    @Test func dueReviewsComeFirstAndSwitchingBooksSharesTheSameMemories() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        _ = try VocabularyUseCases.openDaily(in: store, at: start)
        try finishActive(in: store, at: start)
        let learned = Set(store.state.vocabulary.memories.keys)
        var settings = store.state.vocabulary.settings
        settings.bookID = "campus-life"
        settings.dailyNewLimit = 0
        try VocabularyUseCases.saveSettings(settings, in: store)
        let dueDate = start.addingTimeInterval(86_400)
        _ = try VocabularyUseCases.openDaily(in: store, at: dueDate)
        let session = try #require(store.state.vocabulary.activeSession)
        #expect(session.cards.count == 5)
        #expect(session.cards.allSatisfy { !$0.isNew && $0.phase == .recall })
        #expect(Set(session.cards.map { $0.entry.id }) == learned)
        try finishActive(in: store, at: dueDate)
        #expect(store.state.vocabulary.memories.count == 5)
        #expect(store.state.vocabulary.memories.values.allSatisfy { $0.reviewCount == 2 })
        #expect(try VocabularyUseCases.openDaily(in: store, at: dueDate) == nil)
        #expect(try VocabularyUseCases.openDaily(in: store, at: dueDate, earlyReview: true) != nil)
        #expect(store.state.vocabulary.activeSession?.mode == .early)
    }

    @Test func queueIsIdempotentAndPronunciationSelectionSurvivesReopen() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        #expect(try VocabularyUseCases.queue(entryID: "read", in: store, at: start))
        let original = try #require(store.state.vocabulary.memories["read"])
        #expect(try !VocabularyUseCases.queue(entryID: "read", in: store, at: start.addingTimeInterval(100)))
        #expect(store.state.vocabulary.memories["read"]?.queuedAt == original.queuedAt)
        let id = try #require(try VocabularyUseCases.openDaily(in: store, at: start))
        let card = try #require(store.state.vocabulary.activeSession?.currentCard)
        #expect(card.entry.id == "read")
        try VocabularyUseCases.changeUsage("past", sessionID: id, cardID: card.id, in: store)
        let reopened = try fixture.reopen()
        #expect(reopened.state.vocabulary.activeSession?.currentCard?.usageID == "past")
        #expect(reopened.state.vocabulary.activeSession?.currentCard?.phase == .study)
        #expect(reopened.state.vocabulary.reviewLog.isEmpty)
        try reopened.state.validateForRestore()
    }

    @Test func selectedReferenceEntriesUseOneSavedPlanAndRespectTheDailyLimit() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let noun = try #require(VocabularyCatalog.entry(id: "record-noun"))
        let verb = try #require(VocabularyCatalog.entry(id: "record-verb"))
        var settings = store.state.vocabulary.settings
        settings.dailyNewLimit = 1
        let bookIDs = Set(VocabularyCatalog.entries(settings: settings).map(\.id))
        #expect(!bookIDs.contains(noun.id) && !bookIDs.contains(verb.id))
        try VocabularyUseCases.saveSettings(settings, in: store)
        try VocabularyUseCases.favorite(noun, in: store, at: start)
        let sequence = store.state.localSequence
        #expect(try VocabularyUseCases.addToStudyPlan([noun, verb, noun], in: store, at: start) == 2)
        #expect(store.state.localSequence == (sequence ?? 0) + 1)
        #expect(try VocabularyUseCases.addToStudyPlan([verb, noun], in: store, at: start) == 0)
        #expect(store.state.localSequence == (sequence ?? 0) + 1)
        #expect(VocabularyUseCases.favoriteIDs(in: store) == [noun.id])

        let reopened = try fixture.reopen()
        #expect(reopened.state.vocabulary.studyPlanEntryIDs == [noun.id, verb.id])
        #expect(reopened.state.vocabulary.dueMemories(at: start).isEmpty)
        #expect(VocabularyUseCases.newCountToday(in: reopened.state, at: start) == 0)
        _ = try VocabularyUseCases.openDaily(in: reopened, at: start)
        let first = try #require(reopened.state.vocabulary.activeSession)
        #expect(first.cards.map { $0.entry.id } == [noun.id])
        try finishActive(in: reopened, at: start)
        #expect(reopened.state.activity.last?.scope == .foundation)
        #expect(try VocabularyUseCases.openDaily(in: reopened, at: start) == nil)
        #expect(reopened.state.vocabulary.memories[verb.id]?.hasBeenIntroduced == false)
        try reopened.state.validateForRestore()
    }

    @Test func addingFromReferenceNeverDisplacesCurrentSessionAndCommitsAtomically() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let sessionID = try #require(try VocabularyUseCases.openDaily(in: store, at: start))
        let active = try #require(store.state.vocabulary.activeSession)
        let reserved = try #require(active.currentCard?.entry)
        #expect(try VocabularyUseCases.addToStudyPlan([reserved], in: store, at: start) == 0)
        let other = try #require(VocabularyCatalog.entry(id: "record-verb"))
        let invalid = VocabularyEntry(id: "not-a-catalog-entry", text: "missing", meaning: "", example: "", translation: "")
        #expect(throws: LearningIssue.self) { try VocabularyUseCases.addToStudyPlan([other, invalid], in: store, at: start) }
        #expect(store.state.vocabulary.memories.isEmpty)
        #expect(try VocabularyUseCases.addToStudyPlan([other], in: store, at: start) == 1)
        #expect(try VocabularyUseCases.openDaily(in: store, at: start) == sessionID)
        #expect(store.state.vocabulary.activeSession?.cards.map(\.id) == active.cards.map(\.id))
    }

    @Test func schedulerUsesElapsedTimeAndReducesIntervalAfterForgetting() throws {
        let entry = try #require(VocabularyCatalog.entry(id: "schedule"))
        var memory = VocabularyMemory(entryID: entry.id, profileID: UUID(), entry: entry, queuedAt: start, dueAt: start)
        VocabularyScheduler.apply(.remembered, to: &memory, at: start, eventID: UUID())
        var early = memory
        var delayed = memory
        VocabularyScheduler.apply(.remembered, to: &early, at: start.addingTimeInterval(60), eventID: UUID())
        VocabularyScheduler.apply(.remembered, to: &delayed, at: start.addingTimeInterval(2 * 86_400), eventID: UUID())
        #expect(delayed.stabilityDays > early.stabilityDays)
        #expect(early.stabilityDays < 1.01)
        let beforeFailure = delayed.stabilityDays
        let failureAt = delayed.dueAt
        VocabularyScheduler.apply(.forgot, to: &delayed, at: failureAt, eventID: UUID())
        #expect(delayed.stabilityDays < beforeFailure)
        #expect(delayed.dueAt == failureAt.addingTimeInterval(600))
        #expect(delayed.lapses == 1)
        #expect(delayed.isValid)
        delayed.stabilityDays = 180
        let laterFailure = delayed.dueAt
        VocabularyScheduler.apply(.forgot, to: &delayed, at: laterFailure, eventID: UUID())
        let relearnAt = delayed.dueAt
        VocabularyScheduler.apply(.remembered, to: &delayed, at: relearnAt, eventID: UUID())
        #expect(delayed.dueAt.timeIntervalSince(relearnAt) < 2 * 86_400)
    }

    @Test func legacyFinishedRunsBecomeExposedReviewsWithoutInventedResults() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let group = try #require(VocabularyCatalog.groups.first)
        let oldID = try VocabularyUseCases.open(group, in: store, at: start)
        for _ in group.entries { try VocabularyUseCases.advance(runID: oldID, in: store, at: start) }
        for entry in group.entries {
            try VocabularyUseCases.select(entry.id, runID: oldID, in: store)
            try VocabularyUseCases.check(runID: oldID, in: store)
            try VocabularyUseCases.advance(runID: oldID, in: store, at: start)
        }
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(store.state.vocabulary)) as? [String: Any])
        for key in ["sessions", "memories", "reviewLog", "settings"] { raw.removeValue(forKey: key) }
        var runs = try #require(raw["runs"] as? [[String: Any]])
        var oldGroup = try #require(runs[0]["group"] as? [String: Any])
        var entries = try #require(oldGroup["entries"] as? [[String: Any]])
        for index in entries.indices { entries[index].removeValue(forKey: "lexical") }
        oldGroup["entries"] = entries
        runs[0]["group"] = oldGroup
        raw["runs"] = runs
        let decoded = try JSONDecoder().decode(VocabularyState.self, from: JSONSerialization.data(withJSONObject: raw))
        try store.update { $0.vocabulary = decoded }
        #expect(store.state.vocabulary.runs[0].group.entries[0].lexical == nil)
        let newID = try #require(try VocabularyUseCases.openDaily(in: store, at: start.addingTimeInterval(86_400)))
        #expect(store.state.vocabulary.activeSession?.cards.prefix(4).allSatisfy { !$0.isNew } == true)
        #expect(store.state.vocabulary.memories.count == 4)
        #expect(store.state.vocabulary.memories.values.allSatisfy { $0.legacySourceRunID == oldID && $0.reviewCount == 0 })
        #expect(store.state.vocabulary.reviewLog.isEmpty)
        #expect(try VocabularyUseCases.openDaily(in: store, at: start.addingTimeInterval(86_400)) == newID)
        #expect(store.state.vocabulary.runs[0].id == oldID)
        try store.state.validateForRestore()
    }

    @Test func unfinishedLegacyRunBlocksANewQueueAndInvalidRestoreIsRejected() throws {
        let fixture = try VocabularyV07Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let old = try VocabularyUseCases.open(VocabularyCatalog.groups[0], in: store, at: start)
        try VocabularyUseCases.advance(runID: old, in: store, at: start)
        #expect(try VocabularyUseCases.openDaily(in: store, at: start) == nil)
        #expect(store.state.vocabulary.activeRun?.cursor == 1)
        #expect(store.state.vocabulary.sessions.isEmpty)
        var invalid = VocabularyState()
        let entry = try #require(VocabularyCatalog.entry(id: "read"))
        var card = VocabularyStudyCard(entry: entry, isNew: true)
        card.usageID = "missing-form"
        invalid.sessions = [VocabularyDailySession(id: UUID(), profileID: store.state.profile.id, startedAt: start,
                                                  dayStart: start.addingTimeInterval(-1), dayEnd: start.addingTimeInterval(1),
                                                  mode: .daily, cards: [card])]
        #expect(throws: StudyStorageError.self) { try invalid.validateForRestore(profileID: store.state.profile.id) }
    }

    @Test func independentOfflineSessionsArePreservedAndDoNotIntroduceTheSameSenseTwice() throws {
        let left = try VocabularyV07Fixture()
        let right = try VocabularyV07Fixture()
        defer { left.remove(); right.remove() }
        try right.store.update { $0.profile = left.store.state.profile }
        let firstID = try #require(try VocabularyUseCases.openDaily(in: left.store, at: start))
        let secondID = try #require(try VocabularyUseCases.openDaily(in: right.store, at: start.addingTimeInterval(1)))
        var merged = left.store.state.vocabulary
        merged.sessions = right.store.state.vocabulary.sessions + merged.sessions
        let decoded = try JSONDecoder().decode(VocabularyState.self, from: JSONEncoder().encode(merged))
        try decoded.validateForRestore(profileID: left.store.state.profile.id)
        #expect(decoded.sessions.count == 2)
        #expect(decoded.activeSession?.id == firstID)
        try left.store.update { $0.vocabulary = decoded }
        try finishActive(in: left.store, at: start.addingTimeInterval(10), maximumCards: 5)
        #expect(left.store.state.vocabulary.activeSession?.id == secondID)
        #expect(left.store.state.vocabulary.activeSession?.cards.allSatisfy { !$0.isNew && $0.phase == .recall } == true)
        try finishActive(in: left.store, at: start.addingTimeInterval(20))
        #expect(left.store.state.vocabulary.sessions.count == 2)
        #expect(left.store.state.vocabulary.reviewLog.count == 10)
        #expect(left.store.state.vocabulary.memories.count == 5)
        #expect(VocabularyUseCases.newCountToday(in: left.store.state, at: start.addingTimeInterval(20)) == 5)
        #expect(left.store.state.vocabulary.memories.values.allSatisfy { $0.reviewCount == 2 })
        try left.store.state.validateForRestore()
    }

    @Test func concurrentSubmissionsKeepBothEvidenceRecordsButScheduleSavedCardOnce() throws {
        let left = try VocabularyV07Fixture()
        let right = try VocabularyV07Fixture()
        defer { left.remove(); right.remove() }
        let sessionID = try #require(try VocabularyUseCases.openDaily(in: left.store, at: start))
        let original = try #require(left.store.state.vocabulary.activeSession)
        let card = try #require(original.currentCard)
        try right.store.update { state in
            state.profile = left.store.state.profile
            state.vocabulary = left.store.state.vocabulary
        }
        for store in [left.store, right.store] {
            try VocabularyUseCases.startRecall(sessionID: sessionID, cardID: card.id, in: store)
        }
        try VocabularyUseCases.selectDaily("correct", sessionID: sessionID, cardID: card.id, in: left.store)
        try VocabularyUseCases.revealDaily(sessionID: sessionID, cardID: card.id, in: left.store)
        try VocabularyUseCases.rateDaily(.easy, sessionID: sessionID, cardID: card.id, in: left.store, at: start.addingTimeInterval(10))
        let exercise = try #require(card.entry.lexical?.exercise)
        let wrongID = try #require(exercise.choices.first { $0.id != exercise.answerID }?.id)
        try VocabularyUseCases.selectDaily(wrongID, sessionID: sessionID, cardID: card.id, in: right.store)
        try VocabularyUseCases.revealDaily(sessionID: sessionID, cardID: card.id, in: right.store)
        try VocabularyUseCases.rateDaily(.remembered, sessionID: sessionID, cardID: card.id, in: right.store, at: start.addingTimeInterval(5))

        var merged = left.store.state.vocabulary
        merged.sessions = [original] // Simulate an older session snapshot winning an upsert race.
        merged.reviewLog += right.store.state.vocabulary.reviewLog
        let decoded = try JSONDecoder().decode(VocabularyState.self, from: JSONEncoder().encode(merged))
        try decoded.validateForRestore(profileID: left.store.state.profile.id)
        #expect(decoded.reviewLog.count == 2)
        #expect(decoded.effectiveReviewEvents.count == 1)
        #expect(decoded.sessions[0].cursor == 1)
        #expect(decoded.sessions[0].cards[0].firstAnswerID == wrongID)
        #expect(decoded.memories[card.entry.id]?.reviewCount == 1)
        #expect(decoded.memories[card.entry.id]?.dueAt == start.addingTimeInterval(605))
        merged.reviewLog.reverse()
        let reversed = try JSONDecoder().decode(VocabularyState.self, from: JSONEncoder().encode(merged))
        #expect(reversed.effectiveReviewEvents.first?.id == decoded.effectiveReviewEvents.first?.id)
        #expect(reversed.memories[card.entry.id]?.dueAt == decoded.memories[card.entry.id]?.dueAt)
        let roundTrip = try JSONDecoder().decode(VocabularyState.self, from: JSONEncoder().encode(decoded))
        #expect(roundTrip.reviewLog.count == 2)
        #expect(roundTrip.memories[card.entry.id]?.reviewCount == 1)
    }

    private func finishActive(in store: StudyStore, at date: Date, maximumCards: Int = .max) throws {
        var completed = 0
        while completed < maximumCards, let session = store.state.vocabulary.activeSession, let card = session.currentCard {
            if card.phase == .study { try VocabularyUseCases.startRecall(sessionID: session.id, cardID: card.id, in: store) }
            if store.state.vocabulary.activeSession?.currentCard?.phase == .recall {
                try VocabularyUseCases.selectDaily("correct", sessionID: session.id, cardID: card.id, in: store)
                try VocabularyUseCases.revealDaily(sessionID: session.id, cardID: card.id, in: store)
            }
            try VocabularyUseCases.rateDaily(.remembered, sessionID: session.id, cardID: card.id, in: store, at: date)
            completed += 1
        }
    }
}

@MainActor
private struct VocabularyV07Fixture {
    private let root: URL
    private let files: StudyMediaFiles
    let store: StudyStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "MolaVocabularyV07-\(UUID())")
        files = try StudyMediaFiles(root: root, cacheDirectory: root.appending(path: "Cache"))
        store = try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
    }

    func reopen() throws -> StudyStore {
        try StudyStore(repository: SwiftDataStudyRepository(url: root.appending(path: "Personal.store")), files: files)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
