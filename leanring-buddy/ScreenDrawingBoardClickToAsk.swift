//
//  ScreenDrawingBoardClickToAsk.swift
//  leanring-buddy
//
//  Click a picture on a whiteboard to ask about it (like HeyClicky's
//  "what's this?"). The overlay normally lets every click through to the
//  app underneath; while the pointer is over a fully drawn picture on a
//  board, the overlay takes clicks instead (pointing-hand cursor), so the
//  click asks Clicky and never lands in the user's app.
//

import AppKit

/// One picture on a board that can be clicked.
nonisolated struct ScreenDrawingBoardClickTarget: Equatable, Sendable {
    /// AppKit global coordinates.
    let frame: CGRect
    /// The words written under the picture ("f/2", "web server").
    let thingText: String
    /// The board's title, for context ("exposure = how much light gets in").
    let boardTitle: String?
}

/// The rules, kept apart from AppKit so they can be tested.
nonisolated enum ScreenDrawingBoardClickRules {

    /// The topmost (last drawn) target under the point, if any.
    static func target(at point: CGPoint, in targets: [ScreenDrawingBoardClickTarget]) -> ScreenDrawingBoardClickTarget? {
        targets.last { $0.frame.contains(point) }
    }

    /// The question asked for a clicked picture.
    static func question(for target: ScreenDrawingBoardClickTarget) -> String {
        let thingText = target.thingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let boardTitle = target.boardTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !boardTitle.isEmpty {
            return "what's the \(thingText) here, in \(boardTitle)? zoom into it and explain it"
        }
        return "what's the \(thingText) here? zoom into it and explain it"
    }
}

/// Watches the pointer while a board is up and turns a click on one of its
/// pictures into a question.
final class ScreenDrawingBoardClickWatcher {
    private let screenDrawingCanvas: ScreenDrawingCanvas
    private let overlayWindowManager: OverlayWindowManager
    /// Called with the clicked picture.
    private let onPictureClicked: (ScreenDrawingBoardClickTarget) -> Void
    /// Whether clicks are allowed right now (not while Clicky is listening,
    /// doing a task, or during setup).
    private let isClickToAskAllowed: () -> Bool

    private var pointerCheckTimer: Timer?
    private var localMouseDownMonitor: Any?
    private var targetUnderPointer: ScreenDrawingBoardClickTarget?

    init(
        screenDrawingCanvas: ScreenDrawingCanvas,
        overlayWindowManager: OverlayWindowManager,
        isClickToAskAllowed: @escaping () -> Bool,
        onPictureClicked: @escaping (ScreenDrawingBoardClickTarget) -> Void
    ) {
        self.screenDrawingCanvas = screenDrawingCanvas
        self.overlayWindowManager = overlayWindowManager
        self.isClickToAskAllowed = isClickToAskAllowed
        self.onPictureClicked = onPictureClicked
    }

    func start() {
        guard pointerCheckTimer == nil else { return }
        // 15 checks a second is enough to feel instant on hover and costs
        // nothing while no board is up (the target list is empty).
        pointerCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkPointer()
            }
        }
        // The overlay only receives a click while it accepts clicks, that is
        // while the pointer is over a picture.
        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] mouseDownEvent in
            let wasClickOnOverlay = mouseDownEvent.window is OverlayWindow
            let didHandleClick = MainActor.assumeIsolated { () -> Bool in
                guard let self, wasClickOnOverlay, let clickedTarget = self.targetUnderPointer else { return false }
                self.stopTakingClicks()
                print("👆 Board click: \"\(clickedTarget.thingText)\"")
                self.onPictureClicked(clickedTarget)
                return true
            }
            return didHandleClick ? nil : mouseDownEvent
        }
    }

    private func checkPointer() {
        let pointerLocation = NSEvent.mouseLocation
        let clickTargets = isClickToAskAllowed() ? screenDrawingCanvas.boardClickTargets(at: Date()) : []
        let hoveredTarget = ScreenDrawingBoardClickRules.target(at: pointerLocation, in: clickTargets)
        guard hoveredTarget != targetUnderPointer else {
            if hoveredTarget != nil {
                // Other apps can reset the cursor; keep the hand while over it.
                NSCursor.pointingHand.set()
            }
            return
        }
        targetUnderPointer = hoveredTarget
        if hoveredTarget != nil {
            overlayWindowManager.setTakesClicks(true)
            NSCursor.pointingHand.set()
        } else {
            stopTakingClicks()
        }
    }

    private func stopTakingClicks() {
        targetUnderPointer = nil
        overlayWindowManager.setTakesClicks(false)
        NSCursor.arrow.set()
    }
}
