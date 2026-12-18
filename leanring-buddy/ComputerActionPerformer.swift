//
//  ComputerActionPerformer.swift
//  leanring-buddy
//
//  "Do it for me", the hands and eyes: reads the front window through
//  Accessibility into a numbered outline the model can point at, and does
//  the actions (press or click a control, type by pasting, press keys,
//  scroll, open an app or a web address). The rules live in
//  ComputerActions.swift; CompanionManager runs the loop and flies the
//  blue cursor to each control before it is used.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - The front window, as the model sees it

/// One control in the outline. The element stays usable from any thread.
nonisolated struct ComputerActionElement: @unchecked Sendable {
    let number: Int
    let element: AXUIElement
    let role: String
    let subrole: String?
    let name: String
    let value: String?
    let frameInCoreGraphicsCoordinates: CGRect
    let isOnScreen: Bool
    let isFocused: Bool

    var isSecureTextField: Bool { subrole == (kAXSecureTextFieldSubrole as String) }

    var isTextInput: Bool {
        ComputerActionScreenReader.textInputRoles.contains(role)
    }

    /// Text areas (message and email bodies) take many lines; Return there
    /// may send.
    var isMultiLineTextInput: Bool { role == (kAXTextAreaRole as String) }

    /// The words the model reads, like "search field" or "link".
    var readableRoleName: String {
        ComputerActionScreenReader.readableRoleName(role: role, subrole: subrole)
    }
}

nonisolated struct ComputerActionWindowReading: @unchecked Sendable {
    let applicationName: String
    let bundleIdentifier: String
    let processIdentifier: pid_t
    let windowTitle: String
    let pageAddress: URL?
    let isWebBrowser: Bool
    let windowFrameInCoreGraphicsCoordinates: CGRect?
    let elements: [ComputerActionElement]
    /// The numbered outline sent to the model.
    let outlineText: String
    /// Set when the window is on the never-send list; nothing else is read.
    let leftOutReason: String?
    let focusedElementRole: String?
    let focusedElementIsMultiLineTextInput: Bool
    /// The run's control numbers after this look, for the next look (so a
    /// control keeps its number while it stays; ComputerActionOutlineChanges.swift).
    let elementNumbering: ComputerActionElementNumbering

    func element(numbered elementNumber: Int) -> ComputerActionElement? {
        elements.first { $0.number == elementNumber }
    }
}

nonisolated enum ComputerActionScreenReader {

    static let maximumNumberedElementCount = 220
    static let maximumOutlineCharacterCount = 14_000

    static let textInputRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String, "AXSearchField",
    ]

    /// Roles a person can click, press or type into.
    static let actionableRoles: Set<String> = [
        kAXButtonRole as String, "AXLink", kAXTextFieldRole as String, kAXTextAreaRole as String,
        kAXComboBoxRole as String, kAXCheckBoxRole as String, kAXRadioButtonRole as String,
        kAXPopUpButtonRole as String, kAXMenuButtonRole as String, kAXMenuItemRole as String,
        kAXRowRole as String, kAXSliderRole as String, kAXDisclosureTriangleRole as String,
        "AXTab", "AXSearchField", kAXMenuBarItemRole as String, "AXSwitch", "AXToggle",
    ]

    static let webBrowserBundleIdentifiers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox",
    ]

    static func readableRoleName(role: String, subrole: String?) -> String {
        if subrole == "AXSearchField" { return "search field" }
        if subrole == (kAXSecureTextFieldSubrole as String) { return "password field" }
        if subrole == "AXSwitch" { return "switch" }
        if subrole == "AXTabButton" { return "tab" }
        switch role {
        case "AXButton": return "button"
        case "AXLink": return "link"
        case "AXTextField": return "text field"
        case "AXTextArea": return "text box"
        case "AXComboBox": return "combo box"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio button"
        case "AXPopUpButton": return "pop-up menu"
        case "AXMenuButton": return "menu button"
        case "AXMenuItem": return "menu item"
        case "AXMenuBarItem": return "menu"
        case "AXRow": return "row"
        case "AXSlider": return "slider"
        case "AXTab": return "tab"
        case "AXSearchField": return "search field"
        default: return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    /// Reads the front app's front window (and any open menu) in reading
    /// order. Runs off the main thread; every Accessibility call has a
    /// short timeout so a busy app can't hang Clicky.
    /// `elementNumbering` carries the numbers given in the run's earlier
    /// looks, so a control that is still there keeps its number.
    static func readFrontWindow(
        neverSendEntries: [String],
        elementNumbering earlierElementNumbering: ComputerActionElementNumbering = ComputerActionElementNumbering(),
        timeBudgetInSeconds: TimeInterval = 1.6
    ) -> ComputerActionWindowReading? {
        var elementNumbering = earlierElementNumbering
        elementNumbering.startLook()
        guard let frontApplication = NSWorkspace.shared.frontmostApplication else { return nil }
        let processIdentifier = frontApplication.processIdentifier
        let applicationName = frontApplication.localizedName ?? "the app"
        let bundleIdentifier = frontApplication.bundleIdentifier ?? ""
        let isWebBrowser = ScreenCaptureExclusion.chromiumBrowserBundleIdentifiers.contains(bundleIdentifier)
            || webBrowserBundleIdentifiers.contains(bundleIdentifier)

        func leftOutReading(reason: String, windowTitle: String) -> ComputerActionWindowReading {
            ComputerActionWindowReading(
                applicationName: applicationName, bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier,
                windowTitle: windowTitle, pageAddress: nil, isWebBrowser: isWebBrowser,
                windowFrameInCoreGraphicsCoordinates: nil, elements: [], outlineText: "(hidden: \(reason))",
                leftOutReason: reason, focusedElementRole: nil, focusedElementIsMultiLineTextInput: false,
                elementNumbering: earlierElementNumbering
            )
        }

        // Clicky itself in front (just launched from Xcode, or its panel
        // was clicked): its own windows are never read or sent, and reading
        // its menus from this background thread trips AppKit's main-menu
        // check. The model sees that no app is in front and can open one.
        if bundleIdentifier == Bundle.main.bundleIdentifier {
            return ComputerActionWindowReading(
                applicationName: "none (no app window is in front)", bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier,
                windowTitle: "", pageAddress: nil, isWebBrowser: false,
                windowFrameInCoreGraphicsCoordinates: nil, elements: [], outlineText: "(no app window is in front; open_app or open_url to start)",
                leftOutReason: nil, focusedElementRole: nil, focusedElementIsMultiLineTextInput: false,
                elementNumbering: earlierElementNumbering
            )
        }

        for neverSendEntry in neverSendEntries where !NeverSendList.isWebsiteEntry(neverSendEntry) {
            if NeverSendList.appEntry(neverSendEntry, matchesApplicationName: applicationName, bundleIdentifier: bundleIdentifier) {
                return leftOutReading(reason: "\(applicationName) is on the never-send list", windowTitle: "")
            }
        }

        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: applicationElement)
        AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: applicationElement)

        let windowElement = ReplyButtonFinder.focusedOrFirstWindow(of: applicationElement)
        let windowTitle = windowElement.flatMap { AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: $0) } ?? ""
        let windowFrame = windowElement.flatMap { AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: $0) }
        if isWebBrowser, ScreenCaptureExclusion.isPrivateBrowsingWindowTitle(windowTitle) {
            return leftOutReading(reason: "it's a private browsing window", windowTitle: "")
        }

        let focusedElement = focusedElement(of: applicationElement)
        let focusedElementRole = focusedElement.flatMap { AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: $0) }

        // Open menus (a context menu, a menu bar menu) come first: they
        // sit on top of everything.
        var rootElements: [AXUIElement] = AccessibilityElementReading.children(of: applicationElement).filter { childElement in
            AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: childElement) == (kAXMenuRole as String)
        }
        if let windowElement { rootElements.append(windowElement) }
        guard !rootElements.isEmpty else { return nil }

        // Display bounds in Core Graphics coordinates (top-left origin),
        // read without AppKit since this runs off the main thread.
        var activeDisplayCount: UInt32 = 0
        var activeDisplayIdentifiers = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &activeDisplayIdentifiers, &activeDisplayCount)
        let visibleScreenFrames = activeDisplayIdentifiers.prefix(Int(activeDisplayCount)).map { CGDisplayBounds($0) }

        struct ElementToVisit {
            let element: AXUIElement
            /// Text inside a button or link is its name, so it isn't
            /// listed again as page text.
            let isInsideNamedControl: Bool
        }

        let deadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var elementsToVisit: [ElementToVisit] = rootElements.reversed().map { ElementToVisit(element: $0, isInsideNamedControl: false) }
        var numberedElements: [ComputerActionElement] = []
        var outlineLines: [String] = []
        var outlineCharacterCount = 0
        var visitedElementCount = 0
        var pageAddress: URL?
        var leftOutWebsiteReason: String?

        while let elementToVisit = elementsToVisit.popLast(),
              visitedElementCount < 15_000,
              outlineCharacterCount < maximumOutlineCharacterCount,
              Date() < deadline {
            visitedElementCount += 1
            let element = elementToVisit.element
            AccessibilityElementReading.setShortMessagingTimeout(on: element)
            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""
            let subrole = AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: element)

            if role == "AXWebArea", let webAreaAddress = AccessibilityElementReading.urlAttribute("AXURL", of: element) {
                pageAddress = pageAddress ?? webAreaAddress
                if neverSendEntries.contains(where: { NeverSendList.isWebsiteEntry($0) && NeverSendList.websiteEntry($0, matchesAddress: webAreaAddress) }) {
                    leftOutWebsiteReason = "\(webAreaAddress.host ?? "this site") is on the never-send list"
                    break
                }
            }

            var childrenAreInsideNamedControl = elementToVisit.isInsideNamedControl
            if actionableRoles.contains(role), numberedElements.count < maximumNumberedElementCount,
               let elementFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
               elementFrame.width >= 2, elementFrame.height >= 2 {
                let elementName = controlName(of: element, role: role)
                let isSecureField = subrole == (kAXSecureTextFieldSubrole as String)
                var elementValue: String?
                if !isSecureField, textInputRoles.contains(role) || [kAXCheckBoxRole as String, kAXRadioButtonRole as String, kAXSliderRole as String, kAXPopUpButtonRole as String].contains(role) {
                    elementValue = shortValue(of: element)
                }
                // Nameless groups of nothing aren't worth a number.
                if !elementName.isEmpty || textInputRoles.contains(role) {
                    let isOnScreen = visibleScreenFrames.contains { $0.intersects(elementFrame) }
                        && (windowFrame.map { $0.insetBy(dx: -2, dy: -2).intersects(elementFrame) } ?? true)
                    let isFocused = focusedElement.map { CFEqual($0, element) } ?? false
                    let numberedElement = ComputerActionElement(
                        number: elementNumbering.number(forRole: role, subrole: subrole, name: elementName),
                        element: element,
                        role: role,
                        subrole: subrole,
                        name: elementName,
                        value: elementValue,
                        frameInCoreGraphicsCoordinates: elementFrame,
                        isOnScreen: isOnScreen,
                        isFocused: isFocused
                    )
                    numberedElements.append(numberedElement)
                    let outlineLine = outlineLine(for: numberedElement)
                    outlineLines.append(outlineLine)
                    outlineCharacterCount += outlineLine.count + 1
                    if !elementName.isEmpty { childrenAreInsideNamedControl = true }
                }
            } else if role == (kAXStaticTextRole as String) || role == "AXHeading" {
                if !elementToVisit.isInsideNamedControl {
                    let textValue = (role == "AXHeading"
                        ? AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: element)
                        : AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: element))?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    // Lines with a card number, key or code are left out.
                    if !textValue.isEmpty, SensitiveTextFinder.findSensitiveText(in: textValue).isEmpty {
                        let outlineLine = (role == "AXHeading" ? "# " : "  ") + String(textValue.prefix(400))
                        outlineLines.append(outlineLine)
                        outlineCharacterCount += outlineLine.count + 1
                    }
                }
                if role == (kAXStaticTextRole as String) { continue }
            }

            // Password fields' insides are never read.
            if subrole == (kAXSecureTextFieldSubrole as String) { continue }
            let childElements = AccessibilityElementReading.children(of: element)
            elementsToVisit.append(contentsOf: childElements.reversed().map {
                ElementToVisit(element: $0, isInsideNamedControl: childrenAreInsideNamedControl)
            })
        }

        if let leftOutWebsiteReason {
            return leftOutReading(reason: leftOutWebsiteReason, windowTitle: windowTitle)
        }

        // The app's menu bar, so jobs like "convert this to png" can go
        // through File > Export the way a person would. Only the top
        // titles, plus the items of a menu that is open right now (and of
        // an open submenu inside it): closed menus would flood the list.
        let menuBarLines = appendMenuBarElements(
            of: applicationElement,
            to: &numberedElements,
            elementNumbering: &elementNumbering,
            focusedElement: focusedElement,
            visibleScreenFrames: visibleScreenFrames
        )
        if !menuBarLines.isEmpty {
            outlineLines.append("Menu bar:")
            outlineLines.append(contentsOf: menuBarLines)
        }

        var headerLines: [String] = ["App: \(applicationName)"]
        if !windowTitle.isEmpty { headerLines.append("Window: \(windowTitle)") }
        if let pageAddress { headerLines.append("Page address: \(pageAddress.absoluteString.prefix(300))") }
        if let focusedNumberedElement = numberedElements.first(where: \.isFocused) {
            headerLines.append("Has focus: [\(focusedNumberedElement.number)]")
        } else if let focusedElementRole {
            headerLines.append("Has focus: a \(readableRoleName(role: focusedElementRole, subrole: nil)) not in the list")
        }
        if outlineCharacterCount >= maximumOutlineCharacterCount || numberedElements.count >= maximumNumberedElementCount {
            outlineLines.append("(outline cut short; scroll to see more)")
        }
        print("🤖 Do it: read \(applicationName) (\(visitedElementCount) elements, \(numberedElements.count) numbered, \(outlineCharacterCount) characters)")

        return ComputerActionWindowReading(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: processIdentifier,
            windowTitle: windowTitle,
            pageAddress: pageAddress,
            isWebBrowser: isWebBrowser,
            windowFrameInCoreGraphicsCoordinates: windowFrame,
            elements: numberedElements,
            outlineText: (headerLines + outlineLines).joined(separator: "\n"),
            leftOutReason: nil,
            focusedElementRole: focusedElementRole,
            focusedElementIsMultiLineTextInput: focusedElementRole == (kAXTextAreaRole as String),
            elementNumbering: elementNumbering
        )
    }

    /// Numbers the menu bar titles (and an open menu's items) after the
    /// window's controls and returns their outline lines.
    private static func appendMenuBarElements(
        of applicationElement: AXUIElement,
        to numberedElements: inout [ComputerActionElement],
        elementNumbering: inout ComputerActionElementNumbering,
        focusedElement: AXUIElement?,
        visibleScreenFrames: [CGRect]
    ) -> [String] {
        var menuBarReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXMenuBarAttribute as CFString, &menuBarReference) == .success,
              let menuBarReference,
              CFGetTypeID(menuBarReference) == AXUIElementGetTypeID() else { return [] }
        let menuBarElement = menuBarReference as! AXUIElement
        AccessibilityElementReading.setShortMessagingTimeout(on: menuBarElement)

        var menuBarLines: [String] = []

        func isSelected(_ element: AXUIElement) -> Bool {
            var selectedReference: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedAttribute as CFString, &selectedReference) == .success else { return false }
            return (selectedReference as? Bool) == true
        }

        func addNumberedElement(_ element: AXUIElement, role: String, indent: String) -> Bool {
            guard numberedElements.count < maximumNumberedElementCount + 60 else { return false }
            let elementName = controlName(of: element, role: role)
            guard !elementName.isEmpty,
                  let elementFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
                  elementFrame.width >= 2, elementFrame.height >= 2 else { return true }
            let elementSubrole = AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: element)
            let numberedElement = ComputerActionElement(
                number: elementNumbering.number(forRole: role, subrole: elementSubrole, name: elementName),
                element: element,
                role: role,
                subrole: elementSubrole,
                name: elementName,
                value: nil,
                frameInCoreGraphicsCoordinates: elementFrame,
                isOnScreen: visibleScreenFrames.contains { $0.intersects(elementFrame) },
                isFocused: focusedElement.map { CFEqual($0, element) } ?? false
            )
            numberedElements.append(numberedElement)
            menuBarLines.append(indent + outlineLine(for: numberedElement))
            return true
        }

        /// Items of an open menu; an open submenu inside it is listed too.
        func addItems(ofOpenMenuUnder parentElement: AXUIElement, indent: String, depth: Int) {
            guard depth <= 2 else { return }
            for menuElement in AccessibilityElementReading.children(of: parentElement)
            where AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: menuElement) == (kAXMenuRole as String) {
                for menuItemElement in AccessibilityElementReading.children(of: menuElement) {
                    AccessibilityElementReading.setShortMessagingTimeout(on: menuItemElement)
                    guard AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: menuItemElement) == (kAXMenuItemRole as String) else { continue }
                    guard addNumberedElement(menuItemElement, role: kAXMenuItemRole as String, indent: indent) else { return }
                    if isSelected(menuItemElement) {
                        addItems(ofOpenMenuUnder: menuItemElement, indent: indent + "  ", depth: depth + 1)
                    }
                }
            }
        }

        for menuBarItemElement in AccessibilityElementReading.children(of: menuBarElement) {
            AccessibilityElementReading.setShortMessagingTimeout(on: menuBarItemElement)
            guard AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: menuBarItemElement) == (kAXMenuBarItemRole as String) else { continue }
            guard addNumberedElement(menuBarItemElement, role: kAXMenuBarItemRole as String, indent: "") else { break }
            if isSelected(menuBarItemElement) {
                addItems(ofOpenMenuUnder: menuBarItemElement, indent: "  ", depth: 1)
            }
        }
        return menuBarLines
    }

    static func outlineLine(for numberedElement: ComputerActionElement) -> String {
        var outlineLine = "[\(numberedElement.number)] \(numberedElement.readableRoleName)"
        if !numberedElement.name.isEmpty {
            outlineLine += " \u{201C}\(numberedElement.name.prefix(120))\u{201D}"
        }
        if let elementValue = numberedElement.value, !elementValue.isEmpty {
            outlineLine += " value: \u{201C}\(elementValue.prefix(160))\u{201D}"
        }
        if numberedElement.isFocused { outlineLine += " (focused)" }
        if !numberedElement.isOnScreen { outlineLine += " (off screen)" }
        return outlineLine
    }

    /// Title, description, placeholder or help; else the first text inside
    /// (a link's words, a row's first cell).
    private static func controlName(of element: AXUIElement, role: String) -> String {
        for attributeName in [kAXTitleAttribute as String, kAXDescriptionAttribute as String, "AXPlaceholderValue", kAXHelpAttribute as String] {
            if let attributeText = AccessibilityElementReading.stringAttribute(attributeName, of: element)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !attributeText.isEmpty {
                return String(attributeText.prefix(200))
            }
        }
        if textInputRoles.contains(role) { return "" }
        return firstTextInside(element, depthLeft: 4) ?? ""
    }

    private static func firstTextInside(_ element: AXUIElement, depthLeft: Int) -> String? {
        guard depthLeft > 0 else { return nil }
        var collectedWords: [String] = []
        for childElement in AccessibilityElementReading.children(of: element).prefix(6) {
            AccessibilityElementReading.setShortMessagingTimeout(on: childElement)
            let childRole = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: childElement)
            if childRole == (kAXStaticTextRole as String),
               let childText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: childElement)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !childText.isEmpty {
                collectedWords.append(childText)
            } else if childRole == (kAXImageRole as String),
                      let imageDescription = AccessibilityElementReading.stringAttribute(kAXDescriptionAttribute, of: childElement),
                      !imageDescription.isEmpty {
                collectedWords.append(imageDescription)
            } else if let nestedText = firstTextInside(childElement, depthLeft: depthLeft - 1) {
                collectedWords.append(nestedText)
            }
            if collectedWords.joined(separator: " ").count > 100 { break }
        }
        let joinedText = collectedWords.joined(separator: " ")
        return joinedText.isEmpty ? nil : String(joinedText.prefix(200))
    }

    private static func shortValue(of element: AXUIElement) -> String? {
        var valueObject: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueObject) == .success,
              let valueObject else { return nil }
        if let stringValue = valueObject as? String {
            let trimmedValue = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedValue.isEmpty ? nil : String(trimmedValue.prefix(200))
        }
        if let numberValue = valueObject as? NSNumber {
            return numberValue.stringValue
        }
        return nil
    }

    private static func focusedElement(of applicationElement: AXUIElement) -> AXUIElement? {
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        return (focusedValue as! AXUIElement)
    }
}

// MARK: - Doing the actions

nonisolated enum ComputerActionPerformer {

    /// Every mouse and key event Clicky posts carries this, so Clicky's own
    /// monitors (Escape to stop, pointer hiding) can tell them apart from
    /// the user's.
    static let syntheticEventTag: Int64 = 0x434C_4B41

    /// Brings a control into view (web pages list everything, also what's
    /// scrolled away) and returns its new frame.
    static func scrollIntoViewIfNeeded(_ computerActionElement: ComputerActionElement) -> CGRect {
        guard !computerActionElement.isOnScreen else { return computerActionElement.frameInCoreGraphicsCoordinates }
        AXUIElementPerformAction(computerActionElement.element, "AXScrollToVisible" as CFString)
        Thread.sleep(forTimeInterval: 0.35)
        return AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: computerActionElement.element)
            ?? computerActionElement.frameInCoreGraphicsCoordinates
    }

    /// Presses a control. Web pages often only react to a real mouse
    /// click, so in a browser (and for rows, which have no press) Clicky
    /// clicks the middle of it; elsewhere it uses the Accessibility press
    /// and clicks only if that fails.
    static func press(
        _ computerActionElement: ComputerActionElement,
        frameInCoreGraphicsCoordinates: CGRect,
        clickCount: Int,
        isInWebBrowser: Bool
    ) -> Bool {
        let prefersRealClick = isInWebBrowser || clickCount > 1 || computerActionElement.role == (kAXRowRole as String)
        let clickPoint = CGPoint(x: frameInCoreGraphicsCoordinates.midX, y: frameInCoreGraphicsCoordinates.midY)
        if !prefersRealClick {
            AccessibilityElementReading.setShortMessagingTimeout(on: computerActionElement.element)
            if AXUIElementPerformAction(computerActionElement.element, kAXPressAction as CFString) == .success {
                return true
            }
        }
        if isPointOnAnyScreen(clickPoint) {
            return clickRealMouse(atCoreGraphicsPoint: clickPoint, clickCount: clickCount)
        }
        return AXUIElementPerformAction(computerActionElement.element, kAXPressAction as CFString) == .success
    }

    /// Puts the text cursor in a field: a click in browsers, else focus
    /// through Accessibility (a click when the app refuses).
    static func focusTextField(_ computerActionElement: ComputerActionElement, frameInCoreGraphicsCoordinates: CGRect, isInWebBrowser: Bool) {
        if !isInWebBrowser,
           AXUIElementSetAttributeValue(computerActionElement.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
            return
        }
        let clickPoint = CGPoint(x: frameInCoreGraphicsCoordinates.midX, y: frameInCoreGraphicsCoordinates.midY)
        if isPointOnAnyScreen(clickPoint) {
            _ = clickRealMouse(atCoreGraphicsPoint: clickPoint, clickCount: 1)
        } else {
            AXUIElementSetAttributeValue(computerActionElement.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// A real click (or double click), then the mouse goes back where the
    /// user left it. The blue cursor is what moves on screen.
    @discardableResult
    static func clickRealMouse(atCoreGraphicsPoint clickPoint: CGPoint, clickCount: Int) -> Bool {
        let mouseLocationBeforeClick = CGEvent(source: nil)?.location
        let eventSource = CGEventSource(stateID: .combinedSessionState)
        for clickIndex in 1...max(1, min(clickCount, 3)) {
            guard let mouseDown = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: clickPoint, mouseButton: .left),
                  let mouseUp = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: clickPoint, mouseButton: .left) else {
                return false
            }
            for mouseEvent in [mouseDown, mouseUp] {
                mouseEvent.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                mouseEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            }
            mouseDown.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.03)
            mouseUp.post(tap: .cghidEventTap)
            if clickIndex < clickCount { Thread.sleep(forTimeInterval: 0.08) }
        }
        if let mouseLocationBeforeClick {
            Thread.sleep(forTimeInterval: 0.05)
            CGWarpMouseCursorPosition(mouseLocationBeforeClick)
        }
        return true
    }

    static func pressKeys(_ keyCombination: ComputerActionKeyCombination) {
        let eventSource = CGEventSource(stateID: .combinedSessionState)
        guard let keyDownEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCombination.keyCode, keyDown: true),
              let keyUpEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCombination.keyCode, keyDown: false) else {
            return
        }
        // Only the asked-for modifiers, so the still-held push-to-talk keys
        // can't turn Return into Control+Option+Return.
        keyDownEvent.flags = keyCombination.modifierFlags
        keyUpEvent.flags = keyCombination.modifierFlags
        keyDownEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        keyUpEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        keyDownEvent.post(tap: .cgSessionEventTap)
        keyUpEvent.post(tap: .cgSessionEventTap)
    }

    /// Scrolls whatever is under the point. Five steps of 120 pixels is
    /// about two thirds of a screen; instant commands ("scroll down a
    /// bit") pass fewer or more.
    static func scroll(atCoreGraphicsPoint scrollPoint: CGPoint, direction: ComputerActionScrollDirection, scrollStepCount: Int = 5) {
        let mouseLocationBeforeScroll = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(scrollPoint)
        Thread.sleep(forTimeInterval: 0.05)
        let scrollStepInPixels: Int32 = 120
        for _ in 0..<max(1, scrollStepCount) {
            let verticalPixels: Int32
            let horizontalPixels: Int32
            switch direction {
            case .down: (verticalPixels, horizontalPixels) = (-scrollStepInPixels, 0)
            case .up: (verticalPixels, horizontalPixels) = (scrollStepInPixels, 0)
            case .right: (verticalPixels, horizontalPixels) = (0, -scrollStepInPixels)
            case .left: (verticalPixels, horizontalPixels) = (0, scrollStepInPixels)
            }
            guard let scrollEvent = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: verticalPixels,
                wheel2: horizontalPixels,
                wheel3: 0
            ) else { continue }
            scrollEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            scrollEvent.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.03)
        }
        if let mouseLocationBeforeScroll {
            CGWarpMouseCursorPosition(mouseLocationBeforeScroll)
        }
    }

    static func isPointOnAnyScreen(_ coreGraphicsPoint: CGPoint) -> Bool {
        var displayCount: UInt32 = 0
        var displayIdentifier: CGDirectDisplayID = 0
        return CGGetDisplaysWithPoint(coreGraphicsPoint, 1, &displayIdentifier, &displayCount) == .success && displayCount > 0
    }
}

// MARK: - Opening apps and pages

@MainActor
enum ComputerActionAppOpener {

    /// Short names people say for apps whose real names differ.
    private static let applicationNameAliases: [String: String] = [
        "chrome": "Google Chrome", "vs code": "Visual Studio Code", "vscode": "Visual Studio Code",
        "settings": "System Settings", "system preferences": "System Settings", "word": "Microsoft Word",
        "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook",
        "teams": "Microsoft Teams", "mail app": "Mail", "apple mail": "Mail", "itunes": "Music",
        "apple music": "Music", "facetime": "FaceTime", "terminal app": "Terminal",
    ]

    private static let applicationFolders: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    /// Opens (or brings forward) an app by name. Returns its real name.
    static func openApplication(named spokenApplicationName: String) async -> String? {
        let trimmedName = spokenApplicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".app", with: "")
        let wantedName = applicationNameAliases[trimmedName.lowercased()] ?? trimmedName
        let wantedNameLowercased = wantedName.lowercased()

        // Already running: bring it forward.
        let runningApplications = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let runningApplication = runningApplications.first(where: { ($0.localizedName ?? "").lowercased() == wantedNameLowercased })
            ?? runningApplications.first(where: { ($0.localizedName ?? "").lowercased().contains(wantedNameLowercased) }),
           let applicationURL = runningApplication.bundleURL {
            return await openApplication(at: applicationURL) ? runningApplication.localizedName : nil
        }

        guard let applicationURL = findInstalledApplication(named: wantedNameLowercased) else { return nil }
        let didOpen = await openApplication(at: applicationURL)
        return didOpen ? applicationURL.deletingPathExtension().lastPathComponent : nil
    }

    /// Opens a web page in the browser in front, or else the default
    /// browser.
    static func openWebAddress(_ webAddress: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let frontApplication = NSWorkspace.shared.frontmostApplication,
           let frontBundleIdentifier = frontApplication.bundleIdentifier,
           ScreenCaptureExclusion.chromiumBrowserBundleIdentifiers.contains(frontBundleIdentifier)
            || ComputerActionScreenReader.webBrowserBundleIdentifiers.contains(frontBundleIdentifier),
           let browserURL = frontApplication.bundleURL {
            do {
                _ = try await NSWorkspace.shared.open([webAddress], withApplicationAt: browserURL, configuration: configuration)
                return true
            } catch {
                print("⚠️ Do it: couldn't open \(webAddress) in the front browser: \(error)")
                return NSWorkspace.shared.open(webAddress)
            }
        }
        return NSWorkspace.shared.open(webAddress)
    }

    private static func openApplication(at applicationURL: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            return true
        } catch {
            print("⚠️ Do it: couldn't open \(applicationURL.lastPathComponent): \(error)")
            return false
        }
    }

    private static func findInstalledApplication(named wantedNameLowercased: String) -> URL? {
        var looseMatch: URL?
        for applicationFolder in applicationFolders {
            guard let folderContents = try? FileManager.default.contentsOfDirectory(at: applicationFolder, includingPropertiesForKeys: nil) else { continue }
            for applicationURL in folderContents where applicationURL.pathExtension == "app" {
                let applicationName = applicationURL.deletingPathExtension().lastPathComponent.lowercased()
                if applicationName == wantedNameLowercased { return applicationURL }
                if looseMatch == nil, applicationName.contains(wantedNameLowercased) || wantedNameLowercased.contains(applicationName) && applicationName.count >= 4 {
                    looseMatch = applicationURL
                }
            }
        }
        return looseMatch
    }
}
