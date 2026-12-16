//
//  SkillSteps.swift
//  leanring-buddy
//
//  Skills v2 (docs/architecture/skills-v2-architecture.md), the plain
//  data and rules. A skill is a task someone showed Clicky once. Version 2
//  keeps, for every step, not only where the mouse went but what the step
//  was for and what it changed on screen, so Clicky can:
//
//  - know a step is done when its result appears, whichever way the
//    person got there (menu, shortcut, toolbar),
//  - start guiding from wherever the person already is,
//  - find a control again by the text near it or its picture when the
//    app has no Accessibility for it,
//  - remember a better way to find a control once one worked.
//
//  Everything here is pure (no screen, no Accessibility, no model), so it
//  is unit tested in leanring-buddyTests/SkillStepsTests.swift. The parts
//  that look at the screen live in SkillObservation.swift.
//

import CoreGraphics
import Foundation

// MARK: - Text On Screen

/// One line of text Vision read on screen.
nonisolated struct ScreenTextLine: Codable, Equatable, Sendable {
    let text: String
    /// Core Graphics global coordinates (top-left origin of the main display).
    let frameOnScreen: CGRect
}

/// Text near a click, for apps that don't describe the control through
/// Accessibility: "the dot 64 points below the words Move Here".
nonisolated struct RecordedTextAnchor: Codable, Equatable, Sendable {
    let text: String
    /// From the center of the anchor text to the click, in points.
    let offsetFromAnchorCenterToClick: CGSize
}

nonisolated enum RecordedTextAnchorFinder {

    /// Text this far from the click (points) still counts as its anchor.
    static let maximumAnchorDistanceInPoints: CGFloat = 220

    /// The words right under the click: a control's visible label when
    /// Accessibility had no name for it ("PDF" on a wheel of choices).
    static func textUnderClick(
        among textLines: [ScreenTextLine],
        clickPointOnScreen: CGPoint
    ) -> String? {
        let linesUnderClick = textLines.filter { $0.frameOnScreen.insetBy(dx: -6, dy: -4).contains(clickPointOnScreen) }
        guard let shortestLineUnderClick = linesUnderClick.min(by: { $0.text.count < $1.text.count }) else { return nil }
        let trimmedText = shortestLineUnderClick.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ReplayTextMatching.isWorthReadingOnScreen(trimmedText), trimmedText.count <= 40 else { return nil }
        return trimmedText
    }

    /// The nearest readable line that isn't under the click, with the
    /// click's offset from its center. Lines that look like they change
    /// (a file name, a date, a number) make poor anchors and are skipped.
    static func nearestAnchor(
        among textLines: [ScreenTextLine],
        clickPointOnScreen: CGPoint
    ) -> RecordedTextAnchor? {
        var bestAnchor: RecordedTextAnchor?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for textLine in textLines {
            let trimmedText = textLine.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ReplayTextMatching.isWorthReadingOnScreen(trimmedText),
                  trimmedText.count <= 40,
                  !TaskReplayItemNames.looksLikeFileOrDatedName(trimmedText),
                  !textLine.frameOnScreen.insetBy(dx: -2, dy: -2).contains(clickPointOnScreen) else { continue }
            let anchorCenter = CGPoint(x: textLine.frameOnScreen.midX, y: textLine.frameOnScreen.midY)
            let distance = hypot(clickPointOnScreen.x - anchorCenter.x, clickPointOnScreen.y - anchorCenter.y)
            guard distance <= maximumAnchorDistanceInPoints, distance < bestDistance else { continue }
            bestDistance = distance
            bestAnchor = RecordedTextAnchor(
                text: trimmedText,
                offsetFromAnchorCenterToClick: CGSize(
                    width: clickPointOnScreen.x - anchorCenter.x,
                    height: clickPointOnScreen.y - anchorCenter.y
                )
            )
        }
        return bestAnchor
    }

    /// Where to ring now: the anchor found on screen, moved by the
    /// recorded offset.
    static func clickPoint(anchorFrameOnScreenNow: CGRect, anchor: RecordedTextAnchor) -> CGPoint {
        CGPoint(
            x: anchorFrameOnScreenNow.midX + anchor.offsetFromAnchorCenterToClick.width,
            y: anchorFrameOnScreenNow.midY + anchor.offsetFromAnchorCenterToClick.height
        )
    }
}

// MARK: - What A Step Changed

/// What changed on screen because of one step, compared before and after
/// it (on the Mac, from two captures, the window list and file events).
nonisolated struct StepObservedChange: Codable, Equatable, Sendable {
    /// Lines of text that showed up in the changed part of the window.
    var appearedTextLines: [String] = []
    /// Lines that were there before and are gone.
    var disappearedTextLines: [String] = []
    /// Files that were created while the step happened (names only).
    var createdFileNames: [String] = []
    /// The part of the window that changed, relative to the window's
    /// top-left corner, in points. Nil when nothing visible changed or
    /// the pictures couldn't be compared.
    var changedAreaInWindow: CGRect?

    var isEmpty: Bool {
        appearedTextLines.isEmpty && disappearedTextLines.isEmpty && createdFileNames.isEmpty && changedAreaInWindow == nil
    }

    var descriptionForPeople: String? {
        var changes: [String] = []
        if !createdFileNames.isEmpty {
            changes.append("created \(createdFileNames.prefix(3).map { "\"\($0)\"" }.joined(separator: ", "))")
        }
        if !appearedTextLines.isEmpty {
            changes.append("text appeared: \(appearedTextLines.prefix(4).map { "\"\(RecordedControlTarget.shortened($0, maximumCharacterCount: 40))\"" }.joined(separator: ", "))")
        }
        if !disappearedTextLines.isEmpty {
            changes.append("text went away: \(disappearedTextLines.prefix(3).map { "\"\(RecordedControlTarget.shortened($0, maximumCharacterCount: 40))\"" }.joined(separator: ", "))")
        }
        if changes.isEmpty, changedAreaInWindow != nil {
            changes.append("part of the window changed")
        }
        return changes.isEmpty ? nil : changes.joined(separator: "; ")
    }
}

nonisolated enum TextLineDifference {

    /// The most lines kept each way, longest first.
    static let maximumLinesKept = 8

    /// Lines that appeared and lines that went away between two reads of
    /// the same area. Lines with fewer than three letters are noise.
    static func appearedAndGoneLines(before linesBefore: [String], after linesAfter: [String]) -> (appeared: [String], gone: [String]) {
        let normalizedBefore = Set(linesBefore.map(normalizedLine))
        let normalizedAfter = Set(linesAfter.map(normalizedLine))
        let appearedLines = uniqueReadableLines(linesAfter.filter { !normalizedBefore.contains(normalizedLine($0)) })
        let goneLines = uniqueReadableLines(linesBefore.filter { !normalizedAfter.contains(normalizedLine($0)) })
        return (appearedLines, goneLines)
    }

    static func normalizedLine(_ line: String) -> String {
        line.lowercased()
            .replacingOccurrences(of: "…", with: "...")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func letterCount(_ line: String) -> Int {
        line.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
    }

    private static func uniqueReadableLines(_ lines: [String]) -> [String] {
        var seenNormalizedLines = Set<String>()
        var readableLines: [String] = []
        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalizedLine(trimmedLine)
            guard letterCount(trimmedLine) >= 3, !seenNormalizedLines.contains(normalized) else { continue }
            seenNormalizedLines.insert(normalized)
            readableLines.append(trimmedLine)
        }
        return Array(readableLines.sorted { $0.count > $1.count }.prefix(maximumLinesKept))
    }
}

/// Which part of a picture changed, from two greyscale versions of it.
nonisolated enum ChangedAreaFinder {

    /// Tiles of this many pixels a side are compared.
    static let tileSizeInPixels = 8
    /// A tile counts as changed when its pixels differ by this much on
    /// average (0 to 255).
    static let changedTileMeanDifference: Float = 10

    /// The box around every changed tile, in pixels of the buffers (which
    /// must be the same size). Nil when nothing changed.
    static func changedArea(before pictureBefore: GrayscalePixelBuffer, after pictureAfter: GrayscalePixelBuffer) -> CGRect? {
        guard pictureBefore.width == pictureAfter.width,
              pictureBefore.height == pictureAfter.height,
              pictureBefore.width > 0, pictureBefore.height > 0 else { return nil }
        let width = pictureBefore.width
        let height = pictureBefore.height
        var changedArea: CGRect?
        var tileOriginY = 0
        while tileOriginY < height {
            let tileHeight = min(tileSizeInPixels, height - tileOriginY)
            var tileOriginX = 0
            while tileOriginX < width {
                let tileWidth = min(tileSizeInPixels, width - tileOriginX)
                var differenceSum: Float = 0
                for rowIndex in tileOriginY..<(tileOriginY + tileHeight) {
                    let rowStart = rowIndex * width
                    for columnIndex in tileOriginX..<(tileOriginX + tileWidth) {
                        differenceSum += abs(pictureBefore.pixels[rowStart + columnIndex] - pictureAfter.pixels[rowStart + columnIndex])
                    }
                }
                let meanDifference = differenceSum / Float(tileWidth * tileHeight)
                if meanDifference >= changedTileMeanDifference {
                    let tileRect = CGRect(x: tileOriginX, y: tileOriginY, width: tileWidth, height: tileHeight)
                    changedArea = changedArea.map { $0.union(tileRect) } ?? tileRect
                }
                tileOriginX += tileSizeInPixels
            }
            tileOriginY += tileSizeInPixels
        }
        return changedArea
    }
}

// MARK: - Checking A Step's Result

nonisolated enum SkillResultCheckKind: String, Codable, Sendable {
    /// A menu or pop-up list is open.
    case menuOpened
    /// A new window (or sheet, panel) opened; `value` is words of its title.
    case windowOpened
    /// This app is in front (`value` = the app's name).
    case appInFront
    /// These words showed up on screen (`value`).
    case textAppeared
    /// These words are gone from the screen (`value`).
    case textGone
    /// A file was created; `value` is its extension ("pdf") or name.
    case fileCreated
}

/// One thing that proves a step worked, chosen from what was really seen
/// changing while recording (never invented).
nonisolated struct SkillResultCheck: Codable, Equatable, Sendable {
    let kind: SkillResultCheckKind
    var value: String?

    /// "the Export window", "the words "Saved"", for the voice and logs.
    var descriptionForPeople: String {
        switch kind {
        case .menuOpened:
            return "a menu"
        case .windowOpened:
            if let value, !value.isEmpty {
                return "the \"\(RecordedControlTarget.shortened(value, maximumCharacterCount: 40))\" window"
            }
            return "a new window"
        case .appInFront:
            return (value ?? "the app") + " opening"
        case .textAppeared:
            return "\"\(RecordedControlTarget.shortened(value ?? "", maximumCharacterCount: 40))\" on screen"
        case .textGone:
            return "\"\(RecordedControlTarget.shortened(value ?? "", maximumCharacterCount: 40))\" going away"
        case .fileCreated:
            if let value, !value.isEmpty, !value.contains(".") {
                return "a new .\(value) file"
            }
            return "a new file" + (value.map { " \"\($0)\"" } ?? "")
        }
    }

    /// A check that can't be met by accident while the person does
    /// something else: only these finish a step without its click.
    var isStrongEnoughToFinishStepOnItsOwn: Bool {
        switch kind {
        case .menuOpened, .textGone:
            return false
        case .windowOpened:
            return !(value ?? "").isEmpty
        case .appInFront, .fileCreated:
            return true
        case .textAppeared:
            return TextLineDifference.letterCount(value ?? "") >= 5
        }
    }

    /// Needs the text on screen read (Vision), which is slower than the
    /// other checks.
    var needsScreenText: Bool {
        kind == .textAppeared || kind == .textGone
    }
}

/// What the screen looks like right now, for judging checks. Pieces that
/// weren't read are nil, and checks that need them are "unknown".
nonisolated struct SkillScreenState: Sendable {
    var windowsNow: [OnScreenWindowSummary]
    var windowNumbersWhenStepStarted: Set<CGWindowID>
    var frontApplicationName: String?
    /// Text read on screen now (front window or cursor display).
    var visibleTextLines: [String]?
    /// Text read when the step was shown.
    var visibleTextLinesWhenStepStarted: [String]?
    /// Names of files created since the step was shown.
    var fileNamesCreatedSinceStepStarted: [String] = []
    /// The app in front when the step was shown: an app already in front
    /// proves nothing about this step.
    var frontApplicationNameWhenStepStarted: String? = nil
}

nonisolated enum SkillResultCheckOutcome: Equatable, Sendable {
    case passed
    case failed
    case unknown
}

nonisolated enum SkillResultCheckEvaluator {

    static func outcome(of resultCheck: SkillResultCheck, in screenState: SkillScreenState) -> SkillResultCheckOutcome {
        switch resultCheck.kind {
        case .menuOpened:
            let isMenuOpen = screenState.windowsNow.contains { $0.windowLayer == OnScreenWindowList.popUpMenuWindowLayer }
            return isMenuOpen ? .passed : .failed

        case .windowOpened:
            let newWindows = screenState.windowsNow.filter {
                !screenState.windowNumbersWhenStepStarted.contains($0.windowNumber)
                    && $0.windowLayer != OnScreenWindowList.popUpMenuWindowLayer
            }
            guard !newWindows.isEmpty else { return .failed }
            guard let expectedTitleWords = resultCheck.value.flatMap({ ReplayTargetScoring.normalizedName($0) }) else { return .passed }
            if newWindows.contains(where: { (ReplayTargetScoring.normalizedName($0.windowTitle) ?? "").contains(expectedTitleWords) }) {
                return .passed
            }
            // Sheets and panels often have no title: a new window counts
            // when none of the new ones has a title to compare.
            return newWindows.allSatisfy({ $0.windowTitle.isEmpty }) ? .passed : .failed

        case .appInFront:
            guard let expectedApplicationName = resultCheck.value, let frontApplicationName = screenState.frontApplicationName else { return .unknown }
            guard frontApplicationName.caseInsensitiveCompare(expectedApplicationName) == .orderedSame else { return .failed }
            if let frontApplicationNameWhenStepStarted = screenState.frontApplicationNameWhenStepStarted,
               frontApplicationNameWhenStepStarted.caseInsensitiveCompare(expectedApplicationName) == .orderedSame {
                return .unknown
            }
            return .passed

        case .textAppeared:
            guard let expectedText = resultCheck.value, let visibleTextLines = screenState.visibleTextLines else { return .unknown }
            let isVisibleNow = containsText(expectedText, in: visibleTextLines)
            guard isVisibleNow else { return .failed }
            // Already there when the step began: it proves nothing.
            if let linesWhenStepStarted = screenState.visibleTextLinesWhenStepStarted,
               containsText(expectedText, in: linesWhenStepStarted) {
                return .unknown
            }
            return .passed

        case .textGone:
            guard let expectedText = resultCheck.value, let visibleTextLines = screenState.visibleTextLines else { return .unknown }
            if containsText(expectedText, in: visibleTextLines) { return .failed }
            if let linesWhenStepStarted = screenState.visibleTextLinesWhenStepStarted,
               !containsText(expectedText, in: linesWhenStepStarted) {
                return .unknown
            }
            return .passed

        case .fileCreated:
            let expectedEnding = (resultCheck.value ?? "").lowercased()
            let hasMatchingFile = screenState.fileNamesCreatedSinceStepStarted.contains { createdFileName in
                let lowercasedName = createdFileName.lowercased()
                if expectedEnding.isEmpty { return true }
                if expectedEnding.contains(".") { return lowercasedName == expectedEnding }
                return (lowercasedName as NSString).pathExtension == expectedEnding
            }
            return hasMatchingFile ? .passed : .failed
        }
    }

    /// True when the step's result is there: nothing failed and at least
    /// one check passed. False when one failed. Nil when nothing could be
    /// judged (no checks, or only unread ones).
    static func resultAppeared(checks resultChecks: [SkillResultCheck], in screenState: SkillScreenState) -> Bool? {
        var passedCount = 0
        for resultCheck in resultChecks {
            switch outcome(of: resultCheck, in: screenState) {
            case .failed: return false
            case .passed: passedCount += 1
            case .unknown: continue
            }
        }
        return passedCount > 0 ? true : nil
    }

    /// The step finished without the click Clicky was waiting for (a
    /// shortcut, the toolbar): every check passed and one of them can't
    /// happen by accident.
    static func resultAppearedOnItsOwn(checks resultChecks: [SkillResultCheck], in screenState: SkillScreenState) -> Bool {
        guard resultChecks.contains(where: \.isStrongEnoughToFinishStepOnItsOwn) else { return false }
        return resultChecks.allSatisfy { outcome(of: $0, in: screenState) == .passed }
    }

    /// The first check that failed, in words, for "last time that brought
    /// up …". Nil when none failed.
    static func firstMissingResult(checks resultChecks: [SkillResultCheck], in screenState: SkillScreenState) -> String? {
        resultChecks.first(where: { outcome(of: $0, in: screenState) == .failed })?.descriptionForPeople
    }

    static func containsText(_ expectedText: String, in textLines: [String]) -> Bool {
        let normalizedExpectedText = TextLineDifference.normalizedLine(expectedText)
        guard !normalizedExpectedText.isEmpty else { return false }
        return textLines.contains { TextLineDifference.normalizedLine($0).contains(normalizedExpectedText) }
    }
}

// MARK: - Starting Where The Person Already Is

nonisolated enum SkillStartPointFinder {

    /// A check that shows a lasting state (a window still open, words still
    /// showing), which tells that a step was already done before the guide
    /// began. Events like "a file was created" can't tell that.
    static func isLastingStateCheck(_ resultCheck: SkillResultCheck) -> Bool {
        switch resultCheck.kind {
        case .windowOpened:
            return (resultCheck.value?.count ?? 0) >= 3
        case .textAppeared:
            return TextLineDifference.letterCount(resultCheck.value ?? "") >= 6
        case .menuOpened, .appInFront, .textGone, .fileCreated:
            return false
        }
    }

    /// Is the state this check describes showing now, whenever it began?
    static func isStateShowingNow(
        _ resultCheck: SkillResultCheck,
        windowsNow: [OnScreenWindowSummary],
        visibleTextLines: [String]?
    ) -> Bool {
        switch resultCheck.kind {
        case .windowOpened:
            guard let expectedTitleWords = resultCheck.value.flatMap({ ReplayTargetScoring.normalizedName($0) }) else { return false }
            return windowsNow.contains {
                $0.windowLayer == 0 && (ReplayTargetScoring.normalizedName($0.windowTitle) ?? "").contains(expectedTitleWords)
            }
        case .textAppeared:
            guard let expectedText = resultCheck.value, let visibleTextLines else { return false }
            return SkillResultCheckEvaluator.containsText(expectedText, in: visibleTextLines)
        case .menuOpened, .appInFront, .textGone, .fileCreated:
            return false
        }
    }

    /// The index (into the step plan) to start at: after the last step
    /// whose lasting result is still on screen, in the app in front. 0
    /// when nothing shows that a step was done. Never skips the last step.
    static func startingStepPlanIndex(
        resultChecksByPlannedStep: [[SkillResultCheck]],
        applicationNamesByPlannedStep: [String?],
        frontApplicationName: String?,
        windowsNow: [OnScreenWindowSummary],
        visibleTextLines: [String]?
    ) -> Int {
        guard resultChecksByPlannedStep.count >= 2 else { return 0 }
        var startingIndex = 0
        for plannedStepIndex in 0..<(resultChecksByPlannedStep.count - 1) {
            let lastingChecks = resultChecksByPlannedStep[plannedStepIndex].filter(isLastingStateCheck)
            guard !lastingChecks.isEmpty else { continue }
            // The step's result lives in its own app (or the app it opened):
            // only judge it while an app of this task is in front.
            if let stepApplicationName = applicationNamesByPlannedStep[plannedStepIndex],
               let frontApplicationName,
               stepApplicationName != frontApplicationName,
               !applicationNamesByPlannedStep.contains(where: { $0 == frontApplicationName }) {
                continue
            }
            let allShowing = lastingChecks.allSatisfy {
                isStateShowingNow($0, windowsNow: windowsNow, visibleTextLines: visibleTextLines)
            }
            if allShowing {
                startingIndex = plannedStepIndex + 1
            }
        }
        return startingIndex
    }
}

// MARK: - Menu Item Shortcuts

nonisolated enum MenuItemShortcutText {

    /// "⇧⌘E" from Accessibility's AXMenuItemCmdChar and
    /// AXMenuItemCmdModifiers (bit 0 Shift, bit 1 Option, bit 2 Control,
    /// bit 3 "no Command"). Nil when the item has no shortcut.
    static func shortcutText(commandCharacter: String?, modifiersMask: Int?) -> String? {
        guard let commandCharacter = commandCharacter?.trimmingCharacters(in: .whitespacesAndNewlines),
              !commandCharacter.isEmpty else { return nil }
        let mask = modifiersMask ?? 0
        let hasShift = mask & 1 != 0
        let hasOption = mask & 2 != 0
        let hasControl = mask & 4 != 0
        let hasCommand = mask & 8 == 0
        return RecordedKeyDescription.shortcutText(
            keyName: commandCharacter.uppercased(),
            hasControl: hasControl,
            hasOption: hasOption,
            hasShift: hasShift,
            hasCommand: hasCommand
        )
    }

    /// The menu bar menu a menu item sits in ("File"), from its recorded
    /// path; nil for context menus and anything else.
    static func menuBarMenuTitle(of recordedTarget: RecordedControlTarget) -> String? {
        guard recordedTarget.role == "AXMenuItem" else { return nil }
        return recordedTarget.accessibilityPath
            .first(where: { $0.role == "AXMenuBarItem" })?
            .title
            .flatMap { $0.isEmpty ? nil : $0 }
    }
}

// MARK: - Possible Checks For The Clean-Up Call

/// A check the recording saw happen, numbered so the model can pick
/// among them ("c3") but never make one up.
nonisolated struct SkillCheckChoice: Equatable, Sendable {
    let choiceIdentifier: String
    let recordedStepNumber: Int
    let resultCheck: SkillResultCheck
}

nonisolated enum SkillCheckChoices {

    /// Every check the recorded steps support, numbered c1, c2, … across
    /// the whole task. Step numbers are 1-based.
    static func choices(for recordedSteps: [RecordedTaskStep]) -> [SkillCheckChoice] {
        var allChoices: [SkillCheckChoice] = []
        for (stepIndex, recordedStep) in recordedSteps.enumerated() {
            for resultCheck in possibleChecks(for: recordedStep) {
                allChoices.append(SkillCheckChoice(
                    choiceIdentifier: "c\(allChoices.count + 1)",
                    recordedStepNumber: stepIndex + 1,
                    resultCheck: resultCheck
                ))
            }
        }
        return allChoices
    }

    /// What this one step was seen doing, as checks.
    static func possibleChecks(for recordedStep: RecordedTaskStep) -> [SkillResultCheck] {
        var possibleChecks: [SkillResultCheck] = []
        if let afterClick = recordedStep.afterClick {
            if afterClick.menuOpened {
                possibleChecks.append(SkillResultCheck(kind: .menuOpened))
            }
            for newWindowTitle in afterClick.newWindowTitles.prefix(2) {
                possibleChecks.append(SkillResultCheck(kind: .windowOpened, value: newWindowTitle.isEmpty ? nil : newWindowTitle))
            }
            if let frontApplicationNameAfterClick = afterClick.frontApplicationNameAfterClick,
               let recordedApplicationName = recordedStep.applicationName,
               frontApplicationNameAfterClick != recordedApplicationName {
                possibleChecks.append(SkillResultCheck(kind: .appInFront, value: frontApplicationNameAfterClick))
            }
        }
        if let observedChange = recordedStep.observedChange {
            for createdFileName in observedChange.createdFileNames.prefix(2) {
                let fileExtension = (createdFileName as NSString).pathExtension.lowercased()
                possibleChecks.append(SkillResultCheck(kind: .fileCreated, value: fileExtension.isEmpty ? nil : fileExtension))
            }
            for appearedTextLine in observedChange.appearedTextLines.prefix(4) {
                possibleChecks.append(SkillResultCheck(kind: .textAppeared, value: appearedTextLine))
            }
            for disappearedTextLine in observedChange.disappearedTextLines.prefix(2) {
                possibleChecks.append(SkillResultCheck(kind: .textGone, value: disappearedTextLine))
            }
        }
        // The same check twice (two untitled windows) is one choice.
        var uniqueChecks: [SkillResultCheck] = []
        for possibleCheck in possibleChecks where !uniqueChecks.contains(possibleCheck) {
            uniqueChecks.append(possibleCheck)
        }
        return uniqueChecks
    }

    /// Checks used when the model didn't choose: the ones that can't
    /// mislead (a new window, a new file, another app in front). Changed
    /// text is left out: it is often a clock or a counter.
    static func defaultChecks(for recordedStep: RecordedTaskStep) -> [SkillResultCheck] {
        possibleChecks(for: recordedStep).filter { possibleCheck in
            switch possibleCheck.kind {
            case .windowOpened, .fileCreated, .appInFront, .menuOpened:
                return true
            case .textAppeared, .textGone:
                return false
            }
        }
    }
}

// MARK: - Run Log And Learned Targets

/// One finished (or abandoned) step of a guided run, appended to the
/// skill's runs.jsonl. Stays on the Mac; it shows which steps are hard.
nonisolated struct SkillRunLogEntry: Codable, Equatable, Sendable {
    let date: Date
    let stepNumber: Int
    let stepInstruction: String
    /// "accessibility", "learned accessibility", "words on screen",
    /// "text near it", "recorded picture", "menu bar", "selected item",
    /// "model", "nothing to find".
    let foundBy: String?
    /// "click", "result appeared", "next", "already done".
    let finishedBy: String
    let secondsOnStep: Double
    let askedModel: Bool
}

nonisolated enum SkillLearnedTargets {

    /// Learned ways to find a control kept per step, newest first.
    static let maximumLearnedTargetsPerStep = 2

    /// Adds a control read where the person clicked, when it says more
    /// than what is saved (a name or a stable identifier), and isn't
    /// already known.
    static func adding(
        _ newTarget: RecordedControlTarget,
        to existingLearnedTargets: [RecordedControlTarget]?,
        recordedTarget: RecordedControlTarget?
    ) -> [RecordedControlTarget]? {
        let hasName = !(newTarget.name ?? "").isEmpty
        let hasStableIdentifier = ReplayTargetScoring.isStableIdentifier(newTarget.identifier)
        guard hasName || hasStableIdentifier, !newTarget.isSecureField else { return nil }
        guard RecordedControlReader.clickableRoles.contains(newTarget.role) else { return nil }
        var learnedTargets = existingLearnedTargets ?? []
        let isAlreadyKnown = ([recordedTarget].compactMap { $0 } + learnedTargets).contains { knownTarget in
            knownTarget.role == newTarget.role
                && knownTarget.name == newTarget.name
                && knownTarget.identifier == newTarget.identifier
        }
        guard !isAlreadyKnown else { return nil }
        learnedTargets.insert(newTarget, at: 0)
        return Array(learnedTargets.prefix(maximumLearnedTargetsPerStep))
    }
}

// MARK: - SKILL.md

/// The skill in plain words, written next to task.json so people (and
/// other agents that read Agent Skills folders) can follow it without
/// Clicky.
nonisolated enum SkillMarkdownWriter {

    static let fileName = "SKILL.md"

    static func markdown(for recordedTask: RecordedTask) -> String {
        var lines: [String] = []
        let descriptionLine = (recordedTask.goal ?? recordedTask.summary ?? recordedTask.name)
            .replacingOccurrences(of: "\n", with: " ")
        lines.append("---")
        lines.append("name: \(yamlSafe(recordedTask.name))")
        lines.append("description: \(yamlSafe(descriptionLine))")
        lines.append("---")
        lines.append("")
        lines.append("# \(recordedTask.name)")
        lines.append("")
        if let summary = recordedTask.summary, !summary.isEmpty {
            lines.append(summary)
            lines.append("")
        }
        if let exampleAsks = recordedTask.exampleAsks, !exampleAsks.isEmpty {
            lines.append("Use when someone asks: " + exampleAsks.map { "\"\($0)\"" }.joined(separator: ", "))
            lines.append("")
        }

        var currentPartTitle: String?
        var stepNumber = 0
        for recordedStep in recordedTask.steps where recordedStep.kind != .spokenNote {
            if let partTitle = recordedStep.partTitle, !partTitle.isEmpty, partTitle != currentPartTitle {
                currentPartTitle = partTitle
                lines.append("## \(partTitle)")
                lines.append("")
            }
            stepNumber += 1
            var stepLine = "\(stepNumber). \(recordedStep.instruction)"
            if let purpose = recordedStep.purpose, !purpose.isEmpty {
                stepLine += " (\(purpose))"
            }
            lines.append(stepLine)
            if let shortcutText = recordedStep.target?.menuItemShortcutText {
                lines.append("   - Shortcut: \(shortcutText)")
            }
            if let resultChecks = recordedStep.resultChecks, !resultChecks.isEmpty {
                lines.append("   - Done when you see: " + resultChecks.map(\.descriptionForPeople).joined(separator: ", "))
            }
            if let noteText = recordedStep.noteText, !noteText.isEmpty {
                lines.append("   - Note: \(noteText)")
            }
            if recordedStep.changesEachTime {
                lines.append("   - Changes each time: \(recordedStep.inputName ?? "this value")")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func yamlSafe(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
