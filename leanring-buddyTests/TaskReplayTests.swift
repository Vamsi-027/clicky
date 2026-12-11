//
//  TaskReplayTests.swift
//  leanring-buddyTests
//
//  Checks the replay rules: which saved task a sentence asks for, the step
//  plan, what Clicky says, key matching, scoring candidates found through
//  Accessibility, and the context menu offset. No Accessibility, capture
//  or model.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct TaskReplayTests {

    private func makeTask(named taskName: String, steps: [RecordedTaskStep], spokenRequestToStart: String? = nil) -> RecordedTask {
        RecordedTask(
            id: taskName,
            name: taskName,
            createdDate: Date(timeIntervalSince1970: 0),
            steps: steps,
            spokenRequestToStart: spokenRequestToStart
        )
    }

    private func makeStep(_ instruction: String, kind: RecordedTaskEventKind) -> RecordedTaskStep {
        RecordedTaskStep(instruction: instruction, kind: kind, eventIndices: [0])
    }

    private var convertTask: RecordedTask {
        makeTask(named: "Convert and Move a Screenshot", steps: [makeStep("Click the \"Move Here\" button", kind: .click)])
    }

    private var branchTask: RecordedTask {
        makeTask(named: "Make a new branch", steps: [makeStep("Click the \"New Branch…\" menu item", kind: .click)])
    }

    // MARK: Which task

    @Test func replayWordsWithPartOfTheNamePickTheTask() {
        let taskReplayRequest = TaskReplayRequestDetector.classify(
            "replay the convert screenshot task",
            savedTasks: [convertTask, branchTask]
        )
        #expect(taskReplayRequest == .replay(convertTask))
    }

    @Test func aPlainQuestionNamingTheTaskClearlyPicksIt() {
        let taskReplayRequest = TaskReplayRequestDetector.classify(
            "how do I convert and move a screenshot",
            savedTasks: [convertTask, branchTask]
        )
        #expect(taskReplayRequest == .replay(convertTask))
    }

    @Test func anOrdinaryQuestionIsNotAReplay() {
        #expect(TaskReplayRequestDetector.classify("who is virat kohli", savedTasks: [convertTask, branchTask]) == nil)
        #expect(TaskReplayRequestDetector.classify("what's this screenshot about", savedTasks: [convertTask, branchTask]) == nil)
    }

    @Test func noSavedTasksMeansNoReplay() {
        #expect(TaskReplayRequestDetector.classify("replay my task", savedTasks: []) == nil)
    }

    @Test func replayMyTaskWithOneSavedTaskPicksIt() {
        #expect(TaskReplayRequestDetector.classify("replay my task", savedTasks: [convertTask]) == .replay(convertTask))
    }

    @Test func replayMyTaskWithSeveralAsksWhichOne() {
        #expect(TaskReplayRequestDetector.classify("replay my task", savedTasks: [convertTask, branchTask]) == .askWhichTask)
    }

    @Test func askingForTheListListsTasks() {
        #expect(TaskReplayRequestDetector.classify("what tasks do you know?", savedTasks: [convertTask]) == .listSavedTasks)
        #expect(TaskReplayRequestDetector.classify("what have I taught you", savedTasks: [convertTask]) == .listSavedTasks)
    }

    @Test func wordFormsMatch() {
        #expect(TaskReplayRequestDetector.stemmed("screenshots") == TaskReplayRequestDetector.stemmed("screenshot"))
        #expect(TaskReplayRequestDetector.stemmed("moving") == TaskReplayRequestDetector.stemmed("move"))
        #expect(TaskReplayRequestDetector.stemmed("moved") == TaskReplayRequestDetector.stemmed("move"))
    }

    // MARK: Plan

    @Test func typingFollowedByReturnBecomesOneStep() {
        var typingStep = makeStep("Type into the \"Name\" field", kind: .typing)
        typingStep.typedFieldName = "Name"
        var returnStep = makeStep("Press Return", kind: .keyPress)
        returnStep.keyName = "Return"
        let savedTask = makeTask(named: "Name it", steps: [typingStep, returnStep, makeStep("Click the \"OK\" button", kind: .click)])

        let stepPlans = TaskReplayPlanner.makePlan(for: savedTask)
        #expect(stepPlans.count == 2)
        #expect(stepPlans[0].waitKind == .typeIntoField(returnFinishesIt: true))
        #expect(stepPlans[0].spokenInstruction.hasSuffix("then press return"))
        #expect(stepPlans[1].recordedStepIndex == 2)
        #expect(stepPlans[1].waitKind == .clickOnRecordedControl)
    }

    @Test func aClickOnSomethingThatChangesAcceptsAnyClick() {
        var fileStep = makeStep("Click the screenshot file", kind: .click)
        fileStep.changesEachTime = true
        fileStep.inputName = "screenshot"
        let stepPlans = TaskReplayPlanner.makePlan(for: makeTask(named: "Move", steps: [fileStep]))
        #expect(stepPlans[0].waitKind == .clickAnywhere)
        #expect(stepPlans[0].spokenInstruction.contains("pick whichever screenshot you want"))
    }

    @Test func shortcutsAreSaidInWordsAndFinishedByTheKeys() {
        var shortcutStep = makeStep("Press ⌘⇧N", kind: .shortcut)
        shortcutStep.shortcutText = "⇧⌘N"
        let stepPlans = TaskReplayPlanner.makePlan(for: makeTask(named: "Folder", steps: [shortcutStep]))
        #expect(stepPlans[0].waitKind == .pressKeys(keysText: "⇧⌘N"))
        #expect(stepPlans[0].spokenInstruction == "Press command shift N")
    }

    @Test func aStandaloneNoteIsSaidWithTheNextStep() {
        var noteStep = makeStep("make sure it's the latest one", kind: .spokenNote)
        noteStep.noteText = "make sure it's the latest one"
        let stepPlans = TaskReplayPlanner.makePlan(for: makeTask(named: "Note", steps: [noteStep, makeStep("Click the \"OK\" button", kind: .click)]))
        #expect(stepPlans.count == 1)
        #expect(stepPlans[0].spokenInstruction.contains("you said: make sure it's the latest one"))
    }

    @Test func heldKeysDroppedByTheTidyUpAreSaidAnyway() {
        var menuStep = makeStep("Choose \"Convert Image\" from the menu", kind: .click)
        menuStep.heldModifierKeys = "⇧"
        let spokenInstruction = TaskReplaySpeech.spokenInstruction(for: menuStep, waitKind: .clickOnRecordedControl)
        #expect(spokenInstruction.hasPrefix("hold shift and choose"))
    }

    @Test func heldKeysAlreadyInTheStepAreNotRepeated() {
        var clickStep = makeStep("Hold Shift and click the \"Move Here\" button", kind: .click)
        clickStep.heldModifierKeys = "⇧"
        #expect(TaskReplaySpeech.spokenInstruction(for: clickStep, waitKind: .clickOnRecordedControl) == "Hold Shift and click the \"Move Here\" button")
    }

    @Test func submenuArrowsAreSpoken() {
        #expect(TaskReplaySpeech.wordsForSymbols(in: "Choose Quick Actions › Convert Image…") == "Choose Quick Actions, then Convert Image")
    }

    // MARK: Keys

    @Test func theRecordedShortcutMatches() {
        #expect(TaskReplayKeyMatching.pressedKeyMatches(
            expectedKeysText: "⇧⌘N", keyCode: 45,
            hasControl: false, hasOption: false, hasShift: true, hasCommand: true,
            charactersIgnoringModifiers: "n"
        ))
        #expect(!TaskReplayKeyMatching.pressedKeyMatches(
            expectedKeysText: "⇧⌘N", keyCode: 45,
            hasControl: false, hasOption: false, hasShift: false, hasCommand: true,
            charactersIgnoringModifiers: "n"
        ))
    }

    @Test func aNamedKeyOnItsOwnMatches() {
        #expect(TaskReplayKeyMatching.pressedKeyMatches(
            expectedKeysText: "Tab", keyCode: 48,
            hasControl: false, hasOption: false, hasShift: false, hasCommand: false,
            charactersIgnoringModifiers: "\t"
        ))
    }

    // MARK: Scoring

    private let recordedMoveHereButton = RecordedControlTarget(
        role: "AXButton",
        name: "Move Here",
        identifier: "OKButton",
        accessibilityPath: [
            RecordedAccessibilityPathComponent(role: "AXWindow", indexAmongSiblingsWithSameRole: 0),
            RecordedAccessibilityPathComponent(role: "AXButton", indexAmongSiblingsWithSameRole: 3)
        ],
        frameInWindow: CGRect(x: 400, y: 300, width: 90, height: 24)
    )

    private func makeCandidate(
        role: String = "AXButton",
        name: String?,
        identifier: String? = nil,
        buttonIndex: Int = 3,
        frameInWindow: CGRect
    ) -> ReplayCandidateControl {
        let windowFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        return ReplayCandidateControl(
            role: role,
            name: name,
            identifier: identifier,
            pathFromTop: [
                RecordedAccessibilityPathComponent(role: "AXWindow", indexAmongSiblingsWithSameRole: 1),
                RecordedAccessibilityPathComponent(role: role, indexAmongSiblingsWithSameRole: buttonIndex)
            ],
            frameOnScreen: frameInWindow.offsetBy(dx: windowFrame.minX, dy: windowFrame.minY),
            windowFrameOnScreen: windowFrame
        )
    }

    @Test func theSameButtonWinsOverItsNeighbours() {
        let cancelButton = makeCandidate(name: "Cancel", identifier: "CancelButton", buttonIndex: 2, frameInWindow: CGRect(x: 300, y: 300, width: 90, height: 24))
        let moveHereButton = makeCandidate(name: "Move Here", identifier: "OKButton", frameInWindow: CGRect(x: 400, y: 300, width: 90, height: 24))
        let locatedControl = ReplayTargetScoring.bestMatch(
            among: [cancelButton, moveHereButton],
            recordedTarget: recordedMoveHereButton,
            recordedWindowTitle: nil
        )
        #expect(locatedControl?.frameOnScreen == moveHereButton.frameOnScreen)
        #expect(locatedControl?.reasons.contains("identifier") == true)
    }

    @Test func aMovedButtonIsStillFoundByName() {
        let movedButton = makeCandidate(name: "Move Here", buttonIndex: 5, frameInWindow: CGRect(x: 50, y: 20, width: 90, height: 24))
        #expect(ReplayTargetScoring.bestMatch(among: [movedButton], recordedTarget: recordedMoveHereButton, recordedWindowTitle: nil) != nil)
    }

    @Test func aDifferentButtonInTheSameSpotIsNotAccepted() {
        let otherButton = makeCandidate(name: "Delete", identifier: "DeleteButton", frameInWindow: CGRect(x: 400, y: 300, width: 90, height: 24))
        #expect(ReplayTargetScoring.bestMatch(among: [otherButton], recordedTarget: recordedMoveHereButton, recordedWindowTitle: nil) == nil)
    }

    @Test func theWrongRoleIsNeverACandidate() {
        let link = makeCandidate(role: "AXLink", name: "Move Here", frameInWindow: CGRect(x: 400, y: 300, width: 90, height: 24))
        #expect(ReplayTargetScoring.score(candidate: link, recordedTarget: recordedMoveHereButton, recordedWindowTitle: nil) == nil)
    }

    @Test func appKitMadeIdentifiersDontCount() {
        #expect(!ReplayTargetScoring.isStableIdentifier("_NS:42"))
        #expect(ReplayTargetScoring.isStableIdentifier("NewFolderButton"))
    }

    @Test func aNamelessFieldIsFoundByTheLabelBesideIt() {
        let recordedField = RecordedControlTarget(
            role: "AXTextField",
            anchorLabelText: "Name of new folder:",
            accessibilityPath: []
        )
        var fieldCandidate = makeCandidate(role: "AXTextField", name: nil, frameInWindow: CGRect(x: 10, y: 10, width: 200, height: 22))
        fieldCandidate.anchorLabelText = "Name of new folder:"
        #expect(ReplayTargetScoring.bestMatch(among: [fieldCandidate], recordedTarget: recordedField, recordedWindowTitle: nil) != nil)
        fieldCandidate.anchorLabelText = "Where:"
        #expect(ReplayTargetScoring.bestMatch(among: [fieldCandidate], recordedTarget: recordedField, recordedWindowTitle: nil) == nil)
    }

    @Test func pathPointsPreferTheSamePath() {
        let recordedPath = recordedMoveHereButton.accessibilityPath
        let samePath = makeCandidate(name: nil, frameInWindow: .zero).pathFromTop
        let otherIndexPath = makeCandidate(name: nil, buttonIndex: 4, frameInWindow: .zero).pathFromTop
        #expect(ReplayTargetScoring.pathSimilarityPoints(recordedPath: recordedPath, candidatePath: samePath) == 30)
        #expect(ReplayTargetScoring.pathSimilarityPoints(recordedPath: recordedPath, candidatePath: otherIndexPath) == 0)
    }

    @Test func aContextMenuItemKeepsItsOffsetFromTheRightClick() {
        let expectedPoint = ReplayTargetScoring.expectedMenuItemPoint(
            recordedOpeningClickPoint: CGPoint(x: 500, y: 300),
            recordedMenuItemClickPoint: CGPoint(x: 560, y: 420),
            openingClickPointNow: CGPoint(x: 100, y: 200)
        )
        #expect(expectedPoint == CGPoint(x: 160, y: 320))
    }

    // MARK: Fallback question

    @Test func theFallbackQuestionCarriesTheRecordedStep() {
        var moveStep = makeStep("Click the \"Move Here\" button", kind: .click)
        moveStep.applicationName = "Tangerine"
        moveStep.windowTitle = "Move Item"
        moveStep.target = recordedMoveHereButton
        let savedTask = makeTask(named: "Convert and Move a Screenshot", steps: [moveStep])
        let stepPlan = TaskReplayPlanner.makePlan(for: savedTask)[0]
        let question = TaskReplayPrompt.findStepQuestion(savedTask: savedTask, stepPlan: stepPlan, stepNumber: 1, stepCount: 1, userWords: nil)
        #expect(question.contains("step 1 of 1"))
        #expect(question.contains("in Tangerine"))
        #expect(question.contains("target(...)"))
    }

    // MARK: Drags and particular files

    private let recordedScreenshotCell = RecordedControlTarget(
        role: "AXCell",
        anchorLabelText: "Screenshot 2026-11-23 at 3.11.20 PM.jpg",
        accessibilityPath: []
    )

    private func makePressStep(_ instruction: String) -> RecordedTaskStep {
        var pressStep = makeStep(instruction, kind: .click)
        pressStep.target = recordedScreenshotCell
        pressStep.clickPointOnScreen = CGPoint(x: 914, y: 274)
        return pressStep
    }

    private func makeReleaseStep(_ instruction: String, dragStart: CGPoint?, insideMenu: Bool, target: RecordedControlTarget? = nil) -> RecordedTaskStep {
        var releaseStep = makeStep(instruction, kind: .click)
        releaseStep.wasChosenByReleasingMouse = true
        releaseStep.clickedInsideOpenMenu = insideMenu
        releaseStep.clickPointOnScreen = CGPoint(x: 880, y: 223)
        releaseStep.dragStartPointOnScreen = dragStart
        releaseStep.heldModifierKeys = "⇧"
        releaseStep.target = target
        return releaseStep
    }

    @Test func fileAndDatedNamesLookLikeOneParticularItem() {
        #expect(TaskReplayItemNames.looksLikeFileOrDatedName("Screenshot 2026-11-23 at 3.11.20 PM.jpg"))
        #expect(TaskReplayItemNames.looksLikeFileOrDatedName("report.pdf"))
        #expect(TaskReplayItemNames.looksLikeFileOrDatedName("Notes 2025-01-05"))
        #expect(!TaskReplayItemNames.looksLikeFileOrDatedName("Move Here"))
        #expect(!TaskReplayItemNames.looksLikeFileOrDatedName("test"))
        #expect(TaskReplayItemNames.looksLikeOneParticularItem(recordedScreenshotCell))
        #expect(!TaskReplayItemNames.looksLikeOneParticularItem(RecordedControlTarget(role: "AXButton", name: "Save.pdf", accessibilityPath: [])))
    }

    @Test func aClickOnAParticularFileAcceptsAnyClick() {
        let selectStep = makePressStep("Select the image you want to convert.")
        let stepPlans = TaskReplayPlanner.makePlan(for: makeTask(named: "Convert", steps: [selectStep]))
        #expect(stepPlans.map(\.waitKind) == [.clickAnywhere])
        #expect(stepPlans[0].spokenInstruction.contains("whichever one you want"))
    }

    @Test func aPressAndTheReleaseThatEndedItsDragBecomeOneDragStep() {
        let task = makeTask(named: "Convert an Image to PDF", steps: [
            makePressStep("Select the image you want to convert."),
            makePressStep("Press on the selected image and start dragging, then hold Shift to open the Tangerine wheel."),
            makeReleaseStep("Keep holding Shift, drag to PDF on the wheel, and let go.", dragStart: nil, insideMenu: true)
        ])
        let stepPlans = TaskReplayPlanner.makePlan(for: task)
        #expect(stepPlans.count == 2)
        #expect(stepPlans[1].recordedStepIndex == 1)
        #expect(stepPlans[1].dragReleaseRecordedStepIndex == 2)
        #expect(stepPlans[1].waitKind == .dragAndLetGo(releaseOffsetFromPress: CGSize(width: -34, height: -51), startsOnSelectedItem: true))
        #expect(stepPlans[1].spokenInstruction.contains("then keep holding Shift, drag to PDF"))
    }

    @Test func aReleaseThatStartedElsewhereIsNotFoldedIntoThePress() {
        let steps = [
            makePressStep("Click the image"),
            makeReleaseStep("Drag to the spot shown and let go", dragStart: CGPoint(x: 100, y: 100), insideMenu: false)
        ]
        #expect(TaskReplayPlanner.dragReleaseStepIndex(forPressAt: 0, in: steps) == nil)
        let stepPlans = TaskReplayPlanner.makePlan(for: makeTask(named: "Drag", steps: steps))
        #expect(stepPlans.map(\.waitKind.isDrag) == [false, true])
    }

    @Test func aReadableMenuItemChosenByLettingGoKeepsItsOwnStep() {
        let menuItem = RecordedControlTarget(role: "AXMenuItem", name: "Move Item", accessibilityPath: [])
        let steps = [
            makePressStep("Click the image"),
            makeReleaseStep("Choose Move Item", dragStart: CGPoint(x: 914, y: 274), insideMenu: true, target: menuItem)
        ]
        #expect(TaskReplayPlanner.dragReleaseStepIndex(forPressAt: 0, in: steps) == nil)
    }

    @Test func aDragStepSaysTheHeldKeysAndWhereToLetGo() {
        var pressStep = makePressStep("Click the image")
        pressStep.target = RecordedControlTarget(role: "AXImage", name: "Photo", accessibilityPath: [])
        let releaseStep = makeReleaseStep("Drag to the \"PDF\" item and let go", dragStart: nil, insideMenu: false)
        let spokenLine = TaskReplaySpeech.spokenDragInstruction(pressStep: pressStep, releaseStep: releaseStep)
        #expect(spokenLine.hasPrefix("Press on the image, then drag to"))
        #expect(spokenLine.hasSuffix("holding shift while you drag"))
    }
}
