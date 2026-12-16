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

    /// Draws Clicky's logo as the menu bar icon: the download site's favicon
    /// triangle (site/favicon.svg) with two eyes looking up at its tip, the
    /// same drawing as the app icon. It is a template image, so macOS tints
    /// it for light and dark menu bars. The eyes are holes with the pupils
    /// left in, so you can still see where it looks. Drawn in a handler so
    /// it stays sharp on Retina screens.
    private func makeClickyMenuBarIcon() -> NSImage {
        let iconSize: CGFloat = 18
        // The logo is drawn in the favicon's own 32-unit grid, where y
        // points down like SVG. Units 1 to 31 fill the 18 pt icon.
        let firstFaviconUnitShownInIcon: CGFloat = 1
        let faviconUnitsShownAcrossIcon: CGFloat = 30
        let faviconCenterPoint = CGPoint(x: 16, y: 16)
        let triangleCornersInFaviconUnits = [
            CGPoint(x: 16, y: 3),
            CGPoint(x: 29, y: 26),
            CGPoint(x: 3, y: 26)
        ]
        let eyeCentersInFaviconUnits = [CGPoint(x: 12.9, y: 19.4), CGPoint(x: 19.1, y: 19.4)]
        // Each pupil sits up toward the tip and a little inward: it looks
        // at whatever it points at.
        let pupilOffsetsFromEyeCentersInFaviconUnits = [CGPoint(x: 0.2, y: -0.9), CGPoint(x: -0.2, y: -0.9)]
        let eyeHoleRadiusInFaviconUnits: CGFloat = 2.85
        let pupilRadiusInFaviconUnits: CGFloat = 1.35
        // The favicon tilts the triangle -35 degrees (tip up and to the left).
        let faviconTiltInRadians = -35.0 * CGFloat.pi / 180.0

        // flipped: true makes the drawing y point down, like the favicon.
        let image = NSImage(size: NSSize(width: iconSize, height: iconSize), flipped: true) { _ in
            let iconPointsPerFaviconUnit = iconSize / faviconUnitsShownAcrossIcon

            func iconPoint(fromFaviconPoint faviconPoint: CGPoint) -> CGPoint {
                let distanceFromCenterX = faviconPoint.x - faviconCenterPoint.x
                let distanceFromCenterY = faviconPoint.y - faviconCenterPoint.y
                let tiltedFaviconPointX = faviconCenterPoint.x
                    + distanceFromCenterX * cos(faviconTiltInRadians)
                    - distanceFromCenterY * sin(faviconTiltInRadians)
                let tiltedFaviconPointY = faviconCenterPoint.y
                    + distanceFromCenterX * sin(faviconTiltInRadians)
                    + distanceFromCenterY * cos(faviconTiltInRadians)
                return CGPoint(
                    x: (tiltedFaviconPointX - firstFaviconUnitShownInIcon) * iconPointsPerFaviconUnit,
                    y: (tiltedFaviconPointY - firstFaviconUnitShownInIcon) * iconPointsPerFaviconUnit
                )
            }

            func circleRect(centeredOnFaviconPoint faviconPoint: CGPoint, radiusInFaviconUnits: CGFloat) -> NSRect {
                let centerInIcon = iconPoint(fromFaviconPoint: faviconPoint)
                let radiusInIcon = radiusInFaviconUnits * iconPointsPerFaviconUnit
                return NSRect(
                    x: centerInIcon.x - radiusInIcon,
                    y: centerInIcon.y - radiusInIcon,
                    width: radiusInIcon * 2,
                    height: radiusInIcon * 2
                )
            }

            // The triangle with the eye holes cut out (even-odd filling).
            let triangleWithEyeHolesPath = NSBezierPath()
            triangleWithEyeHolesPath.move(to: iconPoint(fromFaviconPoint: triangleCornersInFaviconUnits[0]))
            triangleWithEyeHolesPath.line(to: iconPoint(fromFaviconPoint: triangleCornersInFaviconUnits[1]))
            triangleWithEyeHolesPath.line(to: iconPoint(fromFaviconPoint: triangleCornersInFaviconUnits[2]))
            triangleWithEyeHolesPath.close()
            for eyeCenter in eyeCentersInFaviconUnits {
                triangleWithEyeHolesPath.appendOval(in: circleRect(
                    centeredOnFaviconPoint: eyeCenter,
                    radiusInFaviconUnits: eyeHoleRadiusInFaviconUnits
                ))
            }
            triangleWithEyeHolesPath.windingRule = .evenOdd

            NSColor.black.setFill()
            triangleWithEyeHolesPath.fill()

            // The pupils, filled inside the holes.
            for (eyeCenter, pupilOffset) in zip(eyeCentersInFaviconUnits, pupilOffsetsFromEyeCentersInFaviconUnits) {
                let pupilCenter = CGPoint(x: eyeCenter.x + pupilOffset.x, y: eyeCenter.y + pupilOffset.y)
                NSBezierPath(ovalIn: circleRect(
                    centeredOnFaviconPoint: pupilCenter,
                    radiusInFaviconUnits: pupilRadiusInFaviconUnits
                )).fill()
            }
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
