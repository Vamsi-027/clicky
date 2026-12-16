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
    /// never saved) are skipped. Renaming and deleting live in
    /// SavedTasksList.swift.
    static func loadAllSavedTasks(inTasksFolder tasksFolderURL: URL = RecordedTaskStore.tasksFolderURL) -> [RecordedTask] {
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

        // Skills v2: the task's goal and the ways the clean-up guessed
        // someone would ask for it ("how do I export a slow zoom?"). One of
        // them has to be named clearly.
        if let askedTask = taskMatchingGoalOrExampleAsk(transcriptWords: transcriptWords, savedTasks: savedTasks) {
            return .replay(askedTask)
        }

        if hasReplayIntent && mentionsATask(normalizedTranscript) {
            return savedTasks.count == 1 ? .replay(savedTasks[0]) : .askWhichTask
        }
        return nil
    }

    /// The task one of whose asks (goal or example ask) the sentence
    /// covers best, when it covers at least three quarters of that ask's
    /// words and two or more of them.
    static func taskMatchingGoalOrExampleAsk(transcriptWords: Set<String>, savedTasks: [RecordedTask]) -> RecordedTask? {
        var bestTask: RecordedTask?
        var bestCoverage = 0.0
        var bestMatchedWordCount = 0
        for savedTask in savedTasks {
            var asks: [String] = savedTask.exampleAsks ?? []
            if let goal = savedTask.goal { asks.insert(goal, at: 0) }
            for ask in asks {
                let askWords = Set(meaningfulWords(in: ask))
                guard askWords.count >= 2 else { continue }
                let matchedWordCount = transcriptWords.intersection(askWords).count
                let coverage = Double(matchedWordCount) / Double(askWords.count)
                if coverage > bestCoverage || (coverage == bestCoverage && matchedWordCount > bestMatchedWordCount) {
                    bestTask = savedTask
                    bestCoverage = coverage
                    bestMatchedWordCount = matchedWordCount
                }
            }
        }
        guard bestCoverage >= coverageNeededWithoutReplayWords, bestMatchedWordCount >= 2 else { return nil }
        return bestTask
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
    /// Press, drag and let go (a file onto a folder, a picture onto a
    /// wheel of choices that appears mid-drag). The step finishes when the
    /// mouse is let go away from where it was pressed. The offset is how
    /// far the recording dragged (Core Graphics, y down), for the arrow;
    /// nil when unknown. When it starts on the selected item (a file that
    /// is different each time), the ring goes on whatever is selected now.
    case dragAndLetGo(releaseOffsetFromPress: CGSize?, startsOnSelectedItem: Bool)
    /// Scrolling "up", "down", "left" or "right"; finishes once the user
    /// has scrolled that way and paused (or says next).
    case scroll(direction: String)
}

extension TaskReplayWaitKind {
    var isDrag: Bool {
        if case .dragAndLetGo = self { return true }
        return false
    }
}

/// Tells a click on one particular file, photo or row (different next
/// time) from a click on a control (the same every time).
nonisolated enum TaskReplayItemNames {

    /// True when the clicked thing is named like a file ("Screenshot
    /// 2026-11-23 at 3.11.20 PM.jpg", "report.pdf") or carries a date.
    static func looksLikeOneParticularItem(_ target: RecordedControlTarget?) -> Bool {
        guard let target else { return false }
        let itemRoles: Set<String> = ["AXCell", "AXRow", "AXImage", "AXStaticText", "AXTextField", "AXGroup", "AXOutlineRow"]
        guard itemRoles.contains(target.role) else { return false }
        let names = [target.name, target.anchorLabelText].compactMap { $0 }
        return names.contains { looksLikeFileOrDatedName($0) }
    }

    static func looksLikeFileOrDatedName(_ name: String) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileExtensionPattern = #"\.[A-Za-z0-9]{2,5}$"#
        let datePattern = #"\b(19|20)\d{2}[-/.]\d{1,2}[-/.]\d{1,2}\b"#
        let timePattern = #"\b\d{1,2}[.:]\d{2}([.:]\d{2})?\s?(AM|PM|am|pm)\b"#
        return [fileExtensionPattern, datePattern, timePattern].contains {
            trimmedName.range(of: $0, options: .regularExpression) != nil
        }
    }
}

nonisolated struct TaskReplayStepPlan: Equatable, Sendable {
    /// The recorded step this replays (index into `RecordedTask.steps`).
    let recordedStepIndex: Int
    let waitKind: TaskReplayWaitKind
    /// The line Clicky says, in words (no key symbols).
    let spokenInstruction: String
    /// For a drag whose release was recorded as the next step: that step
    /// (folded into this one).
    var dragReleaseRecordedStepIndex: Int? = nil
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
                if let dragReleaseStepIndex = dragReleaseStepIndex(forPressAt: recordedStepIndex, in: savedTask.steps) {
                    // A press whose drag ended on the next step: one step.
                    let releaseStep = savedTask.steps[dragReleaseStepIndex]
                    let dragWaitKind = TaskReplayWaitKind.dragAndLetGo(
                        releaseOffsetFromPress: releaseOffset(from: recordedStep.clickPointOnScreen, to: releaseStep.clickPointOnScreen),
                        startsOnSelectedItem: startsOnItemThatChangesEachTime(recordedStep)
                    )
                    stepPlans.append(TaskReplayStepPlan(
                        recordedStepIndex: recordedStepIndex,
                        waitKind: dragWaitKind,
                        spokenInstruction: spokenInstructionWithNotes(
                            TaskReplaySpeech.spokenDragInstruction(pressStep: recordedStep, releaseStep: releaseStep),
                            noteTexts: [pendingNoteText, recordedStep.noteText, releaseStep.noteText]
                        ),
                        dragReleaseRecordedStepIndex: dragReleaseStepIndex
                    ))
                    pendingNoteText = nil
                    recordedStepIndex = dragReleaseStepIndex
                    continue
                }
                if recordedStep.dragReleasePointOnScreen != nil {
                    // The tidy-up merged the press and its release.
                    waitKind = .dragAndLetGo(
                        releaseOffsetFromPress: releaseOffset(from: recordedStep.clickPointOnScreen, to: recordedStep.dragReleasePointOnScreen),
                        startsOnSelectedItem: startsOnItemThatChangesEachTime(recordedStep)
                    )
                } else if recordedStep.wasChosenByReleasingMouse == true, recordedStep.clickedInsideOpenMenu != true {
                    // The end of a drag whose press wasn't kept: any drag.
                    waitKind = .dragAndLetGo(releaseOffsetFromPress: nil, startsOnSelectedItem: false)
                } else if recordedStep.changesEachTime
                            || isClickInPrivateWindow(recordedStep)
                            || TaskReplayItemNames.looksLikeOneParticularItem(recordedStep.target) {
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
            case .scroll:
                waitKind = .scroll(direction: recordedStep.scrollDirection ?? "down")
            }

            let spokenInstruction = spokenInstructionWithNotes(
                waitKind.isDrag
                    ? TaskReplaySpeech.spokenDragInstruction(pressStep: recordedStep, releaseStep: nil)
                    : TaskReplaySpeech.spokenInstruction(for: recordedStep, waitKind: waitKind),
                noteTexts: [pendingNoteText, recordedStep.noteText]
            )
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

    /// The press of a drag and drop whose release is the next step: the
    /// next step was recorded by letting go of the mouse, and either began
    /// at this press or (older recordings) doesn't say where it began. A
    /// release on a readable menu item keeps its own step (press to open
    /// the menu, then the item is ringed).
    static func dragReleaseStepIndex(forPressAt pressStepIndex: Int, in steps: [RecordedTaskStep]) -> Int? {
        let pressStep = steps[pressStepIndex]
        guard pressStep.kind == .click || pressStep.kind == .rightClick,
              pressStep.wasChosenByReleasingMouse != true,
              pressStep.dragReleasePointOnScreen == nil else { return nil }
        let releaseStepIndex = pressStepIndex + 1
        guard steps.indices.contains(releaseStepIndex) else { return nil }
        let releaseStep = steps[releaseStepIndex]
        guard releaseStep.kind == .click, releaseStep.wasChosenByReleasingMouse == true else { return nil }
        if releaseStep.clickedInsideOpenMenu == true, releaseStep.target?.role == "AXMenuItem" { return nil }
        if let dragStartPoint = releaseStep.dragStartPointOnScreen, let pressPoint = pressStep.clickPointOnScreen {
            guard hypot(dragStartPoint.x - pressPoint.x, dragStartPoint.y - pressPoint.y) <= 16 else { return nil }
        }
        return releaseStepIndex
    }

    static func releaseOffset(from pressPoint: CGPoint?, to releasePoint: CGPoint?) -> CGSize? {
        guard let pressPoint, let releasePoint else { return nil }
        return CGSize(width: releasePoint.x - pressPoint.x, height: releasePoint.y - pressPoint.y)
    }

    private static func startsOnItemThatChangesEachTime(_ pressStep: RecordedTaskStep) -> Bool {
        pressStep.changesEachTime || TaskReplayItemNames.looksLikeOneParticularItem(pressStep.target)
    }

    private static func spokenInstructionWithNotes(_ spokenInstruction: String, noteTexts: [String?]) -> String {
        let cleanedNoteTexts = noteTexts.compactMap { noteText -> String? in
            guard let noteText = noteText?.trimmingCharacters(in: .whitespacesAndNewlines), !noteText.isEmpty else { return nil }
            return noteText
        }
        guard !cleanedNoteTexts.isEmpty else { return spokenInstruction }
        return spokenInstruction + ". you said: " + cleanedNoteTexts.joined(separator: ". ")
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
            // A menu item with a keyboard shortcut: say the faster way too.
            if let menuItemShortcutText = recordedStep.target?.menuItemShortcutText,
               !menuItemShortcutText.isEmpty,
               !instruction.contains(menuItemShortcutText) {
                if instruction.hasSuffix(".") { instruction.removeLast() }
                instruction += ". or press " + menuItemShortcutText
            }
        case .clickAnywhere:
            if let inputName = recordedStep.inputName, !inputName.isEmpty {
                instruction += ". pick whichever \(inputName) you want this time"
            } else if TaskReplayItemNames.looksLikeOneParticularItem(recordedStep.target) {
                instruction += ". pick whichever one you want this time"
            }
        case .typeIntoField(let returnFinishesIt):
            if recordedStep.changesEachTime, let inputName = recordedStep.inputName, !inputName.isEmpty {
                instruction += ". type the \(inputName) you want this time"
            }
            instruction += returnFinishesIt ? ", then press return" : ", then say next"
        case .pressKeys, .dragAndLetGo:
            break
        case .scroll:
            instruction += ", and i'll go on once you've scrolled"
        }

        return wordsForSymbols(in: instruction)
    }

    /// One press-drag-release said as one line: the press step's words
    /// ("click" becomes "press on"), then where to let go when the press
    /// step doesn't already say it, and any held keys the words left out.
    static func spokenDragInstruction(pressStep: RecordedTaskStep, releaseStep: RecordedTaskStep?) -> String {
        var instruction = pressStep.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if instruction.hasPrefix("Click ") {
            instruction = "Press on " + String(instruction.dropFirst("Click ".count))
        }
        let pressWordsSayWhereToLetGo = ["let go", "release", "drop"].contains { instruction.lowercased().contains($0) }
        if let releaseStep, !pressWordsSayWhereToLetGo {
            let releaseInstruction = releaseStep.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !releaseInstruction.isEmpty {
                if instruction.hasSuffix(".") { instruction.removeLast() }
                instruction += ", then " + lowercasingFirstLetter(releaseInstruction)
            }
        } else if releaseStep == nil, !pressWordsSayWhereToLetGo {
            if instruction.hasSuffix(".") { instruction.removeLast() }
            instruction += ", drag, and let go where you did last time"
        }

        let heldKeyNames = RecordedKeyDescription.heldModifierKeyNames(fromSymbols: pressStep.heldModifierKeys, leavingOutControlForRightClick: pressStep.kind == .rightClick)
            + RecordedKeyDescription.heldModifierKeyNames(fromSymbols: releaseStep?.heldModifierKeys, leavingOutControlForRightClick: false)
        var missingHeldKeyNames: [String] = []
        for heldKeyName in heldKeyNames where !instruction.lowercased().contains(heldKeyName.lowercased())
            && !missingHeldKeyNames.contains(heldKeyName) {
            missingHeldKeyNames.append(heldKeyName)
        }
        if !missingHeldKeyNames.isEmpty {
            if instruction.hasSuffix(".") { instruction.removeLast() }
            instruction += ", holding \(missingHeldKeyNames.joined(separator: " and ").lowercased()) while you drag"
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
    /// The windows on screen when the current step was shown, to tell
    /// whether the step opened a new one (TaskReplayStepCheck).
    var windowNumbersWhenStepStarted: Set<CGWindowID> = []
    /// The step check already sent the user back once on this step; the
    /// next attempt goes on whatever happens, so a check that's wrong for
    /// this app can't trap the replay.
    var hasRepeatedCurrentStepAfterFailedCheck = false

    // Skills v2: what the guide knows about the current step.

    /// How the current step's control was found ("accessibility", "learned
    /// clue", "its words", "picture", "model"), for the run log.
    var currentStepFoundBy: String?
    /// When the current step was shown.
    var currentStepStartDate = Date()
    /// The model was asked to find the current step.
    var askedModelOnCurrentStep = false
    /// Text on screen when the step was shown, for "text appeared/gone"
    /// checks. Nil until read.
    var visibleTextLinesWhenStepStarted: [String]?
    /// Watches for the current step's result while waiting (any route
    /// counts). Cancelled when the step changes or the replay ends.
    var resultWatchTask: Task<Void, Never>?
    /// The step's menu bar menu was ringed first; the step is shown again
    /// once that menu opens.
    var isWaitingForMenuBarMenuToOpen = false
    /// The app in front when the current step was shown.
    var frontApplicationNameWhenStepStarted: String?

    init(savedTask: RecordedTask) {
        self.savedTask = savedTask
        self.savedTaskWithLearnedClues = savedTask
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

    /// The task as saved, plus clues learned while guiding (written back
    /// to task.json so the next run finds the controls faster).
    var savedTaskWithLearnedClues: RecordedTask

    /// The recorded step whose result shows that a planned step is done:
    /// for a drag, what happened after letting go.
    func recordedStepThatEndsStepPlan(at stepPlanIndex: Int) -> RecordedTaskStep? {
        guard stepPlans.indices.contains(stepPlanIndex) else { return nil }
        let stepPlan = stepPlans[stepPlanIndex]
        let endingStepIndex = stepPlan.dragReleaseRecordedStepIndex ?? stepPlan.recordedStepIndex
        return savedTask.steps[endingStepIndex]
    }

    /// Skills v2 result checks of a planned step; empty for old tasks.
    func resultChecks(ofStepPlanAt stepPlanIndex: Int) -> [SkillResultCheck] {
        recordedStepThatEndsStepPlan(at: stepPlanIndex)?.resultChecks ?? []
    }

    var resultChecksByPlannedStep: [[SkillResultCheck]] {
        stepPlans.indices.map { resultChecks(ofStepPlanAt: $0) }
    }

    var applicationNamesByPlannedStep: [String?] {
        stepPlans.map { savedTask.steps[$0.recordedStepIndex].applicationName }
    }

    func moveToNextStep() {
        jumpToStepPlan(at: currentStepPlanIndex + 1)
    }

    /// Goes to any step (start mid-task, "go back", "start over").
    func jumpToStepPlan(at stepPlanIndex: Int) {
        stopWatchingCurrentStep()
        currentStepPlanIndex = max(0, min(stepPlanIndex, stepPlans.count))
        hasRepeatedCurrentStepAfterFailedCheck = false
        currentStepFoundBy = nil
        askedModelOnCurrentStep = false
        visibleTextLinesWhenStepStarted = nil
        isWaitingForMenuBarMenuToOpen = false
    }

    func cancel() {
        stopWatchingCurrentStep()
    }

    private func stopWatchingCurrentStep() {
        locateTask?.cancel()
        locateTask = nil
        resultWatchTask?.cancel()
        resultWatchTask = nil
    }
}

// MARK: - Going Back

/// Words during a replay that move it: "go back", "start over".
nonisolated enum TaskReplayNavigationCommand: Equatable, Sendable {
    case goBackOneStep
    case startOver

    static func command(from spokenWords: String) -> TaskReplayNavigationCommand? {
        let normalizedWords = TaskReplayRequestDetector.normalizedSentence(spokenWords)
        let startOverPhrases = ["start over", "from the start", "from the beginning", "start again", "restart"]
        if startOverPhrases.contains(where: { normalizedWords.contains($0) }) {
            return .startOver
        }
        let goBackPhrases = ["go back", "back one", "previous step", "last step again", "step back", "undo that step"]
        if goBackPhrases.contains(where: { normalizedWords.contains($0) }) || normalizedWords == "back" {
            return .goBackOneStep
        }
        return nil
    }
}

// MARK: - Did The Step Work

/// After a step's click, compares what the recording saw happen (a menu
/// opening, a new window, another app coming forward) with what is on
/// screen now. Only signals that hold in any app are used: window titles
/// are not compared, since they often carry a file or item name.
nonisolated enum TaskReplayStepCheck {

    /// What the recording expected that isn't there, in words for the
    /// voice ("a menu"); nil when the step looks done or there's nothing
    /// to check.
    static func missingResult(
        expectedAfterClick: RecordedAfterClickObservation?,
        recordedApplicationName: String?,
        windowNumbersWhenStepStarted: Set<CGWindowID>,
        windowsNow: [OnScreenWindowSummary],
        frontApplicationNameNow: String?
    ) -> String? {
        guard let expectedAfterClick else { return nil }
        if expectedAfterClick.menuOpened {
            let isMenuOpenNow = windowsNow.contains { $0.windowLayer == OnScreenWindowList.popUpMenuWindowLayer }
            return isMenuOpenNow ? nil : "a menu"
        }
        if !expectedAfterClick.newWindowTitles.isEmpty {
            let hasNewWindowNow = windowsNow.contains {
                !windowNumbersWhenStepStarted.contains($0.windowNumber) && $0.windowLayer == 0
            }
            if !hasNewWindowNow { return "a new window" }
        }
        // The step brought another app forward (a file opening in its app).
        if let expectedFrontApplicationName = expectedAfterClick.frontApplicationNameAfterClick,
           let recordedApplicationName,
           expectedFrontApplicationName != recordedApplicationName,
           let frontApplicationNameNow,
           frontApplicationNameNow != expectedFrontApplicationName {
            return expectedFrontApplicationName + " opening"
        }
        return nil
    }

    static func spokenRetryLine(missingResult: String) -> String {
        "hmm, last time that brought up \(missingResult), and i don't see it. try that step again, or say next if it worked."
    }
}

// MARK: - The Selected Item

/// Finds the item selected in an app right now (the file selected in a
/// Finder window, a row in a list), for a drag that starts on whatever the
/// user picked this time.
nonisolated enum SelectedItemLocator {

    private static let messagingTimeoutInSeconds: Float = 0.25

    /// The first selected item's frame on screen (Core Graphics), or nil.
    static func selectedItemFrame(inApplicationWithProcessIdentifier processIdentifier: pid_t) -> CGRect? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutInSeconds)

        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return nil }
        // The focused element is usually the list itself, or a row in it:
        // look on it and up to three parents for a selection.
        var elementToCheck: AXUIElement? = (focusedElementValue as! AXUIElement)
        for _ in 0..<4 {
            guard let currentElement = elementToCheck else { break }
            for selectionAttributeName in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute, kAXSelectedCellsAttribute] {
                var selectedElementsValue: CFTypeRef?
                guard AXUIElementCopyAttributeValue(currentElement, selectionAttributeName as CFString, &selectedElementsValue) == .success,
                      let selectedElements = selectedElementsValue as? [AXUIElement] else { continue }
                for selectedElement in selectedElements {
                    if let selectedFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: selectedElement),
                       selectedFrame.width > 2, selectedFrame.height > 2 {
                        return selectedFrame
                    }
                }
            }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue,
                  CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { break }
            elementToCheck = (parentValue as! AXUIElement)
        }
        return nil
    }
}
