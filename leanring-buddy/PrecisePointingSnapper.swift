//
//  PrecisePointingSnapper.swift
//  leanring-buddy
//
//  Precise pointing: the model picks a spot by looking at a 1024 px
//  screenshot, so it often lands a few points off a small button, or on the
//  label beside it. Apps tell macOS exactly where their buttons, menu
//  items, links and fields are (Accessibility, the same data VoiceOver
//  reads), so after the reply arrives Clicky looks around the model's spot
//  and moves the cursor onto the center of the real control.
//
//  Only a nearby control is ever chosen, and a control whose name matches
//  the model's label ("save button", "color inspector") wins over one that
//  is merely closest. When nothing suitable is close, the model's spot is
//  kept. Runs off the main thread with a small time budget, since it asks
//  other apps.
//

import ApplicationServices
import CoreGraphics
import Foundation

/// One control found near the model's spot.
nonisolated struct PointingSnapCandidate: Sendable {
    let role: String
    /// Title, description, value and help joined, for matching the label.
    let nameText: String
    /// Core Graphics global coordinates (top-left origin of the main display).
    let frameInCoreGraphicsCoordinates: CGRect
}

/// Where the cursor should go, and why.
nonisolated struct PointingSnapResult: Sendable {
    let snappedPointInCoreGraphicsCoordinates: CGPoint
    let chosenCandidate: PointingSnapCandidate
    let labelMatchScore: Double
    let distanceFromModelPointInPoints: CGFloat
}

nonisolated enum PrecisePointingSnapper {

    /// The whole lookup stops after this long; the cursor then goes to the
    /// model's spot.
    static let timeBudgetInSeconds: TimeInterval = 0.15

    /// Controls further than this from the model's spot are never chosen.
    static let searchRadiusInPoints: CGFloat = 48

    /// Without a label match, snap only to a control this close (or one the
    /// spot is already inside): a near miss, not a different control.
    static let snapRadiusWithoutLabelMatchInPoints: CGFloat = 14

    /// Controls bigger than this are containers (a whole list, a web page
    /// area), not something to point at.
    static let largestControlSideInPoints: CGFloat = 600

    /// Roles worth pointing at. Text and groups are walked up from to find
    /// the control that holds them.
    static let pointableRoles: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton",
        "AXLink", "AXCheckBox", "AXRadioButton", "AXTab", "AXTextField", "AXTextArea",
        "AXComboBox", "AXSearchField", "AXSlider", "AXIncrementor", "AXDisclosureTriangle",
        "AXSegmentedControl", "AXCell", "AXRow", "AXImage", "AXToolbarButton", "AXDockItem",
        "AXColorWell", "AXStepper", "AXSwitch", "AXToggle"
    ]

    /// How far up from the element under a probe point to look for a control.
    private static let maximumAncestorSteps = 4

    /// Words in the model's label that describe the kind of control rather
    /// than its name ("the save button" → "save").
    private static let labelWordsToIgnore: Set<String> = [
        "the", "a", "an", "button", "icon", "menu", "item", "tab", "link", "field",
        "box", "bar", "option", "toggle", "switch", "checkbox", "this", "that", "here", "in", "on", "of"
    ]

    // MARK: Lookup

    /// Looks around the model's spot and returns where to point, or nil to
    /// keep the model's spot. Call off the main thread.
    static func findSnapTarget(
        nearModelPointInCoreGraphicsCoordinates modelPoint: CGPoint,
        modelLabel: String?
    ) -> PointingSnapResult? {
        let lookupDeadline = Date().addingTimeInterval(timeBudgetInSeconds)
        let systemWideElement = AXUIElementCreateSystemWide()
        AccessibilityElementReading.setShortMessagingTimeout(on: systemWideElement)

        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        var candidates: [PointingSnapCandidate] = []
        var alreadySeenFrames: Set<String> = []

        for probePoint in makeProbePoints(around: modelPoint) {
            guard Date() < lookupDeadline else { break }

            var elementAtProbePoint: AXUIElement?
            guard AXUIElementCopyElementAtPosition(
                systemWideElement,
                Float(probePoint.x),
                Float(probePoint.y),
                &elementAtProbePoint
            ) == .success, let elementAtProbePoint else { continue }

            // Clicky's own overlay and strip can sit on top; never snap to them.
            var owningProcessIdentifier: pid_t = 0
            if AXUIElementGetPid(elementAtProbePoint, &owningProcessIdentifier) == .success,
               owningProcessIdentifier == ownProcessIdentifier { continue }

            guard let candidate = nearestPointableControl(startingAt: elementAtProbePoint) else { continue }
            let frameKey = "\(Int(candidate.frameInCoreGraphicsCoordinates.minX)),\(Int(candidate.frameInCoreGraphicsCoordinates.minY)),\(Int(candidate.frameInCoreGraphicsCoordinates.width)),\(Int(candidate.frameInCoreGraphicsCoordinates.height))"
            guard !alreadySeenFrames.contains(frameKey) else { continue }
            alreadySeenFrames.insert(frameKey)
            candidates.append(candidate)
        }

        return chooseSnapTarget(among: candidates, modelPoint: modelPoint, modelLabel: modelLabel)
    }

    /// The control under one spot (the element there, walked up to the
    /// pointable control that holds it), for checking which control a
    /// walkthrough click landed on. Nil over Clicky's own windows or when
    /// the app there reports nothing. Call off the main thread.
    static func pointableControl(atCoreGraphicsPoint point: CGPoint) -> PointingSnapCandidate? {
        let systemWideElement = AXUIElementCreateSystemWide()
        AccessibilityElementReading.setShortMessagingTimeout(on: systemWideElement)
        var elementAtPoint: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWideElement,
            Float(point.x),
            Float(point.y),
            &elementAtPoint
        ) == .success, let elementAtPoint else { return nil }

        var owningProcessIdentifier: pid_t = 0
        if AXUIElementGetPid(elementAtPoint, &owningProcessIdentifier) == .success,
           owningProcessIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        return nearestPointableControl(startingAt: elementAtPoint)
    }

    /// The model's spot first, then rings of points around it, so the
    /// closest controls are found before the time runs out.
    static func makeProbePoints(around modelPoint: CGPoint) -> [CGPoint] {
        var probePoints = [modelPoint]
        let ringRadiiInPoints: [CGFloat] = [8, 18, 32, 46]
        let pointsPerRing = 8
        for ringRadius in ringRadiiInPoints {
            for pointIndexOnRing in 0..<pointsPerRing {
                let angle = CGFloat(pointIndexOnRing) / CGFloat(pointsPerRing) * 2 * .pi
                probePoints.append(CGPoint(
                    x: modelPoint.x + cos(angle) * ringRadius,
                    y: modelPoint.y + sin(angle) * ringRadius
                ))
            }
        }
        return probePoints
    }

    /// Walks up from the element under a point (often a piece of text or
    /// an image inside a button) to the control that holds it.
    private static func nearestPointableControl(startingAt startElement: AXUIElement) -> PointingSnapCandidate? {
        var currentElement: AXUIElement? = startElement
        for _ in 0...maximumAncestorSteps {
            guard let element = currentElement else { return nil }
            AccessibilityElementReading.setShortMessagingTimeout(on: element)

            let role = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""
            if pointableRoles.contains(role),
               let elementFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
               elementFrame.width > 0, elementFrame.height > 0,
               elementFrame.width <= largestControlSideInPoints,
               elementFrame.height <= largestControlSideInPoints {
                let nameText = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
                    .compactMap { attributeName in AccessibilityElementReading.stringAttribute(attributeName, of: element) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                return PointingSnapCandidate(role: role, nameText: nameText, frameInCoreGraphicsCoordinates: elementFrame)
            }

            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue, CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return nil }
            currentElement = (parentValue as! AXUIElement)
        }
        return nil
    }

    // MARK: Choosing

    /// The rules, kept free of Accessibility calls so they can be unit
    /// tested with made-up controls.
    static func chooseSnapTarget(
        among candidates: [PointingSnapCandidate],
        modelPoint: CGPoint,
        modelLabel: String?
    ) -> PointingSnapResult? {
        var bestResult: PointingSnapResult?
        var bestScore = -Double.greatestFiniteMagnitude

        for candidate in candidates {
            let distance = distanceFromPoint(modelPoint, to: candidate.frameInCoreGraphicsCoordinates)
            guard distance <= searchRadiusInPoints else { continue }

            let labelMatchScore = labelMatchScore(modelLabel: modelLabel, candidateName: candidate.nameText)
            let hasLabelMatch = labelMatchScore >= 0.5

            // A control with an unrelated name is only taken when the spot
            // is on it or just beside it.
            if !hasLabelMatch && distance > snapRadiusWithoutLabelMatchInPoints { continue }

            // Name match counts most; distance breaks ties. Smaller
            // controls win over bigger ones that also contain the spot
            // (a button inside a toolbar row).
            let controlArea = candidate.frameInCoreGraphicsCoordinates.width * candidate.frameInCoreGraphicsCoordinates.height
            let score = labelMatchScore * 100 - Double(distance) - Double(controlArea) / 20_000

            if score > bestScore {
                bestScore = score
                bestResult = PointingSnapResult(
                    snappedPointInCoreGraphicsCoordinates: CGPoint(
                        x: candidate.frameInCoreGraphicsCoordinates.midX,
                        y: candidate.frameInCoreGraphicsCoordinates.midY
                    ),
                    chosenCandidate: candidate,
                    labelMatchScore: labelMatchScore,
                    distanceFromModelPointInPoints: distance
                )
            }
        }
        return bestResult
    }

    /// 0 when the point is inside the frame, otherwise the gap to its edge.
    static func distanceFromPoint(_ point: CGPoint, to frame: CGRect) -> CGFloat {
        let horizontalGap = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let verticalGap = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return (horizontalGap * horizontalGap + verticalGap * verticalGap).squareRoot()
    }

    /// Share of the label's naming words (not "button", "the", …) found in
    /// the control's name, 0 to 1. A word matches when one starts with the
    /// other ("settings" / "setting").
    static func labelMatchScore(modelLabel: String?, candidateName: String) -> Double {
        let labelWords = significantWords(in: modelLabel ?? "")
        guard !labelWords.isEmpty else { return 0 }
        let candidateWords = significantWords(in: candidateName)
        guard !candidateWords.isEmpty else { return 0 }

        let matchedWordCount = labelWords.filter { labelWord in
            candidateWords.contains { candidateWord in
                candidateWord.hasPrefix(labelWord) || labelWord.hasPrefix(candidateWord)
            }
        }.count
        return Double(matchedWordCount) / Double(labelWords.count)
    }

    private static func significantWords(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in word.count >= 2 && !labelWordsToIgnore.contains(word) }
    }
}
