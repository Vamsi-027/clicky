//
//  TaskReplay.swift
//  leanring-buddy
//
//  Replay a saved task (Show me once, part 3). A task recorded with
//  "watch me…" is guided back one step at a time: Clicky finds the
//  recorded control on screen through Accessibility (identifier, name,
//  label beside it, place in the window), rings it, says the step and
//  waits for the click, using the click-along walkthrough's watching
//  (ClickAlongWalkthrough). Only when Accessibility can't find a control
//  does the model get a screenshot and the recorded step, and ring it
//  itself.
//
//  Clicky never clicks or types for the user: replay is a guide.
//
//  This file holds the plain rules (which saved task a sentence asks for,
//  the step plan, what to say, key matching, the model's fallback
//  question, scoring candidates) and the Accessibility search. The flow
//  lives in CompanionManager ("Replay a Saved Task"). Rules are tested in
//  leanring-buddyTests/TaskReplayTests.swift.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - Saved Tasks on Disk

nonisolated enum SavedTaskLibrary {

    /// Every task saved under ~/Library/Application Support/Clicky/Tasks,
    /// newest first. Folders without a task.json (a recording that was
    /// never saved) are skipped.
    static func loadAllSavedTasks() -> [RecordedTask] {
        let tasksFolderURL = RecordedTaskStore.tasksFolderURL
        guard let taskFolderURLs = try? FileManager.default.contentsOfDirectory(
            at: tasksFolderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var savedTasks: [RecordedTask] = []
        for taskFolderURL in taskFolderURLs {
            guard let savedTask = try? RecordedTaskStore.readTask(fromTaskFolder: taskFolderURL),
                  !savedTask.steps.isEmpty else { continue }
            savedTasks.append(savedTask)
        }
        return savedTasks.sorted { $0.createdDate > $1.createdDate }
    }
}

// MARK: - Which Saved Task Was Asked For

nonisolated enum TaskReplayRequest: Equatable {
    /// Guide this saved task.
    case replay(RecordedTask)
    /// "what tasks do you know?"
    case listSavedTasks
    /// "replay my task" with several saved and no words naming one.
    case askWhichTask
}

nonisolated enum TaskReplayRequestDetector {

    /// Words that say "the thing I taught you", which lower the bar for
    /// matching a task by its name.
    static let replayIntentPhrases: [String] = [
        "replay", "run my", "run the", "do my", "do the task", "my task", "saved task",
        "the task", "skill", "again", "i showed you", "i taught you", "like before",
        "like last time", "the way i did", "help me do", "guide me"
    ]

    /// Words too common to tell tasks apart.
    static let wordsThatDontNameATask: Set<String> = [
        "the", "a", "an", "to", "my", "me", "of", "and", "in", "into", "on", "for", "it",
        "this", "that", "how", "do", "does", "i", "you", "can", "could", "would", "please",
        "show", "help", "with", "from", "again", "task", "tasks", "skill", "skills", "replay",
        "run", "clicky", "hey", "what", "is", "are", "want", "let", "us", "lets", "go",
        "through", "walk", "step", "steps", "now", "one", "some", "guide", "like", "before",
        "last", "time", "way", "did", "taught", "showed", "saved", "just", "then",
        "at", "by", "be", "will", "we", "our", "your", "all"
    ]

    /// Share of a task name's words a sentence must contain.
    static let coverageNeededWithReplayWords = 0.5
    static let coverageNeededWithoutReplayWords = 0.75

    static func classify(_ transcript: String, savedTasks: [RecordedTask]) -> TaskReplayRequest? {
        guard !savedTasks.isEmpty else { return nil }
        let normalizedTranscript = normalizedSentence(transcript)

        if isAskingForTaskList(normalizedTranscript) {
            return .listSavedTasks
        }

        let hasReplayIntent = replayIntentPhrases.contains { normalizedTranscript.contains($0) }
        let transcriptWords = Set(meaningfulWords(in: transcript))

        var bestTask: RecordedTask?
        var bestCoverage = 0.0
        var bestMatchedWordCount = 0
        for savedTask in savedTasks {
            let taskNameWords = Set(meaningfulWords(in: savedTask.name))
                .union(meaningfulWords(in: savedTask.spokenRequestToStart.flatMap {
                    TaskRecordingVoiceCommand.spokenGoal(fromStartRequest: $0)
                } ?? ""))
            guard !taskNameWords.isEmpty else { continue }
            let nameOnlyWords = Set(meaningfulWords(in: savedTask.name))
            let matchedWordCount = transcriptWords.intersection(taskNameWords).count
            // Coverage counts the name's own words so a long spoken goal
            // doesn't make a match harder.
            let coverageBase = max(1, nameOnlyWords.isEmpty ? taskNameWords.count : nameOnlyWords.count)
            let coverage = min(1, Double(matchedWordCount) / Double(coverageBase))
            if coverage > bestCoverage || (coverage == bestCoverage && matchedWordCount > bestMatchedWordCount) {
                bestTask = savedTask
                bestCoverage = coverage
                bestMatchedWordCount = matchedWordCount
            }
        }

        if let bestTask {
            if hasReplayIntent && bestCoverage >= coverageNeededWithReplayWords && bestMatchedWordCount >= 1 {
                return .replay(bestTask)
            }
            // Without "replay"/"again", a plain question has to name the
            // task clearly ("convert and move a screenshot"), so ordinary
            // questions still go to the model.
            if bestCoverage >= coverageNeededWithoutReplayWords && bestMatchedWordCount >= 2 {
                return .replay(bestTask)
            }
        }

        if hasReplayIntent && mentionsATask(normalizedTranscript) {
            return savedTasks.count == 1 ? .replay(savedTasks[0]) : .askWhichTask
        }
        return nil
    }

    private static func isAskingForTaskList(_ normalizedTranscript: String) -> Bool {
        let listPhrases = [
            "what have i taught you", "what did i teach you", "what have i shown you",
            "what tasks do you know", "what skills do you know", "list my tasks", "list my skills",
            "which tasks", "which skills", "what tasks", "what skills", "my saved tasks", "show my tasks"
        ]
        return listPhrases.contains { normalizedTranscript.contains($0) }
    }

    private static func mentionsATask(_ normalizedTranscript: String) -> Bool {
        ["task", "skill", "replay", "again", "showed you", "taught you"].contains { normalizedTranscript.contains($0) }
    }

    static func normalizedSentence(_ sentence: String) -> String {
        sentence
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "' ")).inverted)
            .joined(separator: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// Lowercased, simply stemmed words that can name a task.
    static func meaningfulWords(in text: String) -> [String] {
        normalizedSentence(text)
            .replacingOccurrences(of: "'", with: "")
            .split(separator: " ")
            .map(String.init)
            .filter { !wordsThatDontNameATask.contains($0) }
            .map(stemmed)
            .filter { !$0.isEmpty }
    }

    /// "screenshots" → "screenshot", "moving" → "mov", "moved" → "mov",
    /// "move" → "mov": rough, but the same on both sides.
    static func stemmed(_ word: String) -> String {
        var stemmedWord = word
        if stemmedWord.count > 5, stemmedWord.hasSuffix("ing") {
            stemmedWord.removeLast(3)
        } else if stemmedWord.count > 4, stemmedWord.hasSuffix("ed") {
            stemmedWord.removeLast(2)
        } else if stemmedWord.count > 3, stemmedWord.hasSuffix("es") {
            stemmedWord.removeLast(2)
        } else if stemmedWord.count > 3, stemmedWord.hasSuffix("s"), !stemmedWord.hasSuffix("ss") {
            stemmedWord.removeLast(1)
        }
        if stemmedWord.count > 3, stemmedWord.hasSuffix("e") {
            stemmedWord.removeLast(1)
        }
        return stemmedWord
    }
}

// MARK: - The Replay Plan

/// How Clicky waits for one replayed step.
nonisolated enum TaskReplayWaitKind: Equatable, Sendable {
    /// Ring the recorded control and wait for a click on it.
    case clickOnRecordedControl
    /// The thing to click is different every time (a file, a contact):
    /// any click counts.
    case clickAnywhere
    /// Typing into a field. Return finishes it when the recording pressed
    /// Return right after typing (that Return step is folded in).
    case typeIntoField(returnFinishesIt: Bool)
    /// A shortcut or a named key ("⌘⇧N", "Tab"); pressing it finishes the
    /// step.
    case pressKeys(keysText: String)
}

nonisolated struct TaskReplayStepPlan: Equatable, Sendable {
    /// The recorded step this replays (index into `RecordedTask.steps`).
    let recordedStepIndex: Int
    let waitKind: TaskReplayWaitKind
    /// The line Clicky says, in words (no key symbols).
    let spokenInstruction: String
}

nonisolated enum TaskReplayPlanner {

    static func makePlan(for savedTask: RecordedTask) -> [TaskReplayStepPlan] {
        var stepPlans: [TaskReplayStepPlan] = []
        var recordedStepIndex = 0
        var pendingNoteText: String?

        while recordedStepIndex < savedTask.steps.count {
            let recordedStep = savedTask.steps[recordedStepIndex]
            defer { recordedStepIndex += 1 }

            let waitKind: TaskReplayWaitKind
            switch recordedStep.kind {
            case .spokenNote:
                // A note on its own is said with the next step.
                pendingNoteText = recordedStep.noteText ?? recordedStep.instruction
                continue
            case .click, .rightClick:
                if recordedStep.changesEachTime || isClickInPrivateWindow(recordedStep) {
                    waitKind = .clickAnywhere
                } else {
                    waitKind = .clickOnRecordedControl
                }
            case .typing:
                let nextStepIndex = recordedStepIndex + 1
                let nextStepIsReturn = nextStepIndex < savedTask.steps.count
                    && savedTask.steps[nextStepIndex].kind == .keyPress
                    && savedTask.steps[nextStepIndex].keyName == "Return"
                waitKind = .typeIntoField(returnFinishesIt: nextStepIsReturn)
            case .shortcut:
                waitKind = .pressKeys(keysText: recordedStep.shortcutText ?? "")
            case .keyPress:
                waitKind = .pressKeys(keysText: recordedStep.keyName ?? "")
            }

            var spokenInstruction = TaskReplaySpeech.spokenInstruction(for: recordedStep, waitKind: waitKind)
            let noteTexts = [pendingNoteText, recordedStep.noteText].compactMap { noteText -> String? in
                guard let noteText = noteText?.trimmingCharacters(in: .whitespacesAndNewlines), !noteText.isEmpty else { return nil }
                return noteText
            }
            if !noteTexts.isEmpty {
                spokenInstruction += ". you said: " + noteTexts.joined(separator: ". ")
            }
            pendingNoteText = nil

            stepPlans.append(TaskReplayStepPlan(
                recordedStepIndex: recordedStepIndex,
                waitKind: waitKind,
                spokenInstruction: spokenInstruction
            ))

            // The Return pressed right after typing is part of the typing step.
            if case .typeIntoField(let returnFinishesIt) = waitKind, returnFinishesIt {
                recordedStepIndex += 1
            }
        }
        return stepPlans
    }

    private static func isClickInPrivateWindow(_ recordedStep: RecordedTaskStep) -> Bool {
        recordedStep.target == nil
            && recordedStep.clickedInsideOpenMenu != true
            && recordedStep.instruction.hasPrefix("Click in ")
    }
}

// MARK: - What Clicky Says

nonisolated enum TaskReplaySpeech {

    /// The step's instruction as a spoken line: key symbols become words,
    /// held keys are said even if the tidy-up dropped them, and the end
    /// says how to go on.
    static func spokenInstruction(for recordedStep: RecordedTaskStep, waitKind: TaskReplayWaitKind) -> String {
        var instruction = recordedStep.instruction.trimmingCharacters(in: .whitespacesAndNewlines)

        // "Hold Shift and click…": keep the held keys even when the model
        // rewrote the step without them.
        let heldKeyNames = RecordedKeyDescription.heldModifierKeyNames(
            fromSymbols: recordedStep.heldModifierKeys,
            leavingOutControlForRightClick: recordedStep.kind == .rightClick
        )
        let missingHeldKeyNames = heldKeyNames.filter { !instruction.lowercased().contains($0.lowercased()) }
        if !missingHeldKeyNames.isEmpty, recordedStep.kind == .click || recordedStep.kind == .rightClick {
            instruction = "hold \(missingHeldKeyNames.joined(separator: " and ").lowercased()) and "
                + lowercasingFirstLetter(instruction)
        }

        switch waitKind {
        case .clickOnRecordedControl:
            break
        case .clickAnywhere:
            if let inputName = recordedStep.inputName, !inputName.isEmpty {
                instruction += ". pick whichever \(inputName) you want this time"
            }
        case .typeIntoField(let returnFinishesIt):
            if recordedStep.changesEachTime, let inputName = recordedStep.inputName, !inputName.isEmpty {
                instruction += ". type the \(inputName) you want this time"
            }
            instruction += returnFinishesIt ? ", then press return" : ", then say next"
        case .pressKeys:
            break
        }

        return wordsForSymbols(in: instruction)
    }

    /// "⌘⇧N" → "command shift N", "A › B" → "A, then B".
    static func wordsForSymbols(in text: String) -> String {
        var spokenText = text
        let symbolWords: [(String, String)] = [
            ("⌃", "control "), ("⌥", "option "), ("⇧", "shift "), ("⌘", "command "),
            (" › ", ", then "), ("›", ", then "), ("…", "")
        ]
        for (symbol, words) in symbolWords {
            spokenText = spokenText.replacingOccurrences(of: symbol, with: words)
        }
        return spokenText
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    private static func lowercasingFirstLetter(_ text: String) -> String {
        guard let firstCharacter = text.first else { return text }
        return firstCharacter.lowercased() + text.dropFirst()
    }

    /// "okay, let's do convert and move a screenshot. 7 steps."
    static func openingLine(taskName: String, stepCount: Int) -> String {
        "okay, let's do \(taskName). \(stepCount) step\(stepCount == 1 ? "" : "s"), and i'll circle each one."
    }

    static func closingLine(taskName: String) -> String {
        "that's it, \(taskName) is done."
    }

    static func taskListLine(taskNames: [String]) -> String {
        guard !taskNames.isEmpty else {
            return "you haven't taught me any tasks yet. say watch me, then do it once."
        }
        let shownNames = taskNames.prefix(6)
        return "you've taught me \(taskNames.count) task\(taskNames.count == 1 ? "" : "s"): "
            + shownNames.joined(separator: ", ")
            + ". say replay and the name to start one."
    }
}

// MARK: - Keys That Finish a Step

nonisolated enum TaskReplayKeyMatching {

    /// True when the pressed key is the recorded one, compared the same
    /// way the recorder wrote it ("⌘⇧N", "Tab").
    static func pressedKeyMatches(
        expectedKeysText: String,
        keyCode: UInt16,
        hasControl: Bool,
        hasOption: Bool,
        hasShift: Bool,
        hasCommand: Bool,
        charactersIgnoringModifiers: String?
    ) -> Bool {
        guard !expectedKeysText.isEmpty else { return false }
        let keyName = RecordedKeyDescription.keyNameForShortcut(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers
        )
        // A named key on its own (Tab, Escape) was recorded with no symbols.
        let isRecordedWithModifiers = hasCommand || hasControl
        let pressedKeysText = isRecordedWithModifiers
            ? RecordedKeyDescription.shortcutText(
                keyName: keyName,
                hasControl: hasControl,
                hasOption: hasOption,
                hasShift: hasShift,
                hasCommand: hasCommand
            )
            : keyName
        return pressedKeysText.caseInsensitiveCompare(expectedKeysText) == .orderedSame
    }
}

// MARK: - The Model's Fallback Question

nonisolated enum TaskReplayPrompt {

    /// Sent with a screenshot when Accessibility couldn't find the step's
    /// control (or the user said something): the model rings it with
    /// target(...) or says what to do with waitForUser(...).
    static func findStepQuestion(
        savedTask: RecordedTask,
        stepPlan: TaskReplayStepPlan,
        stepNumber: Int,
        stepCount: Int,
        userWords: String?
    ) -> String {
        let recordedStep = savedTask.steps[stepPlan.recordedStepIndex]
        var lines: [String] = []
        lines.append("(replaying the user's saved task \"\(savedTask.name)\", step \(stepNumber) of \(stepCount))")
        if let summary = savedTask.summary, !summary.isEmpty {
            lines.append("what the task does: \(summary)")
        }
        lines.append("this step, as recorded: \(recordedStep.instruction)")
        var whereLines: [String] = []
        if let applicationName = recordedStep.applicationName {
            whereLines.append("in \(applicationName)")
        }
        if let windowTitle = recordedStep.windowTitle, !windowTitle.isEmpty {
            whereLines.append("window \"\(RecordedControlTarget.shortened(windowTitle))\"")
        }
        if let target = recordedStep.target {
            whereLines.append("the control was \(target.descriptionForPeople)")
            if let anchorLabelText = target.anchorLabelText {
                whereLines.append("next to the text \"\(RecordedControlTarget.shortened(anchorLabelText))\"")
            }
        }
        if let heldModifierKeys = recordedStep.heldModifierKeys {
            whereLines.append("keys held: \(TaskReplaySpeech.wordsForSymbols(in: heldModifierKeys))")
        }
        if let afterClickDescription = recordedStep.afterClick?.descriptionForPeople {
            whereLines.append("afterwards: \(afterClickDescription)")
        }
        if !whereLines.isEmpty {
            lines.append("details: " + whereLines.joined(separator: "; "))
        }
        if let userWords, !userWords.isEmpty {
            lines.append("the user just said: \"\(userWords)\"")
        } else {
            lines.append("clicky couldn't find that control on screen by itself.")
        }
        lines.append("look at the screenshot. if the control is visible, say the step in one short line and ring it with target(...). if the app or window isn't open yet, or the user needs to do something first, say what to do and end with waitForUser(\"what to do\"). don't use done() unless this is the last step and it's already finished. one step only.")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Finding the Recorded Control Again

/// A control found on screen while looking for a recorded one.
nonisolated struct ReplayCandidateControl: Equatable, Sendable {
    let role: String
    var subrole: String?
    var name: String?
    var identifier: String?
    var anchorLabelText: String?
    /// From the top (window, menu bar or menu) down to the control.
    var pathFromTop: [RecordedAccessibilityPathComponent]
    /// Core Graphics global coordinates.
    let frameOnScreen: CGRect
    var windowFrameOnScreen: CGRect?
    var windowTitle: String?
}

nonisolated struct ReplayLocatedControl: Equatable, Sendable {
    /// Core Graphics global coordinates.
    let frameOnScreen: CGRect
    let score: Int
    let reasons: [String]
}

nonisolated enum ReplayTargetScoring {

    /// A candidate needs this much to be ringed without asking the model.
    static let minimumAcceptedScore = 55

    /// Rows and cells stand in for each other between app versions.
    private static let rowLikeRoles: Set<String> = ["AXRow", "AXOutlineRow", "AXCell"]

    static func rolesMatch(recordedRole: String, candidateRole: String) -> Bool {
        recordedRole == candidateRole
            || (rowLikeRoles.contains(recordedRole) && rowLikeRoles.contains(candidateRole))
    }

    /// AppKit makes identifiers like "_NS:123" itself; they change between
    /// launches, so they don't identify anything.
    static func isStableIdentifier(_ identifier: String?) -> Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        return !identifier.hasPrefix("_NS:")
    }

    static func normalizedName(_ name: String?) -> String? {
        guard let name else { return nil }
        let normalized = name
            .lowercased()
            .replacingOccurrences(of: "…", with: "...")
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }

    /// Points for how well a candidate fits the recorded control, with the
    /// reasons (for the log). Nil when the role is wrong.
    static func score(
        candidate: ReplayCandidateControl,
        recordedTarget: RecordedControlTarget,
        recordedWindowTitle: String?
    ) -> (score: Int, reasons: [String])? {
        guard rolesMatch(recordedRole: recordedTarget.role, candidateRole: candidate.role) else { return nil }
        var score = 0
        var reasons: [String] = []

        if isStableIdentifier(recordedTarget.identifier), isStableIdentifier(candidate.identifier) {
            if recordedTarget.identifier == candidate.identifier {
                score += 100
                reasons.append("identifier")
            } else {
                score -= 40
            }
        }

        if let recordedName = normalizedName(recordedTarget.name) {
            if let candidateName = normalizedName(candidate.name) {
                if candidateName == recordedName {
                    score += 60
                    reasons.append("name")
                } else if recordedName.count >= 3,
                          candidateName.contains(recordedName) || recordedName.contains(candidateName) {
                    score += 20
                    reasons.append("part of name")
                } else {
                    score -= 30
                }
            }
        }

        if let recordedAnchorLabel = normalizedName(recordedTarget.anchorLabelText),
           let candidateAnchorLabel = normalizedName(candidate.anchorLabelText),
           recordedAnchorLabel == candidateAnchorLabel {
            // Strong on its own: fields often have no name, and the text
            // beside them is what a person reads.
            score += 55
            reasons.append("label beside it")
        }

        let pathPoints = pathSimilarityPoints(
            recordedPath: recordedTarget.accessibilityPath,
            candidatePath: candidate.pathFromTop
        )
        if pathPoints > 0 {
            score += pathPoints
            reasons.append("place in window")
        }

        if let recordedFrameInWindow = recordedTarget.frameInWindow,
           let candidateWindowFrame = candidate.windowFrameOnScreen {
            let candidateFrameInWindow = candidate.frameOnScreen.offsetBy(
                dx: -candidateWindowFrame.minX,
                dy: -candidateWindowFrame.minY
            )
            let centerDistance = hypot(
                candidateFrameInWindow.midX - recordedFrameInWindow.midX,
                candidateFrameInWindow.midY - recordedFrameInWindow.midY
            )
            if centerDistance <= 8 {
                score += 25
                reasons.append("same spot")
            } else if centerDistance <= 40 {
                score += 12
                reasons.append("near the same spot")
            }
            let widthRatio = candidateFrameInWindow.width / max(1, recordedFrameInWindow.width)
            let heightRatio = candidateFrameInWindow.height / max(1, recordedFrameInWindow.height)
            if (0.8...1.25).contains(widthRatio) && (0.8...1.25).contains(heightRatio) {
                score += 5
            }
        }

        if let recordedWindowTitle = normalizedName(recordedWindowTitle),
           let candidateWindowTitle = normalizedName(candidate.windowTitle),
           recordedWindowTitle == candidateWindowTitle {
            score += 10
            reasons.append("window title")
        }

        return (score, reasons)
    }

    /// 30 for the same path from the window down; otherwise 4 a level for
    /// the matching levels counted up from the control, at most 20. The
    /// window's own place among the app's windows is ignored.
    static func pathSimilarityPoints(
        recordedPath: [RecordedAccessibilityPathComponent],
        candidatePath: [RecordedAccessibilityPathComponent]
    ) -> Int {
        guard !recordedPath.isEmpty, !candidatePath.isEmpty else { return 0 }
        func levelsMatch(_ recordedLevel: RecordedAccessibilityPathComponent, _ candidateLevel: RecordedAccessibilityPathComponent, isTopLevel: Bool) -> Bool {
            guard recordedLevel.role == candidateLevel.role else { return false }
            if isTopLevel { return true }
            return recordedLevel.indexAmongSiblingsWithSameRole == candidateLevel.indexAmongSiblingsWithSameRole
        }

        if recordedPath.count == candidatePath.count {
            let allLevelsMatch = zip(recordedPath, candidatePath).enumerated().allSatisfy { enumeratedLevels in
                levelsMatch(enumeratedLevels.element.0, enumeratedLevels.element.1, isTopLevel: enumeratedLevels.offset == 0)
            }
            if allLevelsMatch { return 30 }
        }

        var matchingLevelsFromControlUp = 0
        for (recordedLevel, candidateLevel) in zip(recordedPath.reversed(), candidatePath.reversed()) {
            guard levelsMatch(recordedLevel, candidateLevel, isTopLevel: false) else { break }
            matchingLevelsFromControlUp += 1
        }
        return min(20, matchingLevelsFromControlUp * 4)
    }

    /// The best candidate if it clears the bar.
    static func bestMatch(
        among candidates: [ReplayCandidateControl],
        recordedTarget: RecordedControlTarget,
        recordedWindowTitle: String?
    ) -> ReplayLocatedControl? {
        var bestLocatedControl: ReplayLocatedControl?
        for candidate in candidates {
            guard let candidateScore = Self.score(
                candidate: candidate,
                recordedTarget: recordedTarget,
                recordedWindowTitle: recordedWindowTitle
            ) else { continue }
            if candidateScore.score > (bestLocatedControl?.score ?? Int.min) {
                bestLocatedControl = ReplayLocatedControl(
                    frameOnScreen: candidate.frameOnScreen,
                    score: candidateScore.score,
                    reasons: candidateScore.reasons
                )
            }
        }
        guard let bestLocatedControl, bestLocatedControl.score >= minimumAcceptedScore else { return nil }
        return bestLocatedControl
    }

    /// Where a menu item should be now: the recorded item's offset from the
    /// right-click that opened its menu, applied to where the user
    /// right-clicked this time (context menus open at the pointer).
    static func expectedMenuItemPoint(
        recordedOpeningClickPoint: CGPoint,
        recordedMenuItemClickPoint: CGPoint,
        openingClickPointNow: CGPoint
    ) -> CGPoint {
        CGPoint(
            x: openingClickPointNow.x + (recordedMenuItemClickPoint.x - recordedOpeningClickPoint.x),
            y: openingClickPointNow.y + (recordedMenuItemClickPoint.y - recordedOpeningClickPoint.y)
        )
    }
}

/// Walks an app's Accessibility tree (windows, the open menu bar menu,
/// open context menus) and scores every control with the recorded role.
/// Runs off the main thread: it asks another app.
nonisolated enum ReplayTargetLocator {

    static let searchBudgetInSeconds: TimeInterval = 1.0
    static let maximumElementsToVisit = 5000
    static let maximumChildrenPerElement = 400
    static let maximumDepth = 30
    static let messagingTimeoutInSeconds: Float = 0.25

    static func locate(
        recordedTarget: RecordedControlTarget,
        recordedWindowTitle: String?,
        inApplicationWithProcessIdentifier processIdentifier: pid_t
    ) -> ReplayLocatedControl? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutInSeconds)
        AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: applicationElement)

        let candidates = collectCandidates(
            under: applicationElement,
            recordedTarget: recordedTarget
        )
        let locatedControl = ReplayTargetScoring.bestMatch(
            among: candidates,
            recordedTarget: recordedTarget,
            recordedWindowTitle: recordedWindowTitle
        )
        if let locatedControl {
            print("🔁 Task replay: found \(recordedTarget.descriptionForPeople) (score \(locatedControl.score): \(locatedControl.reasons.joined(separator: ", "))) among \(candidates.count) candidate(s)")
        } else {
            print("🔁 Task replay: couldn't find \(recordedTarget.descriptionForPeople) among \(candidates.count) candidate(s)")
        }
        return locatedControl
    }

    private struct ElementToVisit {
        let element: AXUIElement
        let role: String
        let pathFromTop: [RecordedAccessibilityPathComponent]
        let windowFrameOnScreen: CGRect?
        let windowTitle: String?
        /// Static texts among this element's siblings, for the label
        /// beside a nameless control. Read only when needed.
        let siblingLabels: [(text: String, frame: CGRect)]
    }

    private static func collectCandidates(
        under applicationElement: AXUIElement,
        recordedTarget: RecordedControlTarget
    ) -> [ReplayCandidateControl] {
        let deadline = Date().addingTimeInterval(searchBudgetInSeconds)
        var candidates: [ReplayCandidateControl] = []
        var elementsToVisit: [ElementToVisit] = []
        var nextElementIndex = 0
        var visitedElementCount = 0

        func enqueueChildren(of parentElement: AXUIElement, parentPath: [RecordedAccessibilityPathComponent], windowFrameOnScreen: CGRect?, windowTitle: String?) {
            let childElements = Array(AccessibilityElementReading.children(of: parentElement).prefix(maximumChildrenPerElement))
            var childRoles: [String] = []
            for childElement in childElements {
                AXUIElementSetMessagingTimeout(childElement, messagingTimeoutInSeconds)
                childRoles.append(AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: childElement) ?? "AXUnknown")
            }

            // Labels beside nameless controls come from the same parent.
            var siblingLabels: [(text: String, frame: CGRect)] = []
            let anyChildNeedsLabel = recordedTarget.anchorLabelText != nil
                && childRoles.contains { ReplayTargetScoring.rolesMatch(recordedRole: recordedTarget.role, candidateRole: $0) }
            if anyChildNeedsLabel {
                for (childElement, childRole) in zip(childElements, childRoles) where childRole == "AXStaticText" {
                    guard let labelText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: childElement)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                          !labelText.isEmpty,
                          let labelFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: childElement) else { continue }
                    siblingLabels.append((labelText, labelFrame))
                }
            }

            var sameRoleCounts: [String: Int] = [:]
            for (childElement, childRole) in zip(childElements, childRoles) {
                let indexAmongSiblingsWithSameRole = sameRoleCounts[childRole, default: 0]
                sameRoleCounts[childRole] = indexAmongSiblingsWithSameRole + 1

                var childWindowFrame = windowFrameOnScreen
                var childWindowTitle = windowTitle
                if childRole == "AXWindow" {
                    childWindowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: childElement)
                    childWindowTitle = AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: childElement)
                }
                let childPath = parentPath + [RecordedAccessibilityPathComponent(
                    role: childRole,
                    title: nil,
                    identifier: nil,
                    indexAmongSiblingsWithSameRole: indexAmongSiblingsWithSameRole
                )]
                elementsToVisit.append(ElementToVisit(
                    element: childElement,
                    role: childRole,
                    pathFromTop: childPath,
                    windowFrameOnScreen: childWindowFrame,
                    windowTitle: childWindowTitle,
                    siblingLabels: siblingLabels
                ))
            }
        }

        enqueueChildren(of: applicationElement, parentPath: [], windowFrameOnScreen: nil, windowTitle: nil)

        while nextElementIndex < elementsToVisit.count,
              visitedElementCount < maximumElementsToVisit,
              Date() < deadline {
            let elementToVisit = elementsToVisit[nextElementIndex]
            nextElementIndex += 1
            visitedElementCount += 1

            if ReplayTargetScoring.rolesMatch(recordedRole: recordedTarget.role, candidateRole: elementToVisit.role),
               let candidate = describeCandidate(elementToVisit, recordedTarget: recordedTarget) {
                candidates.append(candidate)
            }

            guard elementToVisit.pathFromTop.count < maximumDepth else { continue }
            // Closed menu bar menus still list their items, at stale
            // places: only an open (selected) menu bar item is entered.
            if elementToVisit.role == "AXMenuBarItem" {
                var selectedValue: CFTypeRef?
                let isOpen = AXUIElementCopyAttributeValue(elementToVisit.element, kAXSelectedAttribute as CFString, &selectedValue) == .success
                    && (selectedValue as? Bool) == true
                guard isOpen else { continue }
            }
            enqueueChildren(
                of: elementToVisit.element,
                parentPath: elementToVisit.pathFromTop,
                windowFrameOnScreen: elementToVisit.windowFrameOnScreen,
                windowTitle: elementToVisit.windowTitle
            )
        }
        return candidates
    }

    private static func describeCandidate(_ elementToVisit: ElementToVisit, recordedTarget: RecordedControlTarget) -> ReplayCandidateControl? {
        let element = elementToVisit.element
        guard let frameOnScreen = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
              frameOnScreen.width > 1, frameOnScreen.height > 1 else { return nil }

        let subrole = AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: element)
        let isTextEntryRole = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(elementToVisit.role)
        let isSecureField = subrole == "AXSecureTextField"
        // Same name rule as the recorder: a text field's value is what
        // was typed, never its name.
        var nameAttributeNames = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
        if !isTextEntryRole && !isSecureField {
            nameAttributeNames.insert(kAXValueAttribute, at: 2)
        }
        let name = nameAttributeNames
            .lazy
            .compactMap { attributeName in AccessibilityElementReading.stringAttribute(attributeName, of: element) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let identifier = AccessibilityElementReading.stringAttribute("AXIdentifier", of: element)
            .flatMap { $0.isEmpty ? nil : $0 }

        var anchorLabelText: String?
        if recordedTarget.anchorLabelText != nil, name == nil || isTextEntryRole {
            var titleElementValue: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXTitleUIElementAttribute as CFString, &titleElementValue) == .success,
               let titleElementValue, CFGetTypeID(titleElementValue) == AXUIElementGetTypeID() {
                let titleElement = titleElementValue as! AXUIElement
                anchorLabelText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: titleElement)
                    ?? AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: titleElement)
            }
            if anchorLabelText == nil {
                anchorLabelText = RecordedControlReader.nearestAnchorLabel(
                    among: elementToVisit.siblingLabels,
                    controlFrame: frameOnScreen
                )
            }
        }

        return ReplayCandidateControl(
            role: elementToVisit.role,
            subrole: subrole,
            name: isSecureField ? nil : name,
            identifier: identifier,
            anchorLabelText: anchorLabelText,
            pathFromTop: elementToVisit.pathFromTop,
            frameOnScreen: frameOnScreen,
            windowFrameOnScreen: elementToVisit.windowFrameOnScreen,
            windowTitle: elementToVisit.windowTitle
        )
    }
}

// MARK: - One Replay in Progress

/// A saved task being guided: the plan and which step is up. The click
/// and key watching is the walkthrough's (`ClickAlongWalkthrough`).
@MainActor
final class TaskReplay {
    let savedTask: RecordedTask
    let stepPlans: [TaskReplayStepPlan]
    private(set) var currentStepPlanIndex = 0
    /// The click that finished the previous step, Core Graphics
    /// coordinates (used to find a context menu's item).
    var previousStepClickPointInCoreGraphicsCoordinates: CGPoint?
    /// Accessibility search for the current step, cancelled when the step
    /// changes or the replay ends.
    var locateTask: Task<Void, Never>?

    init(savedTask: RecordedTask) {
        self.savedTask = savedTask
        self.stepPlans = TaskReplayPlanner.makePlan(for: savedTask)
    }

    var currentStepPlan: TaskReplayStepPlan? {
        currentStepPlanIndex < stepPlans.count ? stepPlans[currentStepPlanIndex] : nil
    }

    var currentRecordedStep: RecordedTaskStep? {
        currentStepPlan.map { savedTask.steps[$0.recordedStepIndex] }
    }

    /// The recorded step before the current one (a right-click that opened
    /// the menu the current step chooses from).
    var previousRecordedStep: RecordedTaskStep? {
        guard let currentStepPlan, currentStepPlan.recordedStepIndex > 0 else { return nil }
        return savedTask.steps[currentStepPlan.recordedStepIndex - 1]
    }

    var stepNumber: Int { currentStepPlanIndex + 1 }
    var stepCount: Int { stepPlans.count }

    func moveToNextStep() {
        locateTask?.cancel()
        locateTask = nil
        currentStepPlanIndex += 1
    }

    func cancel() {
        locateTask?.cancel()
        locateTask = nil
    }
}
