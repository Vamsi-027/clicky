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

    var onStopPressed: (() -> Void)?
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

struct ComputerActionPanelView: View {
    @ObservedObject var panelState: ComputerActionPanelState

    var body: some View {
        if panelState.phase == .hidden {
            Color.clear.frame(width: 1, height: 1)
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(titleText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(panelState.statusText)
                        .font(.system(size: 11))
                        .foregroundColor(ClickyPanelStyle.secondaryText)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }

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
                    ClickyQuietButton(title: "Stop") {
                        panelState.onStopPressed?()
                    }
                    .help("Escape stops too")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: 440)
            .clickyLightSurface()
        }
    }

    private var titleText: String {
        switch panelState.phase {
        case .waitingForConfirmation:
            return "Should I go ahead?"
        case .waitingForAnswer:
            return "Clicky has a question"
        default:
            let stepText = panelState.stepCount > 0 ? ", step \(panelState.stepCount)" : ""
            return "Clicky is on it\(stepText)"
        }
    }
}
