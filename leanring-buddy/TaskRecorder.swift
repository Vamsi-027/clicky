//
//  TaskRecorder.swift
//  leanring-buddy
//
//  "Watch me do this" (Show me once, PR 2): watches the user do a task
//  once and writes what they did to a task folder (see TaskRecording.swift).
//
//  For every click it keeps: the app and window, the control under the
//  click described several ways through Accessibility (path from the
//  window, role, name, identifier, the label beside it, frame in the
//  window), a small picture around the click and of the window (secrets
//  covered first, written only to the Mac), and what changed 0.6 s later
//  (a menu or new window). Keys with Command or Control are shortcuts;
//  plain typing is kept only as "N characters into field X", never the
//  text. Clicks in windows on the never send list keep only the app name.
//
//  Monitors are listen-only (they can't block or change anything) and
//  never see Clicky's own windows.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Accessibility Reading

/// The control under a click, read through Accessibility.
nonisolated struct RecordedControlReading: Sendable {
    let target: RecordedControlTarget?
    let owningProcessIdentifier: pid_t?
    let applicationName: String?
    let applicationBundleIdentifier: String?
    let windowTitle: String?
    /// Core Graphics global coordinates.
    let windowFrameOnScreen: CGRect?
}

nonisolated enum RecordedControlReader {

    /// Roles a person clicks on purpose. The element under the click (often
    /// text or an image inside a button) is walked up to the nearest one.
    static let clickableRoles: Set<String> = PrecisePointingSnapper.pointableRoles.union([
        "AXOutlineRow", "AXTabButton", "AXDisclosureButton", "AXValueIndicator"
    ])

    static let maximumAncestorSteps = 8
    static let maximumPathDepth = 30
    /// Reading sibling positions in a huge list (thousands of rows) would
    /// take too long; the index is skipped there.
    static let maximumSiblingsToIndex = 200
    /// How far from a nameless field a label may sit to count as its label.
    static let maximumAnchorLabelDistanceInPoints: CGFloat = 160

    /// An app that is building a context menu (Finder gathers its Services
    /// and Quick Actions) can take far longer than the 0.05 s pointing
    /// uses. Recording isn't in a hurry, so wait longer.
    static let recorderMessagingTimeoutInSeconds: Float = 0.5

    private static func setRecorderMessagingTimeout(on element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, recorderMessagingTimeoutInSeconds)
    }

    static func readControl(atCoreGraphicsPoint clickPoint: CGPoint) -> RecordedControlReading {
        let systemWideElement = AXUIElementCreateSystemWide()
        setRecorderMessagingTimeout(on: systemWideElement)
        var elementAtPoint: AXUIElement?
        let elementLookupResult = AXUIElementCopyElementAtPosition(systemWideElement, Float(clickPoint.x), Float(clickPoint.y), &elementAtPoint)
        guard elementLookupResult == .success, let elementAtPoint else {
            print("🎬 Task recording: Accessibility had nothing at the click (error \(elementLookupResult.rawValue))")
            return RecordedControlReading(target: nil, owningProcessIdentifier: nil, applicationName: nil,
                                          applicationBundleIdentifier: nil, windowTitle: nil, windowFrameOnScreen: nil)
        }

        var owningProcessIdentifier: pid_t = 0
        let hasProcessIdentifier = AXUIElementGetPid(elementAtPoint, &owningProcessIdentifier) == .success
        let owningApplication = hasProcessIdentifier ? NSRunningApplication(processIdentifier: owningProcessIdentifier) : nil

        let controlElement = nearestClickableElement(startingAt: elementAtPoint) ?? elementAtPoint
        let windowElement = containingWindow(of: controlElement)
        let windowTitle = windowElement.flatMap { AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: $0) }
        let windowFrameOnScreen = windowElement.flatMap { AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: $0) }

        let target = describeControl(controlElement, windowElement: windowElement, windowFrameOnScreen: windowFrameOnScreen)
        return RecordedControlReading(
            target: target,
            owningProcessIdentifier: hasProcessIdentifier ? owningProcessIdentifier : nil,
            applicationName: owningApplication?.localizedName,
            applicationBundleIdentifier: owningApplication?.bundleIdentifier,
            windowTitle: windowTitle,
            windowFrameOnScreen: windowFrameOnScreen
        )
    }

    /// A menu item chosen by letting go of the mouse is gone a moment
    /// later, so it is read right away, on the spot, with a short wait.
    static let menuReleaseMessagingTimeoutInSeconds: Float = 0.15

    /// The menu item under the pointer the moment the mouse is released,
    /// with the submenus it sits in ("Quick Actions" › "Convert Image").
    /// Nil when the menu already closed or the app doesn't answer in time.
    static func readMenuItemImmediately(atCoreGraphicsPoint releasePoint: CGPoint) -> RecordedControlTarget? {
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, menuReleaseMessagingTimeoutInSeconds)
        var elementAtPoint: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWideElement, Float(releasePoint.x), Float(releasePoint.y), &elementAtPoint) == .success,
              let elementAtPoint else { return nil }
        AXUIElementSetMessagingTimeout(elementAtPoint, menuReleaseMessagingTimeoutInSeconds)
        guard AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: elementAtPoint) == "AXMenuItem",
              let itemTitle = AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: elementAtPoint),
              !itemTitle.isEmpty else { return nil }

        // Walk up: menu item → menu → the item that opened that submenu → …
        var pathFromItemUpward = [RecordedAccessibilityPathComponent(
            role: "AXMenuItem",
            title: itemTitle,
            identifier: AccessibilityElementReading.stringAttribute("AXIdentifier", of: elementAtPoint).flatMap { $0.isEmpty ? nil : $0 }
        )]
        var currentElement = parent(of: elementAtPoint)
        for _ in 0..<8 {
            guard let ancestorElement = currentElement else { break }
            AXUIElementSetMessagingTimeout(ancestorElement, menuReleaseMessagingTimeoutInSeconds)
            let ancestorRole = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: ancestorElement) ?? ""
            if ancestorRole == "AXMenuItem" || ancestorRole == "AXMenuBarItem" {
                pathFromItemUpward.append(RecordedAccessibilityPathComponent(
                    role: ancestorRole,
                    title: AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: ancestorElement)
                ))
            } else if ancestorRole == "AXMenu" {
                pathFromItemUpward.append(RecordedAccessibilityPathComponent(role: "AXMenu"))
            } else {
                break
            }
            currentElement = parent(of: ancestorElement)
        }
        return RecordedControlTarget(
            role: "AXMenuItem",
            name: itemTitle,
            identifier: pathFromItemUpward.first?.identifier,
            accessibilityPath: pathFromItemUpward.reversed(),
            frameOnScreen: AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: elementAtPoint),
            menuItemShortcutText: readMenuItemShortcutText(of: elementAtPoint)
        )
    }

    /// The field keyboard input goes to, for "typed into field X".
    static func readFocusedField() -> RecordedControlTarget? {
        let systemWideElement = AXUIElementCreateSystemWide()
        setRecorderMessagingTimeout(on: systemWideElement)
        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue, CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else { return nil }
        let focusedElement = focusedElementValue as! AXUIElement
        let windowElement = containingWindow(of: focusedElement)
        let windowFrameOnScreen = windowElement.flatMap { AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: $0) }
        return describeControl(focusedElement, windowElement: windowElement, windowFrameOnScreen: windowFrameOnScreen)
    }

    // MARK: Describing

    private static func describeControl(
        _ controlElement: AXUIElement,
        windowElement: AXUIElement?,
        windowFrameOnScreen: CGRect?
    ) -> RecordedControlTarget? {
        setRecorderMessagingTimeout(on: controlElement)
        guard let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: controlElement) else { return nil }
        let subrole = AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: controlElement)
        let isSecureField = subrole == "AXSecureTextField"

        // A text field's value is what the user typed, so it is never
        // used as the name. Other controls (pop-up menus, checkboxes)
        // show their value as their visible label.
        let isTextEntryRole = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
        var nameAttributeNames = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
        if !isTextEntryRole && !isSecureField {
            nameAttributeNames.insert(kAXValueAttribute, at: 2)
        }
        let name = nameAttributeNames
            .lazy
            .compactMap { attributeName in AccessibilityElementReading.stringAttribute(attributeName, of: controlElement) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let identifier = AccessibilityElementReading.stringAttribute("AXIdentifier", of: controlElement)
            .flatMap { $0.isEmpty ? nil : $0 }

        let frameOnScreen = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: controlElement)
        var frameInWindow: CGRect?
        if let frameOnScreen, let windowFrameOnScreen {
            frameInWindow = frameOnScreen.offsetBy(dx: -windowFrameOnScreen.minX, dy: -windowFrameOnScreen.minY)
        }

        let anchorLabelText = name == nil || isTextEntryRole
            ? findAnchorLabel(for: controlElement, controlFrame: frameOnScreen)
            : nil
        let menuItemShortcutText = role == "AXMenuItem" ? readMenuItemShortcutText(of: controlElement) : nil

        return RecordedControlTarget(
            role: role,
            subrole: subrole,
            name: isSecureField ? nil : name,
            identifier: identifier,
            anchorLabelText: anchorLabelText,
            accessibilityPath: accessibilityPath(from: windowElement, to: controlElement),
            frameInWindow: frameInWindow,
            frameOnScreen: frameOnScreen,
            isSecureField: isSecureField,
            menuItemShortcutText: menuItemShortcutText
        )
    }

    /// Skills v2: a menu item's keyboard shortcut ("⇧⌘E"), so the guide
    /// can offer it as another way to do the step.
    static func readMenuItemShortcutText(of menuItemElement: AXUIElement) -> String? {
        let commandCharacter = AccessibilityElementReading.stringAttribute("AXMenuItemCmdChar", of: menuItemElement)
        var modifiersValue: CFTypeRef?
        var modifiersMask: Int?
        if AXUIElementCopyAttributeValue(menuItemElement, "AXMenuItemCmdModifiers" as CFString, &modifiersValue) == .success {
            modifiersMask = (modifiersValue as? NSNumber)?.intValue
        }
        return MenuItemShortcutText.shortcutText(commandCharacter: commandCharacter, modifiersMask: modifiersMask)
    }

    private static func nearestClickableElement(startingAt startElement: AXUIElement) -> AXUIElement? {
        var currentElement: AXUIElement? = startElement
        for _ in 0...maximumAncestorSteps {
            guard let element = currentElement else { return nil }
            setRecorderMessagingTimeout(on: element)
            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""
            if clickableRoles.contains(role) {
                return element
            }
            if role == "AXWindow" || role == "AXApplication" {
                return nil
            }
            currentElement = parent(of: element)
        }
        return nil
    }

    private static func containingWindow(of element: AXUIElement) -> AXUIElement? {
        var windowValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowValue) == .success,
           let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() {
            return (windowValue as! AXUIElement)
        }
        // Some apps (sheets, open panels, column browsers) don't report
        // AXWindow on deep elements, so walk up to the window instead.
        // Menus have none at all; their path starts at the menu bar or menu.
        var currentElement: AXUIElement? = parent(of: element)
        for _ in 0..<maximumPathDepth {
            guard let ancestorElement = currentElement else { return nil }
            setRecorderMessagingTimeout(on: ancestorElement)
            let ancestorRole = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: ancestorElement)
            if ancestorRole == "AXWindow" { return ancestorElement }
            if ancestorRole == "AXApplication" { return nil }
            currentElement = parent(of: ancestorElement)
        }
        return nil
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        var parentValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentValue) == .success,
              let parentValue, CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return nil }
        return (parentValue as! AXUIElement)
    }

    /// From the window (or the top of a menu) down to the control.
    private static func accessibilityPath(from windowElement: AXUIElement?, to controlElement: AXUIElement) -> [RecordedAccessibilityPathComponent] {
        var pathFromControlUpward: [RecordedAccessibilityPathComponent] = []
        var currentElement: AXUIElement? = controlElement
        for _ in 0..<maximumPathDepth {
            guard let element = currentElement else { break }
            setRecorderMessagingTimeout(on: element)
            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? "AXUnknown"
            if role == "AXApplication" { break }

            let parentElement = parent(of: element)
            var indexAmongSiblingsWithSameRole: Int?
            if let parentElement {
                let siblings = AccessibilityElementReading.children(of: parentElement)
                if siblings.count <= maximumSiblingsToIndex {
                    var sameRoleIndex = 0
                    for sibling in siblings {
                        if CFEqual(sibling, element) {
                            indexAmongSiblingsWithSameRole = sameRoleIndex
                            break
                        }
                        if AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: sibling) == role {
                            sameRoleIndex += 1
                        }
                    }
                }
            }

            // Text field titles can be what the user typed in some apps,
            // so only non-text roles keep a title in the path.
            let isTextEntryRole = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
            let title = isTextEntryRole ? nil : AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: element)
            pathFromControlUpward.append(RecordedAccessibilityPathComponent(
                role: role,
                title: (title?.isEmpty ?? true) ? nil : title,
                identifier: AccessibilityElementReading.stringAttribute("AXIdentifier", of: element).flatMap { $0.isEmpty ? nil : $0 },
                indexAmongSiblingsWithSameRole: indexAmongSiblingsWithSameRole
            ))

            if let windowElement, CFEqual(element, windowElement) { break }
            currentElement = parentElement
        }
        return pathFromControlUpward.reversed()
    }

    /// The text beside a nameless control: its AXTitleUIElement when the app
    /// links one, else the nearest static text left of it on the same row
    /// or just above it, among its parent's children.
    private static func findAnchorLabel(for controlElement: AXUIElement, controlFrame: CGRect?) -> String? {
        var titleElementValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(controlElement, kAXTitleUIElementAttribute as CFString, &titleElementValue) == .success,
           let titleElementValue, CFGetTypeID(titleElementValue) == AXUIElementGetTypeID() {
            let titleElement = titleElementValue as! AXUIElement
            if let titleText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: titleElement)
                ?? AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: titleElement),
               !titleText.isEmpty {
                return titleText
            }
        }

        guard let controlFrame, let parentElement = parent(of: controlElement) else { return nil }
        var labelCandidates: [(text: String, frame: CGRect)] = []
        for siblingElement in AccessibilityElementReading.children(of: parentElement).prefix(maximumSiblingsToIndex) {
            guard AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: siblingElement) == "AXStaticText",
                  let labelText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: siblingElement)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !labelText.isEmpty,
                  let labelFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: siblingElement) else { continue }
            labelCandidates.append((labelText, labelFrame))
        }
        return nearestAnchorLabel(among: labelCandidates, controlFrame: controlFrame)
    }

    /// The label rule, kept free of Accessibility calls for tests.
    static func nearestAnchorLabel(among labelCandidates: [(text: String, frame: CGRect)], controlFrame: CGRect) -> String? {
        var bestLabelText: String?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for labelCandidate in labelCandidates {
            let labelFrame = labelCandidate.frame
            let overlapsVertically = labelFrame.maxY > controlFrame.minY && labelFrame.minY < controlFrame.maxY
            let overlapsHorizontally = labelFrame.maxX > controlFrame.minX && labelFrame.minX < controlFrame.maxX
            let isLeftOnSameRow = overlapsVertically && labelFrame.maxX <= controlFrame.minX + 4
            let isJustAbove = overlapsHorizontally && labelFrame.maxY <= controlFrame.minY + 4
            guard isLeftOnSameRow || isJustAbove else { continue }
            let distance = isLeftOnSameRow
                ? controlFrame.minX - labelFrame.maxX
                : controlFrame.minY - labelFrame.maxY
            guard distance <= maximumAnchorLabelDistanceInPoints, distance < bestDistance else { continue }
            bestDistance = distance
            bestLabelText = labelCandidate.text
        }
        return bestLabelText
    }
}

// MARK: - On-Screen Windows (for the after-click check)

nonisolated struct OnScreenWindowSummary: Sendable, Equatable {
    let windowNumber: CGWindowID
    let owningProcessIdentifier: pid_t
    let owningApplicationName: String
    let windowTitle: String
    let windowLayer: Int
    /// Core Graphics global coordinates.
    let frameOnScreen: CGRect
}

nonisolated enum OnScreenWindowList {

    /// Pop-up menus and context menus sit on this window level.
    static let popUpMenuWindowLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))

    static func currentWindows() -> [OnScreenWindowSummary] {
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        return windowInfoList.compactMap { windowInfo in
            guard let windowNumber = windowInfo[kCGWindowNumber as String] as? CGWindowID,
                  let owningProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? pid_t,
                  owningProcessIdentifier != ownProcessIdentifier,
                  let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let frameOnScreen = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  frameOnScreen.width > 1, frameOnScreen.height > 1 else { return nil }
            return OnScreenWindowSummary(
                windowNumber: windowNumber,
                owningProcessIdentifier: owningProcessIdentifier,
                owningApplicationName: windowInfo[kCGWindowOwnerName as String] as? String ?? "",
                windowTitle: windowInfo[kCGWindowName as String] as? String ?? "",
                windowLayer: windowInfo[kCGWindowLayer as String] as? Int ?? 0,
                frameOnScreen: frameOnScreen
            )
        }
    }

    /// What appeared between two looks at the window list.
    static func afterClickObservation(
        windowsBeforeClick: [OnScreenWindowSummary],
        windowsAfterClick: [OnScreenWindowSummary],
        frontApplication: NSRunningApplication?
    ) -> RecordedAfterClickObservation {
        let windowNumbersBeforeClick = Set(windowsBeforeClick.map(\.windowNumber))
        let newWindows = windowsAfterClick.filter { !windowNumbersBeforeClick.contains($0.windowNumber) }
        let menuOpened = newWindows.contains { $0.windowLayer == popUpMenuWindowLayer }
        let newNormalWindowTitles = newWindows.filter { $0.windowLayer == 0 }.map(\.windowTitle)

        var frontWindowTitle: String?
        if let frontApplication {
            frontWindowTitle = windowsAfterClick.first(where: {
                $0.owningProcessIdentifier == frontApplication.processIdentifier && $0.windowLayer == 0
            })?.windowTitle
        }
        return RecordedAfterClickObservation(
            frontApplicationNameAfterClick: frontApplication?.localizedName,
            frontWindowTitleAfterClick: (frontWindowTitle?.isEmpty ?? true) ? nil : frontWindowTitle,
            newWindowTitles: newNormalWindowTitles,
            menuOpened: menuOpened
        )
    }
}

// MARK: - Pictures

nonisolated enum TaskRecordingPictureMaker {

    /// The picture around a click, in points.
    static let clickPictureSizeInPoints = CGSize(width: 300, height: 200)
    static let clickPictureMaximumLongEdgeInPixels = 800
    static let windowPictureMaximumLongEdgeInPixels = 640

    /// An area of `size` centered on a point, moved inside the display.
    static func areaCentered(on centerPoint: CGPoint, size: CGSize, insideDisplayOfSize displaySize: CGSize) -> CGRect {
        let width = min(size.width, displaySize.width)
        let height = min(size.height, displaySize.height)
        let originX = min(max(centerPoint.x - width / 2, 0), displaySize.width - width)
        let originY = min(max(centerPoint.y - height / 2, 0), displaySize.height - height)
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// Fills each area (points, top-left origin, relative to the picture)
    /// with solid dark grey, the same as the sent-image boxes.
    static func coveringAreas(_ areasInPicturePointsTopLeftOrigin: [CGRect], in pictureImage: CGImage, pictureSizeInPoints: CGSize) -> CGImage? {
        guard !areasInPicturePointsTopLeftOrigin.isEmpty else { return pictureImage }
        guard pictureSizeInPoints.width > 0, pictureSizeInPoints.height > 0,
              let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let drawingContext = CGContext(
                data: nil,
                width: pictureImage.width,
                height: pictureImage.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let pixelWidth = CGFloat(pictureImage.width)
        let pixelHeight = CGFloat(pictureImage.height)
        drawingContext.draw(pictureImage, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        drawingContext.setFillColor(CGColor(gray: 0.12, alpha: 1))
        let pixelsPerPointHorizontally = pixelWidth / pictureSizeInPoints.width
        let pixelsPerPointVertically = pixelHeight / pictureSizeInPoints.height
        for areaInPoints in areasInPicturePointsTopLeftOrigin {
            // Core Graphics contexts have a bottom-left origin.
            let areaInPixels = CGRect(
                x: areaInPoints.minX * pixelsPerPointHorizontally,
                y: pixelHeight - areaInPoints.maxY * pixelsPerPointVertically,
                width: areaInPoints.width * pixelsPerPointHorizontally,
                height: areaInPoints.height * pixelsPerPointVertically
            ).insetBy(dx: -3, dy: -3)
            drawingContext.fill(areaInPixels)
        }
        return drawingContext.makeImage()
    }
}

/// A finished picture handed back from the background task.
nonisolated struct TaskRecordingPictureBox: @unchecked Sendable {
    let image: CGImage
    let coveredAreaCount: Int
}

// MARK: - Recorder

@MainActor
final class TaskRecorder {

    /// A recording stops by itself after this many events or this long, so
    /// a forgotten recording doesn't run all day.
    static let maximumEventCount = 300
    static let maximumRecordingDurationInSeconds: TimeInterval = 45 * 60
    /// Skills v2: files a step makes (an export, a conversion) can take a
    /// moment; new files are looked for until this long after the click.
    static let createdFileWaitInSeconds: Double = 2.0
    /// Menus and new windows have opened by then.
    static let afterClickObservationDelayInSeconds: Double = 0.6

    let taskIdentifier: String
    let taskFolderURL: URL
    let recordingStartDate: Date
    let spokenRequestToStart: String?

    /// Called once when the limit is reached; the owner stops the recording.
    var onReachedLimit: (() -> Void)?
    /// Called after each recorded step-worthy event, for the pill's count.
    var onEventCountChanged: ((Int) -> Void)?

    private let neverSendListEntries: [String]
    /// Skills v2: new files, to tell which step made one.
    private let fileCreationWatcher = FileCreationWatcher()
    /// Files already credited to a step, so two quick steps don't both
    /// claim the same new file.
    private var filePathsCreditedToSteps = Set<String>()

    private var mouseDownMonitor: Any?
    private var keyDownMonitor: Any?
    private var scrollWheelMonitor: Any?
    private var recordingLimitTask: Task<Void, Never>?

    /// Events in the order they happened. A click's slot is filled once its
    /// details and pictures are ready, which can be after later events.
    private var eventSlots: [RecordedTaskEvent?] = []
    /// Slots before this index are already in events.jsonl.
    private var nextEventIndexToWrite = 0
    private var pendingEventTasks: [Task<Void, Never>] = []

    /// Typing in progress: the slot it will fill, characters so far, and
    /// the focused field read once when typing began.
    private var currentTypingEventIndex: Int?
    private var currentTypingCharacterCount = 0
    private var currentTypingFieldReadTask: Task<RecordedControlTarget?, Never>?
    private var currentTypingApplication: NSRunningApplication?

    /// Only one screen capture runs at a time; a click during it keeps its
    /// details but gets no pictures.
    private var isCapturingPictures = false
    private var isRecording = false
    private var wasCancelled = false
    private var hasReportedLimit = false

    init(spokenRequestToStart: String?, neverSendListEntries: [String]) throws {
        recordingStartDate = Date()
        taskIdentifier = RecordedTaskStore.makeTaskIdentifier(startDate: recordingStartDate)
        taskFolderURL = try RecordedTaskStore.createTaskFolder(taskIdentifier: taskIdentifier)
        self.spokenRequestToStart = spokenRequestToStart
        self.neverSendListEntries = neverSendListEntries
    }

    var recordedEventCount: Int {
        eventSlots.count
    }

    func startRecording() {
        guard !isRecording else { return }
        isRecording = true

        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] mouseEvent in
            let isMouseUp = mouseEvent.type == .leftMouseUp || mouseEvent.type == .rightMouseUp
            // Control+Option held together is Clicky's push-to-talk: the
            // user is talking to Clicky while clicking, not holding keys
            // for the task, so those two keys are left out of the click
            // (and Control doesn't turn it into a right-click).
            let isHoldingPushToTalkShortcut = mouseEvent.modifierFlags.contains(.control)
                && mouseEvent.modifierFlags.contains(.option)
            let isRightClick = mouseEvent.type == .rightMouseDown
                || (mouseEvent.modifierFlags.contains(.control) && !isHoldingPushToTalkShortcut)
            let clickCount = mouseEvent.clickCount
            let heldModifierKeysText = RecordedKeyDescription.heldModifierKeysText(
                hasControl: mouseEvent.modifierFlags.contains(.control) && !isHoldingPushToTalkShortcut,
                hasOption: mouseEvent.modifierFlags.contains(.option) && !isHoldingPushToTalkShortcut,
                hasShift: mouseEvent.modifierFlags.contains(.shift),
                hasCommand: mouseEvent.modifierFlags.contains(.command)
            )
            // NSEvent.mouseLocation is AppKit (bottom-left origin); the
            // CGEvent location is the Core Graphics point Accessibility uses.
            let clickPointInCoreGraphicsCoordinates = mouseEvent.cgEvent?.location ?? .zero
            // Global monitors run on the main thread; handle the click now
            // so the window list is read before the app reacts much.
            MainActor.assumeIsolated {
                if isMouseUp {
                    self?.recordMouseUpIfItChoseAMenuItem(
                        atCoreGraphicsPoint: clickPointInCoreGraphicsCoordinates,
                        heldModifierKeysText: heldModifierKeysText
                    )
                } else {
                    self?.lastMouseDownPointInCoreGraphicsCoordinates = clickPointInCoreGraphicsCoordinates
                    self?.recordClick(
                        atCoreGraphicsPoint: clickPointInCoreGraphicsCoordinates,
                        isRightClick: isRightClick,
                        clickCount: clickCount,
                        heldModifierKeysText: heldModifierKeysText,
                        wasChosenByReleasingMouse: false
                    )
                }
            }
        }

        scrollWheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] scrollEvent in
            // The coasting after a trackpad flick is the system's, not the user's.
            let isMomentumScroll = scrollEvent.momentumPhase != []
            let horizontalDeltaInPoints = Double(scrollEvent.hasPreciseScrollingDeltas ? scrollEvent.scrollingDeltaX : scrollEvent.scrollingDeltaX * 10)
            let verticalDeltaInPoints = Double(scrollEvent.hasPreciseScrollingDeltas ? scrollEvent.scrollingDeltaY : scrollEvent.scrollingDeltaY * 10)
            let pointerLocationInCoreGraphicsCoordinates = scrollEvent.cgEvent?.location ?? .zero
            MainActor.assumeIsolated {
                guard !isMomentumScroll else { return }
                self?.recordScroll(
                    horizontalDeltaInPoints: horizontalDeltaInPoints,
                    verticalDeltaInPoints: verticalDeltaInPoints,
                    atCoreGraphicsPoint: pointerLocationInCoreGraphicsCoordinates
                )
            }
        }

        keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] keyEvent in
            let keyCode = keyEvent.keyCode
            let modifierFlags = keyEvent.modifierFlags
            let characters = keyEvent.characters
            let charactersIgnoringModifiers = keyEvent.charactersIgnoringModifiers
            MainActor.assumeIsolated {
                self?.recordKeyDown(
                    keyCode: keyCode,
                    modifierFlags: modifierFlags,
                    characters: characters,
                    charactersIgnoringModifiers: charactersIgnoringModifiers
                )
            }
        }

        recordingLimitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.maximumRecordingDurationInSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            print("🎬 Task recording: reached \(Int(Self.maximumRecordingDurationInSeconds / 60)) minutes")
            guard let self, !self.hasReportedLimit else { return }
            self.hasReportedLimit = true
            self.onReachedLimit?()
        }
        fileCreationWatcher.start()
        print("🎬 Task recording: started, saving to \(taskFolderURL.path)")
    }

    /// Stops watching, waits for clicks still being described, and returns
    /// every event in order (also all in events.jsonl by then).
    func stopRecording() async -> [RecordedTaskEvent] {
        if isRecording {
            isRecording = false
            removeMonitors()
            finishTypingRun()
            finishScrollRun()
        }
        let tasksToWaitFor = pendingEventTasks
        pendingEventTasks.removeAll()
        for pendingEventTask in tasksToWaitFor {
            await pendingEventTask.value
        }
        fileCreationWatcher.stop()
        writeCompletedEventsInOrder()
        let recordedEvents = eventSlots.compactMap { $0 }
        print("🎬 Task recording: stopped with \(recordedEvents.count) event(s)")
        return recordedEvents
    }

    /// Stops without keeping anything: the folder is deleted.
    func cancelRecording() {
        isRecording = false
        wasCancelled = true
        removeMonitors()
        for pendingEventTask in pendingEventTasks {
            pendingEventTask.cancel()
        }
        pendingEventTasks.removeAll()
        fileCreationWatcher.stop()
        RecordedTaskStore.deleteTaskFolder(taskFolderURL)
        print("🎬 Task recording: cancelled, folder deleted")
    }

    /// Something the user said while recording ("this name changes each time").
    func addSpokenNote(_ noteText: String) {
        guard isRecording else { return }
        finishTypingRun()
        finishScrollRun()
        let noteEvent = RecordedTaskEvent(
            kind: .spokenNote,
            secondsSinceStart: secondsSinceStart(),
            noteText: noteText
        )
        let eventIndex = reserveEventSlot()
        fillEventSlot(eventIndex, with: noteEvent)
        print("🎬 Task recording: note \"\(noteText)\"")
    }

    private func removeMonitors() {
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
        }
        if let scrollWheelMonitor {
            NSEvent.removeMonitor(scrollWheelMonitor)
        }
        mouseDownMonitor = nil
        keyDownMonitor = nil
        scrollWheelMonitor = nil
        scrollRunIdleTask?.cancel()
        scrollRunIdleTask = nil
        recordingLimitTask?.cancel()
        recordingLimitTask = nil
    }

    // MARK: Slots

    private func secondsSinceStart() -> Double {
        (Date().timeIntervalSince(recordingStartDate) * 100).rounded() / 100
    }

    private func reserveEventSlot() -> Int {
        eventSlots.append(nil)
        let eventIndex = eventSlots.count - 1
        onEventCountChanged?(eventSlots.count)
        if eventSlots.count >= Self.maximumEventCount && !hasReportedLimit {
            hasReportedLimit = true
            print("🎬 Task recording: reached \(Self.maximumEventCount) events")
            onReachedLimit?()
        }
        return eventIndex
    }

    private func fillEventSlot(_ eventIndex: Int, with recordedEvent: RecordedTaskEvent) {
        guard eventSlots.indices.contains(eventIndex) else { return }
        eventSlots[eventIndex] = recordedEvent
        writeCompletedEventsInOrder()
    }

    /// Appends finished events to events.jsonl in the order they happened,
    /// stopping at the first one still being described.
    private func writeCompletedEventsInOrder() {
        guard !wasCancelled else { return }
        while nextEventIndexToWrite < eventSlots.count, let recordedEvent = eventSlots[nextEventIndexToWrite] {
            do {
                try RecordedTaskStore.appendEvent(recordedEvent, toTaskFolder: taskFolderURL)
            } catch {
                print("⚠️ Task recording: couldn't write an event: \(error.localizedDescription)")
            }
            nextEventIndexToWrite += 1
        }
    }

    // MARK: Clicks

    /// Where the last mouse button went down, to tell a press-drag-release
    /// through a menu from a plain click.
    private var lastMouseDownPointInCoreGraphicsCoordinates: CGPoint?

    /// A drag shorter than this (points) is a wobbly click, not a drag and
    /// drop. Menus count from 6 pt: letting go on an item is a choice.
    static let shortestDragAndDropInPoints: CGFloat = 24

    /// Letting go of the mouse away from where it was pressed. Inside an
    /// open menu (press on a file, drag into the menu that opens, let go on
    /// an item) the item is chosen on mouse up, with no click of its own.
    /// Anywhere else past a short distance it is the end of a drag and drop
    /// (a file onto a folder or app, a picture onto a wheel of choices),
    /// which replay must guide as one press-drag-release.
    private func recordMouseUpIfItChoseAMenuItem(atCoreGraphicsPoint releasePoint: CGPoint, heldModifierKeysText: String?) {
        guard isRecording, let mouseDownPoint = lastMouseDownPointInCoreGraphicsCoordinates else { return }
        lastMouseDownPointInCoreGraphicsCoordinates = nil
        let distanceFromMouseDown = hypot(releasePoint.x - mouseDownPoint.x, releasePoint.y - mouseDownPoint.y)
        guard distanceFromMouseDown > 6 else { return }
        let isReleasedInsideOpenMenu = OnScreenWindowList.currentWindows().contains(where: {
            $0.windowLayer == OnScreenWindowList.popUpMenuWindowLayer && $0.frameOnScreen.contains(releasePoint)
        })
        guard isReleasedInsideOpenMenu else {
            guard distanceFromMouseDown >= Self.shortestDragAndDropInPoints else { return }
            print("🎬 Task recording: a drag ended \(Int(distanceFromMouseDown)) pt from where it started")
            recordClick(
                atCoreGraphicsPoint: releasePoint,
                isRightClick: false,
                clickCount: 1,
                heldModifierKeysText: heldModifierKeysText,
                wasChosenByReleasingMouse: true,
                wasReleasedInsideOpenMenu: false,
                dragStartPoint: mouseDownPoint
            )
            return
        }
        // Read the item now, before the menu closes. This briefly waits on
        // the other app, at most menuReleaseMessagingTimeoutInSeconds a call.
        let menuItemReadAtRelease = RecordedControlReader.readMenuItemImmediately(atCoreGraphicsPoint: releasePoint)
        print("🎬 Task recording: a menu item was chosen by letting go of the mouse: \(menuItemReadAtRelease?.name.map { "\"\($0)\"" } ?? "couldn't read its name")")
        recordClick(
            atCoreGraphicsPoint: releasePoint,
            isRightClick: false,
            clickCount: 1,
            heldModifierKeysText: heldModifierKeysText,
            wasChosenByReleasingMouse: true,
            wasReleasedInsideOpenMenu: true,
            dragStartPoint: mouseDownPoint,
            menuItemReadAtRelease: menuItemReadAtRelease
        )
    }

    private func recordClick(
        atCoreGraphicsPoint clickPoint: CGPoint,
        isRightClick: Bool,
        clickCount: Int,
        heldModifierKeysText: String?,
        wasChosenByReleasingMouse: Bool,
        wasReleasedInsideOpenMenu: Bool = false,
        dragStartPoint: CGPoint? = nil,
        menuItemReadAtRelease: RecordedControlTarget? = nil
    ) {
        guard isRecording else { return }
        finishTypingRun()
        finishScrollRun()

        let eventIndex = reserveEventSlot()
        let secondsSinceStartAtClick = secondsSinceStart()
        let clickDate = Date()
        let windowsBeforeClick = OnScreenWindowList.currentWindows()
        let shouldCapturePictures = !isCapturingPictures
        if shouldCapturePictures {
            isCapturingPictures = true
        }

        let clickEventTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Accessibility talks to the other app and can be slow; keep it
            // off the main thread. The screen capture runs at the same time.
            let controlReadingTask = Task.detached(priority: .userInitiated) {
                RecordedControlReader.readControl(atCoreGraphicsPoint: clickPoint)
            }
            var snapshot: ScreenContextSnapshot?
            if shouldCapturePictures {
                snapshot = try? await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: self.neverSendListEntries)
                self.isCapturingPictures = false
            }
            var controlReading = await controlReadingTask.value
            // An app busy opening a menu may not answer yet; ask once more.
            if controlReading.target == nil {
                try? await Task.sleep(nanoseconds: 250_000_000)
                controlReading = await Task.detached(priority: .userInitiated) {
                    RecordedControlReader.readControl(atCoreGraphicsPoint: clickPoint)
                }.value
            }

            // Never keep details of windows the user never wants sent.
            let isInWindowLeftOutOfCapture = snapshot?.windowsLeftOutOfCapture.contains(where: {
                $0.frameInCoreGraphicsCoordinates.contains(clickPoint)
            }) ?? false

            var clickEvent = RecordedTaskEvent(
                kind: isRightClick ? .rightClick : .click,
                secondsSinceStart: secondsSinceStartAtClick,
                applicationName: controlReading.applicationName,
                applicationBundleIdentifier: controlReading.applicationBundleIdentifier
            )
            clickEvent.clickCount = clickCount
            clickEvent.clickPointOnScreen = clickPoint
            clickEvent.heldModifierKeys = heldModifierKeysText
            if wasChosenByReleasingMouse {
                clickEvent.wasChosenByReleasingMouse = true
                clickEvent.dragStartPointOnScreen = dragStartPoint
            }
            // A click inside a menu that was already open is choosing a
            // menu item, even when Accessibility couldn't name it.
            clickEvent.clickedInsideOpenMenu = wasReleasedInsideOpenMenu || windowsBeforeClick.contains(where: {
                $0.windowLayer == OnScreenWindowList.popUpMenuWindowLayer && $0.frameOnScreen.contains(clickPoint)
            })
            if clickEvent.applicationName == nil {
                let frontApplication = NSWorkspace.shared.frontmostApplication
                clickEvent.applicationName = frontApplication?.localizedName
                clickEvent.applicationBundleIdentifier = frontApplication?.bundleIdentifier
            }
            if clickEvent.clickedInsideOpenMenu == true {
                print("🎬 Task recording: click \(eventIndex + 1) was inside an open menu")
            }
            if isInWindowLeftOutOfCapture {
                clickEvent.wasInWindowLeftOutOfCapture = true
            } else {
                clickEvent.windowTitle = controlReading.windowTitle
                clickEvent.target = controlReading.target
                // If the menu closed before Accessibility answered, it named
                // whatever was under the menu, which replay must not click.
                if clickEvent.clickedInsideOpenMenu == true, controlReading.target?.role != "AXMenuItem" {
                    clickEvent.target = nil
                }
                if let menuItemReadAtRelease {
                    clickEvent.target = menuItemReadAtRelease
                }
                if let windowFrameOnScreen = controlReading.windowFrameOnScreen {
                    clickEvent.clickPointInWindow = CGPoint(
                        x: clickPoint.x - windowFrameOnScreen.minX,
                        y: clickPoint.y - windowFrameOnScreen.minY
                    )
                }
                if let snapshot, controlReading.target?.isSecureField != true {
                    let pictureFileNames = await self.savePictures(
                        eventNumber: eventIndex + 1,
                        clickPoint: clickPoint,
                        windowFrameOnScreen: controlReading.windowFrameOnScreen,
                        snapshot: snapshot
                    )
                    clickEvent.clickCropFileName = pictureFileNames.clickCropFileName
                    clickEvent.clickPointInClickPicture = pictureFileNames.clickPointInClickPicture
                    clickEvent.windowThumbnailFileName = pictureFileNames.windowThumbnailFileName
                }
            }

            // The post-click check: what changed once the app reacted.
            let elapsedSinceClick = Date().timeIntervalSince(self.recordingStartDate) - secondsSinceStartAtClick
            let remainingWait = Self.afterClickObservationDelayInSeconds - elapsedSinceClick
            if remainingWait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingWait * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            if !isInWindowLeftOutOfCapture {
                clickEvent.afterClick = OnScreenWindowList.afterClickObservation(
                    windowsBeforeClick: windowsBeforeClick,
                    windowsAfterClick: OnScreenWindowList.currentWindows(),
                    frontApplication: NSWorkspace.shared.frontmostApplication
                )
            }

            // Skills v2: words near the click, a tight picture of the
            // control, the window after the step, and what changed.
            if !isInWindowLeftOutOfCapture, let snapshot, controlReading.target?.isSecureField != true {
                clickEvent = await self.addingSkillObservations(
                    to: clickEvent,
                    eventNumber: eventIndex + 1,
                    clickPoint: clickPoint,
                    clickDate: clickDate,
                    windowFrameOnScreen: controlReading.windowFrameOnScreen,
                    beforeSnapshot: snapshot
                )
            }
            guard !Task.isCancelled else { return }

            self.fillEventSlot(eventIndex, with: clickEvent)
            print("🎬 Task recording: step \(eventIndex + 1) \(RecordedTaskStepBuilder.automaticInstruction(kind: clickEvent.kind, target: clickEvent.target, clickCount: clickCount, recordedEvent: clickEvent))"
                  + (clickEvent.afterClick?.descriptionForPeople.map { " → \($0)" } ?? ""))
        }
        pendingEventTasks.append(clickEventTask)
    }

    /// Writes the picture around the click and the window picture, each
    /// with secrets and left-out windows covered. Returns the file names
    /// that were written.
    private func savePictures(
        eventNumber: Int,
        clickPoint: CGPoint,
        windowFrameOnScreen: CGRect?,
        snapshot: ScreenContextSnapshot
    ) async -> (clickCropFileName: String?, clickPointInClickPicture: CGPoint?, windowThumbnailFileName: String?) {
        guard let displayIndex = snapshot.capturedDisplays.firstIndex(where: {
            $0.displayFrameInCoreGraphicsCoordinates.contains(clickPoint)
        }) else { return (nil, nil, nil) }
        let capturedDisplay = snapshot.capturedDisplays[displayIndex]
        let displayOrigin = capturedDisplay.displayFrameInCoreGraphicsCoordinates.origin
        let displaySizeInPoints = capturedDisplay.displayFrameInCoreGraphicsCoordinates.size
        let clickPointOnDisplay = CGPoint(x: clickPoint.x - displayOrigin.x, y: clickPoint.y - displayOrigin.y)

        let leftOutAreasOnDisplay = snapshot.leftOutWindowAreas
            .filter { $0.displayIndex == displayIndex }
            .map(\.frameInDisplayPointsTopLeftOrigin)

        var clickCropFileName: String?
        let clickArea = TaskRecordingPictureMaker.areaCentered(
            on: clickPointOnDisplay,
            size: TaskRecordingPictureMaker.clickPictureSizeInPoints,
            insideDisplayOfSize: displaySizeInPoints
        )
        if let pictureFileName = await saveCoveredPicture(
            of: clickArea,
            from: capturedDisplay,
            leftOutAreasOnDisplay: leftOutAreasOnDisplay,
            maximumLongEdgeInPixels: TaskRecordingPictureMaker.clickPictureMaximumLongEdgeInPixels,
            pictureFileName: RecordedTaskStore.pictureFileName(eventNumber: eventNumber, pictureKind: "click")
        ) {
            clickCropFileName = pictureFileName
        }

        var windowThumbnailFileName: String?
        if let windowFrameOnScreen {
            let windowAreaOnDisplay = windowFrameOnScreen
                .offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y)
                .intersection(CGRect(origin: .zero, size: displaySizeInPoints))
            if !windowAreaOnDisplay.isNull, windowAreaOnDisplay.width > 20, windowAreaOnDisplay.height > 20,
               let pictureFileName = await saveCoveredPicture(
                of: windowAreaOnDisplay,
                from: capturedDisplay,
                leftOutAreasOnDisplay: leftOutAreasOnDisplay,
                maximumLongEdgeInPixels: TaskRecordingPictureMaker.windowPictureMaximumLongEdgeInPixels,
                pictureFileName: RecordedTaskStore.pictureFileName(eventNumber: eventNumber, pictureKind: "window")
               ) {
                windowThumbnailFileName = pictureFileName
            }
        }
        let clickPointInClickPicture = CGPoint(x: clickPointOnDisplay.x - clickArea.minX, y: clickPointOnDisplay.y - clickArea.minY)
        return (clickCropFileName, clickCropFileName == nil ? nil : clickPointInClickPicture, windowThumbnailFileName)
    }

    private func saveCoveredPicture(
        of areaOnDisplay: CGRect,
        from capturedDisplay: ScreenContextCapturedDisplay,
        leftOutAreasOnDisplay: [CGRect],
        maximumLongEdgeInPixels: Int,
        pictureFileName: String
    ) async -> String? {
        guard let pictureImage = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(
            of: areaOnDisplay,
            from: capturedDisplay
        ) else { return nil }
        let pictureSizeInPoints = areaOnDisplay.size
        let taskFolderURL = self.taskFolderURL

        // Text recognition runs off the main thread.
        let coveredPicture = await Task.detached(priority: .utility) { () -> TaskRecordingPictureBox? in
            let secretAreas = await SensitiveScreenAreaDetector.findSensitiveTextAreas(in: [
                SensitiveTextRecognitionInput(displayIndex: 0, displayImage: pictureImage, displaySizeInPoints: pictureSizeInPoints)
            ]).map(\.frameInDisplayPointsTopLeftOrigin)
            let leftOutAreasInPicture = leftOutAreasOnDisplay.compactMap { leftOutArea -> CGRect? in
                let overlap = leftOutArea.intersection(areaOnDisplay)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return nil }
                return overlap.offsetBy(dx: -areaOnDisplay.minX, dy: -areaOnDisplay.minY)
            }
            let areasToCover = secretAreas + leftOutAreasInPicture
            guard let coveredImage = TaskRecordingPictureMaker.coveringAreas(
                areasToCover, in: pictureImage, pictureSizeInPoints: pictureSizeInPoints
            ) else { return nil }
            return TaskRecordingPictureBox(image: coveredImage, coveredAreaCount: areasToCover.count)
        }.value

        guard let coveredPicture,
              let encodedPicture = ScreenContextImageBuilder.makeResizedJPEG(
                from: coveredPicture.image,
                maximumLongEdgeInPixels: maximumLongEdgeInPixels
              ) else { return nil }
        do {
            try RecordedTaskStore.writePicture(encodedPicture.jpegData, named: pictureFileName, toTaskFolder: taskFolderURL)
        } catch {
            print("⚠️ Task recording: couldn't save \(pictureFileName): \(error.localizedDescription)")
            return nil
        }
        if coveredPicture.coveredAreaCount > 0 {
            print("🎬 Task recording: covered \(coveredPicture.coveredAreaCount) area(s) in \(pictureFileName)")
        }
        return pictureFileName
    }

    // MARK: Skills v2 Observations

    /// Adds what skills v2 keeps about a click: the words under it and the
    /// nearest readable words with the click's offset from them (to find
    /// controls Accessibility can't name), a tight picture of the control,
    /// a picture of the window after the step settled, and what the step
    /// changed (text that appeared or went away, files it created, the
    /// part of the window that changed). Pictures are covered like the
    /// others; text that looks like a secret is never kept.
    private func addingSkillObservations(
        to clickEvent: RecordedTaskEvent,
        eventNumber: Int,
        clickPoint: CGPoint,
        clickDate: Date,
        windowFrameOnScreen: CGRect?,
        beforeSnapshot: ScreenContextSnapshot
    ) async -> RecordedTaskEvent {
        var observedEvent = clickEvent
        guard let displayIndexBefore = beforeSnapshot.capturedDisplays.firstIndex(where: {
            $0.displayFrameInCoreGraphicsCoordinates.contains(clickPoint)
        }) else { return observedEvent }
        let displayBefore = beforeSnapshot.capturedDisplays[displayIndexBefore]
        let displayFrame = displayBefore.displayFrameInCoreGraphicsCoordinates
        let displayBounds = CGRect(origin: .zero, size: displayFrame.size)
        let clickPointOnDisplay = CGPoint(x: clickPoint.x - displayFrame.minX, y: clickPoint.y - displayFrame.minY)
        let leftOutAreasBefore = beforeSnapshot.leftOutWindowAreas
            .filter { $0.displayIndex == displayIndexBefore }
            .map(\.frameInDisplayPointsTopLeftOrigin)

        // 1. Words under and near the click.
        let clickAreaOnDisplay = TaskRecordingPictureMaker.areaCentered(
            on: clickPointOnDisplay,
            size: TaskRecordingPictureMaker.clickPictureSizeInPoints,
            insideDisplayOfSize: displayFrame.size
        )
        if let clickAreaImage = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(of: clickAreaOnDisplay, from: displayBefore) {
            let clickAreaOnScreen = clickAreaOnDisplay.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY)
            let clickAreaPicture = SkillPictureBox(image: clickAreaImage)
            let textLinesNearClick = await Task.detached(priority: .utility) {
                ScreenTextReader.textLines(in: clickAreaPicture.image, showingAreaOnScreen: clickAreaOnScreen, isAccurate: true)
            }.value
            let textLinesWithoutSecrets = textLinesNearClick.filter { textLine in
                SensitiveTextFinder.findSensitiveText(in: textLine.text).isEmpty
                    && !leftOutAreasBefore.contains(where: {
                        $0.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY).intersects(textLine.frameOnScreen)
                    })
            }
            observedEvent.textUnderClick = RecordedTextAnchorFinder.textUnderClick(among: textLinesWithoutSecrets, clickPointOnScreen: clickPoint)
            observedEvent.textAnchor = RecordedTextAnchorFinder.nearestAnchor(among: textLinesWithoutSecrets, clickPointOnScreen: clickPoint)
        }

        // 2. A tight picture of the control itself (or the spot clicked).
        var controlFrameOnScreen = CGRect(x: clickPoint.x - 36, y: clickPoint.y - 18, width: 72, height: 36)
        if let recordedControlFrame = clickEvent.target?.frameOnScreen,
           recordedControlFrame.width >= 6, recordedControlFrame.height >= 6,
           recordedControlFrame.width <= 420, recordedControlFrame.height <= 220 {
            controlFrameOnScreen = recordedControlFrame
        }
        let targetAreaOnDisplay = controlFrameOnScreen
            .insetBy(dx: -8, dy: -8)
            .offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
            .intersection(displayBounds)
        if !targetAreaOnDisplay.isNull, targetAreaOnDisplay.width > 8, targetAreaOnDisplay.height > 8 {
            observedEvent.targetPictureFileName = await saveCoveredPicture(
                of: targetAreaOnDisplay,
                from: displayBefore,
                leftOutAreasOnDisplay: leftOutAreasBefore,
                maximumLongEdgeInPixels: 480,
                pictureFileName: RecordedTaskStore.pictureFileName(eventNumber: eventNumber, pictureKind: "target")
            )
        }

        // 3. The screen after the step: the window clicked in plus whatever
        //    is in front now (a dialog, a sheet, a new window).
        guard !Task.isCancelled,
              let afterSnapshot = try? await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries),
              let displayIndexAfter = afterSnapshot.capturedDisplays.firstIndex(where: {
                  $0.displayFrameInCoreGraphicsCoordinates == displayFrame
              }) else { return observedEvent }
        let displayAfter = afterSnapshot.capturedDisplays[displayIndexAfter]
        var comparedAreaOnScreen = windowFrameOnScreen ?? displayFrame
        if let frontWindowAfter = afterSnapshot.visibleWindows.first(where: { $0.isFrontmostApplicationTopWindow }),
           frontWindowAfter.fullFrameInCoreGraphicsCoordinates.intersects(displayFrame) {
            comparedAreaOnScreen = comparedAreaOnScreen.union(frontWindowAfter.fullFrameInCoreGraphicsCoordinates)
        }
        comparedAreaOnScreen = comparedAreaOnScreen.intersection(displayFrame)
        guard !comparedAreaOnScreen.isNull, comparedAreaOnScreen.width > 20, comparedAreaOnScreen.height > 20 else { return observedEvent }
        let comparedAreaOnDisplay = comparedAreaOnScreen.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        let leftOutAreasAfter = afterSnapshot.leftOutWindowAreas
            .filter { $0.displayIndex == displayIndexAfter }
            .map(\.frameInDisplayPointsTopLeftOrigin)
        observedEvent.afterPictureFileName = await saveCoveredPicture(
            of: comparedAreaOnDisplay,
            from: displayAfter,
            leftOutAreasOnDisplay: leftOutAreasAfter,
            maximumLongEdgeInPixels: TaskRecordingPictureMaker.windowPictureMaximumLongEdgeInPixels,
            pictureFileName: RecordedTaskStore.pictureFileName(eventNumber: eventNumber, pictureKind: "after")
        )

        // 4. Files the step made, given a moment to appear.
        let secondsLeftToWaitForFiles = Self.createdFileWaitInSeconds - Date().timeIntervalSince(clickDate)
        if secondsLeftToWaitForFiles > 0 {
            try? await Task.sleep(nanoseconds: UInt64(secondsLeftToWaitForFiles * 1_000_000_000))
        }
        let newlyCreatedFiles = fileCreationWatcher.createdFiles(since: clickDate.addingTimeInterval(-0.2))
            .filter { !filePathsCreditedToSteps.contains($0.path) }
        for newlyCreatedFile in newlyCreatedFiles {
            filePathsCreditedToSteps.insert(newlyCreatedFile.path)
        }
        let createdFileNames = newlyCreatedFiles.map(\.fileName)

        // 5. What changed, compared on the same area of both captures.
        guard let comparedImageBefore = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(of: comparedAreaOnDisplay, from: displayBefore),
              let comparedImageAfter = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(of: comparedAreaOnDisplay, from: displayAfter) else {
            if !createdFileNames.isEmpty {
                observedEvent.observedChange = StepObservedChange(createdFileNames: createdFileNames)
            }
            return observedEvent
        }
        let pictureBefore = SkillPictureBox(image: comparedImageBefore)
        let pictureAfter = SkillPictureBox(image: comparedImageAfter)
        let windowOriginOnScreen = (windowFrameOnScreen ?? comparedAreaOnScreen).origin
        let leftOutAreasOnScreen = (leftOutAreasBefore + leftOutAreasAfter).map {
            $0.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY)
        }
        var observedChange = await Task.detached(priority: .utility) {
            StepChangeMeasurer.observedChange(
                before: pictureBefore,
                after: pictureAfter,
                areaOnScreen: comparedAreaOnScreen,
                windowOriginOnScreen: windowOriginOnScreen,
                createdFileNames: createdFileNames
            )
        }.value
        // Text in a left-out window or that looks like a secret is dropped.
        let changedAreaOnScreen = observedChange.changedAreaInWindow?.offsetBy(dx: windowOriginOnScreen.x, dy: windowOriginOnScreen.y)
        let changedAreaIsInLeftOutWindow = changedAreaOnScreen.map { changedArea in
            leftOutAreasOnScreen.contains(where: { $0.intersects(changedArea) })
        } ?? false
        if changedAreaIsInLeftOutWindow {
            observedChange.appearedTextLines = []
            observedChange.disappearedTextLines = []
        }
        observedChange.appearedTextLines = observedChange.appearedTextLines.filter { SensitiveTextFinder.findSensitiveText(in: $0).isEmpty }
        observedChange.disappearedTextLines = observedChange.disappearedTextLines.filter { SensitiveTextFinder.findSensitiveText(in: $0).isEmpty }
        if !observedChange.isEmpty {
            observedEvent.observedChange = observedChange
            print("🎬 Task recording: step \(eventNumber) changed: \(observedChange.descriptionForPeople ?? "part of the window")")
        }
        return observedEvent
    }

    // MARK: Keys

    private func recordKeyDown(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        characters: String?,
        charactersIgnoringModifiers: String?
    ) {
        guard isRecording else { return }
        finishScrollRun()
        let hasControl = modifierFlags.contains(.control)
        let hasOption = modifierFlags.contains(.option)
        let hasCommand = modifierFlags.contains(.command)
        let hasShift = modifierFlags.contains(.shift)

        // Control+Option is Clicky's push-to-talk; keys pressed with it
        // aren't part of the task.
        if hasControl && hasOption { return }

        if hasCommand || hasControl {
            finishTypingRun()
            let keyName = RecordedKeyDescription.keyNameForShortcut(
                keyCode: keyCode,
                charactersIgnoringModifiers: charactersIgnoringModifiers
            )
            var shortcutEvent = makeKeyEvent(kind: .shortcut)
            shortcutEvent.shortcutText = RecordedKeyDescription.shortcutText(
                keyName: keyName,
                hasControl: hasControl,
                hasOption: hasOption,
                hasShift: hasShift,
                hasCommand: hasCommand
            )
            fillEventSlot(reserveEventSlot(), with: shortcutEvent)
            print("🎬 Task recording: shortcut \(shortcutEvent.shortcutText ?? "")")
            return
        }

        if RecordedKeyDescription.deletingKeyCodes.contains(keyCode) {
            if currentTypingEventIndex != nil {
                currentTypingCharacterCount = max(0, currentTypingCharacterCount - 1)
            }
            return
        }

        // Space types a character; the other named keys are steps.
        if let namedKey = RecordedKeyDescription.namedKeysByKeyCode[keyCode], keyCode != 49 {
            finishTypingRun()
            var keyPressEvent = makeKeyEvent(kind: .keyPress)
            keyPressEvent.keyName = namedKey
            fillEventSlot(reserveEventSlot(), with: keyPressEvent)
            return
        }

        // Plain typing: count characters only, never keep them.
        guard let characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return }

        let frontApplication = NSWorkspace.shared.frontmostApplication
        if currentTypingEventIndex != nil,
           currentTypingApplication?.processIdentifier != frontApplication?.processIdentifier {
            finishTypingRun()
        }
        if currentTypingEventIndex == nil {
            currentTypingEventIndex = reserveEventSlot()
            currentTypingCharacterCount = 0
            currentTypingApplication = frontApplication
            currentTypingFieldReadTask = Task.detached(priority: .userInitiated) {
                RecordedControlReader.readFocusedField()
            }
        }
        currentTypingCharacterCount += characters.count
    }

    private func makeKeyEvent(kind: RecordedTaskEventKind) -> RecordedTaskEvent {
        let frontApplication = NSWorkspace.shared.frontmostApplication
        return RecordedTaskEvent(
            kind: kind,
            secondsSinceStart: secondsSinceStart(),
            applicationName: frontApplication?.localizedName,
            applicationBundleIdentifier: frontApplication?.bundleIdentifier
        )
    }

    /// Closes the typing run in progress, if any, as one typing event.
    // MARK: Scrolling

    /// Scrolling in progress: one run per direction and place, cut by a
    /// pause, a click, a key or a change of direction.
    private struct ScrollRun {
        let startPoint: CGPoint
        var horizontalDistanceInPoints: Double = 0
        var verticalDistanceInPoints: Double = 0
        /// Reserved once the run is long enough to be a step.
        var eventIndex: Int?
        var secondsSinceStartAtStart: Double
        var controlReadingTask: Task<RecordedControlReading, Never>?
    }
    private var currentScrollRun: ScrollRun?
    private var scrollRunIdleTask: Task<Void, Never>?

    /// Shorter scrolls (a nudge, a stray touch) are not steps.
    static let shortestRecordedScrollInPoints: Double = 40
    static let scrollRunPauseInSeconds: Double = 0.9

    private func recordScroll(horizontalDeltaInPoints: Double, verticalDeltaInPoints: Double, atCoreGraphicsPoint pointerPoint: CGPoint) {
        guard isRecording, horizontalDeltaInPoints != 0 || verticalDeltaInPoints != 0 else { return }
        if let currentScrollRun {
            let pointerMovedFromStart = hypot(pointerPoint.x - currentScrollRun.startPoint.x, pointerPoint.y - currentScrollRun.startPoint.y)
            let turnedAround = TaskRecordingScrollRules.isTurningAround(
                runHorizontalDistance: currentScrollRun.horizontalDistanceInPoints,
                runVerticalDistance: currentScrollRun.verticalDistanceInPoints,
                horizontalDelta: horizontalDeltaInPoints,
                verticalDelta: verticalDeltaInPoints
            )
            if pointerMovedFromStart > 120 || turnedAround {
                finishScrollRun()
            }
        }
        if currentScrollRun == nil {
            currentScrollRun = ScrollRun(startPoint: pointerPoint, secondsSinceStartAtStart: secondsSinceStart())
        }
        currentScrollRun?.horizontalDistanceInPoints += horizontalDeltaInPoints
        currentScrollRun?.verticalDistanceInPoints += verticalDeltaInPoints

        if let runSoFar = currentScrollRun, runSoFar.eventIndex == nil,
           max(abs(runSoFar.horizontalDistanceInPoints), abs(runSoFar.verticalDistanceInPoints)) >= Self.shortestRecordedScrollInPoints {
            finishTypingRun()
            currentScrollRun?.eventIndex = reserveEventSlot()
            let scrollStartPoint = runSoFar.startPoint
            currentScrollRun?.controlReadingTask = Task.detached(priority: .userInitiated) {
                RecordedControlReader.readControl(atCoreGraphicsPoint: scrollStartPoint)
            }
        }

        scrollRunIdleTask?.cancel()
        scrollRunIdleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.scrollRunPauseInSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finishScrollRun()
        }
    }

    private func finishScrollRun() {
        guard let finishedScrollRun = currentScrollRun else { return }
        currentScrollRun = nil
        scrollRunIdleTask?.cancel()
        scrollRunIdleTask = nil
        guard let scrollEventIndex = finishedScrollRun.eventIndex else { return }
        let scrollDirection = TaskRecordingScrollRules.direction(
            horizontalDistance: finishedScrollRun.horizontalDistanceInPoints,
            verticalDistance: finishedScrollRun.verticalDistanceInPoints
        )
        let scrollDistance = max(abs(finishedScrollRun.horizontalDistanceInPoints), abs(finishedScrollRun.verticalDistanceInPoints))

        let scrollEventTask = Task { @MainActor [weak self] in
            let controlReading = await finishedScrollRun.controlReadingTask?.value
            var scrollEvent = RecordedTaskEvent(
                kind: .scroll,
                secondsSinceStart: finishedScrollRun.secondsSinceStartAtStart,
                applicationName: controlReading?.applicationName ?? NSWorkspace.shared.frontmostApplication?.localizedName,
                applicationBundleIdentifier: controlReading?.applicationBundleIdentifier
            )
            scrollEvent.windowTitle = controlReading?.windowTitle
            scrollEvent.target = controlReading?.target
            scrollEvent.clickPointOnScreen = finishedScrollRun.startPoint
            scrollEvent.scrollDirection = scrollDirection
            scrollEvent.scrollDistanceInPoints = (scrollDistance).rounded()
            self?.fillEventSlot(scrollEventIndex, with: scrollEvent)
            print("🎬 Task recording: scrolled \(scrollDirection) about \(Int(scrollDistance)) pt")
        }
        pendingEventTasks.append(scrollEventTask)
    }

    private func finishTypingRun() {
        guard let typingEventIndex = currentTypingEventIndex else { return }
        let typedCharacterCount = currentTypingCharacterCount
        let typingApplication = currentTypingApplication
        let fieldReadTask = currentTypingFieldReadTask
        let typingSecondsSinceStart = secondsSinceStart()
        currentTypingEventIndex = nil
        currentTypingCharacterCount = 0
        currentTypingApplication = nil
        currentTypingFieldReadTask = nil

        let typingEventTask = Task { @MainActor [weak self] in
            let focusedField = await fieldReadTask?.value
            var typingEvent = RecordedTaskEvent(
                kind: .typing,
                secondsSinceStart: typingSecondsSinceStart,
                applicationName: typingApplication?.localizedName,
                applicationBundleIdentifier: typingApplication?.bundleIdentifier
            )
            typingEvent.target = focusedField
            typingEvent.typedFieldName = focusedField?.name ?? focusedField?.anchorLabelText
            typingEvent.typedCharacterCount = typedCharacterCount
            typingEvent.typedIntoSecureField = focusedField?.isSecureField ?? false
            self?.fillEventSlot(typingEventIndex, with: typingEvent)
            print("🎬 Task recording: typed \(typedCharacterCount) character(s) into \(typingEvent.typedFieldName ?? "a field")")
        }
        pendingEventTasks.append(typingEventTask)
    }
}

// MARK: - Scroll Rules

nonisolated enum TaskRecordingScrollRules {

    /// The way the view moved through the content. Scroll deltas say how
    /// the content moved (negative y: content moved up, so the view went
    /// further down), the same whatever the natural scrolling setting.
    static func direction(horizontalDistance: Double, verticalDistance: Double) -> String {
        if abs(verticalDistance) >= abs(horizontalDistance) {
            return verticalDistance < 0 ? "down" : "up"
        }
        return horizontalDistance < 0 ? "right" : "left"
    }

    /// A clear push the other way on the run's main axis starts a new run.
    static func isTurningAround(runHorizontalDistance: Double, runVerticalDistance: Double, horizontalDelta: Double, verticalDelta: Double) -> Bool {
        if abs(runVerticalDistance) >= abs(runHorizontalDistance) {
            return abs(runVerticalDistance) > 10 && verticalDelta * runVerticalDistance < 0 && abs(verticalDelta) > 2
        }
        return abs(runHorizontalDistance) > 10 && horizontalDelta * runHorizontalDistance < 0 && abs(horizontalDelta) > 2
    }
}
