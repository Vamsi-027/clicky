//
//  SentScreenImagesPreviewPanelManager.swift
//  leanring-buddy
//
//  Shows the user the images Clicky sends to the model with each question,
//  in a small strip at the bottom of the screen they're on, and lets them
//  remove images, send without the screen, or (in "Ask before sending"
//  mode) approve the images before anything is uploaded.
//

import AppKit
import Combine
import SwiftUI

/// How the strip of sent images behaves. Chosen in the menu bar panel and
/// kept in UserDefaults.
enum SentScreenImagesReviewMode: String, CaseIterable {
    /// Nothing is shown, the way Clicky worked before.
    case off
    /// The strip appears as the question goes out, with no added wait.
    /// Removing an image stops the answer and asks again without it.
    case showWhileSending
    /// Nothing is uploaded until the user presses Send in the strip.
    case askBeforeSending

    var displayNameForSettings: String {
        switch self {
        case .off:
            return "Off"
        case .showWhileSending:
            return "Show while sending"
        case .askBeforeSending:
            return "Ask before sending"
        }
    }

    var explanationForSettings: String {
        switch self {
        case .off:
            return "Images are sent without showing them"
        case .showWhileSending:
            return "See each image as it's sent, remove any to ask again"
        case .askBeforeSending:
            return "Nothing is uploaded until you press Send"
        }
    }
}

/// What the strip is showing right now.
enum SentScreenImagesPreviewPhase {
    /// "Ask before sending": the images wait for the user's Send.
    case waitingForUserToSend
    /// The images went out with the question (or are going out now).
    case sentWithQuestion
    /// The decision step sent no screenshot with this question.
    case noScreenSent
}

/// One image in the strip.
struct SentScreenImagesPreviewItem: Identifiable {
    /// Position of the image in the list of captures that was shown, so a
    /// removal maps back to the right capture.
    let id: Int
    let thumbnailImage: NSImage
    let descriptionForUser: String
    /// Whether the editor can open for this image (it has a sharp source).
    let canBeEdited: Bool
    /// Whether the user already cropped it or hid parts of it.
    let hasUserEdits: Bool
    /// How many areas Clicky covered on its own because they looked private.
    let automaticallyHiddenAreaCount: Int
}

/// State the strip's SwiftUI view reads. The manager fills it in and the
/// view calls back through the closures when the user acts.
@MainActor
final class SentScreenImagesPreviewState: ObservableObject {
    @Published var previewItems: [SentScreenImagesPreviewItem] = []
    @Published var previewPhase: SentScreenImagesPreviewPhase = .sentWithQuestion
    /// Set while the editor is open for one image; the strip shows the
    /// editor in place of the thumbnails.
    @Published var imageEditorState: SentScreenImageEditorState?

    /// The user removed one image (by its `SentScreenImagesPreviewItem.id`).
    var onRemoveImage: (Int) -> Void = { _ in }
    /// The user wants the question answered without any screenshot.
    var onSendWithoutScreen: () -> Void = {}
    /// "Ask before sending": the user approved the images still in the strip.
    var onSendApprovedImages: () -> Void = {}
    /// No screenshot was sent, and the user wants to send their screens.
    var onSendScreensAfterAll: () -> Void = {}
    /// The user closed the strip.
    var onCloseStrip: () -> Void = {}
    /// The user clicked an image to edit it (by its `SentScreenImagesPreviewItem.id`).
    var onEditImage: (Int) -> Void = { _ in }
    /// The user finished editing an image: its id and the edits to apply.
    var onFinishEditing: (Int, SentScreenImageEdits) -> Void = { _, _ in }
    /// The user left the editor without applying anything.
    var onCancelEditing: () -> Void = {}
}

@MainActor
final class SentScreenImagesPreviewPanelManager {
    let previewState = SentScreenImagesPreviewState()

    private var previewPanel: NSPanel?
    private var scheduledHideTask: Task<Void, Never>?

    /// Distance between the strip and the bottom of the screen's visible
    /// area (above the Dock), in points.
    private let distanceFromBottomOfVisibleScreen: CGFloat = 28

    /// Height of each thumbnail in the strip, in points.
    static let thumbnailHeightInPoints: CGFloat = 72

    var isShowingPreview: Bool {
        previewPanel?.isVisible ?? false
    }

    /// Shows (or updates) the strip with these images. An empty list shows
    /// "Clicky didn't send your screen".
    func showPreview(
        of screenCaptures: [CompanionScreenCapture],
        previewPhase: SentScreenImagesPreviewPhase
    ) {
        scheduledHideTask?.cancel()
        scheduledHideTask = nil
        // New images in the strip end any editing of the old ones.
        previewState.imageEditorState = nil

        previewState.previewItems = screenCaptures.enumerated().compactMap { captureIndex, screenCapture in
            guard let thumbnailImage = NSImage(data: screenCapture.imageData) else { return nil }
            return SentScreenImagesPreviewItem(
                id: captureIndex,
                thumbnailImage: thumbnailImage,
                descriptionForUser: screenCapture.descriptionForUser,
                canBeEdited: screenCapture.sourceImageForEditing != nil,
                hasUserEdits: screenCapture.userEdits.hasUserMadeEdits,
                automaticallyHiddenAreaCount: screenCapture.userEdits.automaticallyHiddenAreaCountStillCovered
            )
        }
        // While waiting for Send, an empty list (the user removed every
        // image) still needs the Send button, so keep that phase.
        if screenCaptures.isEmpty && previewPhase != .waitingForUserToSend {
            previewState.previewPhase = .noScreenSent
        } else {
            previewState.previewPhase = previewPhase
        }

        createPreviewPanelIfNeeded()
        bringPreviewPanelForwardAtItsNewSize()
    }

    /// Opens the editor for one image in place of the thumbnails. The strip
    /// stays up until the user is done: a pending hide waits for the editor
    /// to close (see `hidePreview(afterSeconds:)`).
    func showImageEditor(_ imageEditorState: SentScreenImageEditorState) {
        previewState.imageEditorState = imageEditorState
        createPreviewPanelIfNeeded()
        bringPreviewPanelForwardAtItsNewSize()
    }

    /// Goes back from the editor to the thumbnails.
    func closeImageEditor() {
        previewState.imageEditorState = nil
        guard isShowingPreview else { return }
        bringPreviewPanelForwardAtItsNewSize()
    }

    private func bringPreviewPanelForwardAtItsNewSize() {
        resizeAndPositionPreviewPanel()
        previewPanel?.alphaValue = 1
        previewPanel?.orderFrontRegardless()
        // SwiftUI applies the new content on the next pass of the run loop,
        // so measure again then (the first measurement can be one image off).
        DispatchQueue.main.async { [weak self] in
            self?.resizeAndPositionPreviewPanel()
        }
    }

    /// Hides the strip after a delay, unless it is shown again or the
    /// pointer is over it (the user may be about to click).
    func hidePreview(afterSeconds delayInSeconds: Double) {
        scheduledHideTask?.cancel()
        scheduledHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delayInSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            // Don't pull the strip away from under the user's pointer, or
            // while they're editing an image.
            while let previewPanel = self.previewPanel,
                  previewPanel.frame.contains(NSEvent.mouseLocation) || self.previewState.imageEditorState != nil {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
            }
            self.hidePreviewNow()
        }
    }

    func hidePreviewNow() {
        scheduledHideTask?.cancel()
        scheduledHideTask = nil
        previewState.imageEditorState = nil
        previewPanel?.orderOut(nil)
    }

    // MARK: - Private

    private func createPreviewPanelIfNeeded() {
        if previewPanel != nil { return }

        let initialFrame = NSRect(x: 0, y: 0, width: 300, height: 120)
        // Non-activating so clicking the strip never takes focus away from
        // the app the user is asking about. Unlike the cursor overlay, it
        // accepts mouse clicks.
        let sentScreenImagesPanel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Same level as the cursor overlay so the strip shows over
        // full-screen apps too. The overlay ignores mouse events, so clicks
        // reach the strip.
        sentScreenImagesPanel.level = .screenSaver
        sentScreenImagesPanel.isOpaque = false
        sentScreenImagesPanel.backgroundColor = .clear
        sentScreenImagesPanel.hasShadow = true
        // Light like the menu bar panel, whatever the system appearance, so
        // the translucent material matches the strip's white wash.
        sentScreenImagesPanel.appearance = NSAppearance(named: .aqua)
        sentScreenImagesPanel.ignoresMouseEvents = false
        sentScreenImagesPanel.hidesOnDeactivate = false
        sentScreenImagesPanel.becomesKeyOnlyIfNeeded = true
        sentScreenImagesPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sentScreenImagesPanel.isExcludedFromWindowsMenu = true

        let hostingView = NSHostingView(
            rootView: SentScreenImagesPreviewView(previewState: previewState)
        )
        hostingView.frame = initialFrame
        sentScreenImagesPanel.contentView = hostingView

        previewPanel = sentScreenImagesPanel
    }

    /// Sizes the panel to the strip's content and centers it at the bottom
    /// of the screen the mouse is on, where it doesn't cover the blue
    /// cursor or its reply bubble.
    private func resizeAndPositionPreviewPanel() {
        guard let previewPanel, let hostingView = previewPanel.contentView else { return }

        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize

        let mouseLocation = NSEvent.mouseLocation
        let screenUnderMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
        guard let screenUnderMouse else { return }
        let visibleScreenFrame = screenUnderMouse.visibleFrame

        let panelWidth = min(fittingSize.width, visibleScreenFrame.width - 40)
        let panelHeight = fittingSize.height
        let panelOriginX = visibleScreenFrame.midX - panelWidth / 2
        let panelOriginY = visibleScreenFrame.minY + distanceFromBottomOfVisibleScreen

        previewPanel.setFrame(
            NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: panelHeight),
            display: true
        )
        // The shadow follows the strip's rounded shape only once it is
        // recomputed for the new content.
        DispatchQueue.main.async {
            previewPanel.invalidateShadow()
        }
    }
}
