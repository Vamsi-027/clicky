//
//  SensitiveAccessibilityFieldFinder.swift
//  leanring-buddy
//
//  Auto-hide, layer 2: asks the apps on screen where their secret fields
//  are, through Accessibility (the same description of buttons, labels and
//  fields that VoiceOver reads). This finds secrets by what the app says
//  they are, not by how the text looks, and gives exact frames:
//
//  - Password boxes are marked as secure text fields (native apps, and
//    <input type="password"> in Safari and Chrome).
//  - A field whose own label says what it holds ("Password", "API key",
//    "Recovery code") is covered once it has a value, even after the
//    password is revealed and the field is no longer a secure one.
//  - The value shown right of, or right under, a "Password" label (how
//    web vaults like Zoho Vault show a revealed password) is found with the
//    same layout rule as the text recognition, using the exact text and
//    frames the app reports instead of what Vision read from pixels.
//  - Short pieces of text are run through the same pattern checks as the
//    text recognition (card numbers, keys, codes).
//
//  Some apps describe their contents poorly (games, canvas apps, Electron
//  apps that keep their tree off), so the text recognition in
//  SensitiveScreenAreaDetector stays on as the backup. Both run at key
//  release, in parallel, while speech-to-text finishes.
//

import ApplicationServices
import CoreGraphics
import Foundation

/// One window to read, handed to the background scan.
nonisolated struct AccessibilityScanWindow: Sendable {
    let owningProcessIdentifier: pid_t
    let isChromiumBrowser: Bool
    /// Index into ScreenContextSnapshot.capturedDisplays.
    let displayIndex: Int
    /// The whole window frame, used to find the matching Accessibility window.
    let fullFrameInCoreGraphicsCoordinates: CGRect
    /// The part of the window on that display.
    let frameOnDisplayInCoreGraphicsCoordinates: CGRect
    /// Top-left corner of the display, to turn global points into display points.
    let displayOriginInCoreGraphicsCoordinates: CGPoint
    /// Frames of the windows in front of this one, so areas they cover
    /// aren't boxed (that would hide the window the user is asking about).
    let framesOfWindowsInFrontInCoreGraphicsCoordinates: [CGRect]
}

/// One element read from an app: its text, its own label, and where it is.
nonisolated struct AccessibilityTextElement: Sendable {
    let role: String
    let isSecureTextField: Bool
    /// The value (field contents or static text).
    let valueText: String
    /// The element's own title, description, placeholder and identifier,
    /// joined. For a field this usually says what it holds.
    let ownLabelText: String
    let frameInCoreGraphicsCoordinates: CGRect
}

nonisolated enum SensitiveAccessibilityFieldFinder {

    /// The whole scan stops after this long. It runs in parallel with the
    /// text recognition, which takes about as long.
    static let timeBudgetInSeconds: TimeInterval = 0.6

    /// Front windows first; windows further back rarely show much.
    static let maximumWindowsToScan = 6

    /// Big web pages have thousands of elements; stop walking one window
    /// after this many.
    static let maximumElementsVisitedPerWindow = 2500

    /// Longer text (a document, a code file) isn't covered whole: the text
    /// recognition covers just the matching characters there.
    static let longestTextCoveredWhole = 300

    private static let attributesReadPerElement: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
        kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXIdentifier",
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute
    ]

    /// A field whose own label contains one of these holds a secret.
    nonisolated(unsafe) private static let secretFieldLabelPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:password|passcode|passphrase|secret|api[ _\-]?key|access[ _\-]?key|access[ _\-]?token|auth[ _\-]?token|private[ _\-]?key|recovery[ _\-]?(?:code|key)|backup[ _\-]?codes?|seed[ _\-]?phrase|security[ _\-]?answer|one[ \-]time[ _\-]?code|verification[ _\-]?code|cvv|cvc|security[ _\-]?code)\b"#
    )

    // MARK: Scanning

    /// Reads the windows and returns the areas to cover. Call off the main
    /// thread.
    static func findSensitiveFieldAreas(in scanWindows: [AccessibilityScanWindow]) -> [SensitiveScreenArea] {
        let scanDeadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var sensitiveFieldAreas: [SensitiveScreenArea] = []
        var applicationElementByProcessIdentifier: [pid_t: AXUIElement] = [:]
        var accessibilityWindowsByProcessIdentifier: [pid_t: [AXUIElement]] = [:]

        for scanWindow in scanWindows.prefix(maximumWindowsToScan) {
            guard Date() < scanDeadline else {
                print("🔒 Auto-hide: Accessibility scan ran out of time, the text recognition covers the rest")
                break
            }

            let applicationElement = applicationElementByProcessIdentifier[scanWindow.owningProcessIdentifier]
                ?? AXUIElementCreateApplication(scanWindow.owningProcessIdentifier)
            applicationElementByProcessIdentifier[scanWindow.owningProcessIdentifier] = applicationElement
            AccessibilityElementReading.setShortMessagingTimeout(on: applicationElement)
            if scanWindow.isChromiumBrowser {
                AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: applicationElement)
            }

            let accessibilityWindows = accessibilityWindowsByProcessIdentifier[scanWindow.owningProcessIdentifier]
                ?? AccessibilityElementReading.windows(of: applicationElement)
            accessibilityWindowsByProcessIdentifier[scanWindow.owningProcessIdentifier] = accessibilityWindows

            guard let accessibilityWindow = accessibilityWindows.first(where: { accessibilityWindow in
                guard let accessibilityWindowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: accessibilityWindow) else { return false }
                return AccessibilityElementReading.windowNumber(
                    matching: accessibilityWindowFrame,
                    in: [0: scanWindow.fullFrameInCoreGraphicsCoordinates]
                ) != nil
            }) else { continue }

            let textElements = readTextElements(
                inWindow: accessibilityWindow,
                visibleFrameInCoreGraphicsCoordinates: scanWindow.frameOnDisplayInCoreGraphicsCoordinates,
                deadline: scanDeadline
            )

            for sensitiveFrame in sensitiveFrames(in: textElements) {
                let partOnDisplay = sensitiveFrame.frameInCoreGraphicsCoordinates
                    .insetBy(dx: -SensitiveScreenAreaDetector.paddingAroundHiddenTextInPoints,
                             dy: -SensitiveScreenAreaDetector.paddingAroundHiddenTextInPoints)
                    .intersection(scanWindow.frameOnDisplayInCoreGraphicsCoordinates)
                guard !partOnDisplay.isNull, partOnDisplay.width > 0, partOnDisplay.height > 0 else { continue }

                let visibleParts = SensitiveWindowFinder.visibleParts(
                    of: partOnDisplay,
                    belowWindowFrames: scanWindow.framesOfWindowsInFrontInCoreGraphicsCoordinates
                )
                for visiblePart in visibleParts {
                    sensitiveFieldAreas.append(SensitiveScreenArea(
                        kind: sensitiveFrame.kind,
                        displayIndex: scanWindow.displayIndex,
                        frameInDisplayPointsTopLeftOrigin: visiblePart.offsetBy(
                            dx: -scanWindow.displayOriginInCoreGraphicsCoordinates.x,
                            dy: -scanWindow.displayOriginInCoreGraphicsCoordinates.y
                        )
                    ))
                }
            }
        }
        return sensitiveFieldAreas
    }

    /// Walks one window's elements, skipping anything outside the visible
    /// part of the window (scrolled away), and keeps the ones with text or
    /// that are password fields.
    private static func readTextElements(
        inWindow accessibilityWindow: AXUIElement,
        visibleFrameInCoreGraphicsCoordinates: CGRect,
        deadline: Date
    ) -> [AccessibilityTextElement] {
        var textElements: [AccessibilityTextElement] = []
        var elementsToVisit: [AXUIElement] = [accessibilityWindow]
        var visitedElementCount = 0

        while let element = elementsToVisit.popLast(),
              visitedElementCount < maximumElementsVisitedPerWindow,
              Date() < deadline {
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)

            // One round trip to the app for all the attributes.
            var attributeValuesArray: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(
                element,
                attributesReadPerElement as CFArray,
                AXCopyMultipleAttributeOptions(rawValue: 0),
                &attributeValuesArray
            ) == .success, let attributeValues = attributeValuesArray as? [AnyObject],
                  attributeValues.count == attributesReadPerElement.count else { continue }

            // Missing attributes come back as AXValue errors, which the
            // casts below turn into nil.
            let role = attributeValues[0] as? String ?? ""
            let subrole = attributeValues[1] as? String ?? ""
            let valueText = attributeValues[2] as? String ?? ""
            let ownLabelText = [attributeValues[3], attributeValues[4], attributeValues[5], attributeValues[6]]
                .compactMap { $0 as? String }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let elementFrame = AccessibilityElementReading.frame(
                fromPositionValue: attributeValues[7],
                sizeValue: attributeValues[8]
            )

            // Skip whole branches that are scrolled out of view. Containers
            // without a frame are still walked.
            if let elementFrame, elementFrame.width > 0, elementFrame.height > 0,
               !elementFrame.intersects(visibleFrameInCoreGraphicsCoordinates) {
                continue
            }

            let isSecureTextField = subrole == (kAXSecureTextFieldSubrole as String)
            if let elementFrame, elementFrame.width > 0, elementFrame.height > 0,
               isSecureTextField || !valueText.isEmpty || !ownLabelText.isEmpty {
                textElements.append(AccessibilityTextElement(
                    role: role,
                    isSecureTextField: isSecureTextField,
                    valueText: valueText,
                    ownLabelText: ownLabelText,
                    frameInCoreGraphicsCoordinates: elementFrame
                ))
            }

            if let childElements = attributeValues[9] as? [AXUIElement] {
                // Reversed so popLast visits them in reading order.
                elementsToVisit.append(contentsOf: childElements.reversed())
            }
        }
        return textElements
    }

    // MARK: Rules

    /// The rules, kept free of Accessibility calls so they can be unit
    /// tested with made-up elements. Returns global frames.
    static func sensitiveFrames(in textElements: [AccessibilityTextElement]) -> [(kind: SensitiveScreenAreaKind, frameInCoreGraphicsCoordinates: CGRect)] {
        var sensitiveFrames: [(kind: SensitiveScreenAreaKind, frameInCoreGraphicsCoordinates: CGRect)] = []
        var alreadyCoveredElementIndices: Set<Int> = []

        func cover(_ elementIndex: Int, as kind: SensitiveScreenAreaKind) {
            guard !alreadyCoveredElementIndices.contains(elementIndex) else { return }
            alreadyCoveredElementIndices.insert(elementIndex)
            sensitiveFrames.append((kind, textElements[elementIndex].frameInCoreGraphicsCoordinates))
        }

        for (elementIndex, textElement) in textElements.enumerated() {
            // Password boxes, filled or not.
            if textElement.isSecureTextField {
                cover(elementIndex, as: .passwordField)
                continue
            }

            let trimmedValueText = textElement.valueText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedValueText.isEmpty, trimmedValueText.count <= longestTextCoveredWhole else { continue }

            // A field labeled as a secret, with something in it.
            if isTextHoldingRole(textElement.role),
               containsSecretFieldLabel(textElement.ownLabelText),
               SecretLabelLayoutFinder.couldBeSecretValue(trimmedValueText) {
                cover(elementIndex, as: .labeledSecretField)
                continue
            }

            // Card numbers, keys, codes in short text.
            if !SensitiveTextFinder.findSensitiveText(in: trimmedValueText).isEmpty {
                cover(elementIndex, as: .secretKeyOrToken)
            }
        }

        // A value right of or under a "Password" label, using the text and
        // frames the app reports.
        let textElementIndicesWithText = textElements.indices.filter { elementIndex in
            !textElements[elementIndex].isSecureTextField
                && !textElements[elementIndex].valueText.isEmpty
                && textElements[elementIndex].valueText.count <= longestTextCoveredWhole
        }
        let textLines = textElementIndicesWithText.map { elementIndex in
            RecognizedTextLine(
                text: textElements[elementIndex].valueText,
                frameInDisplayPointsTopLeftOrigin: textElements[elementIndex].frameInCoreGraphicsCoordinates
            )
        }
        for textLineIndex in SecretLabelLayoutFinder.indicesOfValuesNextToSecretLabels(in: textLines) {
            cover(textElementIndicesWithText[textLineIndex], as: .valueNextToSecretLabel)
        }

        return sensitiveFrames
    }

    static func containsSecretFieldLabel(_ ownLabelText: String) -> Bool {
        secretFieldLabelPattern.firstMatch(in: ownLabelText, range: NSRange(ownLabelText.startIndex..., in: ownLabelText)) != nil
    }

    private static func isTextHoldingRole(_ role: String) -> Bool {
        role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String)
            || role == (kAXComboBoxRole as String) || role == (kAXStaticTextRole as String)
    }
}
