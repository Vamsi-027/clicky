//
//  MenuBarPanelManager.swift
//  leanring-buddy
//
//  Manages the NSStatusItem (menu bar icon) and a custom borderless NSPanel
//  that drops down below it when clicked. The panel hosts a SwiftUI view
//  (CompanionPanelView) via NSHostingView. Uses the same NSPanel pattern as
//  FloatingSessionButton and GlobalPushToTalkOverlay for consistency.
//
//  The panel is non-activating so it does not steal focus from the user's
//  current app, and auto-dismisses when the user clicks outside.
//

import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    static let clickyDismissPanel = Notification.Name("clickyDismissPanel")
    /// Open the panel with the cursor in its typing box (left Control
    /// double tap). See TypedQuestionCard.swift.
    static let clickyOpenPanelForTyping = Notification.Name("clickyOpenPanelForTyping")
}

/// Custom NSPanel subclass that can become the key window even with
/// .nonactivatingPanel style, allowing text fields to receive focus.
private class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class MenuBarPanelManager: NSObject {
    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var clickOutsideMonitor: Any?
    private var dismissPanelObserver: NSObjectProtocol?
    private var openPanelForTypingObserver: NSObjectProtocol?
    /// The chat history appears at the top of the panel once there is any
    /// (and goes when cleared), so the panel is refitted to its new height.
    private var chatHistoryVisibilityCancellable: AnyCancellable?
    /// Going between the chat and Settings changes the panel's height, so
    /// the panel is refitted to the new page.
    private var panelPageCancellable: AnyCancellable?

    private let companionManager: CompanionManager
    private let panelWidth: CGFloat = ClickyPanelStyle.panelWidth
    private let panelHeight: CGFloat = 380

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        super.init()
        createStatusItem()

        dismissPanelObserver = NotificationCenter.default.addObserver(
            forName: .clickyDismissPanel,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hidePanel()
        }

        openPanelForTypingObserver = NotificationCenter.default.addObserver(
            forName: .clickyOpenPanelForTyping,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.showPanel()
                self.companionManager.putCursorInTypedQuestionField()
            }
        }

        chatHistoryVisibilityCancellable = companionManager.companionChatHistory.$entries
            .map(\.isEmpty)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                // SwiftUI lays out the new content on the next pass.
                DispatchQueue.main.async {
                    self.positionPanelBelowStatusItem()
                }
            }

        panelPageCancellable = companionManager.$menuBarPanelPage
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                DispatchQueue.main.async {
                    self.positionPanelBelowStatusItem()
                }
            }
    }

    deinit {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = dismissPanelObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = openPanelForTypingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Status Item

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        guard let button = statusItem?.button else { return }

        button.image = makeClickyMenuBarIcon()
        button.image?.isTemplate = true
        button.action = #selector(statusItemClicked)
        button.target = self
    }

    /// Draws Clicky's mascot as the menu bar icon: the tilted cursor
    /// triangle with two eyes punched out, the same character as in the
    /// panel and on the download site. It is a template image, so macOS
    /// tints it for light and dark menu bars; the eyes are holes, so they
    /// show the menu bar through them. Drawn in a handler so it stays sharp
    /// on Retina screens.
    private func makeClickyMenuBarIcon() -> NSImage {
        let iconSize: CGFloat = 18
        let image = NSImage(size: NSSize(width: iconSize, height: iconSize), flipped: false) { iconRect in
            let triangleSideLength: CGFloat = 15
            let triangleHeight = triangleSideLength * sqrt(3.0) / 2.0
            let centerPoint = CGPoint(x: iconRect.midX, y: iconRect.midY)

            // Same geometry as `Triangle`: the centroid sits at the center.
            let mascotPath = NSBezierPath()
            mascotPath.move(to: CGPoint(x: centerPoint.x, y: centerPoint.y + triangleHeight * 2 / 3))
            mascotPath.line(to: CGPoint(x: centerPoint.x - triangleSideLength / 2, y: centerPoint.y - triangleHeight / 3))
            mascotPath.line(to: CGPoint(x: centerPoint.x + triangleSideLength / 2, y: centerPoint.y - triangleHeight / 3))
            mascotPath.close()

            // Eyes a little below the centroid, in the wide part, like the
            // site's mascot. Even-odd filling turns them into holes.
            let eyeDiameter = triangleSideLength * 0.2
            let distanceBetweenEyeCenters = triangleSideLength * 0.34
            let eyesCenterY = centerPoint.y - triangleSideLength * 0.1
            for eyeSide in [-1.0, 1.0] {
                let eyeCenterX = centerPoint.x + CGFloat(eyeSide) * distanceBetweenEyeCenters / 2
                mascotPath.appendOval(in: NSRect(
                    x: eyeCenterX - eyeDiameter / 2,
                    y: eyesCenterY - eyeDiameter / 2,
                    width: eyeDiameter,
                    height: eyeDiameter
                ))
            }
            mascotPath.windingRule = .evenOdd

            // Tilt it like the on-screen cursor (tip up and to the left).
            var tiltTransform = AffineTransform.identity
            tiltTransform.translate(x: centerPoint.x, y: centerPoint.y)
            tiltTransform.rotate(byDegrees: 35)
            tiltTransform.translate(x: -centerPoint.x, y: -centerPoint.y)
            mascotPath.transform(using: tiltTransform)

            NSColor.black.setFill()
            mascotPath.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Clicky"
        return image
    }

    /// The menu bar icon's frame in AppKit global coordinates, or nil while
    /// it isn't shown.
    var statusItemFrameInScreenCoordinates: CGRect? {
        statusItem?.button?.window?.frame
    }

    /// Opens the panel automatically on app launch so the user sees
    /// permissions and the start button right away.
    func showPanelOnLaunch() {
        // Small delay so the status item has time to appear in the menu bar
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.showPanel()
        }
    }

    @objc private func statusItemClicked() {
        if let panel, panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    // MARK: - Panel Lifecycle

    private func showPanel() {
        if panel == nil {
            createPanel()
        }

        positionPanelBelowStatusItem()

        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless()
        installClickOutsideMonitor()
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        removeClickOutsideMonitor()
        // Clicking the icon always opens the chat, wherever it was left.
        companionManager.menuBarPanelPage = .chat
    }

    private func createPanel() {
        let companionPanelView = CompanionPanelView(companionManager: companionManager)
            .frame(width: panelWidth)

        let hostingView = NSHostingView(rootView: companionPanelView)
        hostingView.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let menuBarPanel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        menuBarPanel.isFloatingPanel = true
        menuBarPanel.level = .floating
        menuBarPanel.isOpaque = false
        menuBarPanel.backgroundColor = .clear
        // The panel's content draws its own rounded, translucent shape, so
        // the window shadow follows that shape. Always light: the panel is
        // white and blue even when the Mac is in dark mode.
        menuBarPanel.hasShadow = true
        menuBarPanel.appearance = NSAppearance(named: .aqua)
        menuBarPanel.hidesOnDeactivate = false
        menuBarPanel.isExcludedFromWindowsMenu = true
        menuBarPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        menuBarPanel.isMovableByWindowBackground = false
        menuBarPanel.titleVisibility = .hidden
        menuBarPanel.titlebarAppearsTransparent = true

        menuBarPanel.contentView = hostingView
        panel = menuBarPanel
    }

    private func positionPanelBelowStatusItem() {
        guard let panel else { return }
        guard let buttonWindow = statusItem?.button?.window else { return }

        let statusItemFrame = buttonWindow.frame
        let gapBelowMenuBar: CGFloat = 4

        // Calculate the panel's content height from the hosting view's fitting size
        // so the panel snugly wraps the SwiftUI content instead of using a fixed height.
        let fittingSize = panel.contentView?.fittingSize ?? CGSize(width: panelWidth, height: panelHeight)
        let actualPanelHeight = fittingSize.height

        // Horizontally center the panel beneath the status item icon
        let panelOriginX = statusItemFrame.midX - (panelWidth / 2)
        let panelOriginY = statusItemFrame.minY - actualPanelHeight - gapBelowMenuBar

        panel.setFrame(
            NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: actualPanelHeight),
            display: true
        )
        // Recompute the shadow from the new size and rounded corners, once
        // SwiftUI has drawn the content at that size.
        DispatchQueue.main.async {
            panel.invalidateShadow()
        }
    }

    // MARK: - Click Outside Dismissal

    /// Installs a global event monitor that hides the panel when the user clicks
    /// anywhere outside it — the same transient dismissal behavior as NSPopover.
    /// Uses a short delay so that system permission dialogs (triggered by Grant
    /// buttons in the panel) don't immediately dismiss the panel when they appear.
    private func installClickOutsideMonitor() {
        removeClickOutsideMonitor()

        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, let panel = self.panel else { return }

            // Check if the click is inside the status item button — if so, the
            // statusItemClicked handler will toggle the panel, so don't also hide.
            let clickLocation = NSEvent.mouseLocation
            if panel.frame.contains(clickLocation) {
                return
            }

            // Delay dismissal slightly to avoid closing the panel when
            // a system permission dialog appears (e.g. microphone access).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard panel.isVisible else { return }

                // If permissions aren't all granted yet, a system dialog
                // may have focus — don't dismiss while they're being granted.
                if !self.companionManager.allPermissionsGranted && !NSApp.isActive {
                    return
                }

                self.hidePanel()
            }
        }
    }

    private func removeClickOutsideMonitor() {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
    }
}
