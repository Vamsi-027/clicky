//
//  TaskRecording.swift
//  leanring-buddy
//
//  "Watch me do this" (Show me once, PR 2): the saved form of a task the
//  user showed Clicky once, and the rules that turn raw clicks and keys
//  into steps. Everything here is plain data and pure functions, so it can
//  be unit tested without Accessibility, screen capture or a model.
//
//  On disk a task is one folder (the same folder becomes a shareable
//  .clickytask in PR 4):
//
//    ~/Library/Application Support/Clicky/Tasks/<task id>/
//      events.jsonl   one RecordedTaskEvent per line, appended while recording
//      task.json      RecordedTask: name and steps, written when saved
//      crops/         step-NN-click.jpg (about 300x200 pt around the click)
//                     step-NN-window.jpg (small picture of the window)
//
//  Typed text is never stored: only "typed N characters into <field>".
//  Pictures have secrets covered before they are written, and never leave
//  the Mac (the clean-up call sends text only).
//

import CoreGraphics
import Foundation

// MARK: - What Was Clicked

/// One step on the Accessibility path from the window down to a control,
/// like a UiPath selector part. Replay (PR 3) walks this path first, then
/// falls back to a fuzzy match on role and name, then the anchor label,
/// then the picture.
nonisolated struct RecordedAccessibilityPathComponent: Codable, Equatable, Sendable {
    let role: String
    var title: String?
    var identifier: String?
    /// Position among the parent's children that have the same role,
    /// counted from 0. Nil when the parent's children couldn't be read.
    var indexAmongSiblingsWithSameRole: Int?
}

/// The control the user clicked (or typed into), described several ways
/// so replay can still find it after the window moved or the app updated.
nonisolated struct RecordedControlTarget: Codable, Equatable, Sendable {
    let role: String
    var subrole: String?
    /// Title, description or help, whichever the app reports first.
    var name: String?
    /// AXIdentifier, the most stable handle when an app sets it.
    var identifier: String?
    /// Text next to a control that has no name of its own, such as the
    /// "Branch name" label beside a text field.
    var anchorLabelText: String?
    /// From the window down to the control (window first).
    var accessibilityPath: [RecordedAccessibilityPathComponent]
    /// The control's frame relative to its window's top-left corner, in
    /// points. Survives the window being moved.
    var frameInWindow: CGRect?
    /// The control's frame on screen when it was clicked, Core Graphics
    /// global coordinates (top-left origin of the main display).
    var frameOnScreen: CGRect?
    /// Password fields are recorded as "a password field" and nothing else.
    var isSecureField: Bool = false
    /// Skills v2: a menu item's keyboard shortcut ("⇧⌘E"), read from the
    /// menu itself, so the guide can offer it and accept it.
    var menuItemShortcutText: String?

    /// "the "New Branch…" menu item", "a button", for prompts and the
    /// automatic step text.
    var descriptionForPeople: String {
        let roleWords = RecordedControlTarget.readableRoleName(role: role, subrole: subrole)
        if isSecureField {
            return "the password field"
        }
        // A menu item inside submenus reads as "Quick Actions › Convert Image".
        let menuItemTitlesFromTop = accessibilityPath
            .filter { $0.role == "AXMenuItem" }
            .compactMap(\.title)
            .filter { !$0.isEmpty }
        if role == "AXMenuItem", menuItemTitlesFromTop.count > 1 {
            return "the \"\(menuItemTitlesFromTop.map { RecordedControlTarget.shortened($0, maximumCharacterCount: 40) }.joined(separator: " › "))\" menu item"
        }
        if let name, !name.isEmpty {
            return "the \"\(RecordedControlTarget.shortened(name))\" \(roleWords)"
        }
        if let anchorLabelText, !anchorLabelText.isEmpty {
            return "the \(roleWords) next to \"\(RecordedControlTarget.shortened(anchorLabelText))\""
        }
        return "a \(roleWords)"
    }

    static func readableRoleName(role: String, subrole: String?) -> String {
        if subrole == "AXSecureTextField" { return "password field" }
        if subrole == "AXSearchField" { return "search field" }
        switch role {
        case "AXButton": return "button"
        case "AXMenuItem": return "menu item"
        case "AXMenuBarItem": return "menu"
        case "AXMenuButton", "AXPopUpButton": return "pop-up menu"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "option"
        case "AXTextField", "AXTextArea", "AXComboBox": return "field"
        case "AXLink": return "link"
        case "AXTab", "AXTabButton": return "tab"
        case "AXCell", "AXRow": return "row"
        case "AXOutlineRow": return "item in the list"
        case "AXSlider": return "slider"
        case "AXDisclosureTriangle": return "arrow"
        case "AXImage": return "icon"
        case "AXStaticText": return "text"
        case "AXToolbar": return "toolbar"
        case "AXWindow": return "window"
        default:
            let withoutPrefix = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
            return withoutPrefix.isEmpty ? "control" : withoutPrefix.lowercased()
        }
    }

    /// Long names (a whole paragraph in a link) are cut so prompts and
    /// step text stay readable.
    static func shortened(_ text: String, maximumCharacterCount: Int = 60) -> String {
        let singleLineText = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLineText.count > maximumCharacterCount else { return singleLineText }
        return String(singleLineText.prefix(maximumCharacterCount - 1)) + "…"
    }
}

/// What changed on screen about 0.6 s after a click: the post-click check
/// (an OpenAdapt idea). Replay compares against it to know the step worked.
nonisolated struct RecordedAfterClickObservation: Codable, Equatable, Sendable {
    var frontApplicationNameAfterClick: String?
    var frontWindowTitleAfterClick: String?
    /// Titles of normal windows that appeared after the click.
    var newWindowTitles: [String] = []
    /// A menu or pop-up list opened.
    var menuOpened: Bool = false

    var descriptionForPeople: String? {
        var changes: [String] = []
        if menuOpened {
            changes.append("a menu opened")
        }
        let titledNewWindows = newWindowTitles.filter { !$0.isEmpty }
        if !titledNewWindows.isEmpty {
            let quotedTitles = titledNewWindows.prefix(3).map { "\"\(RecordedControlTarget.shortened($0, maximumCharacterCount: 40))\"" }
            changes.append("new window \(quotedTitles.joined(separator: ", "))")
        } else if !newWindowTitles.isEmpty {
            changes.append("a new window opened")
        }
        return changes.isEmpty ? nil : changes.joined(separator: "; ")
    }
}

// MARK: - Raw Events

nonisolated enum RecordedTaskEventKind: String, Codable, Sendable {
    case click
    case rightClick
    /// A key with Command or Control, such as ⌘S.
    case shortcut
    /// Characters typed into one field (count only, never the text).
    case typing
    /// Return, Tab, Escape or an arrow key on its own.
    case keyPress
    /// Something the user said while recording ("this name changes each time").
    case spokenNote
    /// Scrolling with the wheel or trackpad in one direction, to bring
    /// something into view.
    case scroll
}

/// One thing the user did while recording. Written to events.jsonl the
/// moment it happens, so a crash still leaves the recording on disk.
nonisolated struct RecordedTaskEvent: Codable, Equatable, Sendable {
    let kind: RecordedTaskEventKind
    let secondsSinceStart: Double
    var applicationName: String?
    var applicationBundleIdentifier: String?
    var windowTitle: String?

    // Clicks
    var target: RecordedControlTarget?
    /// 2 for a double click.
    var clickCount: Int?
    /// Where the click landed relative to the window's top-left corner.
    var clickPointInWindow: CGPoint?
    /// Where the click landed on screen (Core Graphics global coordinates).
    var clickPointOnScreen: CGPoint?
    /// The click was inside a menu that was open before it: choosing a
    /// menu item.
    var clickedInsideOpenMenu: Bool?
    /// Modifier keys held during the click, like "⇧" or "⌥", which change
    /// what a click does (and which menu items show).
    var heldModifierKeys: String?
    /// The menu item was chosen by pressing, dragging into the menu and
    /// letting go, not by a separate click.
    var wasChosenByReleasingMouse: Bool?
    /// For a step recorded when the mouse was let go away from where it
    /// was pressed (a drag and drop, or a press-drag-release through a
    /// menu): where the button went down (Core Graphics global).
    var dragStartPointOnScreen: CGPoint?
    var afterClick: RecordedAfterClickObservation?
    /// True when the click was in a window on the never send list or a
    /// private window: only the app name is kept.
    var wasInWindowLeftOutOfCapture: Bool = false

    // Keys
    /// "⌘S", "⌃⇧Tab".
    var shortcutText: String?
    /// "Return", "Tab", "Escape", "Down Arrow".
    var keyName: String?

    // Typing
    var typedFieldName: String?
    var typedCharacterCount: Int?
    var typedIntoSecureField: Bool?

    // Notes
    var noteText: String?

    // Scrolling
    /// "up", "down", "left" or "right": the way the view moved through the
    /// content (down = further down the page), whatever the trackpad setting.
    var scrollDirection: String?
    var scrollDistanceInPoints: Double?

    // Pictures (file names inside crops/)
    var clickCropFileName: String?
    /// Where the click is inside the click picture, in points from its
    /// top-left (not always the middle near a display's edge). Replay
    /// matches the picture on screen around this point.
    var clickPointInClickPicture: CGPoint?
    var windowThumbnailFileName: String?

    // Skills v2 (SkillSteps.swift)
    /// The words right under the click, read on screen, when Accessibility
    /// gave the control no name.
    var textUnderClick: String?
    /// Readable text near the click and the click's offset from it.
    var textAnchor: RecordedTextAnchor?
    /// What the step changed: text, files, the changed part of the window.
    var observedChange: StepObservedChange?
    /// The window after the step settled.
    var afterPictureFileName: String?
    /// A tight picture of the control itself.
    var targetPictureFileName: String?
}

// MARK: - Saved Task

/// One step of a saved task, built from one or more raw events.
nonisolated struct RecordedTaskStep: Codable, Equatable, Sendable, Identifiable {
    var id: UUID = UUID()
    /// What the step says to a person: "Click the "New Branch…" menu item".
    var instruction: String
    let kind: RecordedTaskEventKind
    /// Which raw events (indexes into events.jsonl) this step came from.
    var eventIndices: [Int]
    var applicationName: String?
    var windowTitle: String?
    var target: RecordedControlTarget?
    var afterClick: RecordedAfterClickObservation?
    var shortcutText: String?
    var keyName: String?
    var typedFieldName: String?
    var typedCharacterCount: Int?
    var scrollDirection: String?
    var scrollDistanceInPoints: Double?
    /// Where the click landed on screen, for steps Accessibility couldn't name.
    var clickPointOnScreen: CGPoint?
    var clickedInsideOpenMenu: Bool?
    var heldModifierKeys: String?
    var wasChosenByReleasingMouse: Bool?
    /// Where the drag that ends at this step started (see the event).
    var dragStartPointOnScreen: CGPoint?
    /// Set when the tidy-up merged a press with the release that ended
    /// its drag into one step: where the mouse was let go, and what was
    /// under it. Replay guides the whole drag from this one step.
    var dragReleasePointOnScreen: CGPoint?
    var dragReleaseTarget: RecordedControlTarget?
    /// What the user said about this step while recording.
    var noteText: String?
    /// The value is different every run (a branch name, a date): replay
    /// asks for it instead of reusing anything.
    var changesEachTime: Bool = false
    /// What to ask for when it changes each time ("branch name").
    var inputName: String?
    var clickCropFileName: String?
    var clickPointInClickPicture: CGPoint?
    var windowThumbnailFileName: String?

    // Skills v2 (SkillSteps.swift). All optional, so version 1 task.json
    // files still open.
    /// What the step is for, one line ("Open the export options").
    var purpose: String?
    /// The part of the task this step belongs to ("Export the image").
    var partTitle: String?
    /// What proves the step worked, picked from what the recording saw.
    var resultChecks: [SkillResultCheck]?
    var observedChange: StepObservedChange?
    var textUnderClick: String?
    var textAnchor: RecordedTextAnchor?
    var afterPictureFileName: String?
    var targetPictureFileName: String?
    /// Other ways to find the control that worked while guiding (newest
    /// first), tried before the recorded one.
    var learnedTargets: [RecordedControlTarget]?
}

nonisolated struct RecordedTask: Codable, Equatable, Sendable {
    /// 2 = skills v2 (purpose, parts, result checks, text anchors).
    static let currentSchemaVersion = 2

    var schemaVersion: Int = RecordedTask.currentSchemaVersion
    /// Also the folder name.
    let id: String
    var name: String
    /// One sentence on what the task does, written by the clean-up call.
    var summary: String?
    let createdDate: Date
    var steps: [RecordedTaskStep]
    /// True once the model tidied the steps; false means the automatic
    /// step text was kept (no model, or the clean-up failed).
    var cleanedUpByModel: Bool = false
    /// The words the user said to start recording ("watch me make a branch").
    var spokenRequestToStart: String?
    /// Skills v2: what the task achieves, and ways people might ask for it.
    var goal: String?
    var exampleAsks: [String]?
}

// MARK: - Turning Events Into Steps

nonisolated enum RecordedTaskStepBuilder {

    /// Two clicks on the same control this close together are one double
    /// click, even when macOS reported them as two single clicks.
    static let doubleClickMergeWindowInSeconds: Double = 0.5

    static func buildSteps(from recordedEvents: [RecordedTaskEvent]) -> [RecordedTaskStep] {
        var builtSteps: [RecordedTaskStep] = []
        var pendingNoteTexts: [String] = []

        for (eventIndex, recordedEvent) in recordedEvents.enumerated() {
            switch recordedEvent.kind {
            case .spokenNote:
                // A note belongs to the step just done; a note before any
                // step waits for the first one.
                guard let noteText = recordedEvent.noteText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !noteText.isEmpty else { continue }
                if builtSteps.isEmpty {
                    pendingNoteTexts.append(noteText)
                } else {
                    builtSteps[builtSteps.count - 1].noteText = joinedNote(
                        builtSteps[builtSteps.count - 1].noteText, noteText
                    )
                    builtSteps[builtSteps.count - 1].eventIndices.append(eventIndex)
                }
                continue

            case .click, .rightClick:
                if let lastStepIndex = builtSteps.indices.last,
                   isSecondClickOfDoubleClick(recordedEvent, eventIndex: eventIndex, after: builtSteps[lastStepIndex], recordedEvents: recordedEvents) {
                    builtSteps[lastStepIndex].eventIndices.append(eventIndex)
                    builtSteps[lastStepIndex].instruction = automaticInstruction(
                        kind: .click,
                        target: builtSteps[lastStepIndex].target,
                        clickCount: 2,
                        recordedEvent: recordedEvent
                    )
                    if let afterClick = recordedEvent.afterClick {
                        builtSteps[lastStepIndex].afterClick = afterClick
                    }
                    // The double click's result is what the second click saw.
                    if let observedChange = recordedEvent.observedChange {
                        builtSteps[lastStepIndex].observedChange = observedChange
                        builtSteps[lastStepIndex].afterPictureFileName = recordedEvent.afterPictureFileName
                    }
                    builtSteps[lastStepIndex].resultChecks = SkillCheckChoices.defaultChecks(for: builtSteps[lastStepIndex])
                    continue
                }

            case .typing:
                // More typing into the same field is the same step.
                if let lastStepIndex = builtSteps.indices.last,
                   builtSteps[lastStepIndex].kind == .typing,
                   builtSteps[lastStepIndex].typedFieldName == recordedEvent.typedFieldName,
                   builtSteps[lastStepIndex].applicationName == recordedEvent.applicationName {
                    let combinedCount = (builtSteps[lastStepIndex].typedCharacterCount ?? 0) + (recordedEvent.typedCharacterCount ?? 0)
                    builtSteps[lastStepIndex].typedCharacterCount = combinedCount
                    builtSteps[lastStepIndex].eventIndices.append(eventIndex)
                    builtSteps[lastStepIndex].instruction = automaticInstruction(
                        kind: .typing,
                        target: builtSteps[lastStepIndex].target,
                        clickCount: nil,
                        recordedEvent: builtSteps[lastStepIndex].asEventForInstruction
                    )
                    continue
                }
                // Nothing typed (only deletes) is not a step.
                if (recordedEvent.typedCharacterCount ?? 0) == 0 { continue }

            case .scroll:
                // More scrolling the same way in the same app is the same step.
                if let lastStepIndex = builtSteps.indices.last,
                   builtSteps[lastStepIndex].kind == .scroll,
                   builtSteps[lastStepIndex].scrollDirection == recordedEvent.scrollDirection,
                   builtSteps[lastStepIndex].applicationName == recordedEvent.applicationName {
                    builtSteps[lastStepIndex].scrollDistanceInPoints = (builtSteps[lastStepIndex].scrollDistanceInPoints ?? 0)
                        + (recordedEvent.scrollDistanceInPoints ?? 0)
                    builtSteps[lastStepIndex].eventIndices.append(eventIndex)
                    continue
                }

            case .shortcut, .keyPress:
                break
            }

            var newStep = RecordedTaskStep(
                instruction: automaticInstruction(
                    kind: recordedEvent.kind,
                    target: recordedEvent.target,
                    clickCount: recordedEvent.clickCount,
                    recordedEvent: recordedEvent
                ),
                kind: recordedEvent.kind,
                eventIndices: [eventIndex],
                applicationName: recordedEvent.applicationName,
                windowTitle: recordedEvent.windowTitle,
                target: recordedEvent.target,
                afterClick: recordedEvent.afterClick,
                shortcutText: recordedEvent.shortcutText,
                keyName: recordedEvent.keyName,
                typedFieldName: recordedEvent.typedFieldName,
                typedCharacterCount: recordedEvent.typedCharacterCount,
                scrollDirection: recordedEvent.scrollDirection,
                scrollDistanceInPoints: recordedEvent.scrollDistanceInPoints,
                clickPointOnScreen: recordedEvent.clickPointOnScreen,
                clickedInsideOpenMenu: recordedEvent.clickedInsideOpenMenu,
                heldModifierKeys: recordedEvent.heldModifierKeys,
                wasChosenByReleasingMouse: recordedEvent.wasChosenByReleasingMouse,
                dragStartPointOnScreen: recordedEvent.dragStartPointOnScreen,
                clickCropFileName: recordedEvent.clickCropFileName,
                clickPointInClickPicture: recordedEvent.clickPointInClickPicture,
                windowThumbnailFileName: recordedEvent.windowThumbnailFileName,
                observedChange: recordedEvent.observedChange,
                textUnderClick: recordedEvent.textUnderClick,
                textAnchor: recordedEvent.textAnchor,
                afterPictureFileName: recordedEvent.afterPictureFileName,
                targetPictureFileName: recordedEvent.targetPictureFileName
            )
            newStep.resultChecks = SkillCheckChoices.defaultChecks(for: newStep)
            // Typing almost always changes each run (a name, a message).
            if recordedEvent.kind == .typing {
                newStep.changesEachTime = recordedEvent.typedIntoSecureField != true
                newStep.inputName = recordedEvent.typedFieldName
            }
            if !pendingNoteTexts.isEmpty {
                newStep.noteText = pendingNoteTexts.joined(separator: " ")
                pendingNoteTexts.removeAll()
            }
            builtSteps.append(newStep)
        }
        return builtSteps
    }

    private static func isSecondClickOfDoubleClick(
        _ recordedEvent: RecordedTaskEvent,
        eventIndex: Int,
        after previousStep: RecordedTaskStep,
        recordedEvents: [RecordedTaskEvent]
    ) -> Bool {
        guard recordedEvent.kind == .click, previousStep.kind == .click,
              let previousEventIndex = previousStep.eventIndices.last,
              previousEventIndex == eventIndex - 1 else { return false }
        let previousEvent = recordedEvents[previousEventIndex]
        if (recordedEvent.clickCount ?? 1) >= 2 { return previousEvent.target == recordedEvent.target || previousEvent.target == nil }
        let secondsBetweenClicks = recordedEvent.secondsSinceStart - previousEvent.secondsSinceStart
        return secondsBetweenClicks <= doubleClickMergeWindowInSeconds
            && previousEvent.target != nil
            && previousEvent.target == recordedEvent.target
    }

    private static func joinedNote(_ existingNote: String?, _ newNote: String) -> String {
        guard let existingNote, !existingNote.isEmpty else { return newNote }
        return existingNote + " " + newNote
    }

    /// Step text written without a model, also the fallback when the
    /// clean-up call fails.
    static func automaticInstruction(
        kind: RecordedTaskEventKind,
        target: RecordedControlTarget?,
        clickCount: Int?,
        recordedEvent: RecordedTaskEvent
    ) -> String {
        let applicationSuffix = recordedEvent.applicationName.map { " in \($0)" } ?? ""
        switch kind {
        case .click, .rightClick:
            if recordedEvent.wasInWindowLeftOutOfCapture {
                return "Click in \(recordedEvent.applicationName ?? "a private window")"
            }
            var verb: String
            if kind == .rightClick {
                verb = "Right-click"
            } else if (clickCount ?? 1) >= 2 {
                verb = "Double-click"
            } else {
                verb = "Click"
            }
            // "Hold Shift and click…": the held keys matter to replay.
            let heldKeyNames = RecordedKeyDescription.heldModifierKeyNames(
                fromSymbols: recordedEvent.heldModifierKeys,
                leavingOutControlForRightClick: kind == .rightClick
            )
            if !heldKeyNames.isEmpty {
                verb = "Hold \(heldKeyNames.joined(separator: " and ")) and \(verb.lowercased())"
            }
            // Let go away from where the mouse was pressed, not in a menu:
            // the end of a drag and drop.
            if recordedEvent.wasChosenByReleasingMouse == true, recordedEvent.clickedInsideOpenMenu != true {
                let heldKeysPrefix = heldKeyNames.isEmpty ? "" : "Holding \(heldKeyNames.joined(separator: " and ")), "
                let dropPlace = target.map { $0.descriptionForPeople } ?? "the spot shown"
                return "\(heldKeysPrefix)\(heldKeysPrefix.isEmpty ? "Drag" : "drag") to \(dropPlace)\(applicationSuffix) and let go"
            }
            guard let target else {
                if recordedEvent.clickedInsideOpenMenu == true {
                    return "\(heldKeyNames.isEmpty ? "Choose" : verb.replacingOccurrences(of: " click", with: " choose")) an item in the menu that opened\(applicationSuffix)"
                }
                if kind == .rightClick {
                    return "\(verb) at the spot shown\(applicationSuffix) to open its menu"
                }
                return "\(verb) at the spot shown\(applicationSuffix)"
            }
            if recordedEvent.clickedInsideOpenMenu == true, target.role != "AXMenuItem" {
                // Accessibility answered after the menu closed, so it named
                // what was under the menu, not the item.
                return "\(heldKeyNames.isEmpty ? "Choose" : verb.replacingOccurrences(of: " click", with: " choose")) an item in the menu that opened\(applicationSuffix)"
            }
            return "\(verb) \(target.descriptionForPeople)\(applicationSuffix)"
        case .shortcut:
            return "Press \(recordedEvent.shortcutText ?? "the shortcut")\(applicationSuffix)"
        case .keyPress:
            return "Press \(recordedEvent.keyName ?? "the key")"
        case .typing:
            let fieldDescription: String
            if recordedEvent.typedIntoSecureField == true {
                fieldDescription = "the password field"
            } else if let typedFieldName = recordedEvent.typedFieldName, !typedFieldName.isEmpty {
                fieldDescription = "the \"\(RecordedControlTarget.shortened(typedFieldName))\" field"
            } else {
                fieldDescription = "the field"
            }
            return "Type into \(fieldDescription)"
        case .spokenNote:
            return recordedEvent.noteText ?? ""
        case .scroll:
            let scrollPlace: String
            if let target, target.role != "AXWindow" {
                scrollPlace = " in \(target.descriptionForPeople)"
            } else {
                scrollPlace = ""
            }
            return "Scroll \(recordedEvent.scrollDirection ?? "down")\(scrollPlace)\(applicationSuffix)"
        }
    }
}

private extension RecordedTaskStep {
    /// The step as an event, so merged typing can reuse the same text rule.
    nonisolated var asEventForInstruction: RecordedTaskEvent {
        RecordedTaskEvent(
            kind: kind,
            secondsSinceStart: 0,
            applicationName: applicationName,
            windowTitle: windowTitle,
            typedFieldName: typedFieldName,
            typedCharacterCount: typedCharacterCount
        )
    }
}

// MARK: - Keys

nonisolated enum RecordedKeyDescription {

    /// macOS virtual key codes for keys that are steps on their own.
    static let namedKeysByKeyCode: [UInt16: String] = [
        36: "Return",
        76: "Return",
        48: "Tab",
        53: "Escape",
        123: "Left Arrow",
        124: "Right Arrow",
        125: "Down Arrow",
        126: "Up Arrow",
        116: "Page Up",
        121: "Page Down",
        115: "Home",
        119: "End",
        49: "Space"
    ]

    /// Delete and Forward Delete edit typed text; they never count as
    /// characters and never make their own step.
    static let deletingKeyCodes: Set<UInt16> = [51, 117]

    /// "⌃⌥⇧⌘S", in the order macOS menus show modifiers.
    static func shortcutText(
        keyName: String,
        hasControl: Bool,
        hasOption: Bool,
        hasShift: Bool,
        hasCommand: Bool
    ) -> String {
        var modifierSymbols = ""
        if hasControl { modifierSymbols += "⌃" }
        if hasOption { modifierSymbols += "⌥" }
        if hasShift { modifierSymbols += "⇧" }
        if hasCommand { modifierSymbols += "⌘" }
        return modifierSymbols + keyName
    }

    /// "⌃⇧" for the keys held during a click; nil when none.
    static func heldModifierKeysText(hasControl: Bool, hasOption: Bool, hasShift: Bool, hasCommand: Bool) -> String? {
        let symbols = shortcutText(keyName: "", hasControl: hasControl, hasOption: hasOption, hasShift: hasShift, hasCommand: hasCommand)
        return symbols.isEmpty ? nil : symbols
    }

    /// ["Shift", "Option"] from "⌥⇧". Control is left out of a right-click,
    /// since Control-click is how a right-click is made.
    static func heldModifierKeyNames(fromSymbols symbols: String?, leavingOutControlForRightClick: Bool) -> [String] {
        guard let symbols else { return [] }
        var keyNames: [String] = []
        if symbols.contains("⌃") && !leavingOutControlForRightClick { keyNames.append("Control") }
        if symbols.contains("⌥") { keyNames.append("Option") }
        if symbols.contains("⇧") { keyNames.append("Shift") }
        if symbols.contains("⌘") { keyNames.append("Command") }
        return keyNames
    }

    /// The key's own name for a shortcut: a named key, else the letter
    /// the key types without modifiers, upper-cased.
    static func keyNameForShortcut(keyCode: UInt16, charactersIgnoringModifiers: String?) -> String {
        if let namedKey = namedKeysByKeyCode[keyCode] {
            return namedKey
        }
        if deletingKeyCodes.contains(keyCode) {
            return "Delete"
        }
        let characters = (charactersIgnoringModifiers ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return characters.isEmpty ? "key \(keyCode)" : characters.uppercased()
    }
}

// MARK: - Voice While Recording

nonisolated enum TaskRecordingVoiceCommand: Equatable {
    case stopAndReview
    case cancelRecording
    case note(String)

    /// Words that start a recording: "watch me", "let me show you how to…".
    static let startPhrases: [String] = [
        "watch me",
        "watch how i",
        "watch what i do",
        "let me show you",
        "i'll show you how",
        "i will show you how",
        "learn how i",
        "learn this task",
        "record this task",
        "record what i do",
        "teach you how",
        "show me once"
    ]

    static let stopPhrases: Set<String> = [
        "done", "i'm done", "im done", "i am done", "all done", "that's it", "thats it",
        "that is it", "finished", "i'm finished", "stop", "stop recording", "stop watching",
        "you can stop", "end recording", "that's all", "thats all", "okay done", "ok done"
    ]

    static let cancelPhrases: Set<String> = [
        "cancel", "cancel recording", "never mind", "nevermind", "forget it",
        "discard", "discard it", "throw it away", "don't save", "dont save"
    ]

    static func isAskingToStartRecording(_ transcript: String) -> Bool {
        let normalizedTranscript = normalized(transcript)
        return startPhrases.contains { startPhrase in
            normalizedTranscript.hasPrefix(startPhrase)
                || normalizedTranscript.contains(" " + startPhrase)
        }
    }

    /// What the user wants to teach, taken from the words after the start
    /// phrase: "watch me make a new branch in Xcode" → "make a new branch
    /// in Xcode". Nil when nothing useful follows.
    static func spokenGoal(fromStartRequest transcript: String) -> String? {
        let normalizedTranscript = normalized(transcript)
        for startPhrase in startPhrases.sorted(by: { $0.count > $1.count }) {
            guard let phraseRange = normalizedTranscript.range(of: startPhrase) else { continue }
            var remainingText = String(normalizedTranscript[phraseRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for leadingFillerWord in ["how to ", "how i ", "how ", "to ", "do ", "i "] where remainingText.hasPrefix(leadingFillerWord) {
                remainingText = String(remainingText.dropFirst(leadingFillerWord.count))
            }
            remainingText = remainingText.trimmingCharacters(in: .whitespacesAndNewlines)
            return remainingText.split(separator: " ").count >= 2 ? remainingText : nil
        }
        return nil
    }

    static func classifyWhileRecording(_ transcript: String) -> TaskRecordingVoiceCommand {
        let normalizedTranscript = normalized(transcript)
        if stopPhrases.contains(normalizedTranscript) {
            return .stopAndReview
        }
        if cancelPhrases.contains(normalizedTranscript) {
            return .cancelRecording
        }
        return .note(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func normalized(_ transcript: String) -> String {
        transcript
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "' ")).inverted)
            .joined(separator: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }
}

// MARK: - Clean-Up Call

/// After recording, one model call turns the recording into a skill: it
/// names the task, rewrites the automatic step text the way a person
/// would say it, drops stray clicks, marks values that change each run,
/// and (skills v2) writes each step's purpose, groups steps into parts,
/// and picks which of the changes the recording saw prove each step
/// worked. It sees small pictures of the steps (secrets already covered),
/// so controls with no Accessibility name get named from what they show.
nonisolated struct RecordedTaskCleanUpResult: Equatable, Sendable {
    nonisolated struct CleanedStep: Equatable, Sendable {
        /// 1-based numbers of the automatic steps this step covers.
        let originalStepNumbers: [Int]
        let instruction: String
        let changesEachTime: Bool
        let inputName: String?
        var purpose: String? = nil
        var partTitle: String? = nil
        /// "c3", "c7": checks the model picked from the numbered list. Nil
        /// when it gave none (the step keeps its automatic checks).
        var checkChoiceIdentifiers: [String]? = nil
    }

    let taskName: String
    let summary: String?
    let cleanedSteps: [CleanedStep]
    var goal: String? = nil
    var exampleAsks: [String]? = nil
}

/// A recorded picture sent with the clean-up call.
nonisolated struct RecordedTaskCleanUpPicture: Equatable, Sendable {
    let stepNumber: Int
    let pictureFileName: String
    let labelForModel: String
}

nonisolated enum RecordedTaskCleanUp {

    /// Pictures cost time and tokens; this many is plenty to name the
    /// controls Accessibility couldn't.
    static let maximumPicturesSent = 14

    static let systemPrompt = """
    you turn a recording of someone doing a task on their mac into a skill: clear steps another person could follow, \
    with what each step is for and how to tell it worked. \
    you get the steps the recorder wrote automatically: what was clicked (with the app, window, control role and name), \
    keys pressed, how many characters were typed into which field (never the text), what changed after each step, \
    notes the person said out loud while recording, and some pictures of the steps (around the click, and the window after the step).

    reply with json only, no markdown fences, in exactly this shape:
    {"name": "short task name, 2 to 6 words, starting with a verb", \
    "summary": "one sentence on what the task does", \
    "goal": "what is true when the task is done, one sentence", \
    "asks": ["3 to 5 short ways a person might ask for this task"], \
    "steps": [{"from": [1], "instruction": "...", "purpose": "...", "part": "...", "checks": ["c1"], "changesEachTime": false, "inputName": null}]}

    rules:
    - "from" lists the numbers of the recorded steps this step covers, in order. every step number is used at most once.
    - leave out stray steps (a click on empty space, a click that was immediately undone). keep everything needed to repeat the task: \
    never leave out a step that opened a menu or a window, a right-click, a click inside a menu, or the step right before the app or window changed, \
    since those are how the task moves forward even when their names are missing. when a step's name is missing, name it from its picture \
    or from what happened next (for example "Right-click the file, then choose the Tangerine item that opens the Move Item window").
    - keep a scroll when a later step's control was out of view before it; leave out scrolling that only looked around.
    - merge steps only when they are one action to a person (opening a menu and picking an item can stay two steps).
    - a step marked as the end of a drag finishes a press-and-drag that began on the step before it: write that as one movement \
    ("Press on the image, hold Shift while dragging, and let go on PDF in the wheel that appears"), either as one step from both numbers or as two steps \
    where the second says where to let go. never treat the press as a plain click. a drag that only moved a window or selected text is a stray step.
    - a click on one particular file, document, photo, message or row (its name has a file extension like .jpg or .pdf, or a date or time in it) \
    is the thing the task works on, which will be a different one next time: set changesEachTime to true and inputName to what it is, like "image" or "file", \
    and write the instruction without its name ("Select the image you want to convert"). steps that only reopen that same item stay as they are.
    - instructions are short, start with a verb, and name the control the way it reads on screen, like "Click New Branch… in the Source Control menu". \
    use the pictures to name controls the recorder couldn't read.
    - "purpose" says in a few words why the step is done ("open the export options"), not what is clicked.
    - "part" groups steps toward one sub-goal ("Open the image", "Export it"). steps in the same part use the exact same words. \
    a short task can have one part.
    - "checks" picks, from the numbered possible checks listed under each recorded step, the ones that prove the step worked. \
    pick only checks that will happen every time (a window or menu opening, a new file, a word that always appears), never a file name, \
    a count or a time that will differ next time. pick none ([]) when nothing listed proves it. never write a check that isn't listed.
    - set changesEachTime to true for typed values that will differ next time (names, messages, dates), and give inputName, like "branch name". \
    follow the person's notes: if they said something changes or must stay the same, do that.
    - never invent steps or values that are not in the recording.
    """

    static func userPrompt(spokenRequestToStart: String?, steps: [RecordedTaskStep]) -> String {
        let checkChoices = SkillCheckChoices.choices(for: steps)
        let pictures = picturesToSend(for: steps)
        var promptLines: [String] = []
        if let spokenRequestToStart, !spokenRequestToStart.isEmpty {
            promptLines.append("the person started recording by saying: \"\(spokenRequestToStart)\"")
        }
        promptLines.append("recorded steps:")
        for (stepIndex, step) in steps.enumerated() {
            promptLines.append("\(stepIndex + 1). \(describeForModel(step))")
            let choicesForThisStep = checkChoices.filter { $0.recordedStepNumber == stepIndex + 1 }
            if !choicesForThisStep.isEmpty {
                let choiceTexts = choicesForThisStep.map { "\($0.choiceIdentifier) = \($0.resultCheck.descriptionForPeople)" }
                promptLines.append("   possible checks: " + choiceTexts.joined(separator: "; "))
            }
        }
        if !pictures.isEmpty {
            promptLines.append("pictures attached, in this order: " + pictures.map(\.labelForModel).joined(separator: "; "))
        }
        return promptLines.joined(separator: "\n")
    }

    /// Which recorded pictures go with the call. Steps whose control has
    /// no name come first (their picture is all there is to name them),
    /// then every other click picture, then the after pictures.
    static func picturesToSend(for steps: [RecordedTaskStep]) -> [RecordedTaskCleanUpPicture] {
        var namelessStepPictures: [RecordedTaskCleanUpPicture] = []
        var otherClickPictures: [RecordedTaskCleanUpPicture] = []
        var afterPictures: [RecordedTaskCleanUpPicture] = []
        for (stepIndex, step) in steps.enumerated() {
            let stepNumber = stepIndex + 1
            if let clickCropFileName = step.clickCropFileName {
                let clickPicture = RecordedTaskCleanUpPicture(
                    stepNumber: stepNumber,
                    pictureFileName: clickCropFileName,
                    labelForModel: "step \(stepNumber): around the click, the click was at the middle unless near a screen edge"
                )
                if (step.target?.name ?? "").isEmpty {
                    namelessStepPictures.append(clickPicture)
                } else {
                    otherClickPictures.append(clickPicture)
                }
            }
            if let afterPictureFileName = step.afterPictureFileName {
                afterPictures.append(RecordedTaskCleanUpPicture(
                    stepNumber: stepNumber,
                    pictureFileName: afterPictureFileName,
                    labelForModel: "step \(stepNumber): the window after the step"
                ))
            }
        }
        let chosenPictures = Array((namelessStepPictures + otherClickPictures + afterPictures).prefix(maximumPicturesSent))
        // Sent in step order, so the labels read naturally.
        return chosenPictures.sorted { $0.stepNumber < $1.stepNumber }
    }

    static func describeForModel(_ step: RecordedTaskStep) -> String {
        var stepParts = [step.instruction]
        var whereParts: [String] = []
        if let applicationName = step.applicationName { whereParts.append("app \(applicationName)") }
        if let windowTitle = step.windowTitle, !windowTitle.isEmpty {
            whereParts.append("window \"\(RecordedControlTarget.shortened(windowTitle, maximumCharacterCount: 50))\"")
        }
        if !whereParts.isEmpty { stepParts.append("(" + whereParts.joined(separator: ", ") + ")") }
        if let target = step.target, let anchorLabelText = target.anchorLabelText, target.name == nil {
            stepParts.append("[label beside it: \"\(RecordedControlTarget.shortened(anchorLabelText))\"]")
        }
        if let textUnderClick = step.textUnderClick, (step.target?.name ?? "").isEmpty {
            stepParts.append("[words under the click on screen: \"\(RecordedControlTarget.shortened(textUnderClick))\"]")
        }
        if let menuItemShortcutText = step.target?.menuItemShortcutText {
            stepParts.append("[menu shortcut \(menuItemShortcutText)]")
        }
        if step.kind == .scroll, let scrollDistanceInPoints = step.scrollDistanceInPoints {
            stepParts.append("[scrolled about \(Int(scrollDistanceInPoints)) points]")
        }
        if step.kind == .typing, let typedCharacterCount = step.typedCharacterCount {
            stepParts.append("[\(typedCharacterCount) characters typed]")
        }
        if let heldModifierKeys = step.heldModifierKeys, !heldModifierKeys.isEmpty {
            stepParts.append("[keys held during the click: \(heldModifierKeys)]")
        }
        if step.wasChosenByReleasingMouse == true {
            if step.clickedInsideOpenMenu == true {
                stepParts.append("[chosen by pressing, dragging into the menu and letting go]")
            } else {
                stepParts.append("[the end of a drag: the mouse was pressed on the step before and let go here]")
            }
        }
        if step.clickedInsideOpenMenu == true {
            stepParts.append("[a click inside the menu the previous step opened; the item's name wasn't readable]")
        }
        if let afterClickDescription = step.afterClick?.descriptionForPeople {
            stepParts.append("→ then \(afterClickDescription)")
        }
        if let observedChangeDescription = step.observedChange?.descriptionForPeople {
            stepParts.append("→ \(observedChangeDescription)")
        }
        if let noteText = step.noteText, !noteText.isEmpty {
            stepParts.append("— the person said: \"\(noteText)\"")
        }
        return stepParts.joined(separator: " ")
    }

    /// Reads the model's JSON. Nil when it doesn't follow the rules, so
    /// the automatic steps are kept instead.
    static func parseResponse(_ responseText: String, originalStepCount: Int) -> RecordedTaskCleanUpResult? {
        guard let jsonText = firstJSONObjectText(in: responseText),
              let jsonData = jsonText.data(using: .utf8),
              let decodedResponse = try? JSONDecoder().decode(CleanUpResponse.self, from: jsonData) else {
            return nil
        }

        let taskName = decodedResponse.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !taskName.isEmpty, !decodedResponse.steps.isEmpty else { return nil }

        var usedStepNumbers = Set<Int>()
        var lastUsedStepNumber = 0
        var cleanedSteps: [RecordedTaskCleanUpResult.CleanedStep] = []
        for responseStep in decodedResponse.steps {
            let instruction = responseStep.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !instruction.isEmpty, !responseStep.from.isEmpty else { return nil }
            for stepNumber in responseStep.from {
                // Every number must exist, be used once, and keep the order.
                guard stepNumber >= 1, stepNumber <= originalStepCount,
                      !usedStepNumbers.contains(stepNumber),
                      stepNumber > lastUsedStepNumber else { return nil }
                usedStepNumbers.insert(stepNumber)
                lastUsedStepNumber = stepNumber
            }
            let inputName = responseStep.inputName?.trimmingCharacters(in: .whitespacesAndNewlines)
            cleanedSteps.append(RecordedTaskCleanUpResult.CleanedStep(
                originalStepNumbers: responseStep.from,
                instruction: instruction,
                changesEachTime: responseStep.changesEachTime ?? false,
                inputName: (inputName?.isEmpty ?? true) ? nil : inputName,
                purpose: nonEmpty(responseStep.purpose),
                partTitle: nonEmpty(responseStep.part),
                checkChoiceIdentifiers: responseStep.checks
            ))
        }

        let exampleAsks = (decodedResponse.asks ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return RecordedTaskCleanUpResult(
            taskName: taskName,
            summary: nonEmpty(decodedResponse.summary),
            cleanedSteps: cleanedSteps,
            goal: nonEmpty(decodedResponse.goal),
            exampleAsks: exampleAsks.isEmpty ? nil : Array(exampleAsks.prefix(6))
        )
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedText.isEmpty else { return nil }
        return trimmedText
    }

    /// Builds the final steps: each cleaned step keeps the recorded
    /// details (target, pictures, after-click check) of the first
    /// recorded step it covers, and the event indexes of all of them.
    /// Checks the model picked are kept only when they belong to a step
    /// it covers, so a check can never be made up.
    static func applying(_ cleanUpResult: RecordedTaskCleanUpResult, to originalSteps: [RecordedTaskStep]) -> [RecordedTaskStep] {
        let checkChoices = SkillCheckChoices.choices(for: originalSteps)
        return cleanUpResult.cleanedSteps.compactMap { cleanedStep in
            let coveredSteps = cleanedStep.originalStepNumbers.compactMap { stepNumber in
                originalSteps.indices.contains(stepNumber - 1) ? originalSteps[stepNumber - 1] : nil
            }
            guard var mergedStep = coveredSteps.first else { return nil }
            mergedStep.instruction = cleanedStep.instruction
            mergedStep.eventIndices = coveredSteps.flatMap(\.eventIndices)
            mergedStep.changesEachTime = cleanedStep.changesEachTime
            mergedStep.inputName = cleanedStep.inputName ?? (cleanedStep.changesEachTime ? mergedStep.inputName : nil)
            mergedStep.purpose = cleanedStep.purpose
            mergedStep.partTitle = cleanedStep.partTitle
            let notes = coveredSteps.compactMap(\.noteText).filter { !$0.isEmpty }
            mergedStep.noteText = notes.isEmpty ? nil : notes.joined(separator: " ")
            // The last covered step's after-click check is what the merged
            // step should end with.
            if let lastAfterClick = coveredSteps.last?.afterClick {
                mergedStep.afterClick = lastAfterClick
            }
            if let lastObservedChange = coveredSteps.last(where: { $0.observedChange != nil })?.observedChange {
                mergedStep.observedChange = lastObservedChange
            }
            if let lastAfterPictureFileName = coveredSteps.last(where: { $0.afterPictureFileName != nil })?.afterPictureFileName {
                mergedStep.afterPictureFileName = lastAfterPictureFileName
            }
            // A press and the release that ended its drag, merged into one
            // step: keep where the mouse was let go so replay can guide the
            // whole drag, and the keys held at the end (Shift while dragging).
            if mergedStep.kind == .click || mergedStep.kind == .rightClick,
               mergedStep.wasChosenByReleasingMouse != true,
               let releaseStep = coveredSteps.dropFirst().last(where: { $0.wasChosenByReleasingMouse == true }) {
                mergedStep.dragReleasePointOnScreen = releaseStep.clickPointOnScreen
                mergedStep.dragReleaseTarget = releaseStep.target
                if mergedStep.heldModifierKeys?.isEmpty ?? true {
                    mergedStep.heldModifierKeys = releaseStep.heldModifierKeys
                }
            }

            if let checkChoiceIdentifiers = cleanedStep.checkChoiceIdentifiers {
                let coveredStepNumbers = Set(cleanedStep.originalStepNumbers)
                let pickedChecks = checkChoiceIdentifiers.compactMap { checkChoiceIdentifier -> SkillResultCheck? in
                    guard let checkChoice = checkChoices.first(where: { $0.choiceIdentifier == checkChoiceIdentifier }),
                          coveredStepNumbers.contains(checkChoice.recordedStepNumber) else { return nil }
                    return checkChoice.resultCheck
                }
                // An empty pick is the model saying nothing proves it; a
                // pick that named only unknown checks keeps the defaults.
                if checkChoiceIdentifiers.isEmpty || !pickedChecks.isEmpty {
                    mergedStep.resultChecks = pickedChecks
                }
            }
            if mergedStep.resultChecks == nil {
                mergedStep.resultChecks = coveredSteps.last.map { SkillCheckChoices.defaultChecks(for: $0) }
            }
            return mergedStep
        }
    }

    /// Models sometimes wrap JSON in fences or a sentence; take the
    /// outermost {...}.
    static func firstJSONObjectText(in responseText: String) -> String? {
        guard let openingBraceIndex = responseText.firstIndex(of: "{"),
              let closingBraceIndex = responseText.lastIndex(of: "}"),
              openingBraceIndex < closingBraceIndex else { return nil }
        return String(responseText[openingBraceIndex...closingBraceIndex])
    }

    nonisolated private struct CleanUpResponse: Decodable {
        nonisolated struct Step: Decodable {
            let from: [Int]
            let instruction: String
            let changesEachTime: Bool?
            let inputName: String?
            let purpose: String?
            let part: String?
            let checks: [String]?
        }
        let name: String
        let summary: String?
        let goal: String?
        let asks: [String]?
        let steps: [Step]
    }
}

// MARK: - Files

/// Reads and writes task folders. Plain file calls, safe off the main
/// thread; one recorder writes one folder at a time.
nonisolated enum RecordedTaskStore {

    static let eventsFileName = "events.jsonl"
    static let taskFileName = "task.json"
    static let picturesFolderName = "crops"

    /// ~/Library/Application Support/Clicky/Tasks
    static var tasksFolderURL: URL {
        let applicationSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportURL
            .appendingPathComponent("Clicky", isDirectory: true)
            .appendingPathComponent("Tasks", isDirectory: true)
    }

    static func taskFolderURL(forTaskIdentifier taskIdentifier: String) -> URL {
        tasksFolderURL.appendingPathComponent(taskIdentifier, isDirectory: true)
    }

    /// "2026-12-11 143005", readable and sortable in Finder.
    static func makeTaskIdentifier(startDate: Date) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd HHmmss"
        return dateFormatter.string(from: startDate)
    }

    static func createTaskFolder(taskIdentifier: String) throws -> URL {
        let taskFolderURL = taskFolderURL(forTaskIdentifier: taskIdentifier)
        try FileManager.default.createDirectory(
            at: taskFolderURL.appendingPathComponent(picturesFolderName, isDirectory: true),
            withIntermediateDirectories: true
        )
        return taskFolderURL
    }

    static func makeJSONEncoder(prettyPrinted: Bool) -> JSONEncoder {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        jsonEncoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return jsonEncoder
    }

    static func makeJSONDecoder() -> JSONDecoder {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return jsonDecoder
    }

    /// One line of events.jsonl.
    static func encodedEventLine(_ recordedEvent: RecordedTaskEvent) throws -> Data {
        var lineData = try makeJSONEncoder(prettyPrinted: false).encode(recordedEvent)
        lineData.append(0x0A)
        return lineData
    }

    static func appendEvent(_ recordedEvent: RecordedTaskEvent, toTaskFolder taskFolderURL: URL) throws {
        let eventsFileURL = taskFolderURL.appendingPathComponent(eventsFileName)
        let lineData = try encodedEventLine(recordedEvent)
        if !FileManager.default.fileExists(atPath: eventsFileURL.path) {
            try lineData.write(to: eventsFileURL)
            return
        }
        let fileHandle = try FileHandle(forWritingTo: eventsFileURL)
        defer { try? fileHandle.close() }
        try fileHandle.seekToEnd()
        try fileHandle.write(contentsOf: lineData)
    }

    /// Reads events.jsonl back. A damaged line (a crash mid-write) is
    /// skipped rather than losing the whole recording.
    static func decodeEvents(fromJSONLines jsonLinesData: Data) -> [RecordedTaskEvent] {
        let jsonDecoder = makeJSONDecoder()
        return jsonLinesData
            .split(separator: 0x0A)
            .compactMap { lineData in try? jsonDecoder.decode(RecordedTaskEvent.self, from: Data(lineData)) }
    }

    static func writeTask(_ recordedTask: RecordedTask, toTaskFolder taskFolderURL: URL) throws {
        let taskData = try makeJSONEncoder(prettyPrinted: true).encode(recordedTask)
        try taskData.write(to: taskFolderURL.appendingPathComponent(taskFileName), options: .atomic)
        // Skills v2: the same skill in plain words beside it. Not needed
        // to replay, so a failure here isn't one.
        let skillMarkdown = SkillMarkdownWriter.markdown(for: recordedTask)
        try? Data(skillMarkdown.utf8).write(to: taskFolderURL.appendingPathComponent(SkillMarkdownWriter.fileName), options: .atomic)
    }

    static let runLogFileName = "runs.jsonl"

    /// Adds one line to the skill's runs.jsonl (which steps were hard to
    /// find, how they finished). Stays on the Mac.
    static func appendRunLogEntry(_ runLogEntry: SkillRunLogEntry, toTaskFolder taskFolderURL: URL) {
        guard let encodedEntry = try? makeJSONEncoder(prettyPrinted: false).encode(runLogEntry) else { return }
        var lineData = encodedEntry
        lineData.append(0x0A)
        let runLogURL = taskFolderURL.appendingPathComponent(runLogFileName)
        if let fileHandle = try? FileHandle(forWritingTo: runLogURL) {
            defer { try? fileHandle.close() }
            _ = try? fileHandle.seekToEnd()
            try? fileHandle.write(contentsOf: lineData)
        } else {
            try? lineData.write(to: runLogURL, options: .atomic)
        }
    }

    static func readTask(fromTaskFolder taskFolderURL: URL) throws -> RecordedTask {
        let taskData = try Data(contentsOf: taskFolderURL.appendingPathComponent(taskFileName))
        return try makeJSONDecoder().decode(RecordedTask.self, from: taskData)
    }

    static func writePicture(_ jpegData: Data, named pictureFileName: String, toTaskFolder taskFolderURL: URL) throws {
        let pictureFileURL = taskFolderURL
            .appendingPathComponent(picturesFolderName, isDirectory: true)
            .appendingPathComponent(pictureFileName)
        try jpegData.write(to: pictureFileURL, options: .atomic)
    }

    static func deleteTaskFolder(_ taskFolderURL: URL) {
        // Only ever delete inside Clicky's own Tasks folder.
        guard taskFolderURL.standardizedFileURL.path.hasPrefix(tasksFolderURL.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: taskFolderURL)
    }

    /// "step-03-click.jpg"
    static func pictureFileName(eventNumber: Int, pictureKind: String) -> String {
        String(format: "step-%02d-%@.jpg", eventNumber, pictureKind)
    }
}
