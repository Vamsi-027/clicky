//
//  ScreenHighlightTextReader.swift
//  leanring-buddy
//
//  Highlight to search, part 2: the exact text under the highlight. Reading
//  real strings and links lets the model quote a product name, price or
//  error exactly instead of squinting at pixels.
//
//  First choice is the Accessibility API (the same data VoiceOver reads),
//  sampled at points along and inside the highlight. Some apps expose
//  little or nothing that way (Figma, PDFs drawn as images, games, canvas
//  web apps), so when it returns almost nothing, Apple's on-device text
//  recognition (Vision) reads the highlighted crop instead. HeyClicky has
//  no such fallback. Everything here runs on the Mac.
//

import ApplicationServices
import CoreGraphics
import Foundation
import Vision

nonisolated enum ScreenHighlightTextReader {
    /// Stop collecting once this much text was found, to keep the prompt small.
    static let maximumCollectedCharacterCount = 1500

    /// Under this much Accessibility text, the Vision fallback is used.
    static let minimumAccessibilityCharacterCountToSkipTextRecognition = 20

    /// Accessibility calls go to other apps and can hang on a busy app, so
    /// the whole harvest stops after this long.
    private static let accessibilityTimeBudgetInSeconds: TimeInterval = 0.3

    /// One Accessibility call waits at most this long for the other app.
    private static let accessibilityMessagingTimeoutInSeconds: Float = 0.05

    /// A single string longer than this is shortened.
    private static let maximumCharactersPerString = 300

    /// Points to probe: up to 12 along the trail plus a 5×5 grid over the
    /// marked area. Core Graphics global coordinates (top-left origin).
    static func makeAccessibilitySamplePoints(
        trailPointsInCoreGraphicsCoordinates: [CGPoint]
    ) -> [CGPoint] {
        guard !trailPointsInCoreGraphicsCoordinates.isEmpty else { return [] }

        var samplePoints: [CGPoint] = []
        let trailSamplingStep = max(1, trailPointsInCoreGraphicsCoordinates.count / 12)
        for trailPointIndex in stride(from: 0, to: trailPointsInCoreGraphicsCoordinates.count, by: trailSamplingStep) {
            samplePoints.append(trailPointsInCoreGraphicsCoordinates[trailPointIndex])
        }

        let markedArea = ScreenHighlightGestureDescriber.boundingBox(of: trailPointsInCoreGraphicsCoordinates)
        let gridSize = 5
        for rowIndex in 0..<gridSize {
            for columnIndex in 0..<gridSize {
                samplePoints.append(CGPoint(
                    x: markedArea.minX + markedArea.width * (CGFloat(columnIndex) + 0.5) / CGFloat(gridSize),
                    y: markedArea.minY + markedArea.height * (CGFloat(rowIndex) + 0.5) / CGFloat(gridSize)
                ))
            }
        }
        return samplePoints
    }

    /// Reads the text, titles, descriptions and links of the UI elements at
    /// the sample points, without duplicates. Call off the main thread.
    static func readAccessibilityText(atSamplePointsInCoreGraphicsCoordinates samplePoints: [CGPoint]) -> [String] {
        let harvestStartDate = Date()
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, accessibilityMessagingTimeoutInSeconds)

        var collectedStrings: [String] = []
        var alreadyCollectedStrings: Set<String> = []
        var collectedCharacterCount = 0

        func collect(_ candidateString: String?) {
            guard let candidateString else { return }
            var cleanedString = candidateString
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedString.isEmpty, !alreadyCollectedStrings.contains(cleanedString) else { return }
            if cleanedString.count > maximumCharactersPerString {
                cleanedString = String(cleanedString.prefix(maximumCharactersPerString)) + "…"
            }
            guard collectedCharacterCount + cleanedString.count <= maximumCollectedCharacterCount else { return }
            alreadyCollectedStrings.insert(cleanedString)
            collectedStrings.append(cleanedString)
            collectedCharacterCount += cleanedString.count
        }

        for samplePoint in samplePoints {
            guard Date().timeIntervalSince(harvestStartDate) < accessibilityTimeBudgetInSeconds,
                  collectedCharacterCount < maximumCollectedCharacterCount else { break }

            var elementAtPoint: AXUIElement?
            let lookupResult = AXUIElementCopyElementAtPosition(
                systemWideElement,
                Float(samplePoint.x),
                Float(samplePoint.y),
                &elementAtPoint
            )
            guard lookupResult == .success, let elementAtPoint else { continue }
            AXUIElementSetMessagingTimeout(elementAtPoint, accessibilityMessagingTimeoutInSeconds)

            // Never read a password field, even if the app would hand over
            // its contents.
            if stringAttribute(kAXSubroleAttribute, of: elementAtPoint) == (kAXSecureTextFieldSubrole as String) {
                continue
            }

            // In big text views the whole document is one value, so read
            // just the line under the point. Otherwise read the value.
            if let lineUnderPoint = readLineOfText(in: elementAtPoint, at: samplePoint) {
                collect(lineUnderPoint)
            } else {
                collect(stringAttribute(kAXValueAttribute, of: elementAtPoint))
            }
            collect(stringAttribute(kAXTitleAttribute, of: elementAtPoint))
            collect(stringAttribute(kAXDescriptionAttribute, of: elementAtPoint))
            if let linkURLString = urlAttribute(kAXURLAttribute, of: elementAtPoint) {
                collect("link: \(linkURLString)")
            }
        }

        return collectedStrings
    }

    /// Reads printed text from an image with Apple's on-device text
    /// recognition. Call off the main thread; takes roughly 0.1 to 0.3 s.
    static func recognizeText(in image: CGImage) -> [String] {
        let textRecognitionRequest = VNRecognizeTextRequest()
        textRecognitionRequest.recognitionLevel = .accurate
        textRecognitionRequest.usesLanguageCorrection = true

        let imageRequestHandler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try imageRequestHandler.perform([textRecognitionRequest])
        } catch {
            print("⚠️ Highlight: text recognition failed: \(error)")
            return []
        }

        var recognizedLines: [String] = []
        var recognizedCharacterCount = 0
        for textObservation in textRecognitionRequest.results ?? [] {
            guard let bestCandidateText = textObservation.topCandidates(1).first?.string else { continue }
            guard recognizedCharacterCount + bestCandidateText.count <= maximumCollectedCharacterCount else { break }
            recognizedLines.append(bestCandidateText)
            recognizedCharacterCount += bestCandidateText.count
        }
        return recognizedLines
    }

    // MARK: - Accessibility Helpers

    private static func stringAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        return attributeValue as? String
    }

    private static func urlAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        if let linkURL = attributeValue as? URL {
            return linkURL.absoluteString
        }
        return attributeValue as? String
    }

    /// For text views: position → character index → line number → that
    /// line's text. Returns nil for elements that don't support these
    /// parameterized attributes (most buttons, labels and web text).
    private static func readLineOfText(in element: AXUIElement, at pointInCoreGraphicsCoordinates: CGPoint) -> String? {
        var pointToLookUp = pointInCoreGraphicsCoordinates
        guard let pointAXValue = AXValueCreate(.cgPoint, &pointToLookUp) else { return nil }

        var rangeAtPointValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXRangeForPositionParameterizedAttribute as CFString,
            pointAXValue,
            &rangeAtPointValue
        ) == .success, let rangeAtPointValue, CFGetTypeID(rangeAtPointValue) == AXValueGetTypeID() else {
            return nil
        }
        var rangeAtPoint = CFRange()
        guard AXValueGetValue(rangeAtPointValue as! AXValue, .cfRange, &rangeAtPoint) else { return nil }

        var characterIndex = rangeAtPoint.location
        guard let characterIndexValue = CFNumberCreate(kCFAllocatorDefault, .cfIndexType, &characterIndex) else { return nil }
        var lineNumberValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXLineForIndexParameterizedAttribute as CFString,
            characterIndexValue,
            &lineNumberValue
        ) == .success, let lineNumber = lineNumberValue as? Int else {
            return nil
        }

        var lineRangeValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXRangeForLineParameterizedAttribute as CFString,
            lineNumber as CFNumber,
            &lineRangeValue
        ) == .success, let lineRangeValue, CFGetTypeID(lineRangeValue) == AXValueGetTypeID() else {
            return nil
        }

        var lineStringValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            lineRangeValue,
            &lineStringValue
        ) == .success else {
            return nil
        }
        return lineStringValue as? String
    }
}
