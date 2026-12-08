import Foundation

extension LearningState {
    func validateForRestore(profileID: UUID) throws {
        let maxCounter = Int.max / 8
        var totalXP = 0
        for reward in rewards {
            guard reward.profileID == profileID, (0 ... maxCounter - totalXP).contains(reward.experience) else {
                throw StudyStorageError.invalidSnapshot
            }
            totalXP += reward.experience
        }
        guard unique(lessonRuns.map(\.id)), unique(listeningRuns.map(\.id)), unique(attempts.map(\.id)),
              unique(completions.map(\.id)), unique(rewards.map(\.id)), unique(reviewCards.map(\.id)),
              unique(reviewLog.map(\.id)), unique(expressions.map(\.id)),
              Set(rewards.map(\.lessonID)).count == rewards.count,
              completions.allSatisfy({ $0.profileID == profileID && $0.lessonVersion > 0 }),
              attempts.allSatisfy({ $0.profileID == profileID && ($0.question.context?.isValid ?? true) }) else {
            throw StudyStorageError.invalidSnapshot
        }

        let recorded = Dictionary(uniqueKeysWithValues: attempts.map { ($0.id, $0) })
        var materials = attempts.map(\.material)
        var assistance = attempts.map(\.assistance)
        for (key, run) in additionalLessonRuns ?? [:] {
            guard key == run.catalogID, key != LessonRun.correctionID,
                  LearningCatalog.lesson(id: key) != nil else { throw StudyStorageError.invalidSnapshot }
        }
        if let oldSlot = lessonRun, oldSlot.catalogID != LessonRun.correctionID { throw StudyStorageError.invalidSnapshot }
        for lesson in lessonRuns {
            guard LessonStage(rawValue: lesson.step) != nil, lesson.version > 0,
                  (lesson.completedAt != nil) == (lesson.stage == .finish),
                  lesson.cursor.map({ lesson.primary.questions.indices.contains($0) }) ?? true,
                  lesson.attemptIDs.allSatisfy({ questionID, attemptID in
                      recorded[attemptID]?.runID == lesson.id && recorded[attemptID]?.question.id == questionID
                  }) else { throw StudyStorageError.invalidSnapshot }
            materials += [lesson.primary, lesson.transfer]
            assistance.append(contentsOf: lesson.assistance.values)
        }
        for run in listeningRuns {
            guard run.material.questions.indices.contains(run.questionIndex),
                  unique(run.attemptIDs),
                  run.attemptIDs.allSatisfy({ recorded[$0]?.runID == run.id }) else {
                throw StudyStorageError.invalidSnapshot
            }
            if let deadline = run.deadline {
                guard (0 ... 86_400).contains(deadline.timeIntervalSince(run.startedAt)),
                      (0 ... Double(maxCounter)).contains(run.remaining(at: .now) ?? 0) else {
                    throw StudyStorageError.invalidSnapshot
                }
            }
            if let rules = run.testRules {
                guard run.mode == .timed, rules.version > 0,
                      (1 ... 86_400).contains(rules.durationSeconds), !rules.skills.isEmpty,
                      run.deadline?.timeIntervalSince(run.startedAt) == Double(rules.durationSeconds),
                      (0 ... 1).contains(run.assistance.playCount), !run.assistance.receivedHelp,
                      (run.assistance.playCount == 0) == (run.playbackFinished == nil),
                      run.interruption == nil || run.submittedAt != nil else { throw StudyStorageError.invalidSnapshot }
            }
            materials.append(run.material)
            assistance.append(run.assistance)
        }
        for card in reviewCards + reviewLog.map(\.card) {
            guard (0 ... maxCounter).contains(card.repetitions) else { throw StudyStorageError.invalidSnapshot }
            switch card.prompt {
            case let .listening(material, question):
                guard material.questions.contains(question) else { throw StudyStorageError.invalidSnapshot }
                materials.append(material)
            case let .reading(set, questionID):
                try set.validateForRestore()
                guard set.questions.contains(where: { $0.id == questionID }) else { throw StudyStorageError.invalidSnapshot }
            case .expression:
                break
            }
        }
        guard materials.allSatisfy(validMaterial),
              assistance.allSatisfy({ (0 ... maxCounter).contains($0.playCount) }) else {
            throw StudyStorageError.invalidSnapshot
        }
    }

    private func unique<T: Hashable>(_ values: [T]) -> Bool { Set(values).count == values.count }

    private func validMaterial(_ material: ListeningMaterial) -> Bool {
        material.version > 0 && (0.001 ... 86_400).contains(material.duration) &&
            !material.audioName.isEmpty && material.audioName.count <= 120 &&
            material.audioName.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } &&
            unique(material.segments.map(\.id)) && material.segments.allSatisfy { $0.isValid(for: material.duration) } &&
            !material.questions.isEmpty && unique(material.questions.map(\.id)) &&
            material.questions.allSatisfy { question in
                question.version > 0 && question.ruleVersion > 0 &&
                    (question.context?.isValid ?? true) &&
                    (question.segmentID == nil || material.segments.contains { $0.id == question.segmentID })
            }
    }
}
