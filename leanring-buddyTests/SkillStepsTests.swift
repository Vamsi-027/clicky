//
//  SkillStepsTests.swift
//  leanring-buddyTests
//
//  Checks the skills v2 rules: result checks and when they finish a step,
//  where a guide starts, what changed between two pictures and two reads
//  of the text, text anchors, menu shortcuts, the clean-up's check
//  choices, learned clues, old task files still opening, and SKILL.md.
//  No capture, Accessibility, file watching or model.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct SkillStepsTests {

    private let projectWindow = OnScreenWindowSummary(
        windowNumber: 1, owningProcessIdentifier: 10, owningApplicationName: "Keynote",
        windowTitle: "Deck", windowLayer: 0, frameOnScreen: CGRect(x: 0, y: 0, width: 800, height: 600)
    )
    private let exportSheet = OnScreenWindowSummary(
        windowNumber: 2, owningProcessIdentifier: 10, owningApplicationName: "Keynote",
        windowTitle: "Export Your Presentation", windowLayer: 0, frameOnScreen: CGRect(x: 100, y: 100, width: 400, height: 300)
    )
    private let openMenu = OnScreenWindowSummary(
        windowNumber: 3, owningProcessIdentifier: 10, owningApplicationName: "Keynote",
        windowTitle: "", windowLayer: OnScreenWindowList.popUpMenuWindowLayer, frameOnScreen: CGRect(x: 10, y: 10, width: 200, height: 300)
    )

    private func makeScreenState(
        windowsNow: [OnScreenWindowSummary],
        frontApplicationName: String? = "Keynote",
        visibleTextLines: [String]? = nil,
        visibleTextLinesWhenStepStarted: [String]? = nil,
        createdFileNames: [String] = [],
        frontApplicationNameWhenStepStarted: String? = nil
    ) -> SkillScreenState {
        SkillScreenState(
            windowsNow: windowsNow,
            windowNumbersWhenStepStarted: [1],
            frontApplicationName: frontApplicationName,
            visibleTextLines: visibleTextLines,
            visibleTextLinesWhenStepStarted: visibleTextLinesWhenStepStarted,
            fileNamesCreatedSinceStepStarted: createdFileNames,
            frontApplicationNameWhenStepStarted: frontApplicationNameWhenStepStarted
        )
    }

    // MARK: Result checks

    @Test func aNewWindowWithTheRecordedTitlePasses() {
        let exportWindowCheck = SkillResultCheck(kind: .windowOpened, value: "Export Your Presentation")
        #expect(SkillResultCheckEvaluator.outcome(of: exportWindowCheck, in: makeScreenState(windowsNow: [projectWindow, exportSheet])) == .passed)
        #expect(SkillResultCheckEvaluator.outcome(of: exportWindowCheck, in: makeScreenState(windowsNow: [projectWindow])) == .failed)
        // A menu is not a window.
        #expect(SkillResultCheckEvaluator.outcome(of: exportWindowCheck, in: makeScreenState(windowsNow: [projectWindow, openMenu])) == .failed)
    }

    @Test func textAlreadyOnScreenWhenTheStepBeganProvesNothing() {
        let savedTextCheck = SkillResultCheck(kind: .textAppeared, value: "Export complete")
        let appearedNow = makeScreenState(windowsNow: [], visibleTextLines: ["Export complete"], visibleTextLinesWhenStepStarted: ["Deck"])
        let wasAlreadyThere = makeScreenState(windowsNow: [], visibleTextLines: ["Export complete"], visibleTextLinesWhenStepStarted: ["export complete!"])
        let notRead = makeScreenState(windowsNow: [], visibleTextLines: nil)
        #expect(SkillResultCheckEvaluator.outcome(of: savedTextCheck, in: appearedNow) == .passed)
        #expect(SkillResultCheckEvaluator.outcome(of: savedTextCheck, in: wasAlreadyThere) == .unknown)
        #expect(SkillResultCheckEvaluator.outcome(of: savedTextCheck, in: notRead) == .unknown)
    }

    @Test func anAppAlreadyInFrontProvesNothing() {
        let previewCheck = SkillResultCheck(kind: .appInFront, value: "Preview")
        #expect(SkillResultCheckEvaluator.outcome(of: previewCheck, in: makeScreenState(windowsNow: [], frontApplicationName: "Preview", frontApplicationNameWhenStepStarted: "Finder")) == .passed)
        #expect(SkillResultCheckEvaluator.outcome(of: previewCheck, in: makeScreenState(windowsNow: [], frontApplicationName: "Preview", frontApplicationNameWhenStepStarted: "Preview")) == .unknown)
        #expect(SkillResultCheckEvaluator.outcome(of: previewCheck, in: makeScreenState(windowsNow: [], frontApplicationName: "Finder")) == .failed)
    }

    @Test func aCreatedFileMatchesByExtension() {
        let pdfCheck = SkillResultCheck(kind: .fileCreated, value: "pdf")
        #expect(SkillResultCheckEvaluator.outcome(of: pdfCheck, in: makeScreenState(windowsNow: [], createdFileNames: ["Deck.PDF"])) == .passed)
        #expect(SkillResultCheckEvaluator.outcome(of: pdfCheck, in: makeScreenState(windowsNow: [], createdFileNames: ["Deck.key"])) == .failed)
    }

    @Test func onlyStrongChecksFinishAStepWithoutItsClick() {
        let menuOnly = [SkillResultCheck(kind: .menuOpened)]
        let exportWindow = [SkillResultCheck(kind: .windowOpened, value: "Export Your Presentation")]
        let stateWithMenuAndSheet = makeScreenState(windowsNow: [projectWindow, exportSheet, openMenu])
        // A menu can open by accident; it never finishes a step on its own.
        #expect(!SkillResultCheckEvaluator.resultAppearedOnItsOwn(checks: menuOnly, in: stateWithMenuAndSheet))
        #expect(SkillResultCheckEvaluator.resultAppearedOnItsOwn(checks: exportWindow, in: stateWithMenuAndSheet))
        #expect(SkillResultCheckEvaluator.resultAppeared(checks: [], in: stateWithMenuAndSheet) == nil)
        #expect(SkillResultCheckEvaluator.firstMissingResult(checks: exportWindow, in: makeScreenState(windowsNow: [projectWindow])) == "the \"Export Your Presentation\" window")
    }

    // MARK: Starting where the person is

    @Test func startsAfterTheLastStepWhoseLastingResultIsShowing() {
        let checksByStep: [[SkillResultCheck]] = [
            [SkillResultCheck(kind: .menuOpened)],
            [SkillResultCheck(kind: .windowOpened, value: "Export Your Presentation")],
            [SkillResultCheck(kind: .fileCreated, value: "pdf")]
        ]
        let startingIndex = SkillStartPointFinder.startingStepPlanIndex(
            resultChecksByPlannedStep: checksByStep,
            applicationNamesByPlannedStep: ["Keynote", "Keynote", "Keynote"],
            frontApplicationName: "Keynote",
            windowsNow: [projectWindow, exportSheet],
            visibleTextLines: nil
        )
        #expect(startingIndex == 2)
        let fromTheTop = SkillStartPointFinder.startingStepPlanIndex(
            resultChecksByPlannedStep: checksByStep,
            applicationNamesByPlannedStep: ["Keynote", "Keynote", "Keynote"],
            frontApplicationName: "Keynote",
            windowsNow: [projectWindow],
            visibleTextLines: nil
        )
        #expect(fromTheTop == 0)
    }

    @Test func neverJudgesAStepWhileAnotherAppIsInFront() {
        let startingIndex = SkillStartPointFinder.startingStepPlanIndex(
            resultChecksByPlannedStep: [[SkillResultCheck(kind: .windowOpened, value: "Export Your Presentation")], []],
            applicationNamesByPlannedStep: ["Keynote", "Keynote"],
            frontApplicationName: "Safari",
            windowsNow: [exportSheet],
            visibleTextLines: nil
        )
        #expect(startingIndex == 0)
    }

    // MARK: What changed

    @Test func textDifferenceKeepsOnlyReadableNewAndGoneLines() {
        let difference = TextLineDifference.appearedAndGoneLines(
            before: ["Deck", "Untitled", "12"],
            after: ["Deck", "Export Your Presentation", "PDF", "13"]
        )
        #expect(difference.appeared.contains("Export Your Presentation"))
        #expect(difference.appeared.contains("PDF"))
        #expect(!difference.appeared.contains("13"))
        #expect(difference.gone == ["Untitled"])
    }

    @Test func changedAreaCoversOnlyTheTilesThatChanged() {
        let width = 32
        let height = 32
        let pixelsBefore = [Float](repeating: 0, count: width * height)
        var pixelsAfter = pixelsBefore
        for rowIndex in 16..<24 {
            for columnIndex in 8..<16 {
                pixelsAfter[rowIndex * width + columnIndex] = 200
            }
        }
        let pictureBefore = GrayscalePixelBuffer(width: width, height: height, pixels: pixelsBefore)
        let pictureAfter = GrayscalePixelBuffer(width: width, height: height, pixels: pixelsAfter)
        #expect(ChangedAreaFinder.changedArea(before: pictureBefore, after: pictureAfter) == CGRect(x: 8, y: 16, width: 8, height: 8))
        #expect(ChangedAreaFinder.changedArea(before: pictureBefore, after: pictureBefore) == nil)
    }

    // MARK: Text anchors

    @Test func aNamelessClickIsFoundFromTheWordsBesideIt() {
        let textLines = [
            ScreenTextLine(text: "Opacity", frameOnScreen: CGRect(x: 100, y: 100, width: 60, height: 16)),
            ScreenTextLine(text: "Screenshot 2026-12-15 at 9.41.10 AM.png", frameOnScreen: CGRect(x: 100, y: 130, width: 200, height: 16))
        ]
        let clickPoint = CGPoint(x: 200, y: 108)
        #expect(RecordedTextAnchorFinder.textUnderClick(among: textLines, clickPointOnScreen: clickPoint) == nil)
        let anchor = RecordedTextAnchorFinder.nearestAnchor(among: textLines, clickPointOnScreen: clickPoint)
        #expect(anchor?.text == "Opacity")
        #expect(anchor?.offsetFromAnchorCenterToClick == CGSize(width: 70, height: 0))
        // The panel moved: the click moves with its words.
        if let anchor {
            let clickPointNow = RecordedTextAnchorFinder.clickPoint(anchorFrameOnScreenNow: CGRect(x: 400, y: 300, width: 60, height: 16), anchor: anchor)
            #expect(clickPointNow == CGPoint(x: 500, y: 308))
        }
    }

    @Test func wordsUnderTheClickNameTheControl() {
        let textLines = [ScreenTextLine(text: "PDF", frameOnScreen: CGRect(x: 50, y: 50, width: 30, height: 14))]
        #expect(RecordedTextAnchorFinder.textUnderClick(among: textLines, clickPointOnScreen: CGPoint(x: 60, y: 56)) == "PDF")
    }

    // MARK: Menu shortcuts

    @Test func menuShortcutsReadLikeTheMenu() {
        #expect(MenuItemShortcutText.shortcutText(commandCharacter: "e", modifiersMask: 1) == RecordedKeyDescription.shortcutText(keyName: "E", hasControl: false, hasOption: false, hasShift: true, hasCommand: true))
        #expect(MenuItemShortcutText.shortcutText(commandCharacter: nil, modifiersMask: 0) == nil)
        let exportItem = RecordedControlTarget(
            role: "AXMenuItem",
            name: "PDF…",
            accessibilityPath: [
                RecordedAccessibilityPathComponent(role: "AXMenuBar"),
                RecordedAccessibilityPathComponent(role: "AXMenuBarItem", title: "File"),
                RecordedAccessibilityPathComponent(role: "AXMenu"),
                RecordedAccessibilityPathComponent(role: "AXMenuItem", title: "PDF…")
            ]
        )
        #expect(MenuItemShortcutText.menuBarMenuTitle(of: exportItem) == "File")
        let contextMenuItem = RecordedControlTarget(role: "AXMenuItem", name: "Copy", accessibilityPath: [])
        #expect(MenuItemShortcutText.menuBarMenuTitle(of: contextMenuItem) == nil)
    }

    // MARK: Clean-up check choices

    private func makeExportClickStep() -> RecordedTaskStep {
        var exportStep = RecordedTaskStep(instruction: "Click \"Export\"", kind: .click, eventIndices: [0])
        exportStep.applicationName = "Keynote"
        exportStep.afterClick = RecordedAfterClickObservation(newWindowTitles: ["Export Your Presentation"], menuOpened: false)
        exportStep.observedChange = StepObservedChange(appearedTextLines: ["Export Your Presentation"], createdFileNames: ["Deck.pdf"])
        return exportStep
    }

    @Test func checksComeOnlyFromWhatTheRecordingSaw() {
        let exportStep = makeExportClickStep()
        let choices = SkillCheckChoices.choices(for: [exportStep])
        #expect(choices.map(\.choiceIdentifier) == ["c1", "c2", "c3"])
        #expect(choices.map(\.resultCheck.kind) == [.windowOpened, .fileCreated, .textAppeared])
        // Without the model's pick, changed text is left out.
        #expect(SkillCheckChoices.defaultChecks(for: exportStep).map(\.kind) == [.windowOpened, .fileCreated])
    }

    @Test func cleanUpKeepsOnlyChecksOfTheStepsItCovers() {
        let otherStep = RecordedTaskStep(instruction: "Click \"File\"", kind: .click, eventIndices: [1])
        let automaticSteps = [makeExportClickStep(), otherStep]
        let cleanUpResult = RecordedTaskCleanUpResult(
            taskName: "Export a PDF",
            summary: nil,
            cleanedSteps: [
                .init(originalStepNumbers: [1], instruction: "Choose Export", changesEachTime: false, inputName: nil,
                      purpose: "to open the export options", partTitle: "Export it", checkChoiceIdentifiers: ["c2", "c9"]),
                .init(originalStepNumbers: [2], instruction: "Open File", changesEachTime: false, inputName: nil,
                      checkChoiceIdentifiers: ["c1"])
            ],
            goal: "The deck is saved as a PDF",
            exampleAsks: ["how do i export my slides as a pdf"]
        )
        let cleanedSteps = RecordedTaskCleanUp.applying(cleanUpResult, to: automaticSteps)
        #expect(cleanedSteps[0].resultChecks == [SkillResultCheck(kind: .fileCreated, value: "pdf")])
        #expect(cleanedSteps[0].purpose == "to open the export options")
        #expect(cleanedSteps[0].partTitle == "Export it")
        // c1 belongs to step 1, not step 2: never moved onto another step.
        #expect(cleanedSteps[1].resultChecks == [])
    }

    @Test func readsTheNewCleanUpKeys() {
        let replyText = #"""
        {"name": "Export a PDF", "goal": "The deck is saved as a PDF", "asks": ["export my slides as pdf"],
         "steps": [{"from": [1], "instruction": "Choose Export", "purpose": "to open the options", "part": "Export it", "checks": ["c1"]}]}
        """#
        let cleanUpResult = RecordedTaskCleanUp.parseResponse(replyText, originalStepCount: 1)
        #expect(cleanUpResult?.goal == "The deck is saved as a PDF")
        #expect(cleanUpResult?.exampleAsks == ["export my slides as pdf"])
        #expect(cleanUpResult?.cleanedSteps[0].purpose == "to open the options")
        #expect(cleanUpResult?.cleanedSteps[0].partTitle == "Export it")
        #expect(cleanUpResult?.cleanedSteps[0].checkChoiceIdentifiers == ["c1"])
    }

    @Test func picturesForNamelessStepsAreKeptFirst() {
        // More click pictures than can be sent: the nameless step's picture
        // (all there is to name it) is never the one left out.
        var steps: [RecordedTaskStep] = (1...15).map { stepNumber in
            var namedStep = RecordedTaskStep(instruction: "Click \"Button \(stepNumber)\"", kind: .click, eventIndices: [stepNumber - 1])
            namedStep.target = RecordedControlTarget(role: "AXButton", name: "Button \(stepNumber)", accessibilityPath: [])
            namedStep.clickCropFileName = String(format: "step-%02d-click.jpg", stepNumber)
            return namedStep
        }
        var namelessStep = RecordedTaskStep(instruction: "Click in Resolve", kind: .click, eventIndices: [15])
        namelessStep.clickCropFileName = "step-16-click.jpg"
        steps.append(namelessStep)
        let pictures = RecordedTaskCleanUp.picturesToSend(for: steps)
        #expect(pictures.count == RecordedTaskCleanUp.maximumPicturesSent)
        #expect(pictures.contains { $0.pictureFileName == "step-16-click.jpg" })
        // Sent in step order.
        #expect(pictures.map(\.stepNumber) == pictures.map(\.stepNumber).sorted())
    }

    // MARK: Finding a task by what it does

    @Test func aTaskIsFoundByItsGoalOrAnExampleAsk() {
        var exportTask = RecordedTask(
            id: "export",
            name: "Keynote thing",
            createdDate: Date(timeIntervalSince1970: 0),
            steps: [RecordedTaskStep(instruction: "Click \"Export\"", kind: .click, eventIndices: [0])],
            spokenRequestToStart: nil
        )
        exportTask.exampleAsks = ["how do i export my slides as a pdf"]
        let replayRequest = TaskReplayRequestDetector.classify("how do I export slides as a PDF", savedTasks: [exportTask])
        #expect(replayRequest == .replay(exportTask))
        #expect(TaskReplayRequestDetector.classify("what's the weather", savedTasks: [exportTask]) == nil)
    }

    @Test func goBackAndStartOverAreHeard() {
        #expect(TaskReplayNavigationCommand.command(from: "go back") == .goBackOneStep)
        #expect(TaskReplayNavigationCommand.command(from: "let's start over") == .startOver)
        #expect(TaskReplayNavigationCommand.command(from: "i can't find it") == nil)
    }

    @Test func aMenuItemStepSaysItsShortcut() {
        var exportStep = RecordedTaskStep(instruction: "Choose File › Export", kind: .click, eventIndices: [0])
        exportStep.target = RecordedControlTarget(role: "AXMenuItem", name: "Export", accessibilityPath: [], menuItemShortcutText: "⇧⌘E")
        let spokenLine = TaskReplaySpeech.spokenInstruction(for: exportStep, waitKind: .clickOnRecordedControl)
        #expect(spokenLine.contains("or press"))
        #expect(!spokenLine.contains("⌘"))
    }

    // MARK: Learned clues

    @Test func learnedCluesAddOnlyNewNamedControls() {
        let recordedTarget = RecordedControlTarget(role: "AXButton", accessibilityPath: [])
        let namedButton = RecordedControlTarget(role: "AXButton", name: "Render", accessibilityPath: [])
        let learnedOnce = SkillLearnedTargets.adding(namedButton, to: nil, recordedTarget: recordedTarget)
        #expect(learnedOnce == [namedButton])
        #expect(SkillLearnedTargets.adding(namedButton, to: learnedOnce, recordedTarget: recordedTarget) == nil)
        let namelessButton = RecordedControlTarget(role: "AXButton", accessibilityPath: [])
        #expect(SkillLearnedTargets.adding(namelessButton, to: nil, recordedTarget: recordedTarget) == nil)
    }

    // MARK: Files

    @Test func aVersionOneTaskFileStillOpens() throws {
        let versionOneJSON = #"""
        {"schemaVersion": 1, "id": "2026-12-11 031500", "name": "Move a Screenshot", "createdDate": "2026-12-11T03:15:00Z",
         "cleanedUpByModel": true,
         "steps": [{"id": "6F1C2A1E-3B5D-4C8E-9A7B-1D2E3F405162", "instruction": "Click \"Move Here\"", "kind": "click", "eventIndices": [0], "changesEachTime": false}]}
        """#
        let decodedTask = try RecordedTaskStore.makeJSONDecoder().decode(RecordedTask.self, from: Data(versionOneJSON.utf8))
        #expect(decodedTask.schemaVersion == 1)
        #expect(decodedTask.steps[0].resultChecks == nil)
        #expect(decodedTask.goal == nil)
        // An old task plans and plays as before.
        #expect(TaskReplayPlanner.makePlan(for: decodedTask).count == 1)
    }

    @Test func skillMarkdownHasPartsPurposesAndChecks() {
        var exportStep = makeExportClickStep()
        exportStep.purpose = "to open the export options"
        exportStep.partTitle = "Export it"
        exportStep.resultChecks = [SkillResultCheck(kind: .fileCreated, value: "pdf")]
        var exportTask = RecordedTask(id: "x", name: "Export a PDF", createdDate: Date(timeIntervalSince1970: 0), steps: [exportStep], spokenRequestToStart: nil)
        exportTask.goal = "The deck is saved as a \"PDF\""
        let markdown = SkillMarkdownWriter.markdown(for: exportTask)
        #expect(markdown.hasPrefix("---\nname: \"Export a PDF\"\ndescription: \"The deck is saved as a \\\"PDF\\\"\"\n---"))
        #expect(markdown.contains("## Export it"))
        #expect(markdown.contains("1. Click \"Export\" (to open the export options)"))
        #expect(markdown.contains("Done when you see: a new .pdf file"))
    }
}
