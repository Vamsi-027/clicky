//
//  SensitiveScreenAreaDetector.swift
//  leanring-buddy
//
//  Auto-hide: finds secrets on the captured screens before anything is
//  uploaded, so they can be covered with solid boxes in every image Clicky
//  sends. Runs entirely on the Mac:
//
//  - Text: Apple's on-device text recognition (Vision) reads each captured
//    display, and pattern checks find payment card numbers (with the Luhn
//    check), US Social Security numbers, IBANs (with the mod-97 check),
//    API keys and tokens, and one-time codes. Only the matching characters
//    are covered, not the whole line.
//    A value shown beside or under a "Password" / "API key" label is
//    covered too (password managers show a revealed password that way).
//  - Windows: password manager windows, both apps and web vaults found by
//    the browser tab's title (the parts not covered by other windows), and
//    notification banners are covered whole.
//
//  Email addresses and phone numbers are left visible on purpose: people
//  often ask about exactly those (an email they're reading, a contact).
//
//  This is the text layer of auto-hide. ScreenCaptureExclusion leaves
//  whole windows out of the capture; SensitiveAccessibilityFieldFinder
//  asks apps where their password and secret fields are.
//
//  Recognition starts at key release, right after the screens are captured,
//  so it runs while speech-to-text finishes instead of adding a wait.
//

import AppKit
import CoreGraphics
import Foundation
import Vision

/// Why an area is covered. Shown in the logs only.
nonisolated enum SensitiveScreenAreaKind: String, Sendable {
    case paymentCardNumber = "card number"
    case socialSecurityNumber = "Social Security number"
    case bankAccountNumber = "IBAN"
    case secretKeyOrToken = "key or token"
    case oneTimeCode = "one-time code"
    case valueNextToSecretLabel = "value next to a password label"
    case passwordManagerWindow = "password manager window"
    case notificationBanner = "notification banner"
    case passwordField = "password field"
    case labeledSecretField = "field labeled as a secret"
    case windowLeftOutOfCapture = "window left out of the capture"
}

/// One area to cover, on one captured display.
nonisolated struct SensitiveScreenArea: Sendable {
    let kind: SensitiveScreenAreaKind
    /// Index into ScreenContextSnapshot.capturedDisplays.
    let displayIndex: Int
    let frameInDisplayPointsTopLeftOrigin: CGRect
}

/// One captured display to read, handed to the background recognition.
/// Unchecked because CGImage is immutable and safe to read from any thread.
nonisolated struct SensitiveTextRecognitionInput: @unchecked Sendable {
    let displayIndex: Int
    let displayImage: CGImage
    let displaySizeInPoints: CGSize
}

// MARK: - Text On Screen

nonisolated enum SensitiveScreenAreaDetector {

    /// Extra space around each covered piece of text, in display points, so
    /// the edges of the characters don't peek out of the box.
    static let paddingAroundHiddenTextInPoints: CGFloat = 3

    /// Reads every display and returns the areas of sensitive text. Call
    /// from a background task; takes roughly 0.2 to 0.6 s per display.
    static func findSensitiveTextAreas(
        in recognitionInputs: [SensitiveTextRecognitionInput]
    ) async -> [SensitiveScreenArea] {
        await withTaskGroup(of: [SensitiveScreenArea].self) { taskGroup in
            for recognitionInput in recognitionInputs {
                taskGroup.addTask {
                    Self.findSensitiveTextAreas(onOneDisplay: recognitionInput)
                }
            }
            var allSensitiveTextAreas: [SensitiveScreenArea] = []
            for await sensitiveTextAreasOnOneDisplay in taskGroup {
                allSensitiveTextAreas.append(contentsOf: sensitiveTextAreasOnOneDisplay)
            }
            return allSensitiveTextAreas
        }
    }

    private static func findSensitiveTextAreas(
        onOneDisplay recognitionInput: SensitiveTextRecognitionInput
    ) -> [SensitiveScreenArea] {
        let wholeDisplayInPoints = CGRect(origin: .zero, size: recognitionInput.displaySizeInPoints)
        let textReading = readText(onOneDisplay: recognitionInput, insideRegionInDisplayPoints: wholeDisplayInPoints)
        return textReading.patternMatchAreas + valueNextToSecretLabelAreas(
            in: textReading.recognizedTextLines,
            displayIndex: recognitionInput.displayIndex
        )
    }

    /// Reads the text inside one region of a display (the whole display,
    /// or a band that changed since the last look, see SensitiveTextReuse.swift)
    /// and finds the pieces matching the secret patterns. Frames are in
    /// whole-display points either way. Call from a background task.
    static func readText(
        onOneDisplay recognitionInput: SensitiveTextRecognitionInput,
        insideRegionInDisplayPoints regionInDisplayPoints: CGRect
    ) -> SensitiveTextReading {
        let displaySize = recognitionInput.displaySizeInPoints
        let displayImage = recognitionInput.displayImage
        guard displaySize.width > 0, displaySize.height > 0 else {
            return SensitiveTextReading(patternMatchAreas: [], recognizedTextLines: [])
        }

        // Crop the screenshot to the region (in its own pixels). The whole
        // display is read without cropping.
        let pixelsPerPointHorizontally = CGFloat(displayImage.width) / displaySize.width
        let pixelsPerPointVertically = CGFloat(displayImage.height) / displaySize.height
        let regionInPixels = CGRect(
            x: regionInDisplayPoints.minX * pixelsPerPointHorizontally,
            y: regionInDisplayPoints.minY * pixelsPerPointVertically,
            width: regionInDisplayPoints.width * pixelsPerPointHorizontally,
            height: regionInDisplayPoints.height * pixelsPerPointVertically
        ).integral.intersection(CGRect(x: 0, y: 0, width: displayImage.width, height: displayImage.height))
        guard !regionInPixels.isEmpty else {
            return SensitiveTextReading(patternMatchAreas: [], recognizedTextLines: [])
        }
        let isWholeImage = regionInPixels.width >= CGFloat(displayImage.width) && regionInPixels.height >= CGFloat(displayImage.height)
        guard let imageToRead = isWholeImage ? displayImage : displayImage.cropping(to: regionInPixels) else {
            return SensitiveTextReading(patternMatchAreas: [], recognizedTextLines: [])
        }
        // Where the read picture sits on the display, in points.
        let readRegionInDisplayPoints = CGRect(
            x: regionInPixels.minX / pixelsPerPointHorizontally,
            y: regionInPixels.minY / pixelsPerPointVertically,
            width: regionInPixels.width / pixelsPerPointHorizontally,
            height: regionInPixels.height / pixelsPerPointVertically
        )

        let textRecognitionRequest = VNRecognizeTextRequest()
        // Accurate mode reads long keys and card numbers character by
        // character far better than fast mode. Language correction is off:
        // it would "fix" keys and codes into words.
        textRecognitionRequest.recognitionLevel = .accurate
        textRecognitionRequest.usesLanguageCorrection = false

        let imageRequestHandler = VNImageRequestHandler(cgImage: imageToRead, options: [:])
        do {
            try imageRequestHandler.perform([textRecognitionRequest])
        } catch {
            print("⚠️ Auto-hide: text recognition failed on display \(recognitionInput.displayIndex + 1): \(error)")
            return SensitiveTextReading(patternMatchAreas: [], recognizedTextLines: [])
        }

        func frameInDisplayPoints(fromNormalizedBoxBottomLeftOrigin normalizedBoxBottomLeftOrigin: CGRect) -> CGRect {
            CGRect(
                x: readRegionInDisplayPoints.minX + normalizedBoxBottomLeftOrigin.minX * readRegionInDisplayPoints.width,
                y: readRegionInDisplayPoints.minY + (1 - normalizedBoxBottomLeftOrigin.maxY) * readRegionInDisplayPoints.height,
                width: normalizedBoxBottomLeftOrigin.width * readRegionInDisplayPoints.width,
                height: normalizedBoxBottomLeftOrigin.height * readRegionInDisplayPoints.height
            ).insetBy(dx: -paddingAroundHiddenTextInPoints, dy: -paddingAroundHiddenTextInPoints)
        }

        var patternMatchAreas: [SensitiveScreenArea] = []
        var recognizedTextLines: [RecognizedTextLine] = []
        for textObservation in textRecognitionRequest.results ?? [] {
            guard let recognizedText = textObservation.topCandidates(1).first else { continue }
            let recognizedLine = recognizedText.string
            recognizedTextLines.append(RecognizedTextLine(
                text: recognizedLine,
                frameInDisplayPointsTopLeftOrigin: frameInDisplayPoints(fromNormalizedBoxBottomLeftOrigin: textObservation.boundingBox)
            ))

            for sensitiveTextMatch in SensitiveTextFinder.findSensitiveText(in: recognizedLine) {
                // Vision boxes are normalized with a bottom-left origin.
                // Fall back to the whole line if the piece has no box.
                let normalizedBoxBottomLeftOrigin = (try? recognizedText.boundingBox(for: sensitiveTextMatch.matchedRange))?.boundingBox
                    ?? textObservation.boundingBox

                patternMatchAreas.append(SensitiveScreenArea(
                    kind: sensitiveTextMatch.kind,
                    displayIndex: recognitionInput.displayIndex,
                    frameInDisplayPointsTopLeftOrigin: frameInDisplayPoints(fromNormalizedBoxBottomLeftOrigin: normalizedBoxBottomLeftOrigin)
                ))
            }
        }
        return SensitiveTextReading(patternMatchAreas: patternMatchAreas, recognizedTextLines: recognizedTextLines)
    }

    /// Password managers and settings pages show a revealed password as
    /// its own piece of text beside or under a "Password" label, with no
    /// "password:" on the same line, so the line patterns miss it.
    static func valueNextToSecretLabelAreas(
        in recognizedTextLines: [RecognizedTextLine],
        displayIndex: Int
    ) -> [SensitiveScreenArea] {
        SecretLabelLayoutFinder.indicesOfValuesNextToSecretLabels(in: recognizedTextLines).map { valueLineIndex in
            SensitiveScreenArea(
                kind: .valueNextToSecretLabel,
                displayIndex: displayIndex,
                frameInDisplayPointsTopLeftOrigin: recognizedTextLines[valueLineIndex].frameInDisplayPointsTopLeftOrigin
            )
        }
    }
}

/// What text recognition found in one region: the pieces matching the
/// secret patterns, and every line read (for the label layout rule and
/// for reusing the reading on the next look).
nonisolated struct SensitiveTextReading: Sendable {
    let patternMatchAreas: [SensitiveScreenArea]
    let recognizedTextLines: [RecognizedTextLine]
}

/// One piece of text Vision read, with where it is on the display.
nonisolated struct RecognizedTextLine: Equatable, Sendable {
    let text: String
    let frameInDisplayPointsTopLeftOrigin: CGRect
}

/// Finds secrets by layout instead of by shape: the value shown right of,
/// or right under, a label like "Password" or "API key". Kept apart from
/// Vision so it can be unit tested with made-up boxes.
nonisolated enum SecretLabelLayoutFinder {

    /// A whole piece of text that is only a secret's label ("Password",
    /// "API Key:", "Recovery code *").
    nonisolated(unsafe) private static let secretLabelPattern = try! NSRegularExpression(
        pattern: #"(?i)^(?:new |current |old |master |account |wi-?fi |app )?(?:password|passcode|passphrase|pin|secret|secret key|api key|api token|access key|access token|secret access key|private key|token|recovery code|recovery key|backup codes?|security answer|seed phrase|license key)\s*[:*]?\s*\*?$"#
    )

    /// Button and link text that often sits next to a password label and
    /// must not be mistaken for the password itself.
    private static let interfaceWordsNextToPasswords: Set<String> = [
        "show", "hide", "copy", "edit", "change", "reveal", "generate", "view",
        "forgot password?", "forgot password", "change password", "reset password",
        "show password", "hide password", "copy password", "required", "optional"
    ]

    /// How far right of the label the value may start, in label heights.
    private static let largestGapRightOfLabelInLabelHeights: CGFloat = 25
    /// How far under the label the value may start, in label heights.
    private static let largestGapUnderLabelInLabelHeights: CGFloat = 2.5

    static func isSecretLabel(_ text: String) -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        return secretLabelPattern.firstMatch(in: trimmedText, range: NSRange(trimmedText.startIndex..., in: trimmedText)) != nil
    }

    /// Text that could be the secret itself: one "word" (passwords and keys
    /// rarely contain more than a couple of spaces), not a button, not
    /// another label.
    static func couldBeSecretValue(_ text: String) -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        guard (4...200).contains(trimmedText.count) else { return false }
        guard trimmedText.filter({ $0 == " " }).count <= 2 else { return false }
        guard !interfaceWordsNextToPasswords.contains(trimmedText.lowercased()) else { return false }
        return !isSecretLabel(trimmedText)
    }

    static func indicesOfValuesNextToSecretLabels(in recognizedTextLines: [RecognizedTextLine]) -> [Int] {
        var valueLineIndices: Set<Int> = []

        for labelLine in recognizedTextLines where isSecretLabel(labelLine.text) {
            let labelFrame = labelLine.frameInDisplayPointsTopLeftOrigin
            let labelHeight = max(1, labelFrame.height)

            var nearestValueIndex: Int?
            var nearestValueDistance = CGFloat.greatestFiniteMagnitude

            for (candidateIndex, candidateLine) in recognizedTextLines.enumerated() where couldBeSecretValue(candidateLine.text) {
                let candidateFrame = candidateLine.frameInDisplayPointsTopLeftOrigin

                // Same row, to the right: the vertical middles line up.
                let isOnSameRow = abs(candidateFrame.midY - labelFrame.midY) <= labelHeight * 0.6
                let gapRightOfLabel = candidateFrame.minX - labelFrame.maxX
                if isOnSameRow && gapRightOfLabel >= -2 && gapRightOfLabel <= labelHeight * largestGapRightOfLabelInLabelHeights {
                    if gapRightOfLabel < nearestValueDistance {
                        nearestValueDistance = gapRightOfLabel
                        nearestValueIndex = candidateIndex
                    }
                    continue
                }

                // Right under the label, starting near where the label starts.
                let gapUnderLabel = candidateFrame.minY - labelFrame.maxY
                let startsNearLabelStart = abs(candidateFrame.minX - labelFrame.minX) <= max(labelFrame.width, labelHeight * 4)
                if gapUnderLabel >= -2 && gapUnderLabel <= labelHeight * largestGapUnderLabelInLabelHeights && startsNearLabelStart {
                    if gapUnderLabel < nearestValueDistance {
                        nearestValueDistance = gapUnderLabel
                        nearestValueIndex = candidateIndex
                    }
                }
            }

            if let nearestValueIndex {
                valueLineIndices.insert(nearestValueIndex)
            }
        }
        return valueLineIndices.sorted()
    }
}

/// A piece of one line of text that looks like a secret.
nonisolated struct SensitiveTextMatch {
    let kind: SensitiveScreenAreaKind
    let matchedRange: Range<String.Index>
    var matchedText: String = ""
}

/// The pattern checks, kept apart from Vision so they can be unit tested
/// with plain strings.
nonisolated enum SensitiveTextFinder {

    static func findSensitiveText(in textLine: String) -> [SensitiveTextMatch] {
        var sensitiveTextMatches: [SensitiveTextMatch] = []
        sensitiveTextMatches += findPaymentCardNumbers(in: textLine)
        sensitiveTextMatches += findMatches(of: socialSecurityNumberPattern, in: textLine, kind: .socialSecurityNumber)
        sensitiveTextMatches += findBankAccountNumbers(in: textLine)
        sensitiveTextMatches += findMatches(of: knownSecretKeyPattern, in: textLine, kind: .secretKeyOrToken)
        sensitiveTextMatches += findMatches(of: labeledSecretValuePattern, in: textLine, kind: .secretKeyOrToken, captureGroupToCover: 1)
        if firstMatch(of: oneTimeCodeContextWordPattern, in: textLine) != nil {
            sensitiveTextMatches += findMatches(of: oneTimeCodeDigitsPattern, in: textLine, kind: .oneTimeCode)
        }
        return sensitiveTextMatches
    }

    // MARK: Patterns

    /// 13 to 19 digits, optionally grouped with spaces or dashes.
    // Matching with an NSRegularExpression is thread-safe, so sharing these
    // across the background recognition tasks is fine.
    nonisolated(unsafe) private static let paymentCardNumberCandidatePattern = makeRegularExpression(#"(?<![\d])(?:\d[ \-]?){12,18}\d(?![\d])"#)

    nonisolated(unsafe) private static let socialSecurityNumberPattern = makeRegularExpression(#"(?<![\d])\d{3}-\d{2}-\d{4}(?![\d])"#)

    /// Country code, two check digits, then 11 to 30 letters or digits,
    /// optionally in groups of four.
    nonisolated(unsafe) private static let bankAccountNumberCandidatePattern = makeRegularExpression(#"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]){11,30}\b"#)

    /// Keys whose prefix says what they are: OpenAI and Anthropic, GitHub,
    /// AWS access keys, Slack, Google, Stripe, and JSON Web Tokens.
    nonisolated(unsafe) private static let knownSecretKeyPattern = makeRegularExpression(
        #"\b(?:sk-(?:ant-|proj-)?[A-Za-z0-9_\-]{20,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}|xox[abprs]-[A-Za-z0-9\-]{10,}|AIza[0-9A-Za-z_\-]{30,}|(?:sk|rk)_live_[A-Za-z0-9]{20,}|eyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,})"#
    )

    /// "api_key = …", "token: …", "password=…": only the value is covered.
    nonisolated(unsafe) private static let labeledSecretValuePattern = makeRegularExpression(
        #"(?i)\b(?:api[_ \-]?key|secret(?:[_ \-]?key)?|access[_ \-]?token|auth[_ \-]?token|token|password|passwd)\b\s*[:=]\s*["']?([^\s"']{8,})"#
    )

    /// Words that, on the same line, make a short run of digits a one-time code.
    nonisolated(unsafe) private static let oneTimeCodeContextWordPattern = makeRegularExpression(
        #"(?i)\b(?:code|otp|passcode|verification|verify|2fa|one[\- ]time)\b"#
    )

    /// Six to eight digits, or "123 456".
    nonisolated(unsafe) private static let oneTimeCodeDigitsPattern = makeRegularExpression(#"(?<![\d.,])(?:\d{6,8}|\d{3} \d{3})(?![\d.,])"#)

    // MARK: Checked Patterns

    private static func findPaymentCardNumbers(in textLine: String) -> [SensitiveTextMatch] {
        findMatches(of: paymentCardNumberCandidatePattern, in: textLine, kind: .paymentCardNumber).filter { candidateMatch in
            let digitsOnly = candidateMatch.matchedText.filter(\.isNumber)
            return (13...19).contains(digitsOnly.count) && passesLuhnCheck(digitsOnly)
        }
    }

    private static func findBankAccountNumbers(in textLine: String) -> [SensitiveTextMatch] {
        findMatches(of: bankAccountNumberCandidatePattern, in: textLine, kind: .bankAccountNumber).filter { candidateMatch in
            isValidInternationalBankAccountNumber(candidateMatch.matchedText)
        }
    }

    /// The checksum every payment card number passes. Random digit runs
    /// (order numbers, phone numbers) fail it 9 times out of 10.
    static func passesLuhnCheck(_ digitsOnly: String) -> Bool {
        let digitValues = digitsOnly.compactMap(\.wholeNumberValue)
        guard digitValues.count == digitsOnly.count, !digitValues.isEmpty else { return false }

        var checksum = 0
        for (positionFromRight, digitValue) in digitValues.reversed().enumerated() {
            if positionFromRight % 2 == 1 {
                let doubledDigitValue = digitValue * 2
                checksum += doubledDigitValue > 9 ? doubledDigitValue - 9 : doubledDigitValue
            } else {
                checksum += digitValue
            }
        }
        return checksum % 10 == 0
    }

    /// IBAN mod-97 check: move the first four characters to the end, turn
    /// letters into numbers (A = 10 … Z = 35), and the remainder by 97 must be 1.
    static func isValidInternationalBankAccountNumber(_ candidateText: String) -> Bool {
        let compactText = candidateText.replacingOccurrences(of: " ", with: "").uppercased()
        guard (15...34).contains(compactText.count) else { return false }

        let rearrangedText = String(compactText.dropFirst(4) + compactText.prefix(4))
        var remainder = 0
        for character in rearrangedText {
            let characterValue: Int
            if let digitValue = character.wholeNumberValue {
                characterValue = digitValue
            } else if let asciiValue = character.asciiValue, character.isLetter {
                characterValue = Int(asciiValue) - 55
            } else {
                return false
            }
            // Letters stand for two digits, so shift the remainder by 100.
            remainder = (remainder * (characterValue >= 10 ? 100 : 10) + characterValue) % 97
        }
        return remainder == 1
    }

    // MARK: Regular Expression Helpers

    private static func makeRegularExpression(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed and tested, so a failure here is a typo
        // in this file.
        try! NSRegularExpression(pattern: pattern)
    }

    private static func firstMatch(of regularExpression: NSRegularExpression, in textLine: String) -> NSTextCheckingResult? {
        regularExpression.firstMatch(in: textLine, range: NSRange(textLine.startIndex..., in: textLine))
    }

    private static func findMatches(
        of regularExpression: NSRegularExpression,
        in textLine: String,
        kind: SensitiveScreenAreaKind,
        captureGroupToCover: Int = 0
    ) -> [SensitiveTextMatch] {
        let fullLineRange = NSRange(textLine.startIndex..., in: textLine)
        return regularExpression.matches(in: textLine, range: fullLineRange).compactMap { regularExpressionMatch in
            let coveredNSRange = regularExpressionMatch.range(at: captureGroupToCover)
            guard coveredNSRange.location != NSNotFound,
                  let coveredRange = Range(coveredNSRange, in: textLine) else { return nil }
            return SensitiveTextMatch(
                kind: kind,
                matchedRange: coveredRange,
                matchedText: String(textLine[coveredRange])
            )
        }
    }
}

// MARK: - Windows

/// Finds windows whose whole content is private: password managers and
/// notification banners. The few helpers marked nonisolated are also used
/// by the background Accessibility work (ScreenCaptureExclusion,
/// SensitiveAccessibilityFieldFinder). Read from the window list at key release, at the
/// same moment the screens are captured.
enum SensitiveWindowFinder {

    /// App names (as the window list reports them) of password managers.
    /// Compared in lowercase; Apple's Passwords app must match exactly so
    /// other apps with "passwords" in their name aren't covered.
    private static let passwordManagerApplicationNameFragments = [
        "1password", "bitwarden", "keychain access", "dashlane", "lastpass",
        "keepassxc", "keepassium", "enpass", "proton pass", "nordpass", "roboform"
    ]
    private static let exactPasswordManagerApplicationNames = ["passwords"]

    /// Browser tab titles (the window title shows the open tab) of web
    /// password managers, such as Zoho Vault or Bitwarden's web vault.
    nonisolated private static let webPasswordManagerWindowTitleFragments = [
        "zoho vault", "1password", "bitwarden", "lastpass", "dashlane", "keeper",
        "nordpass", "proton pass", "roboform", "google password manager", "keepass", "enpass"
    ]

    /// A notification-owned window bigger than this share of its display is
    /// the Notification Center backdrop, not a banner, and is left alone.
    private static let largestNotificationBannerShareOfDisplay: CGFloat = 0.4

    static func isPasswordManagerApplicationName(_ owningApplicationName: String) -> Bool {
        let lowercasedApplicationName = owningApplicationName.lowercased()
        if exactPasswordManagerApplicationNames.contains(lowercasedApplicationName) { return true }
        return passwordManagerApplicationNameFragments.contains { applicationNameFragment in
            lowercasedApplicationName.contains(applicationNameFragment)
        }
    }

    nonisolated static func isWebPasswordManagerWindowTitle(_ windowTitle: String) -> Bool {
        let lowercasedWindowTitle = windowTitle.lowercased()
        return webPasswordManagerWindowTitleFragments.contains { windowTitleFragment in
            lowercasedWindowTitle.contains(windowTitleFragment)
        }
    }

    /// `leftOutWindowNumbers` are windows ScreenCaptureExclusion left out of
    /// the capture; their visible parts are boxed so the model knows
    /// something is hidden there. With `isLookingForPasswordManagersAndBanners`
    /// off (auto-hide switched off), only those are returned.
    /// `windowNumbersAlreadyCovered` are skipped (windows left out of the
    /// capture, already boxed by the snapshot), so they aren't counted twice.
    static func findSensitiveWindowAreas(
        on capturedDisplays: [ScreenContextCapturedDisplay],
        leftOutWindowNumbers: Set<CGWindowID> = [],
        windowNumbersAlreadyCovered: Set<CGWindowID> = [],
        isLookingForPasswordManagersAndBanners: Bool = true
    ) -> [SensitiveScreenArea] {
        guard let windowInfoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier

        // Global Core Graphics frames (top-left origin of the main display).
        var sensitiveFramesInCoreGraphicsCoordinates: [(kind: SensitiveScreenAreaKind, frame: CGRect)] = []
        // Normal windows seen so far, so in front of the current one.
        var normalWindowFramesInFront: [CGRect] = []

        for windowInfo in windowInfoList {
            guard let owningProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? pid_t,
                  owningProcessIdentifier != ownProcessIdentifier else { continue }
            if let windowAlpha = windowInfo[kCGWindowAlpha as String] as? Double, windowAlpha <= 0.01 { continue }
            guard let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let windowFrameInCoreGraphicsCoordinates = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  windowFrameInCoreGraphicsCoordinates.width > 0,
                  windowFrameInCoreGraphicsCoordinates.height > 0 else { continue }
            let owningApplicationName = windowInfo[kCGWindowOwnerName as String] as? String ?? ""
            // Readable because Clicky has Screen Recording permission.
            let windowTitle = windowInfo[kCGWindowName as String] as? String ?? ""
            let windowLayer = windowInfo[kCGWindowLayer as String] as? Int ?? 0
            let windowNumber = windowInfo[kCGWindowNumber as String] as? CGWindowID ?? 0

            if windowNumbersAlreadyCovered.contains(windowNumber) {
                if windowLayer == 0 {
                    normalWindowFramesInFront.append(windowFrameInCoreGraphicsCoordinates)
                }
                continue
            }

            if leftOutWindowNumbers.contains(windowNumber) {
                // Its pixels were never captured (the capture shows what's
                // behind it); box what would have been visible of it.
                let visibleParts = visibleParts(
                    of: windowFrameInCoreGraphicsCoordinates,
                    belowWindowFrames: normalWindowFramesInFront
                )
                for visiblePart in visibleParts {
                    sensitiveFramesInCoreGraphicsCoordinates.append((.windowLeftOutOfCapture, visiblePart))
                }
                if windowLayer == 0 {
                    normalWindowFramesInFront.append(windowFrameInCoreGraphicsCoordinates)
                }
                continue
            }

            guard isLookingForPasswordManagersAndBanners else {
                if windowLayer == 0 {
                    normalWindowFramesInFront.append(windowFrameInCoreGraphicsCoordinates)
                }
                continue
            }

            if owningApplicationName.lowercased().contains("notification"),
               isSmallEnoughToBeNotificationBanner(windowFrameInCoreGraphicsCoordinates, on: capturedDisplays) {
                // Banners float above every app window, so all of it shows.
                sensitiveFramesInCoreGraphicsCoordinates.append((.notificationBanner, windowFrameInCoreGraphicsCoordinates))
                continue
            }

            // Layer 0 is where normal app windows live.
            guard windowLayer == 0 else { continue }

            if isPasswordManagerApplicationName(owningApplicationName) || isWebPasswordManagerWindowTitle(windowTitle) {
                // Cover only what isn't behind other windows, so the
                // window the user is asking about stays visible.
                let visibleParts = visibleParts(
                    of: windowFrameInCoreGraphicsCoordinates,
                    belowWindowFrames: normalWindowFramesInFront
                )
                for visiblePart in visibleParts {
                    sensitiveFramesInCoreGraphicsCoordinates.append((.passwordManagerWindow, visiblePart))
                }
            }
            normalWindowFramesInFront.append(windowFrameInCoreGraphicsCoordinates)
        }

        var sensitiveWindowAreas: [SensitiveScreenArea] = []
        for sensitiveFrame in sensitiveFramesInCoreGraphicsCoordinates {
            for (displayIndex, capturedDisplay) in capturedDisplays.enumerated() {
                let displayFrameInCoreGraphicsCoordinates = capturedDisplay.displayFrameInCoreGraphicsCoordinates
                let partOnThisDisplay = sensitiveFrame.frame.intersection(displayFrameInCoreGraphicsCoordinates)
                guard !partOnThisDisplay.isNull, partOnThisDisplay.width > 0, partOnThisDisplay.height > 0 else { continue }
                sensitiveWindowAreas.append(SensitiveScreenArea(
                    kind: sensitiveFrame.kind,
                    displayIndex: displayIndex,
                    frameInDisplayPointsTopLeftOrigin: partOnThisDisplay.offsetBy(
                        dx: -displayFrameInCoreGraphicsCoordinates.origin.x,
                        dy: -displayFrameInCoreGraphicsCoordinates.origin.y
                    )
                ))
            }
        }
        return sensitiveWindowAreas
    }

    private static func isSmallEnoughToBeNotificationBanner(
        _ windowFrameInCoreGraphicsCoordinates: CGRect,
        on capturedDisplays: [ScreenContextCapturedDisplay]
    ) -> Bool {
        guard let displayUnderWindow = capturedDisplays.first(where: { capturedDisplay in
            capturedDisplay.displayFrameInCoreGraphicsCoordinates.intersects(windowFrameInCoreGraphicsCoordinates)
        }) else { return false }
        let displayArea = displayUnderWindow.displayFrameInCoreGraphicsCoordinates.width
            * displayUnderWindow.displayFrameInCoreGraphicsCoordinates.height
        let windowArea = windowFrameInCoreGraphicsCoordinates.width * windowFrameInCoreGraphicsCoordinates.height
        return displayArea > 0 && windowArea / displayArea <= largestNotificationBannerShareOfDisplay
    }

    /// The parts of a window frame that no window in front of it covers,
    /// as a list of rectangles.
    nonisolated static func visibleParts(of windowFrame: CGRect, belowWindowFrames frontWindowFrames: [CGRect]) -> [CGRect] {
        var visibleParts = [windowFrame]
        for frontWindowFrame in frontWindowFrames {
            visibleParts = visibleParts.flatMap { visiblePart in
                subtracting(frontWindowFrame, from: visiblePart)
            }
            if visibleParts.isEmpty { break }
        }
        return visibleParts
    }

    /// What's left of a rectangle after cutting another out of it: up to
    /// four pieces (above, below, left and right of the cut).
    nonisolated static func subtracting(_ cutRect: CGRect, from rect: CGRect) -> [CGRect] {
        let overlap = rect.intersection(cutRect)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return [rect] }

        var remainingPieces: [CGRect] = []
        if overlap.minY > rect.minY {
            remainingPieces.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: overlap.minY - rect.minY))
        }
        if overlap.maxY < rect.maxY {
            remainingPieces.append(CGRect(x: rect.minX, y: overlap.maxY, width: rect.width, height: rect.maxY - overlap.maxY))
        }
        if overlap.minX > rect.minX {
            remainingPieces.append(CGRect(x: rect.minX, y: overlap.minY, width: overlap.minX - rect.minX, height: overlap.height))
        }
        if overlap.maxX < rect.maxX {
            remainingPieces.append(CGRect(x: overlap.maxX, y: overlap.minY, width: rect.maxX - overlap.maxX, height: overlap.height))
        }
        return remainingPieces
    }
}

// MARK: - Covering The Areas In Sent Images

enum SensitiveScreenAreaHiding {

    /// Covers the sensitive areas that fall inside each image, redrawn from
    /// the image's sharp source (see SentScreenImageEditing). The boxes go
    /// in as automatic hidden areas, so the editor can show them and the
    /// user can uncover one image on purpose.
    static func coveringSensitiveAreas(
        _ sensitiveScreenAreas: [SensitiveScreenArea],
        in screenCaptures: [CompanionScreenCapture],
        snapshot: ScreenContextSnapshot
    ) -> [CompanionScreenCapture] {
        guard !sensitiveScreenAreas.isEmpty else { return screenCaptures }

        return screenCaptures.map { screenCapture in
            guard screenCapture.sourceImageForEditing != nil,
                  let displayIndex = snapshot.capturedDisplays.firstIndex(where: { capturedDisplay in
                      capturedDisplay.displayFrameInAppKitCoordinates == screenCapture.displayFrame
                  }) else { return screenCapture }

            let sourceRegionInDisplayPoints = screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin
                ?? CGRect(x: 0, y: 0, width: screenCapture.displayWidthInPoints, height: screenCapture.displayHeightInPoints)

            let automaticallyHiddenAreasInNormalizedImageCoordinates = sensitiveScreenAreas
                .filter { sensitiveScreenArea in sensitiveScreenArea.displayIndex == displayIndex }
                .compactMap { sensitiveScreenArea in
                    normalizedArea(
                        of: sensitiveScreenArea.frameInDisplayPointsTopLeftOrigin,
                        withinSourceRegionInDisplayPoints: sourceRegionInDisplayPoints
                    )
                }
            guard !automaticallyHiddenAreasInNormalizedImageCoordinates.isEmpty else { return screenCapture }

            var userEditsWithAutomaticAreas = screenCapture.userEdits
            userEditsWithAutomaticAreas.automaticallyHiddenAreasInNormalizedImageCoordinates = automaticallyHiddenAreasInNormalizedImageCoordinates
            return SentScreenImageEditing.applying(userEditsWithAutomaticAreas, to: screenCapture) ?? screenCapture
        }
    }

    /// Where an area of the display falls in an image that shows
    /// `sourceRegionInDisplayPoints`, in the image's normalized coordinates
    /// (clipped to the image). Nil if it's outside the image.
    static func normalizedArea(
        of areaInDisplayPoints: CGRect,
        withinSourceRegionInDisplayPoints sourceRegionInDisplayPoints: CGRect
    ) -> CGRect? {
        guard sourceRegionInDisplayPoints.width > 0, sourceRegionInDisplayPoints.height > 0 else { return nil }
        let partInsideImage = areaInDisplayPoints.intersection(sourceRegionInDisplayPoints)
        guard !partInsideImage.isNull, partInsideImage.width > 0, partInsideImage.height > 0 else { return nil }
        return CGRect(
            x: (partInsideImage.minX - sourceRegionInDisplayPoints.minX) / sourceRegionInDisplayPoints.width,
            y: (partInsideImage.minY - sourceRegionInDisplayPoints.minY) / sourceRegionInDisplayPoints.height,
            width: partInsideImage.width / sourceRegionInDisplayPoints.width,
            height: partInsideImage.height / sourceRegionInDisplayPoints.height
        )
    }
}
