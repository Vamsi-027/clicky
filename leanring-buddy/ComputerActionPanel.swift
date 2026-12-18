//
//  ComputerActionPanel.swift
//  leanring-buddy
//
//  "Do it for me": the small pill at the top of the screen while Clicky is
//  using an app. It says what Clicky is doing, has Stop (Escape works too),
//  and when an action can't be undone (send, buy, delete…) it asks first
//  with "Do it" / "Don't". The panel never takes focus, so pressing its
//  buttons leaves the user's app as it was.
//

import AppKit
import Combine
import SwiftUI

enum ComputerActionPanelPhase: Equatable {
    case hidden
    case working
    case waitingForConfirmation
    case waitingForAnswer
}

@MainActor
final class ComputerActionPanelState: ObservableObject {
    @Published var phase: ComputerActionPanelPhase = .hidden
    @Published var goalText: String = ""
    @Published var statusText: String = ""
    @Published var stepCount: Int = 0
    /// "Slow down" in the Fast pace, "Speed up" in the Watch pace
    /// (ComputerActionSpeed.swift). The choice is kept for later runs.
    @Published var paceButtonTitle: String = ComputerActionPace.defaultPace.switchButtonTitle

    var onStopPressed: (() -> Void)?
    var onPaceButtonPressed: (() -> Void)?
    var onConfirmPressed: (() -> Void)?
    var onDeclinePressed: (() -> Void)?
}

private final class ComputerActionNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ComputerActionPanelManager {
    let panelState = ComputerActionPanelState()

    private var actionPanel: NSPanel?
    private let distanceFromTopOfVisibleScreen: CGFloat = 12

    func show(goalText: String) {
        panelState.goalText = goalText
        panelState.statusText = "Looking at the screen"
        panelState.stepCount = 0
        panelState.phase = .working
        createPanelIfNeeded()
        bringPanelForward()
    }

    func updateStatus(_ statusText: String, stepCount: Int? = nil) {
        guard panelState.phase != .hidden else { return }
        panelState.phase = .working
        panelState.statusText = statusText
        if let stepCount { panelState.stepCount = stepCount }
        bringPanelForward()
    }

    func askForConfirmation(_ confirmationText: String) {
        panelState.phase = .waitingForConfirmation
        panelState.statusText = confirmationText
        bringPanelForward()
    }

    func waitForAnswer(_ questionText: String) {
        panelState.phase = .waitingForAnswer
        panelState.statusText = questionText
        bringPanelForward()
    }

    func hide() {
        panelState.phase = .hidden
        actionPanel?.orderOut(nil)
    }

    /// While Clicky posts a real mouse click, clicks must go through the
    /// pill to the app below (an address bar is often right under it).
    func setLettingClicksThrough(_ isLettingClicksThrough: Bool) {
        actionPanel?.ignoresMouseEvents = isLettingClicksThrough
    }

    private func createPanelIfNeeded() {
        if actionPanel != nil { return }
        let initialFrame = NSRect(x: 0, y: 0, width: 420, height: 56)
        let nonActivatingPanel = ComputerActionNonActivatingPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        nonActivatingPanel.level = .screenSaver
        nonActivatingPanel.isOpaque = false
        nonActivatingPanel.backgroundColor = .clear
        nonActivatingPanel.hasShadow = true
        nonActivatingPanel.appearance = NSAppearance(named: .aqua)
        nonActivatingPanel.hidesOnDeactivate = false
        nonActivatingPanel.becomesKeyOnlyIfNeeded = true
        nonActivatingPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        nonActivatingPanel.isExcludedFromWindowsMenu = true

        let hostingView = NSHostingView(rootView: ComputerActionPanelView(panelState: panelState))
        hostingView.frame = initialFrame
        nonActivatingPanel.contentView = hostingView
        actionPanel = nonActivatingPanel
    }

    private func bringPanelForward() {
        resizeAndPositionPanel()
        actionPanel?.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            self?.resizeAndPositionPanel()
        }
    }

    /// Top center of the screen under the mouse, like the teaching pill.
    private func resizeAndPositionPanel() {
        guard let actionPanel, let hostingView = actionPanel.contentView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let mouseLocation = NSEvent.mouseLocation
        guard let screenUnderMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main else { return }
        let visibleScreenFrame = screenUnderMouse.visibleFrame
        let panelWidth = min(fittingSize.width, visibleScreenFrame.width - 40)
        let panelHeight = min(fittingSize.height, visibleScreenFrame.height - 40)
        actionPanel.setFrame(
            NSRect(
                x: visibleScreenFrame.midX - panelWidth / 2,
                y: visibleScreenFrame.maxY - distanceFromTopOfVisibleScreen - panelHeight,
                width: panelWidth,
                height: panelHeight
            ),
            display: true
        )
        DispatchQueue.main.async {
            actionPanel.invalidateShadow()
        }
    }
}

// MARK: - View

/// The driving pill, in Clicky's own look: the eyed triangle on the left
/// (looking up at the screen while it works, back at you when it asks),
/// a hand-lettered title, what it is doing right now with the pen loop
/// beside it, and Stop with its Escape key. Asking first turns the title
/// into the question and the buttons into Don't / Do it.
struct ComputerActionPanelView: View {
    @ObservedObject var panelState: ComputerActionPanelState

    private var isWorking: Bool {
        panelState.phase == .working
    }

    var body: some View {
        if panelState.phase == .hidden {
            Color.clear.frame(width: 1, height: 1)
        } else {
            HStack(spacing: 12) {
                ClickyMascotFace(markSize: 26, isLookingUp: isWorking)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(titleText)
                            .font(ClickyFonts.display(size: 15))
                            .foregroundColor(ClickyPanelStyle.primaryText)
                            .lineLimit(1)
                        if isWorking && panelState.stepCount > 0 {
                            Text("step \(panelState.stepCount)")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundColor(ClickyPanelStyle.tertiaryText)
                        }
                    }

                    HStack(alignment: .center, spacing: 6) {
                        if isWorking {
                            ClickyPenLoopLoader(loaderDiameter: 12)
                        }
                        Text(panelState.statusText)
                            .font(.system(size: 12))
                            // A question for the user reads darker than a
                            // running commentary.
                            .foregroundColor(isWorking ? ClickyPanelStyle.secondaryText : ClickyPanelStyle.primaryText)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // The whole goal can be long; hovering the words shows it.
                .help(panelState.goalText)

                Spacer(minLength: 12)

                switch panelState.phase {
                case .waitingForConfirmation:
                    ClickyQuietButton(title: "Don't") {
                        panelState.onDeclinePressed?()
                    }
                    ClickyFilledButton(title: "Do it") {
                        panelState.onConfirmPressed?()
                    }
                default:
                    HStack(spacing: 6) {
                        if isWorking {
                            ClickyQuietButton(title: panelState.paceButtonTitle) {
                                panelState.onPaceButtonPressed?()
                            }
                            .help("Slow down waits after each step and flies the cursor slowly so you can follow. Speed up goes on as soon as the screen settles")
                        }
                        ShortcutKeycap(keyText: "esc")
                            .accessibilityHidden(true)
                        ClickyQuietButton(title: "Stop") {
                            panelState.onStopPressed?()
                        }
                        .help("Escape stops too")
                    }
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 11)
            .frame(width: 460)
            .clickyLightSurface()
        }
    }

    private var titleText: String {
        switch panelState.phase {
        case .waitingForConfirmation:
            return "Okay to go ahead?"
        case .waitingForAnswer:
            return "Quick question"
        default:
            return "Clicky is on it"
        }
    }
}
