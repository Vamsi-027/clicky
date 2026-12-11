//
//  ClickAlongWalkthrough.swift
//  leanring-buddy
//
//  Click-along walkthroughs (Show me once, part 1): for a "how do I…"
//  question that takes several clicks, the model guides one step at a
//  time. Each reply says the step, rings the control with target(...),
//  and Clicky waits for the user's click. After the click it checks that
//  the right control was clicked, waits a moment for menus and dialogs to
//  open, takes a fresh look at the screen and asks the model for the next
//  step, until the model says done(...).
//
//  A wrong click doesn't end the guide (HeyClicky ends it there): the
//  model is told what was clicked instead and guides the user back.
//
//  A click is a hit when it lands inside the target (with some slack), or
//  on the control the target is centered on, read through Accessibility at
//  the click (so a ring drawn slightly off the button still counts).
//
//  Clicks are watched with a listen-only global monitor: Clicky never
//  blocks or delays the click itself. The pure rules (hit test, prompts,
//  voice commands) are unit tested in
//  leanring-buddyTests/ClickAlongWalkthroughTests.swift.
//

import AppKit
import Foundation

// MARK: - Values

/// The control a walkthrough step asks the user to click.
nonisolated struct WalkthroughClickTarget: Equatable, Sendable {
    /// The ring's box (snapped onto the real control when one was found),
    /// in AppKit global coordinates (bottom-left origin of the main display).
    let rectInAppKitCoordinates: CGRect
    let label: String?
    let displayFrame: CGRect
    /// Replaying a saved task: a menu item the user chose by pressing on
    /// the menu's opener and letting go over the item. Letting go of the
    /// mouse inside the target counts as clicking it.
    var countsMouseUpInsideAsClick: Bool = false
    /// Replaying a drag and drop: pressing doesn't finish the step; letting
    /// go of the mouse away from where it was pressed does, wherever that
    /// is (a wheel of choices appears in a different place each time).
    var countsOnlyMouseUpAfterDrag: Bool = false
}

/// How one walkthrough reply ends.
nonisolated enum WalkthroughStepEnding: Equatable, Sendable {
    /// target(...): wait for a click on this control.
    case waitForClick(WalkthroughClickTarget)
    /// waitForUser(...): the user does something by hand (typing, dragging)
    /// and says "next" or presses Return when done.
    case waitForUser(hint: String?)
    /// done(...): the task is finished.
    case finished
}

/// The control under the user's click, as the app reports it through
/// Accessibility.
nonisolated struct WalkthroughClickedControl: Equatable, Sendable {
    let role: String
    let nameText: String
    let frameInAppKitCoordinates: CGRect

    /// Like `button "Save"` or `menu item "New Branch…"`, for the model.
    var descriptionForModel: String {
        let readableRole = Self.readableRoleNames[role]
            ?? role.replacingOccurrences(of: "AX", with: "").lowercased()
        let trimmedName = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return readableRole }
        return "\(readableRole) \"\(trimmedName.prefix(60))\""
    }

    private static let readableRoleNames: [String: String] = [
        "AXButton": "button",
        "AXMenuItem": "menu item",
        "AXMenuBarItem": "menu bar item",
        "AXMenuButton": "menu button",
        "AXPopUpButton": "pop-up button",
        "AXLink": "link",
        "AXCheckBox": "checkbox",
        "AXRadioButton": "radio button",
        "AXTab": "tab",
        "AXTextField": "text field",
        "AXTextArea": "text area",
        "AXComboBox": "combo box",
        "AXSearchField": "search field",
        "AXCell": "cell",
        "AXRow": "row",
        "AXImage": "image",
        "AXToolbarButton": "toolbar button",
        "AXDockItem": "dock item",
        "AXSwitch": "switch",
        "AXToggle": "toggle"
    ]
}

/// What happened since the model's last step.
nonisolated enum WalkthroughEvent: Equatable, Sendable {
    /// The user clicked the target.
    case clickedTarget(targetLabel: String?, clickedControlDescription: String?)
    /// The user clicked something else.
    case clickedElsewhere(targetLabel: String?, clickedControlDescription: String?)
    /// After a hand step: the user pressed Return or said "next".
    case userContinued(manualStepHint: String?)
    /// The user said something during the walkthrough ("i can't find it").
    case userSaid(spokenWords: String)
}

// MARK: - Hit Test

nonisolated enum WalkthroughClickHitTest {

    /// A click this close outside the target still counts: the ring is
    /// drawn around the control, and people click near edges.
    static let slackInPoints: CGFloat = 12

    /// A clicked control much bigger than the target is a container (a
    /// whole row, toolbar or page), not the control the target was on.
    static let largestControlToTargetAreaRatio: CGFloat = 4

    /// True when the click landed on the target: inside its box (with
    /// slack), or on the control whose frame holds the target's center and
    /// is about its size (the ring was a little off the real button).
    static func isHit(
        clickPointInAppKitCoordinates clickPoint: CGPoint,
        targetRectInAppKitCoordinates targetRect: CGRect,
        clickedControlFrameInAppKitCoordinates clickedControlFrame: CGRect?
    ) -> Bool {
        if targetRect.insetBy(dx: -slackInPoints, dy: -slackInPoints).contains(clickPoint) {
            return true
        }
        guard let clickedControlFrame,
              clickedControlFrame.width > 0, clickedControlFrame.height > 0 else {
            return false
        }
        let targetCenter = CGPoint(x: targetRect.midX, y: targetRect.midY)
        guard clickedControlFrame.contains(targetCenter) else { return false }
        let targetArea = max(400, targetRect.width * targetRect.height)
        let clickedControlArea = clickedControlFrame.width * clickedControlFrame.height
        return clickedControlArea <= targetArea * largestControlToTargetAreaRatio
    }
}

// MARK: - Prompts

nonisolated enum WalkthroughPrompt {

    /// Added to the system prompt for every step after the first.
    static let systemPromptNote = """


    walkthrough in progress:
    you are guiding the user through a task one step at a time, and this message tells you what happened since your last step. look at the fresh screenshot and reply with only the next step as a drawing block: one or two short say lines, then target(...) around the one control to click next. if the next step is typing or something else done by hand, say what to do and end with waitForUser("what to do"). if the task is finished, reply with done("a short closing line") and nothing to click. if the user clicked something else, look at where they are now and guide them back in one step, without scolding. never describe more than one click per reply.
    """

    /// The message sent for the next step: the goal, the steps done so
    /// far, and what just happened.
    static func questionForModel(
        goal: String,
        completedStepDescriptions: [String],
        latestEvent: WalkthroughEvent,
        nextStepNumber: Int
    ) -> String {
        var lines: [String] = []
        lines.append("(walkthrough, step \(nextStepNumber)) the user's goal: \"\(goal)\"")
        if !completedStepDescriptions.isEmpty {
            lines.append("steps so far:")
            for (stepIndex, completedStepDescription) in completedStepDescriptions.enumerated() {
                lines.append("\(stepIndex + 1). \(completedStepDescription)")
            }
        }
        lines.append("what just happened: \(eventDescription(latestEvent))")
        lines.append("give the next step.")
        return lines.joined(separator: "\n")
    }

    /// One line for "what just happened", also kept as the step's record.
    static func eventDescription(_ walkthroughEvent: WalkthroughEvent) -> String {
        switch walkthroughEvent {
        case .clickedTarget(let targetLabel, let clickedControlDescription):
            let targetName = targetLabel.map { "\"\($0)\"" } ?? "the target"
            if let clickedControlDescription {
                return "clicked \(targetName) (\(clickedControlDescription))"
            }
            return "clicked \(targetName)"
        case .clickedElsewhere(let targetLabel, let clickedControlDescription):
            let targetName = targetLabel.map { "\"\($0)\"" } ?? "the target"
            let clickedName = clickedControlDescription ?? "something else on screen"
            return "was asked to click \(targetName) but clicked \(clickedName) instead"
        case .userContinued(let manualStepHint):
            if let manualStepHint, !manualStepHint.isEmpty {
                return "said they finished: \(manualStepHint)"
            }
            return "said they're ready for the next step"
        case .userSaid(let spokenWords):
            return "said: \"\(spokenWords)\""
        }
    }

    /// One history entry for the whole walkthrough, so a later question
    /// ("why did we do step three?") has the context.
    static func historySummary(completedStepDescriptions: [String], endReason: String) -> String {
        guard !completedStepDescriptions.isEmpty else {
            return "(walked the user through it on screen; \(endReason))"
        }
        return "(walked the user through it on screen: "
            + completedStepDescriptions.joined(separator: "; ")
            + "; \(endReason))"
    }
}

// MARK: - Voice Commands

nonisolated enum WalkthroughVoiceCommand: Equatable {
    /// "stop", "cancel", "never mind": ends the walkthrough.
    case stop
    /// "next", "done", "ok": go on to the next step.
    case continueToNextStep
    /// Anything else goes to the model as what the user said.
    case other

    private static let stopPhrases: Set<String> = [
        "stop", "cancel", "quit", "exit", "end", "never mind", "nevermind",
        "stop it", "stop the walkthrough", "cancel that", "that's enough",
        "thats enough", "forget it", "i'm good", "im good"
    ]

    private static let continuePhrases: Set<String> = [
        "next", "done", "ok", "okay", "ready", "continue", "go on", "go ahead",
        "did it", "i did it", "finished", "got it", "what's next", "whats next",
        "next step", "i'm done", "im done", "all done", "yes", "yep", "yeah",
        "ok next", "okay next", "done next", "ok done", "okay done", "i'm ready", "im ready"
    ]

    static func classify(_ transcript: String) -> WalkthroughVoiceCommand {
        let normalizedTranscript = transcript
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "' ")).inverted)
            .joined()
            .split(separator: " ")
            .joined(separator: " ")
        if stopPhrases.contains(normalizedTranscript) {
            return .stop
        }
        if continuePhrases.contains(normalizedTranscript) {
            return .continueToNextStep
        }
        return .other
    }
}

// MARK: - Walkthrough

/// One walkthrough in progress: what the user is trying to do, the steps
/// so far, and the click and key watching between steps.
@MainActor
final class ClickAlongWalkthrough {

    /// A walkthrough ends after this many steps.
    static let maximumStepCount = 25
    /// After this long with no click, Clicky says it is still waiting (once).
    static let waitBeforeNudgeInSeconds: TimeInterval = 90
    /// After a click, menus and dialogs get this long to open before the
    /// next screenshot.
    static let waitAfterClickBeforeLookingInSeconds: TimeInterval = 0.4

    enum WaitingState: Equatable {
        /// A step is being prepared or spoken; clicks are not checked.
        case busy
        case waitingForClick(WalkthroughClickTarget)
        case waitingForUser(hint: String?)
    }

    let goal: String
    let startDate = Date()
    private(set) var completedStepDescriptions: [String] = []
    /// Steps the model has given so far (the first reply is step 1).
    private(set) var shownStepCount = 0
    private(set) var waitingState: WaitingState = .busy

    /// The user clicked while a target was up. Called after the click was
    /// checked and menus had a moment to open.
    var onClickChecked: ((WalkthroughEvent) -> Void)?
    /// The user pressed Return after a hand step.
    var onUserPressedReturn: ((_ manualStepHint: String?) -> Void)?
    /// The user pressed Escape.
    var onEscapePressed: (() -> Void)?
    /// Nothing happened for `waitBeforeNudgeInSeconds`.
    var onWaitedLong: ((WaitingState) -> Void)?
    /// Clicks are ignored while this is true (push-to-talk held).
    var shouldIgnoreClicks: () -> Bool = { false }
    /// Where the last checked click landed, AppKit global coordinates.
    /// Replay uses it to find a menu item relative to the right-click that
    /// opened the menu.
    private(set) var lastClickPointInAppKitCoordinates: CGPoint?
    /// Replaying a saved task: a hand step that is finished by a key press
    /// (the recorded shortcut, Tab, Escape…). Set per step by
    /// `startWaiting(for:finishingKeyPress:)`; returns true for the key.
    private var finishingKeyPressMatcher: ((_ keyCode: UInt16, _ modifierFlags: NSEvent.ModifierFlags, _ charactersIgnoringModifiers: String?) -> Bool)?
    /// A hand step that finishes by scrolling this way ("down"), then pausing.
    private var finishingScrollDirection: String?
    private var scrolledDistanceTowardFinishingDirection: Double = 0
    private var scrollPauseTask: Task<Void, Never>?
    /// Scrolling this far the right way, then stopping, finishes the step.
    private static let scrollDistanceThatFinishesStepInPoints: Double = 60
    private static let scrollPauseThatFinishesStepInSeconds: Double = 0.7

    private var eventMonitors: [Any] = []
    private var nudgeTask: Task<Void, Never>?
    private var clickCheckTask: Task<Void, Never>?

    init(goal: String) {
        self.goal = goal
    }

    /// Starts waiting for the user after a step was given.
    /// `finishingKeyPress` (replay only): a key press that also finishes a
    /// hand step, checked before Escape and Return.
    func startWaiting(
        for stepEnding: WalkthroughStepEnding,
        finishingKeyPress: ((_ keyCode: UInt16, _ modifierFlags: NSEvent.ModifierFlags, _ charactersIgnoringModifiers: String?) -> Bool)? = nil,
        finishingScrollDirection: String? = nil
    ) {
        finishingKeyPressMatcher = finishingKeyPress
        self.finishingScrollDirection = finishingScrollDirection
        scrolledDistanceTowardFinishingDirection = 0
        scrollPauseTask?.cancel()
        switch stepEnding {
        case .waitForClick(let walkthroughClickTarget):
            waitingState = .waitingForClick(walkthroughClickTarget)
        case .waitForUser(let hint):
            waitingState = .waitingForUser(hint: hint)
        case .finished:
            waitingState = .busy
            return
        }
        shownStepCount += 1
        startWatchingClicksAndKeysIfNeeded()
        scheduleNudge()
        print("🧭 Walkthrough: step \(shownStepCount), \(Self.logDescription(of: waitingState))")
    }

    /// A new step is being prepared (after a click, "next", or the user
    /// speaking): stop checking clicks until it arrives.
    func markBusy() {
        waitingState = .busy
        nudgeTask?.cancel()
        clickCheckTask?.cancel()
    }

    func recordCompletedStep(_ walkthroughEvent: WalkthroughEvent) {
        completedStepDescriptions.append(WalkthroughPrompt.eventDescription(walkthroughEvent))
    }

    /// Stops watching for good.
    func stop() {
        markBusy()
        for eventMonitor in eventMonitors {
            NSEvent.removeMonitor(eventMonitor)
        }
        eventMonitors.removeAll()
    }

    // MARK: Watching

    private func startWatchingClicksAndKeysIfNeeded() {
        guard eventMonitors.isEmpty else { return }

        // Listen-only: the click goes to the app as usual. Global monitors
        // don't see clicks on Clicky's own windows (the strip, the panel).
        if let mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            let clickPointInAppKitCoordinates = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                self?.lastMouseDownPointInAppKitCoordinates = clickPointInAppKitCoordinates
                if case .waitingForClick(let walkthroughClickTarget) = self?.waitingState,
                   walkthroughClickTarget.countsOnlyMouseUpAfterDrag {
                    return
                }
                self?.handleClick(at: clickPointInAppKitCoordinates)
            }
        }) {
            eventMonitors.append(mouseDownMonitor)
        }

        // Replay: a menu item chosen by letting go of the mouse over it.
        if let mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp], handler: { [weak self] _ in
            let releasePointInAppKitCoordinates = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                self?.handleMouseUp(at: releasePointInAppKitCoordinates)
            }
        }) {
            eventMonitors.append(mouseUpMonitor)
        }

        if let scrollWheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] scrollEvent in
            let horizontalDeltaInPoints = Double(scrollEvent.hasPreciseScrollingDeltas ? scrollEvent.scrollingDeltaX : scrollEvent.scrollingDeltaX * 10)
            let verticalDeltaInPoints = Double(scrollEvent.hasPreciseScrollingDeltas ? scrollEvent.scrollingDeltaY : scrollEvent.scrollingDeltaY * 10)
            MainActor.assumeIsolated {
                self?.handleScroll(horizontalDeltaInPoints: horizontalDeltaInPoints, verticalDeltaInPoints: verticalDeltaInPoints)
            }
        }) {
            eventMonitors.append(scrollWheelMonitor)
        }

        if let keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] keyDownEvent in
            let pressedKeyCode = keyDownEvent.keyCode
            let pressedModifierFlags = keyDownEvent.modifierFlags
            let pressedCharactersIgnoringModifiers = keyDownEvent.charactersIgnoringModifiers
            MainActor.assumeIsolated {
                self?.handleKeyDown(
                    keyCode: pressedKeyCode,
                    modifierFlags: pressedModifierFlags,
                    charactersIgnoringModifiers: pressedCharactersIgnoringModifiers
                )
            }
        }) {
            eventMonitors.append(keyDownMonitor)
        }
    }

    private static let escapeKeyCode: UInt16 = 53
    private static let returnKeyCode: UInt16 = 36
    private static let keypadEnterKeyCode: UInt16 = 76

    /// A scroll step: count scrolling the recorded way (content deltas,
    /// see TaskRecordingScrollRules), and finish once it pauses.
    private func handleScroll(horizontalDeltaInPoints: Double, verticalDeltaInPoints: Double) {
        guard case .waitingForUser(let manualStepHint) = waitingState,
              let finishingScrollDirection else { return }
        let distanceTowardDirection: Double
        switch finishingScrollDirection {
        case "up": distanceTowardDirection = verticalDeltaInPoints
        case "left": distanceTowardDirection = horizontalDeltaInPoints
        case "right": distanceTowardDirection = -horizontalDeltaInPoints
        default: distanceTowardDirection = -verticalDeltaInPoints
        }
        guard distanceTowardDirection > 0 else { return }
        scrolledDistanceTowardFinishingDirection += distanceTowardDirection
        guard scrolledDistanceTowardFinishingDirection >= Self.scrollDistanceThatFinishesStepInPoints else { return }
        scrollPauseTask?.cancel()
        scrollPauseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.scrollPauseThatFinishesStepInSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self,
                  case .waitingForUser = self.waitingState else { return }
            self.markBusy()
            print("🧭 Walkthrough: scrolled \(finishingScrollDirection), going on to the next step")
            self.onUserPressedReturn?(manualStepHint)
        }
    }

    private func handleKeyDown(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags, charactersIgnoringModifiers: String?) {
        if case .waitingForUser(let manualStepHint) = waitingState,
           let finishingKeyPressMatcher,
           finishingKeyPressMatcher(keyCode, modifierFlags, charactersIgnoringModifiers) {
            markBusy()
            print("🧭 Walkthrough: the step's key was pressed, going on to the next step")
            // Let the app react to the key (a window opening) first.
            clickCheckTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.waitAfterClickBeforeLookingInSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.onUserPressedReturn?(manualStepHint)
            }
            return
        }
        if keyCode == Self.escapeKeyCode {
            onEscapePressed?()
            return
        }
        guard keyCode == Self.returnKeyCode || keyCode == Self.keypadEnterKeyCode,
              case .waitingForUser(let manualStepHint) = waitingState else { return }
        markBusy()
        print("🧭 Walkthrough: Return pressed, going on to the next step")
        onUserPressedReturn?(manualStepHint)
    }

    /// Where the mouse last went down, to tell a drag from a click.
    private var lastMouseDownPointInAppKitCoordinates: CGPoint?

    /// How far (points) the mouse must move between press and release for
    /// a drag step to count.
    private static let shortestDragInPoints: CGFloat = 6

    private func handleMouseUp(at releasePointInAppKitCoordinates: CGPoint) {
        if case .waitingForClick(let walkthroughClickTarget) = waitingState,
           walkthroughClickTarget.countsOnlyMouseUpAfterDrag {
            guard let mouseDownPoint = lastMouseDownPointInAppKitCoordinates,
                  hypot(releasePointInAppKitCoordinates.x - mouseDownPoint.x,
                        releasePointInAppKitCoordinates.y - mouseDownPoint.y) > Self.shortestDragInPoints else { return }
            print("🧭 Walkthrough: a drag was let go, counted as the step")
            handleClick(at: releasePointInAppKitCoordinates, countsAsHitWherever: true)
            return
        }
        guard case .waitingForClick(let walkthroughClickTarget) = waitingState,
              walkthroughClickTarget.countsMouseUpInsideAsClick,
              walkthroughClickTarget.rectInAppKitCoordinates
                .insetBy(dx: -WalkthroughClickHitTest.slackInPoints, dy: -WalkthroughClickHitTest.slackInPoints)
                .contains(releasePointInAppKitCoordinates) else { return }
        print("🧭 Walkthrough: mouse let go over the target, counted as a click")
        handleClick(at: releasePointInAppKitCoordinates)
    }

    private func handleClick(at clickPointInAppKitCoordinates: CGPoint, countsAsHitWherever: Bool = false) {
        guard case .waitingForClick(let walkthroughClickTarget) = waitingState,
              !shouldIgnoreClicks() else { return }
        markBusy()
        lastClickPointInAppKitCoordinates = clickPointInAppKitCoordinates

        clickCheckTask = Task { [weak self] in
            let clickCheckStartDate = Date()
            let clickedControl = await Self.readClickedControl(atAppKitPoint: clickPointInAppKitCoordinates)
            let isHit = countsAsHitWherever || WalkthroughClickHitTest.isHit(
                clickPointInAppKitCoordinates: clickPointInAppKitCoordinates,
                targetRectInAppKitCoordinates: walkthroughClickTarget.rectInAppKitCoordinates,
                clickedControlFrameInAppKitCoordinates: clickedControl?.frameInAppKitCoordinates
            )
            let clickedControlDescription = clickedControl?.descriptionForModel
            print("🧭 Walkthrough: click on \(clickedControlDescription ?? "unknown control") was a \(isHit ? "hit" : "miss") for \"\(walkthroughClickTarget.label ?? "target")\" (\(Int(Date().timeIntervalSince(clickCheckStartDate) * 1000)) ms)")

            // Let a menu, popover or dialog open before the next look.
            let remainingWaitInSeconds = Self.waitAfterClickBeforeLookingInSeconds - Date().timeIntervalSince(clickCheckStartDate)
            if remainingWaitInSeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingWaitInSeconds * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }

            let walkthroughEvent: WalkthroughEvent = isHit
                ? .clickedTarget(targetLabel: walkthroughClickTarget.label, clickedControlDescription: clickedControlDescription)
                : .clickedElsewhere(targetLabel: walkthroughClickTarget.label, clickedControlDescription: clickedControlDescription)
            self.onClickChecked?(walkthroughEvent)
        }
    }

    /// Reads the control under the click through Accessibility, off the
    /// main thread (it asks another app), converting between AppKit and
    /// Core Graphics coordinates.
    private static func readClickedControl(atAppKitPoint clickPointInAppKitCoordinates: CGPoint) async -> WalkthroughClickedControl? {
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        let clickPointInCoreGraphicsCoordinates = CGPoint(
            x: clickPointInAppKitCoordinates.x,
            y: mainDisplayHeight - clickPointInAppKitCoordinates.y
        )
        let pointableControl = await Task.detached(priority: .userInitiated) {
            PrecisePointingSnapper.pointableControl(atCoreGraphicsPoint: clickPointInCoreGraphicsCoordinates)
        }.value
        guard let pointableControl else { return nil }

        let controlFrameInCoreGraphicsCoordinates = pointableControl.frameInCoreGraphicsCoordinates
        return WalkthroughClickedControl(
            role: pointableControl.role,
            nameText: pointableControl.nameText,
            frameInAppKitCoordinates: CGRect(
                x: controlFrameInCoreGraphicsCoordinates.minX,
                y: mainDisplayHeight - controlFrameInCoreGraphicsCoordinates.maxY,
                width: controlFrameInCoreGraphicsCoordinates.width,
                height: controlFrameInCoreGraphicsCoordinates.height
            )
        )
    }

    private func scheduleNudge() {
        nudgeTask?.cancel()
        let waitingStateWhenScheduled = waitingState
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.waitBeforeNudgeInSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.waitingState == waitingStateWhenScheduled else { return }
            self.onWaitedLong?(waitingStateWhenScheduled)
        }
    }

    private static func logDescription(of waitingState: WaitingState) -> String {
        switch waitingState {
        case .busy:
            return "busy"
        case .waitingForClick(let walkthroughClickTarget):
            return "waiting for a click on \"\(walkthroughClickTarget.label ?? "target")\""
        case .waitingForUser(let hint):
            return "waiting for the user to \(hint ?? "do it by hand") (Return or \"next\")"
        }
    }
}
