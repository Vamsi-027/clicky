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
//  A nearby control whose name matches the model's label ("save button",
//  "color inspector") wins over one that is merely closest. When nothing
//  near the spot carries the label's name, the window is searched for the
//  control that does (within 360 pt), since the model's spot can be off by
//  more than the nearby probes reach. When nothing suitable is found, the
//  model's spot is kept. Runs off the main thread with a small time budget, since it asks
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

        let nearbyResult = chooseSnapTarget(among: candidates, modelPoint: modelPoint, modelLabel: modelLabel)
        if let nearbyResult, nearbyResult.labelMatchScore >= labelMatchScoreForNearbyMatch {
            return nearbyResult
        }

        // Nothing near the spot carries the label's name. The model's spot
        // is often off by more than the probe rings reach (it reads a
        // 1024 px screenshot), and the control the spot happens to be on is
        // then a neighbor, which is how a ring ends up around the wrong
        // button. Look through the window for the control the label names.
        if let modelLabel, !significantWords(in: modelLabel).isEmpty,
           let labelledResult = findControlNamedByLabelInWindow(nearModelPoint: modelPoint, modelLabel: modelLabel) {
            return labelledResult
        }
        return nearbyResult
    }

    /// A nearby control's name matches the label at least this well.
    static let labelMatchScoreForNearbyMatch = 0.5

    /// The window search: only controls this close to the model's spot,
    /// matching the label at least this well, within this time and this
    /// many elements.
    static let windowLabelSearchRadiusInPoints: CGFloat = 360
    static let windowLabelSearchMinimumMatchScore = 0.75
    static let windowLabelSearchTimeBudgetInSeconds: TimeInterval = 0.35
    static let windowLabelSearchElementLimit = 3_000

    /// Walks the window under the model's spot (or the focused window) for
    /// pointable controls and picks the one whose name best matches the
    /// label, nearest first among equals. Call off the main thread.
    static func findControlNamedByLabelInWindow(nearModelPoint modelPoint: CGPoint, modelLabel: String) -> PointingSnapResult? {
        let searchDeadline = Date().addingTimeInterval(windowLabelSearchTimeBudgetInSeconds)
        guard let windowElement = windowToSearch(nearModelPoint: modelPoint) else { return nil }

        var candidates: [PointingSnapCandidate] = []
        var elementsToVisit: [AXUIElement] = [windowElement]
        var visitedElementCount = 0
        while !elementsToVisit.isEmpty,
              visitedElementCount < windowLabelSearchElementLimit,
              Date() < searchDeadline {
            let element = elementsToVisit.removeFirst()
            visitedElementCount += 1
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
                if !nameText.isEmpty {
                    candidates.append(PointingSnapCandidate(role: role, nameText: nameText, frameInCoreGraphicsCoordinates: elementFrame))
                }
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }
        return chooseControlNamedByLabel(among: candidates, modelPoint: modelPoint, modelLabel: modelLabel)
    }

    /// The rules for the window search, free of Accessibility calls so they
    /// can be tested: a strong name match within the radius, the best match
    /// first, then the nearest, then the smallest.
    static func chooseControlNamedByLabel(
        among candidates: [PointingSnapCandidate],
        modelPoint: CGPoint,
        modelLabel: String
    ) -> PointingSnapResult? {
        var bestResult: PointingSnapResult?
        for candidate in candidates {
            let distance = distanceFromPoint(modelPoint, to: candidate.frameInCoreGraphicsCoordinates)
            guard distance <= windowLabelSearchRadiusInPoints else { continue }
            let matchScore = labelMatchScore(modelLabel: modelLabel, candidateName: candidate.nameText)
            guard matchScore >= windowLabelSearchMinimumMatchScore else { continue }
            let candidateResult = PointingSnapResult(
                snappedPointInCoreGraphicsCoordinates: CGPoint(
                    x: candidate.frameInCoreGraphicsCoordinates.midX,
                    y: candidate.frameInCoreGraphicsCoordinates.midY
                ),
                chosenCandidate: candidate,
                labelMatchScore: matchScore,
                distanceFromModelPointInPoints: distance
            )
            guard let currentBest = bestResult else {
                bestResult = candidateResult
                continue
            }
            if matchScore > currentBest.labelMatchScore + 0.001 {
                bestResult = candidateResult
            } else if abs(matchScore - currentBest.labelMatchScore) <= 0.001 {
                if distance < currentBest.distanceFromModelPointInPoints - 0.5 {
                    bestResult = candidateResult
                } else if abs(distance - currentBest.distanceFromModelPointInPoints) <= 0.5 {
                    let candidateArea = candidate.frameInCoreGraphicsCoordinates.width * candidate.frameInCoreGraphicsCoordinates.height
                    let bestArea = currentBest.chosenCandidate.frameInCoreGraphicsCoordinates.width * currentBest.chosenCandidate.frameInCoreGraphicsCoordinates.height
                    if candidateArea < bestArea { bestResult = candidateResult }
                }
            }
        }
        return bestResult
    }

    /// The window that holds the model's spot, or the focused app's focused
    /// window when the spot is on Clicky's own overlay or nothing.
    private static func windowToSearch(nearModelPoint modelPoint: CGPoint) -> AXUIElement? {
        let systemWideElement = AXUIElementCreateSystemWide()
        AccessibilityElementReading.setShortMessagingTimeout(on: systemWideElement)
        var elementAtModelPoint: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWideElement, Float(modelPoint.x), Float(modelPoint.y), &elementAtModelPoint) == .success,
           let elementAtModelPoint {
            var owningProcessIdentifier: pid_t = 0
            let isOwnElement = AXUIElementGetPid(elementAtModelPoint, &owningProcessIdentifier) == .success
                && owningProcessIdentifier == ProcessInfo.processInfo.processIdentifier
            if !isOwnElement, let windowElement = elementAttribute("AXWindow", of: elementAtModelPoint) {
                return windowElement
            }
        }
        guard let focusedApplication = elementAttribute(kAXFocusedApplicationAttribute, of: systemWideElement) else { return nil }
        return elementAttribute(kAXFocusedWindowAttribute, of: focusedApplication)
    }

    private static func elementAttribute(_ attributeName: String, of element: AXUIElement) -> AXUIElement? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success,
              let attributeValue, CFGetTypeID(attributeValue) == AXUIElementGetTypeID() else { return nil }
        return (attributeValue as! AXUIElement)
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

    static func significantWords(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in word.count >= 2 && !labelWordsToIgnore.contains(word) }
    }
}
