//
//  TaskRecordingTests.swift
//  leanring-buddyTests
//
//  Checks the "watch me do this" rules: turning raw events into steps,
//  the voice phrases, reading the clean-up reply, the file format, and the
//  label and picture math. No monitors, Accessibility, capture or model.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct TaskRecordingTests {

    private func makeButtonTarget(named buttonName: String) -> RecordedControlTarget {
        RecordedControlTarget(
            role: "AXButton",
            name: buttonName,
            accessibilityPath: [
                RecordedAccessibilityPathComponent(role: "AXWindow", title: "Project", indexAmongSiblingsWithSameRole: 0),
                RecordedAccessibilityPathComponent(role: "AXButton", title: buttonName, indexAmongSiblingsWithSameRole: 2)
            ]
        )
    }

    private func makeClick(on target: RecordedControlTarget?, at secondsSinceStart: Double, clickCount: Int = 1) -> RecordedTaskEvent {
        var clickEvent = RecordedTaskEvent(kind: .click, secondsSinceStart: secondsSinceStart, applicationName: "Xcode")
        clickEvent.target = target
        clickEvent.clickCount = clickCount
        return clickEvent
    }

    private func makeTyping(into fieldName: String?, characterCount: Int, at secondsSinceStart: Double) -> RecordedTaskEvent {
        var typingEvent = RecordedTaskEvent(kind: .typing, secondsSinceStart: secondsSinceStart, applicationName: "Xcode")
        typingEvent.typedFieldName = fieldName
        typingEvent.typedCharacterCount = characterCount
        typingEvent.typedIntoSecureField = false
        return typingEvent
    }

    // MARK: Steps

    @Test func clickBecomesAStepWithReadableText() {
        let steps = RecordedTaskStepBuilder.buildSteps(from: [makeClick(on: makeButtonTarget(named: "Commit"), at: 1)])
        #expect(steps.count == 1)
        #expect(steps[0].instruction == "Click the \"Commit\" button in Xcode")
        #expect(steps[0].eventIndices == [0])
    }

    @Test func twoQuickClicksOnTheSameButtonAreADoubleClick() {
        let commitButton = makeButtonTarget(named: "Commit")
        let steps = RecordedTaskStepBuilder.buildSteps(from: [
            makeClick(on: commitButton, at: 1.0),
            makeClick(on: commitButton, at: 1.3, clickCount: 2)
        ])
        #expect(steps.count == 1)
        #expect(steps[0].instruction.hasPrefix("Double-click"))
        #expect(steps[0].eventIndices == [0, 1])
    }

    @Test func slowClicksOnTheSameButtonStayTwoSteps() {
        let commitButton = makeButtonTarget(named: "Commit")
        let steps = RecordedTaskStepBuilder.buildSteps(from: [
            makeClick(on: commitButton, at: 1.0),
            makeClick(on: commitButton, at: 3.0)
        ])
        #expect(steps.count == 2)
    }

    @Test func typingInTheSameFieldIsOneStepAndChangesEachTime() {
        let steps = RecordedTaskStepBuilder.buildSteps(from: [
            makeTyping(into: "Branch name", characterCount: 4, at: 1),
            makeTyping(into: "Branch name", characterCount: 6, at: 2)
        ])
        #expect(steps.count == 1)
        #expect(steps[0].typedCharacterCount == 10)
        #expect(steps[0].changesEachTime)
        #expect(steps[0].inputName == "Branch name")
        #expect(steps[0].instruction == "Type into the \"Branch name\" field")
    }

    @Test func onlyDeletingIsNotAStep() {
        let steps = RecordedTaskStepBuilder.buildSteps(from: [makeTyping(into: "Search", characterCount: 0, at: 1)])
        #expect(steps.isEmpty)
    }

    @Test func spokenNotesAttachToTheStepJustDone() {
        var noteEvent = RecordedTaskEvent(kind: .spokenNote, secondsSinceStart: 3)
        noteEvent.noteText = "the name changes every time"
        var earlyNoteEvent = RecordedTaskEvent(kind: .spokenNote, secondsSinceStart: 0.5)
        earlyNoteEvent.noteText = "first open the menu"
        let steps = RecordedTaskStepBuilder.buildSteps(from: [
            earlyNoteEvent,
            makeClick(on: makeButtonTarget(named: "Source Control"), at: 1),
            makeTyping(into: "Branch name", characterCount: 5, at: 2),
            noteEvent
        ])
        #expect(steps.count == 2)
        #expect(steps[0].noteText == "first open the menu")
        #expect(steps[1].noteText == "the name changes every time")
        #expect(steps[1].eventIndices == [2, 3])
    }

    @Test func clicksInPrivateWindowsKeepOnlyTheAppName() {
        var privateClick = makeClick(on: nil, at: 1)
        privateClick.applicationName = "1Password"
        privateClick.wasInWindowLeftOutOfCapture = true
        let steps = RecordedTaskStepBuilder.buildSteps(from: [privateClick])
        #expect(steps[0].instruction == "Click in 1Password")
    }

    @Test func clicksInsideAnOpenMenuAreMenuChoices() {
        var rightClick = RecordedTaskEvent(kind: .rightClick, secondsSinceStart: 1, applicationName: "Finder")
        rightClick.clickCount = 1
        var menuClick = makeClick(on: nil, at: 2)
        menuClick.applicationName = "Finder"
        menuClick.clickedInsideOpenMenu = true
        let steps = RecordedTaskStepBuilder.buildSteps(from: [rightClick, menuClick])
        #expect(steps.count == 2)
        #expect(steps[0].instruction == "Right-click at the spot shown in Finder to open its menu")
        #expect(steps[1].instruction == "Choose an item in the menu that opened in Finder")
        let prompt = RecordedTaskCleanUp.userPrompt(spokenRequestToStart: nil, steps: steps)
        #expect(prompt.contains("a click inside the menu the previous step opened"))
    }

    @Test func heldKeysAreNamedInTheStep() {
        var shiftClick = makeClick(on: makeButtonTarget(named: "Convert"), at: 1)
        shiftClick.heldModifierKeys = RecordedKeyDescription.heldModifierKeysText(hasControl: false, hasOption: false, hasShift: true, hasCommand: false)
        var releasedInMenu = makeClick(on: nil, at: 2)
        releasedInMenu.clickedInsideOpenMenu = true
        releasedInMenu.wasChosenByReleasingMouse = true
        releasedInMenu.heldModifierKeys = "⇧"
        var controlRightClick = RecordedTaskEvent(kind: .rightClick, secondsSinceStart: 3, applicationName: "Finder")
        controlRightClick.heldModifierKeys = "⌃"
        let steps = RecordedTaskStepBuilder.buildSteps(from: [shiftClick, releasedInMenu, controlRightClick])
        #expect(steps[0].instruction == "Hold Shift and click the \"Convert\" button in Xcode")
        #expect(steps[1].instruction == "Hold Shift and choose an item in the menu that opened in Xcode")
        #expect(steps[2].instruction == "Right-click at the spot shown in Finder to open its menu")
        let prompt = RecordedTaskCleanUp.userPrompt(spokenRequestToStart: nil, steps: steps)
        #expect(prompt.contains("[keys held during the click: ⇧]"))
        #expect(prompt.contains("letting go"))
    }

    @Test func submenuItemsShowTheirMenuPath() {
        let convertItem = RecordedControlTarget(
            role: "AXMenuItem",
            name: "Convert to PNG",
            accessibilityPath: [
                RecordedAccessibilityPathComponent(role: "AXMenu"),
                RecordedAccessibilityPathComponent(role: "AXMenuItem", title: "Quick Actions"),
                RecordedAccessibilityPathComponent(role: "AXMenu"),
                RecordedAccessibilityPathComponent(role: "AXMenuItem", title: "Convert to PNG")
            ]
        )
        #expect(convertItem.descriptionForPeople == "the \"Quick Actions › Convert to PNG\" menu item")
    }

    @Test func textFieldsWithoutANameUseTheirLabel() {
        let branchField = RecordedControlTarget(role: "AXTextField", anchorLabelText: "Branch name", accessibilityPath: [])
        #expect(branchField.descriptionForPeople == "the field next to \"Branch name\"")
        let passwordField = RecordedControlTarget(role: "AXTextField", subrole: "AXSecureTextField", accessibilityPath: [], isSecureField: true)
        #expect(passwordField.descriptionForPeople == "the password field")
    }

    // MARK: Keys

    @Test func shortcutsUseMenuOrderSymbols() {
        #expect(RecordedKeyDescription.shortcutText(keyName: "S", hasControl: false, hasOption: false, hasShift: true, hasCommand: true) == "⇧⌘S")
        #expect(RecordedKeyDescription.keyNameForShortcut(keyCode: 1, charactersIgnoringModifiers: "s") == "S")
        #expect(RecordedKeyDescription.keyNameForShortcut(keyCode: 36, charactersIgnoringModifiers: "\r") == "Return")
    }

    // MARK: Voice

    @Test func startPhrasesStartRecording() {
        #expect(TaskRecordingVoiceCommand.isAskingToStartRecording("Watch me make a new branch in Xcode"))
        #expect(TaskRecordingVoiceCommand.isAskingToStartRecording("okay, let me show you how I export this"))
        #expect(!TaskRecordingVoiceCommand.isAskingToStartRecording("how do I make a new branch"))
        #expect(!TaskRecordingVoiceCommand.isAskingToStartRecording("what is the stopwatch app"))
    }

    @Test func spokenGoalComesFromTheWordsAfterTheStartPhrase() {
        #expect(TaskRecordingVoiceCommand.spokenGoal(fromStartRequest: "Watch me make a new branch in Xcode") == "make a new branch in xcode")
        #expect(TaskRecordingVoiceCommand.spokenGoal(fromStartRequest: "let me show you how to export a PDF") == "export a pdf")
        #expect(TaskRecordingVoiceCommand.spokenGoal(fromStartRequest: "watch me") == nil)
    }

    @Test func doneAndCancelWhileRecording() {
        #expect(TaskRecordingVoiceCommand.classifyWhileRecording("Done.") == .stopAndReview)
        #expect(TaskRecordingVoiceCommand.classifyWhileRecording("That's it") == .stopAndReview)
        #expect(TaskRecordingVoiceCommand.classifyWhileRecording("never mind") == .cancelRecording)
        #expect(TaskRecordingVoiceCommand.classifyWhileRecording("this part changes every time") == .note("this part changes every time"))
    }

    // MARK: Clean-up reply

    @Test func readsAValidCleanUpReplyEvenInFences() {
        let replyText = """
        ```json
        {"name": "Make a new branch", "summary": "Creates a git branch in Xcode.",
         "steps": [{"from": [1, 2], "instruction": "Open Source Control, then New Branch…", "changesEachTime": false, "inputName": null},
                   {"from": [4], "instruction": "Type the branch name", "changesEachTime": true, "inputName": "branch name"}]}
        ```
        """
        let cleanUpResult = RecordedTaskCleanUp.parseResponse(replyText, originalStepCount: 4)
        #expect(cleanUpResult?.taskName == "Make a new branch")
        #expect(cleanUpResult?.cleanedSteps.count == 2)
        #expect(cleanUpResult?.cleanedSteps[1].inputName == "branch name")
    }

    @Test func rejectsRepliesThatReuseReorderOrInventSteps() {
        let reusedStep = #"{"name": "X y", "steps": [{"from": [1], "instruction": "a"}, {"from": [1], "instruction": "b"}]}"#
        let outOfOrder = #"{"name": "X y", "steps": [{"from": [2], "instruction": "a"}, {"from": [1], "instruction": "b"}]}"#
        let invented = #"{"name": "X y", "steps": [{"from": [5], "instruction": "a"}]}"#
        #expect(RecordedTaskCleanUp.parseResponse(reusedStep, originalStepCount: 3) == nil)
        #expect(RecordedTaskCleanUp.parseResponse(outOfOrder, originalStepCount: 3) == nil)
        #expect(RecordedTaskCleanUp.parseResponse(invented, originalStepCount: 3) == nil)
        #expect(RecordedTaskCleanUp.parseResponse("sorry, I can't", originalStepCount: 3) == nil)
    }

    @Test func applyingKeepsRecordedDetailsAndDropsLeftOutSteps() {
        let automaticSteps = RecordedTaskStepBuilder.buildSteps(from: [
            makeClick(on: makeButtonTarget(named: "Source Control"), at: 1),
            makeClick(on: makeButtonTarget(named: "Empty"), at: 2),
            makeTyping(into: "Branch name", characterCount: 5, at: 3)
        ])
        let cleanUpResult = RecordedTaskCleanUpResult(
            taskName: "Make a branch",
            summary: nil,
            cleanedSteps: [
                .init(originalStepNumbers: [1], instruction: "Open Source Control", changesEachTime: false, inputName: nil),
                .init(originalStepNumbers: [3], instruction: "Type the branch name", changesEachTime: true, inputName: "branch name")
            ]
        )
        let cleanedSteps = RecordedTaskCleanUp.applying(cleanUpResult, to: automaticSteps)
        #expect(cleanedSteps.count == 2)
        #expect(cleanedSteps[0].target?.name == "Source Control")
        #expect(cleanedSteps[1].eventIndices == [2])
        #expect(cleanedSteps[1].inputName == "branch name")
    }

    private func makeDropEvent(at secondsSinceStart: Double) -> RecordedTaskEvent {
        var dropEvent = makeClick(on: makeButtonTarget(named: "Applications"), at: secondsSinceStart)
        dropEvent.wasChosenByReleasingMouse = true
        dropEvent.clickedInsideOpenMenu = false
        dropEvent.heldModifierKeys = "⌥"
        dropEvent.dragStartPointOnScreen = CGPoint(x: 10, y: 10)
        dropEvent.clickPointOnScreen = CGPoint(x: 300, y: 200)
        return dropEvent
    }

    @Test func aReleaseAwayFromThePressReadsAsADrop() {
        let steps = RecordedTaskStepBuilder.buildSteps(from: [makeDropEvent(at: 1)])
        #expect(steps[0].instruction == "Holding Option, drag to the \"Applications\" button in Xcode and let go")
        #expect(steps[0].dragStartPointOnScreen == CGPoint(x: 10, y: 10))
        let prompt = RecordedTaskCleanUp.userPrompt(spokenRequestToStart: nil, steps: steps)
        #expect(prompt.contains("the end of a drag"))
    }

    @Test func mergingAPressWithItsReleaseKeepsWhereItWasLetGo() {
        var pressEvent = makeClick(on: makeButtonTarget(named: "Photo"), at: 1)
        pressEvent.clickPointOnScreen = CGPoint(x: 10, y: 10)
        let automaticSteps = RecordedTaskStepBuilder.buildSteps(from: [pressEvent, makeDropEvent(at: 2)])
        let cleanUpResult = RecordedTaskCleanUpResult(
            taskName: "Install",
            summary: nil,
            cleanedSteps: [.init(originalStepNumbers: [1, 2], instruction: "Drag the photo onto Applications", changesEachTime: false, inputName: nil)]
        )
        let cleanedSteps = RecordedTaskCleanUp.applying(cleanUpResult, to: automaticSteps)
        #expect(cleanedSteps.count == 1)
        #expect(cleanedSteps[0].dragReleasePointOnScreen == CGPoint(x: 300, y: 200))
        #expect(cleanedSteps[0].dragReleaseTarget?.name == "Applications")
        #expect(cleanedSteps[0].heldModifierKeys == "⌥")
        let stepPlans = TaskReplayPlanner.makePlan(for: RecordedTask(id: "x", name: "Install", createdDate: Date(), steps: cleanedSteps, spokenRequestToStart: nil))
        #expect(stepPlans[0].waitKind == .dragAndLetGo(releaseOffsetFromPress: CGSize(width: 290, height: 190), startsOnSelectedItem: false))
    }

    @Test func promptNeverContainsTypedText() {
        let steps = RecordedTaskStepBuilder.buildSteps(from: [makeTyping(into: "Message", characterCount: 12, at: 1)])
        let prompt = RecordedTaskCleanUp.userPrompt(spokenRequestToStart: "watch me send a message", steps: steps)
        #expect(prompt.contains("[12 characters typed]"))
        #expect(prompt.contains("watch me send a message"))
    }

    // MARK: Files

    @Test func eventsRoundTripThroughJSONLinesAndSkipDamagedLines() throws {
        var clickEvent = makeClick(on: makeButtonTarget(named: "Commit"), at: 1.25)
        clickEvent.afterClick = RecordedAfterClickObservation(newWindowTitles: ["Commit"], menuOpened: false)
        clickEvent.clickPointInWindow = CGPoint(x: 40, y: 12)
        let typingEvent = makeTyping(into: "Message", characterCount: 3, at: 2)

        var jsonLinesData = try RecordedTaskStore.encodedEventLine(clickEvent)
        jsonLinesData.append(Data("{\"kind\": \"cli".utf8))
        jsonLinesData.append(0x0A)
        jsonLinesData.append(try RecordedTaskStore.encodedEventLine(typingEvent))

        let decodedEvents = RecordedTaskStore.decodeEvents(fromJSONLines: jsonLinesData)
        #expect(decodedEvents == [clickEvent, typingEvent])
    }

    @Test func taskRoundTripsThroughJSON() throws {
        let recordedTask = RecordedTask(
            id: "2026-12-11 143005",
            name: "Make a branch",
            createdDate: Date(timeIntervalSince1970: 1_800_000_000),
            steps: RecordedTaskStepBuilder.buildSteps(from: [makeClick(on: makeButtonTarget(named: "Commit"), at: 1)])
        )
        let encodedTask = try RecordedTaskStore.makeJSONEncoder(prettyPrinted: true).encode(recordedTask)
        let decodedTask = try RecordedTaskStore.makeJSONDecoder().decode(RecordedTask.self, from: encodedTask)
        #expect(decodedTask == recordedTask)
        #expect(decodedTask.schemaVersion == 1)
    }

    @Test func pictureFileNamesSortByStep() {
        #expect(RecordedTaskStore.pictureFileName(eventNumber: 3, pictureKind: "click") == "step-03-click.jpg")
    }

    // MARK: Labels and pictures

    @Test func anchorLabelIsTheNearestTextLeftOrAbove() {
        let fieldFrame = CGRect(x: 200, y: 100, width: 180, height: 22)
        let labels: [(text: String, frame: CGRect)] = [
            ("Branch name:", CGRect(x: 100, y: 102, width: 90, height: 18)),
            ("Far away", CGRect(x: 0, y: 400, width: 60, height: 18)),
            ("Heading", CGRect(x: 200, y: 40, width: 100, height: 18))
        ]
        #expect(RecordedControlReader.nearestAnchorLabel(among: labels, controlFrame: fieldFrame) == "Branch name:")
        #expect(RecordedControlReader.nearestAnchorLabel(among: [labels[1]], controlFrame: fieldFrame) == nil)
    }

    @Test func clickPictureStaysInsideTheDisplay() {
        let displaySize = CGSize(width: 1440, height: 900)
        let cornerArea = TaskRecordingPictureMaker.areaCentered(on: CGPoint(x: 5, y: 5), size: CGSize(width: 300, height: 200), insideDisplayOfSize: displaySize)
        #expect(cornerArea == CGRect(x: 0, y: 0, width: 300, height: 200))
        let middleArea = TaskRecordingPictureMaker.areaCentered(on: CGPoint(x: 720, y: 450), size: CGSize(width: 300, height: 200), insideDisplayOfSize: displaySize)
        #expect(middleArea == CGRect(x: 570, y: 350, width: 300, height: 200))
    }

    @Test func afterClickCheckSeesNewMenusAndWindows() {
        let existingWindow = OnScreenWindowSummary(windowNumber: 1, owningProcessIdentifier: 10, owningApplicationName: "Xcode", windowTitle: "Project", windowLayer: 0, frameOnScreen: CGRect(x: 0, y: 0, width: 800, height: 600))
        let newMenu = OnScreenWindowSummary(windowNumber: 2, owningProcessIdentifier: 10, owningApplicationName: "Xcode", windowTitle: "", windowLayer: OnScreenWindowList.popUpMenuWindowLayer, frameOnScreen: CGRect(x: 10, y: 10, width: 200, height: 300))
        let newSheet = OnScreenWindowSummary(windowNumber: 3, owningProcessIdentifier: 10, owningApplicationName: "Xcode", windowTitle: "New Branch", windowLayer: 0, frameOnScreen: CGRect(x: 100, y: 100, width: 400, height: 200))
        let observation = OnScreenWindowList.afterClickObservation(
            windowsBeforeClick: [existingWindow],
            windowsAfterClick: [newMenu, newSheet, existingWindow],
            frontApplication: nil
        )
        #expect(observation.menuOpened)
        #expect(observation.newWindowTitles == ["New Branch"])
        #expect(observation.descriptionForPeople == "a menu opened; new window \"New Branch\"")
    }

    // MARK: Talking while teaching

    @Test func fillerAloneIsNotANote() {
        #expect(TaskRecordingNarrationRules.noteText(fromHeardText: "  um, uh  ") == nil)
        #expect(TaskRecordingNarrationRules.noteText(fromHeardText: "") == nil)
    }

    @Test func aSentenceIsANote() {
        #expect(TaskRecordingNarrationRules.noteText(fromHeardText: " hold shift here so convert shows up ") == "hold shift here so convert shows up")
    }
}
