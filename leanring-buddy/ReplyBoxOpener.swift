//
//  ReplyBoxOpener.swift
//  leanring-buddy
//
//  "Write a reply to this email" when no reply box is open yet: Clicky
//  does what a person would. It finds the Reply button through
//  Accessibility (Gmail, Outlook on the web, Apple Mail, Outlook, Slack…),
//  flies the cursor to it, presses it, waits for the reply box to take
//  focus, reads the whole thread on the page (not only the part that
//  fits on screen), and then writes the reply into the box. It never
//  presses Send.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - Which requests are replies

nonisolated enum ReplyRequestDetector {

    /// "write a reply to this email", "reply to this", "draft a response
    /// to the mail", "respond to her message": a writing request about
    /// answering something. Only these may press a Reply button.
    static func isReplyRequest(_ transcript: String) -> Bool {
        guard DictationWriteRequestDetector.isWriteRequest(transcript) else { return false }
        let paddedText = " " + normalizedWords(transcript) + " "
        let replyWords = [" reply ", " respond ", " response ", " answer ", " write back "]
        return replyWords.contains { paddedText.contains($0) }
    }

    /// "reply all", "reply to all", "reply to everyone".
    static func wantsReplyAll(_ transcript: String) -> Bool {
        let paddedText = " " + normalizedWords(transcript) + " "
        return [" reply all ", " reply to all ", " reply to everyone ", " reply to everybody "]
            .contains { paddedText.contains($0) }
    }

    private static func normalizedWords(_ transcript: String) -> String {
        transcript.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined(separator: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }
}

// MARK: - Matching a Reply button by its name

nonisolated enum ReplyButtonNameMatching {

    /// How well a control's name (title or description) fits. Nil means
    /// it isn't a Reply button. "Reply" is plain reply; "Reply all" /
    /// "Reply to all" is reply all; a shortcut hint in brackets is ignored
    /// ("Reply (r)", "Reply (⌘R)"). Never "Forward", never "Send".
    static func matchScore(forControlName controlName: String, wantsReplyAll: Bool) -> Int? {
        var normalizedName = controlName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let bracketStart = normalizedName.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            normalizedName = String(normalizedName[..<bracketStart]).trimmingCharacters(in: .whitespaces)
        }
        normalizedName = normalizedName.replacingOccurrences(of: "…", with: "")
            .trimmingCharacters(in: .punctuationCharacters)
            .trimmingCharacters(in: .whitespaces)

        let plainReplyNames: Set<String> = ["reply", "reply to sender"]
        let replyAllNames: Set<String> = ["reply all", "reply to all", "reply-all"]

        if plainReplyNames.contains(normalizedName) {
            return wantsReplyAll ? 50 : 100
        }
        if replyAllNames.contains(normalizedName) {
            return wantsReplyAll ? 100 : nil
        }
        return nil
    }
}

// MARK: - Finding and pressing the button

/// One Reply button found on screen. The element stays on the thread that
/// found it until it is pressed; AXUIElement is safe to use across threads.
nonisolated struct FoundReplyButton: @unchecked Sendable {
    let element: AXUIElement
    let name: String
    let frameInCoreGraphicsCoordinates: CGRect
    let processIdentifier: pid_t
    /// Web apps sometimes ignore an Accessibility press; native apps don't,
    /// and a second click there could open a second reply window.
    let isInWebBrowser: Bool
}

nonisolated enum ReplyButtonFinder {

    private static let pressableRoles: Set<String> = [
        kAXButtonRole as String, kAXMenuButtonRole as String, "AXLink", kAXMenuItemRole as String,
    ]

    /// Walks the front app's front window. Among the Reply buttons that are
    /// on screen, the one lowest down wins: in a thread that is the one
    /// under the newest message (Gmail's big Reply button, Outlook's).
    static func findReplyButton(wantsReplyAll: Bool, timeBudgetInSeconds: TimeInterval = 1.2) -> FoundReplyButton? {
        guard let frontApplication = NSWorkspace.shared.frontmostApplication else { return nil }
        let applicationElement = AXUIElementCreateApplication(frontApplication.processIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: applicationElement)
        AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: applicationElement)

        let frontBundleIdentifier = frontApplication.bundleIdentifier ?? ""
        let isWebBrowser = ScreenCaptureExclusion.chromiumBrowserBundleIdentifiers.contains(frontBundleIdentifier)
            || ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox"].contains(frontBundleIdentifier)

        guard let windowElement = focusedOrFirstWindow(of: applicationElement) else { return nil }
        let windowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: windowElement)

        let deadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var elementsToVisit: [AXUIElement] = [windowElement]
        var visitedElementCount = 0
        var bestButton: FoundReplyButton?
        var bestScore = 0

        while !elementsToVisit.isEmpty, visitedElementCount < 8_000, Date() < deadline {
            let element = elementsToVisit.removeFirst()
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)

            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""
            if pressableRoles.contains(role) {
                let controlNames = [
                    AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: element),
                    AccessibilityElementReading.stringAttribute(kAXDescriptionAttribute, of: element),
                ].compactMap { $0 }.filter { !$0.isEmpty }

                for controlName in controlNames {
                    guard let nameScore = ReplyButtonNameMatching.matchScore(forControlName: controlName, wantsReplyAll: wantsReplyAll),
                          let buttonFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
                          buttonFrame.width > 2, buttonFrame.height > 2,
                          windowFrame.map({ $0.intersects(buttonFrame) }) ?? true else { continue }

                    // Lower on screen is newer in a thread; buttons count
                    // more than links and menu items.
                    let roleBonus = role == (kAXButtonRole as String) ? 20 : 0
                    let positionBonus = Int(buttonFrame.maxY / 10)
                    let candidateScore = nameScore * 100 + roleBonus * 10 + positionBonus
                    if candidateScore > bestScore {
                        bestScore = candidateScore
                        bestButton = FoundReplyButton(
                            element: element,
                            name: controlName,
                            frameInCoreGraphicsCoordinates: buttonFrame,
                            processIdentifier: frontApplication.processIdentifier,
                            isInWebBrowser: isWebBrowser
                        )
                    }
                    break
                }
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }
        print("⌨️ Dictation: looked at \(visitedElementCount) controls for a Reply button, \(bestButton.map { "found \"\($0.name)\"" } ?? "found none")")
        return bestButton
    }

    /// Presses the button the way Accessibility does. If the app doesn't
    /// support that, clicks its center instead.
    static func press(_ foundReplyButton: FoundReplyButton) -> Bool {
        if AXUIElementPerformAction(foundReplyButton.element, kAXPressAction as CFString) == .success {
            return true
        }
        return clickCenter(of: foundReplyButton)
    }

    /// A real mouse click on the button's center, then the mouse goes back.
    /// Some web apps (Gmail) only react to real mouse presses, not to an
    /// Accessibility press, so this is the second try.
    static func clickCenter(of foundReplyButton: FoundReplyButton) -> Bool {
        let buttonCenter = CGPoint(
            x: foundReplyButton.frameInCoreGraphicsCoordinates.midX,
            y: foundReplyButton.frameInCoreGraphicsCoordinates.midY
        )
        let mouseLocationBeforeClick = CGEvent(source: nil)?.location
        let eventSource = CGEventSource(stateID: .combinedSessionState)
        guard let mouseDown = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: buttonCenter, mouseButton: .left),
              let mouseUp = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: buttonCenter, mouseButton: .left) else {
            return false
        }
        mouseDown.post(tap: .cghidEventTap)
        mouseUp.post(tap: .cghidEventTap)
        if let mouseLocationBeforeClick {
            CGWarpMouseCursorPosition(mouseLocationBeforeClick)
        }
        return true
    }

    static func focusedOrFirstWindow(of applicationElement: AXUIElement) -> AXUIElement? {
        var focusedWindowValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(applicationElement, kAXFocusedWindowAttribute as CFString, &focusedWindowValue) == .success,
           let focusedWindowValue,
           CFGetTypeID(focusedWindowValue) == AXUIElementGetTypeID() {
            return (focusedWindowValue as! AXUIElement)
        }
        return AccessibilityElementReading.windows(of: applicationElement).first
    }
}

// MARK: - Reading the whole thread

/// The text of the page or message view in the front window, in reading
/// order: a whole email thread, including the parts scrolled off screen.
nonisolated enum WritingContextTextReader {

    static let maximumCharacterCount = 12_000

    /// Nil when the window is on the never-send list (app or website), or
    /// has no readable text.
    static func readTextOfFrontWindow(
        processIdentifier: pid_t,
        neverSendEntries: [String],
        timeBudgetInSeconds: TimeInterval = 1.0
    ) -> String? {
        let runningApplication = NSRunningApplication(processIdentifier: processIdentifier)
        let applicationName = runningApplication?.localizedName ?? ""
        let bundleIdentifier = runningApplication?.bundleIdentifier ?? ""
        for neverSendEntry in neverSendEntries where !NeverSendList.isWebsiteEntry(neverSendEntry) {
            if NeverSendList.appEntry(neverSendEntry, matchesApplicationName: applicationName, bundleIdentifier: bundleIdentifier) {
                return nil
            }
        }

        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: applicationElement)
        AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: applicationElement)
        guard let windowElement = ReplyButtonFinder.focusedOrFirstWindow(of: applicationElement) else { return nil }

        let deadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var collectedLines: [String] = []
        var collectedCharacterCount = 0
        var visitedElementCount = 0

        // Depth first keeps reading order.
        var elementsToVisit: [AXUIElement] = [windowElement]
        while let element = elementsToVisit.popLast(),
              visitedElementCount < 20_000,
              collectedCharacterCount < maximumCharacterCount,
              Date() < deadline {
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)
            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""

            if role == "AXWebArea",
               let pageAddress = AccessibilityElementReading.urlAttribute("AXURL", of: element),
               neverSendEntries.contains(where: { NeverSendList.isWebsiteEntry($0) && NeverSendList.websiteEntry($0, matchesAddress: pageAddress) }) {
                return nil
            }
            // Password fields are never read.
            if AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: element) == (kAXSecureTextFieldSubrole as String) {
                continue
            }
            if role == (kAXStaticTextRole as String),
               let lineText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: element)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !lineText.isEmpty {
                // Lines with a card number, key or code are left out, like
                // highlight text.
                if !SensitiveTextFinder.findSensitiveText(in: lineText).isEmpty { continue }
                collectedLines.append(lineText)
                collectedCharacterCount += lineText.count + 1
                continue
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element).reversed())
        }

        let joinedText = collectedLines.joined(separator: "\n")
        guard joinedText.count >= 40 else { return nil }
        return String(joinedText.prefix(maximumCharacterCount))
    }
}
