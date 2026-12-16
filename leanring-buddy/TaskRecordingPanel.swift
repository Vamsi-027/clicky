//
//  TaskRecordingPanel.swift
//  leanring-buddy
//
//  The two small surfaces of "Watch me do this" (Show me once, PR 2):
//
//  - While recording, a pill at the top of the screen: a red recording dot,
//    how many steps so far, and Cancel / Done. Saying "done" works too.
//  - After recording, a review card at the bottom of the screen: the task
//    name (editable), the steps as Clicky will guide them, a remove button
//    on each step, and Discard / Save. While the model tidies the steps
//    the card shows the automatic steps and says so.
//
//  Same light style as the menu bar panel and the strip of sent images.
//

import AppKit
import Combine
import SwiftUI

enum TaskRecordingPanelPhase: Equatable {
    case hidden
    case recording
    case reviewing
}

@MainActor
final class TaskRecordingPanelState: ObservableObject {
    @Published var phase: TaskRecordingPanelPhase = .hidden
    @Published var recordedEventCount: Int = 0
    /// While recording: the last thing Clicky heard and saved as a note,
    /// shown in the pill for a few seconds (Clicky can't answer out loud
    /// while it listens, or it would hear itself).
    @Published var lastHeardNoteText: String?
    /// True once the microphone is listening for the whole recording.
    @Published var isListeningForNarration: Bool = false

    @Published var taskName: String = ""
    @Published var taskSummary: String?
    @Published var reviewSteps: [RecordedTaskStep] = []
    @Published var isCleaningUpSteps: Bool = false
    /// Shown in the action bar when the clean-up call failed.
    @Published var cleanUpProblemText: String?

    var onStopRecordingPressed: (() -> Void)?
    var onCancelRecordingPressed: (() -> Void)?
    var onSavePressed: (() -> Void)?
    var onDiscardPressed: (() -> Void)?

    func removeReviewStep(withIdentifier stepIdentifier: UUID) {
        reviewSteps.removeAll { $0.id == stepIdentifier }
    }
}

/// A panel that can take keyboard focus (for the name field) without
/// activating Clicky, so the app the user was working in stays in front.
private final class TaskRecordingKeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class TaskRecordingPanelManager {
    let panelState = TaskRecordingPanelState()

    private var recordingPanel: NSPanel?

    private let distanceFromTopOfVisibleScreen: CGFloat = 12
    private let distanceFromBottomOfVisibleScreen: CGFloat = 28

    func showRecordingPill() {
        panelState.phase = .recording
        panelState.recordedEventCount = 0
        panelState.lastHeardNoteText = nil
        panelState.isListeningForNarration = false
        createPanelIfNeeded()
        bringPanelForwardAtItsNewSize(makeKey: false)
    }

    func updateRecordedEventCount(_ recordedEventCount: Int) {
        panelState.recordedEventCount = recordedEventCount
    }

    private var hideHeardNoteTask: Task<Void, Never>?

    /// Shows "Noted: …" in the pill for a few seconds.
    func showHeardNote(_ noteText: String) {
        panelState.lastHeardNoteText = noteText
        hideHeardNoteTask?.cancel()
        hideHeardNoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.panelState.lastHeardNoteText = nil
        }
    }

    func setListeningForNarration(_ isListeningForNarration: Bool) {
        panelState.isListeningForNarration = isListeningForNarration
    }

    func showReviewCard(taskName: String, steps: [RecordedTaskStep]) {
        panelState.phase = .reviewing
        panelState.taskName = taskName
        panelState.taskSummary = nil
        panelState.reviewSteps = steps
        panelState.isCleaningUpSteps = true
        panelState.cleanUpProblemText = nil
        createPanelIfNeeded()
        bringPanelForwardAtItsNewSize(makeKey: true)
    }

    func showCleanedUpSteps(taskName: String, summary: String?, steps: [RecordedTaskStep]) {
        panelState.taskName = taskName
        panelState.taskSummary = summary
        panelState.reviewSteps = steps
        panelState.isCleaningUpSteps = false
        bringPanelForwardAtItsNewSize(makeKey: false)
    }

    func showCleanUpProblem(_ cleanUpProblemText: String) {
        panelState.isCleaningUpSteps = false
        panelState.cleanUpProblemText = cleanUpProblemText
    }

    func hidePanel() {
        panelState.phase = .hidden
        recordingPanel?.orderOut(nil)
    }

    // MARK: - Private

    private func createPanelIfNeeded() {
        if recordingPanel != nil { return }

        let initialFrame = NSRect(x: 0, y: 0, width: 300, height: 60)
        let taskRecordingPanel = TaskRecordingKeyablePanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Over full-screen apps too, like the strip of sent images.
        taskRecordingPanel.level = .screenSaver
        taskRecordingPanel.isOpaque = false
        taskRecordingPanel.backgroundColor = .clear
        taskRecordingPanel.hasShadow = true
        taskRecordingPanel.appearance = NSAppearance(named: .aqua)
        taskRecordingPanel.ignoresMouseEvents = false
        taskRecordingPanel.hidesOnDeactivate = false
        taskRecordingPanel.becomesKeyOnlyIfNeeded = true
        taskRecordingPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        taskRecordingPanel.isExcludedFromWindowsMenu = true

        let hostingView = NSHostingView(rootView: TaskRecordingPanelView(panelState: panelState))
        hostingView.frame = initialFrame
        taskRecordingPanel.contentView = hostingView
        recordingPanel = taskRecordingPanel
    }

    private func bringPanelForwardAtItsNewSize(makeKey: Bool) {
        resizeAndPositionPanel()
        if makeKey {
            recordingPanel?.makeKeyAndOrderFront(nil)
        } else {
            recordingPanel?.orderFrontRegardless()
        }
        // SwiftUI applies new content on the next run loop pass.
        DispatchQueue.main.async { [weak self] in
            self?.resizeAndPositionPanel()
        }
    }

    /// The pill sits at the top center of the screen under the mouse; the
    /// review card at the bottom center, where the strip of sent images goes.
    private func resizeAndPositionPanel() {
        guard let recordingPanel, let hostingView = recordingPanel.contentView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize

        let mouseLocation = NSEvent.mouseLocation
        guard let screenUnderMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main else { return }
        let visibleScreenFrame = screenUnderMouse.visibleFrame

        let panelWidth = min(fittingSize.width, visibleScreenFrame.width - 40)
        let panelHeight = min(fittingSize.height, visibleScreenFrame.height - 40)
        let panelOriginX = visibleScreenFrame.midX - panelWidth / 2
        let panelOriginY = panelState.phase == .recording
            ? visibleScreenFrame.maxY - distanceFromTopOfVisibleScreen - panelHeight
            : visibleScreenFrame.minY + distanceFromBottomOfVisibleScreen

        recordingPanel.setFrame(
            NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: panelHeight),
            display: true
        )
        DispatchQueue.main.async {
            recordingPanel.invalidateShadow()
        }
    }
}

// MARK: - Views

struct TaskRecordingPanelView: View {
    @ObservedObject var panelState: TaskRecordingPanelState

    var body: some View {
        switch panelState.phase {
        case .hidden:
            Color.clear.frame(width: 1, height: 1)
        case .recording:
            TaskRecordingPillView(panelState: panelState)
        case .reviewing:
            TaskRecordingReviewCardView(panelState: panelState)
        }
    }
}

/// The teaching pill, in Clicky's own look: the eyed triangle glances up
/// each time a step is recorded (once, no loop), a hand-lettered
/// "Clicky is watching" with a steady red dot and the step count, and the
/// last thing Clicky heard written in its own hand.
private struct TaskRecordingPillView: View {
    @ObservedObject var panelState: TaskRecordingPanelState

    @State private var isMascotGlancingUp = false
    @State private var mascotGlanceResetTask: Task<Void, Never>?

    private var stepCountText: String {
        switch panelState.recordedEventCount {
        case 0:
            return "no steps yet"
        case 1:
            return "1 step"
        default:
            return "\(panelState.recordedEventCount) steps"
        }
    }

    private var pillHintText: String {
        if panelState.isListeningForNarration {
            return "Talk me through it. Say \u{201C}done\u{201D} at the end"
        }
        return "Do the task, then say \u{201C}done\u{201D}"
    }

    var body: some View {
        HStack(spacing: 12) {
            ClickyMascotFace(markSize: 26, isLookingUp: isMascotGlancingUp)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Clicky is watching")
                        .font(ClickyFonts.display(size: 15))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                        .lineLimit(1)
                    HStack(alignment: .center, spacing: 5) {
                        // A steady red dot, like macOS's own recording
                        // indicator: the count changing is the sign of
                        // life, not a pulse.
                        Circle()
                            .fill(ClickyPanelStyle.errorText)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("Recording")
                        Text(stepCountText)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundColor(ClickyPanelStyle.tertiaryText)
                    }
                }

                if let lastHeardNoteText = panelState.lastHeardNoteText {
                    // Clicky can't say "got it" out loud while it listens
                    // (it would hear itself), so it writes it in its own hand.
                    Text("Noted: \u{201C}\(lastHeardNoteText)\u{201D}")
                        .font(ClickyFonts.spoken(size: 12))
                        .foregroundColor(ClickyPanelStyle.brandBlueForText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(pillHintText)
                        .font(.system(size: 12))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 12)

            ClickyQuietButton(title: "Cancel") {
                panelState.onCancelRecordingPressed?()
            }
            ClickyFilledButton(title: "Done") {
                panelState.onStopRecordingPressed?()
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 11)
        .frame(width: 440)
        .clickyLightSurface()
        .onChange(of: panelState.recordedEventCount) { previousCount, newCount in
            if newCount > previousCount {
                glanceUpOnceForNewStep()
            }
        }
    }

    /// Clicky looks up at the screen for a moment when it notes a step,
    /// then back. One glance per step, never a repeating animation.
    private func glanceUpOnceForNewStep() {
        isMascotGlancingUp = true
        mascotGlanceResetTask?.cancel()
        mascotGlanceResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            isMascotGlancingUp = false
        }
    }
}

private struct TaskRecordingReviewCardView: View {
    @ObservedObject var panelState: TaskRecordingPanelState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 9) {
                    // Looks up while it tidies the steps, back at you
                    // once they're ready to check.
                    ClickyMascotFace(markSize: 22, isLookingUp: panelState.isCleaningUpSteps)
                        .accessibilityHidden(true)
                    Text("Save this task")
                        .font(ClickyFonts.display(size: 17))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                }

                TextField("Task name", text: $panelState.taskName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(ClickyPanelStyle.fieldFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(ClickyPanelStyle.fieldEdge, lineWidth: 1)
                    )
                    .onSubmit {
                        panelState.onSavePressed?()
                    }

                if let taskSummary = panelState.taskSummary {
                    Text(taskSummary)
                        .font(.system(size: 12))
                        .foregroundColor(ClickyPanelStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Rectangle()
                .fill(ClickyPanelStyle.separator)
                .frame(height: 1)

            if panelState.reviewSteps.isEmpty {
                Text("No steps left. Discard, or record again.")
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(panelState.reviewSteps.enumerated()), id: \.element.id) { stepIndex, reviewStep in
                            TaskRecordingReviewStepRow(
                                stepNumber: stepIndex + 1,
                                reviewStep: reviewStep,
                                onRemovePressed: {
                                    panelState.removeReviewStep(withIdentifier: reviewStep.id)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                // A ScrollView has no natural height inside a panel sized to
                // fit, so give it one: about one row per step, capped.
                .frame(height: min(CGFloat(panelState.reviewSteps.count) * 46 + 12, 320))
            }

            ClickyStripActionBar {
                if panelState.isCleaningUpSteps {
                    ClickyPenLoopLoader(loaderDiameter: 16)
                    ClickyStripHintText(text: "Tidying up the steps…")
                } else if let cleanUpProblemText = panelState.cleanUpProblemText {
                    ClickyStripHintText(text: cleanUpProblemText)
                } else {
                    ClickyStripHintText(text: "Saved on this Mac only")
                }
                Spacer(minLength: 8)
                ClickyQuietButton(title: "Discard") {
                    panelState.onDiscardPressed?()
                }
                ClickyFilledButton(title: "Save", showsReturnKeyHint: true) {
                    panelState.onSavePressed?()
                }
                .disabled(panelState.reviewSteps.isEmpty || panelState.taskName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(width: 440)
        .clickyLightSurface()
    }
}

/// "3  Type the branch name
///     Changes each time: branch name"          (× on hover)
private struct TaskRecordingReviewStepRow: View {
    let stepNumber: Int
    let reviewStep: RecordedTaskStep
    let onRemovePressed: () -> Void

    @State private var isHovering = false

    private var detailLines: [String] {
        var lines: [String] = []
        // Skills v2: why the step is there, and how Clicky knows it worked.
        if let purpose = reviewStep.purpose, !purpose.isEmpty {
            lines.append("Why: " + purpose)
        }
        if let resultChecks = reviewStep.resultChecks, !resultChecks.isEmpty {
            lines.append("Done when: " + resultChecks.map(\.descriptionForPeople).joined(separator: ", "))
        }
        if reviewStep.changesEachTime {
            lines.append("Changes each time" + (reviewStep.inputName.map { ": \($0)" } ?? ""))
        }
        if let noteText = reviewStep.noteText, !noteText.isEmpty {
            lines.append("You said: \u{201C}\(noteText)\u{201D}")
        }
        return lines
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(stepNumber)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundColor(ClickyPanelStyle.tertiaryText)
                .frame(width: 16, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2) {
                Text(reviewStep.instruction)
                    .font(.system(size: 13))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(detailLines, id: \.self) { detailLine in
                    Text(detailLine)
                        .font(.system(size: 11))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 6)

            Button(action: onRemovePressed) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovering ? 1 : 0)
            .help("Remove this step")
            .pointerCursor(isEnabled: isHovering)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ClickyPanelStyle.rowCornerRadius, style: .continuous)
                .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
        )
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}
