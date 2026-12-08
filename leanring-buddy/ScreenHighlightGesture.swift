//
//  ScreenHighlightGesture.swift
//  leanring-buddy
//
//  Highlight to search, part 1: the gesture. While the push-to-talk
//  shortcut (Ctrl+Option) is held, moving the mouse leaves a blue paint
//  trail on screen, with no click needed. Circle, underline, scribble over
//  or rest on something and ask about it. On release the trail is turned
//  into a sentence the model can read ("the user circled the top-right
//  area, pausing about 1.2s on it"), the same way HeyClicky does it.
//
//  If the mouse barely moved, it was a normal push-to-talk question and
//  there is no highlight.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

/// One continuous mark: the mouse moving without a pause longer than
/// ScreenHighlightGestureRecorder.pauseThatStartsNewStrokeInSeconds.
struct ScreenHighlightStroke {
    var pointsInAppKitCoordinates: [CGPoint]
}

/// A finished highlight, ready to be sent with the question.
struct ScreenHighlightGesture {
    let strokes: [ScreenHighlightStroke]
    /// The display most of the trail is on. AppKit coordinates.
    let displayFrameInAppKitCoordinates: CGRect
    /// The area the trail covers on that display, in display points with a
    /// top-left origin (the same space as window frames and crops).
    let markedAreaInDisplayPointsTopLeftOrigin: CGRect
    /// The trail on that display, in display points with a top-left origin,
    /// for drawing it into the screenshot.
    let strokePointsInDisplayPointsTopLeftOrigin: [[CGPoint]]
    /// The same points in Core Graphics global coordinates (top-left origin
    /// of the main display), which is what the Accessibility API uses.
    let samplePointsInCoreGraphicsCoordinates: [CGPoint]
    /// "While asking, the user circled the top-right area, ..."
    let gestureSentence: String
}

/// One point of the on-screen paint trail and when it was drawn, so the
/// overlay can fade each piece of the trail by its age.
struct ScreenHighlightTrailPoint {
    let locationInAppKitCoordinates: CGPoint
    let drawnAt: Date
}

final class ScreenHighlightGestureRecorder: ObservableObject {
    /// The paint trail drawn in the overlay, in AppKit coordinates. Kept in
    /// its own observable object so redrawing the trail 60 times a second
    /// doesn't re-render everything that observes CompanionManager. Only the
    /// recent part of the trail is kept here: older paint has already faded.
    /// The full trail is kept separately in recordedStrokes for the gesture
    /// sentence and the screenshot.
    @Published private(set) var visibleTrailStrokes: [[ScreenHighlightTrailPoint]] = []

    /// Like HeyClicky's "little trail of paint": each piece of the trail
    /// fades out this long after it was drawn, so the mark follows the mouse
    /// like a comet tail and never stays on screen. The whole mark is still
    /// drawn into the screenshot the model sees.
    static let trailPaintFadeDurationInSeconds: TimeInterval = 0.7

    /// The mouse must travel at least this far for the gesture to count as a
    /// highlight. Below it, the hand just drifted during a normal question.
    static let minimumTrailLengthForHighlightInPoints: CGFloat = 60

    /// Stopping for longer than this and then moving again starts a new stroke.
    static let pauseThatStartsNewStrokeInSeconds: TimeInterval = 0.4

    /// Ignore jitter smaller than this between samples.
    private static let minimumMovementBetweenSamplesInPoints: CGFloat = 1.5

    private var recordedStrokes: [ScreenHighlightStroke] = []
    private var samplingTimer: Timer?
    private var lastSampledMouseLocation: CGPoint?
    private var lastMovementDate = Date()
    private var isRecording = false
    /// Longest stop on the trail and where it happened, for "pausing about
    /// 1.2s on the top-right".
    private var longestPauseOnTrailInSeconds: TimeInterval = 0
    private var longestPauseLocationInAppKitCoordinates: CGPoint?
    private var pendingTrailClearTask: Task<Void, Never>?

    /// Starts following the mouse. Polls NSEvent.mouseLocation at 60 Hz
    /// instead of listening for mouse-moved events, because global mouse
    /// events need extra permissions and the location needs none.
    func startRecording() {
        clearTrailNow()
        recordedStrokes = []
        longestPauseOnTrailInSeconds = 0
        longestPauseLocationInAppKitCoordinates = nil
        lastSampledMouseLocation = NSEvent.mouseLocation
        lastMovementDate = Date()
        isRecording = true

        samplingTimer?.invalidate()
        let newSamplingTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleMouseLocation()
            }
        }
        // .common so the trail keeps drawing while menus or panels are tracking.
        RunLoop.main.add(newSamplingTimer, forMode: .common)
        samplingTimer = newSamplingTimer
    }

    /// Stops following the mouse. Returns the highlight, or nil if the mouse
    /// barely moved (a normal question), in which case the trail is cleared.
    func stopRecording() -> ScreenHighlightGesture? {
        guard isRecording else { return nil }
        isRecording = false
        samplingTimer?.invalidate()
        samplingTimer = nil

        let totalTrailLength = recordedStrokes.reduce(CGFloat(0)) { lengthSoFar, stroke in
            lengthSoFar + Self.pathLength(of: stroke.pointsInAppKitCoordinates)
        }
        guard totalTrailLength >= Self.minimumTrailLengthForHighlightInPoints else {
            clearTrailNow()
            return nil
        }

        return ScreenHighlightGestureDescriber.makeGesture(
            strokes: recordedStrokes.filter { $0.pointsInAppKitCoordinates.count >= 2 },
            longestPauseOnTrailInSeconds: longestPauseOnTrailInSeconds,
            longestPauseLocationInAppKitCoordinates: longestPauseLocationInAppKitCoordinates
        )
    }

    /// After the shortcut is released, the last bit of paint keeps fading on
    /// its own (the overlay fades it by age); this just empties the list once
    /// all of it is invisible, so the overlay stops redrawing.
    func clearTrailAfterItFades() {
        pendingTrailClearTask?.cancel()
        pendingTrailClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.trailPaintFadeDurationInSeconds + 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.visibleTrailStrokes = []
        }
    }

    func clearTrailNow() {
        pendingTrailClearTask?.cancel()
        pendingTrailClearTask = nil
        visibleTrailStrokes = []
    }

    private func sampleMouseLocation() {
        guard isRecording else { return }
        let currentMouseLocation = NSEvent.mouseLocation
        let now = Date()

        guard let previousMouseLocation = lastSampledMouseLocation else {
            lastSampledMouseLocation = currentMouseLocation
            return
        }

        let distanceMoved = hypot(
            currentMouseLocation.x - previousMouseLocation.x,
            currentMouseLocation.y - previousMouseLocation.y
        )

        guard distanceMoved >= Self.minimumMovementBetweenSamplesInPoints else {
            // Not moving: track how long the mouse has rested on the trail.
            if !recordedStrokes.isEmpty {
                let pauseDuration = now.timeIntervalSince(lastMovementDate)
                if pauseDuration > longestPauseOnTrailInSeconds {
                    longestPauseOnTrailInSeconds = pauseDuration
                    longestPauseLocationInAppKitCoordinates = currentMouseLocation
                }
            }
            return
        }

        let pauseBeforeThisMovement = now.timeIntervalSince(lastMovementDate)
        let shouldStartNewStroke = recordedStrokes.isEmpty
            || pauseBeforeThisMovement > Self.pauseThatStartsNewStrokeInSeconds
        if shouldStartNewStroke {
            recordedStrokes.append(ScreenHighlightStroke(pointsInAppKitCoordinates: [previousMouseLocation]))
        }
        recordedStrokes[recordedStrokes.count - 1].pointsInAppKitCoordinates.append(currentMouseLocation)

        lastSampledMouseLocation = currentMouseLocation
        lastMovementDate = now
        appendToVisibleTrail(
            currentMouseLocation: currentMouseLocation,
            previousMouseLocation: previousMouseLocation,
            startsNewStroke: shouldStartNewStroke,
            now: now
        )
    }

    /// Adds the new piece of paint and drops paint that has fully faded, so
    /// the overlay only ever draws the last ~0.7 s of the trail.
    private func appendToVisibleTrail(
        currentMouseLocation: CGPoint,
        previousMouseLocation: CGPoint,
        startsNewStroke: Bool,
        now: Date
    ) {
        var updatedVisibleTrailStrokes = visibleTrailStrokes
        if startsNewStroke || updatedVisibleTrailStrokes.isEmpty {
            updatedVisibleTrailStrokes.append([
                ScreenHighlightTrailPoint(locationInAppKitCoordinates: previousMouseLocation, drawnAt: now)
            ])
        }
        updatedVisibleTrailStrokes[updatedVisibleTrailStrokes.count - 1].append(
            ScreenHighlightTrailPoint(locationInAppKitCoordinates: currentMouseLocation, drawnAt: now)
        )

        let oldestPaintStillVisibleDate = now.addingTimeInterval(-Self.trailPaintFadeDurationInSeconds)
        updatedVisibleTrailStrokes = updatedVisibleTrailStrokes.compactMap { strokeTrailPoints in
            // Keep one faded point before the first visible one so the
            // visible part still starts with a line segment.
            guard let firstVisiblePointIndex = strokeTrailPoints.firstIndex(where: { $0.drawnAt >= oldestPaintStillVisibleDate }) else {
                return nil
            }
            let firstKeptPointIndex = max(0, firstVisiblePointIndex - 1)
            return Array(strokeTrailPoints[firstKeptPointIndex...])
        }
        visibleTrailStrokes = updatedVisibleTrailStrokes
    }

    static func pathLength(of points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var totalLength: CGFloat = 0
        for pointIndex in 1..<points.count {
            totalLength += hypot(
                points[pointIndex].x - points[pointIndex - 1].x,
                points[pointIndex].y - points[pointIndex - 1].y
            )
        }
        return totalLength
    }
}

/// Turns recorded strokes into the sentence and coordinates that are sent.
/// Pure functions, no state.
enum ScreenHighlightGestureDescriber {
    /// What a single stroke looks like.
    enum StrokeShape {
        case circle
        case scribble
        case line
    }

    /// Rests shorter than this aren't mentioned in the sentence.
    private static let minimumMentionedPauseInSeconds: TimeInterval = 0.6

    static func makeGesture(
        strokes: [ScreenHighlightStroke],
        longestPauseOnTrailInSeconds: TimeInterval,
        longestPauseLocationInAppKitCoordinates: CGPoint?
    ) -> ScreenHighlightGesture? {
        let allPoints = strokes.flatMap(\.pointsInAppKitCoordinates)
        guard !allPoints.isEmpty else { return nil }

        // The display holding most of the trail is the one the user marked.
        let candidateDisplayFrames = NSScreen.screens.map(\.frame)
        guard let markedDisplayFrame = candidateDisplayFrames.max(by: { firstDisplayFrame, secondDisplayFrame in
            allPoints.filter { firstDisplayFrame.contains($0) }.count
                < allPoints.filter { secondDisplayFrame.contains($0) }.count
        }) else { return nil }

        let strokesOnMarkedDisplay = strokes.map { stroke in
            ScreenHighlightStroke(pointsInAppKitCoordinates: stroke.pointsInAppKitCoordinates.filter { markedDisplayFrame.contains($0) })
        }.filter { $0.pointsInAppKitCoordinates.count >= 2 }
        guard !strokesOnMarkedDisplay.isEmpty else { return nil }

        func toDisplayPointsTopLeftOrigin(_ appKitPoint: CGPoint) -> CGPoint {
            return CGPoint(
                x: appKitPoint.x - markedDisplayFrame.minX,
                y: markedDisplayFrame.maxY - appKitPoint.y
            )
        }

        let strokePointsInDisplayPointsTopLeftOrigin = strokesOnMarkedDisplay.map { stroke in
            stroke.pointsInAppKitCoordinates.map(toDisplayPointsTopLeftOrigin)
        }
        let allMarkedPointsInDisplayPoints = strokePointsInDisplayPointsTopLeftOrigin.flatMap { $0 }
        let markedAreaInDisplayPointsTopLeftOrigin = boundingBox(of: allMarkedPointsInDisplayPoints)

        // Core Graphics global coordinates: origin at the top-left of the
        // main display (the screen at AppKit origin 0,0).
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? markedDisplayFrame.height
        let samplePointsInCoreGraphicsCoordinates = strokesOnMarkedDisplay
            .flatMap(\.pointsInAppKitCoordinates)
            .map { appKitPoint in CGPoint(x: appKitPoint.x, y: mainDisplayHeight - appKitPoint.y) }

        let displaySizeInPoints = markedDisplayFrame.size
        var strokeDescriptions: [String] = []
        for strokePoints in strokePointsInDisplayPointsTopLeftOrigin {
            strokeDescriptions.append(describeStroke(strokePoints, displaySizeInPoints: displaySizeInPoints))
        }

        var gestureSentence = "While asking, the user " + strokeDescriptions.joined(separator: ", then ")
        if longestPauseOnTrailInSeconds >= minimumMentionedPauseInSeconds,
           let longestPauseLocationInAppKitCoordinates,
           markedDisplayFrame.contains(longestPauseLocationInAppKitCoordinates) {
            let pauseRegionName = regionName(
                for: toDisplayPointsTopLeftOrigin(longestPauseLocationInAppKitCoordinates),
                displaySizeInPoints: displaySizeInPoints
            )
            gestureSentence += ", pausing about \(String(format: "%.1f", longestPauseOnTrailInSeconds))s on the \(pauseRegionName)"
        }
        gestureSentence += ". Treat this as exactly what they are pointing at."

        return ScreenHighlightGesture(
            strokes: strokesOnMarkedDisplay,
            displayFrameInAppKitCoordinates: markedDisplayFrame,
            markedAreaInDisplayPointsTopLeftOrigin: markedAreaInDisplayPointsTopLeftOrigin,
            strokePointsInDisplayPointsTopLeftOrigin: strokePointsInDisplayPointsTopLeftOrigin,
            samplePointsInCoreGraphicsCoordinates: samplePointsInCoreGraphicsCoordinates,
            gestureSentence: gestureSentence
        )
    }

    /// "circled the top-right area", "scribbled over the center",
    /// "drew a line from the left toward the right".
    static func describeStroke(_ strokePoints: [CGPoint], displaySizeInPoints: CGSize) -> String {
        let strokeBoundingBox = boundingBox(of: strokePoints)
        let strokeCenter = CGPoint(x: strokeBoundingBox.midX, y: strokeBoundingBox.midY)
        let centerRegionName = regionName(for: strokeCenter, displaySizeInPoints: displaySizeInPoints)

        switch shape(of: strokePoints) {
        case .circle:
            return "circled the \(centerRegionName) area"
        case .scribble:
            return "scribbled over the \(centerRegionName)"
        case .line:
            guard let firstPoint = strokePoints.first, let lastPoint = strokePoints.last else {
                return "marked the \(centerRegionName)"
            }
            let startRegionName = regionName(for: firstPoint, displaySizeInPoints: displaySizeInPoints)
            let endRegionName = regionName(for: lastPoint, displaySizeInPoints: displaySizeInPoints)
            if startRegionName == endRegionName {
                return "drew a line across the \(centerRegionName)"
            }
            return "drew a line from the \(startRegionName) toward the \(endRegionName)"
        }
    }

    /// Circle: the stroke ends close to where it started (within a quarter
    /// of its size) and covers real area in both directions. Scribble: many
    /// back-and-forth direction changes. Anything else is a line.
    static func shape(of strokePoints: [CGPoint]) -> StrokeShape {
        guard let firstPoint = strokePoints.first, let lastPoint = strokePoints.last else { return .line }
        let strokeBoundingBox = boundingBox(of: strokePoints)
        let boundingBoxDiagonal = hypot(strokeBoundingBox.width, strokeBoundingBox.height)
        let distanceFromStartToEnd = hypot(lastPoint.x - firstPoint.x, lastPoint.y - firstPoint.y)
        let strokeLength = ScreenHighlightGestureRecorder.pathLength(of: strokePoints)

        let coversAreaInBothDirections = strokeBoundingBox.width >= 20 && strokeBoundingBox.height >= 20
        let endsNearStart = boundingBoxDiagonal > 0 && distanceFromStartToEnd <= boundingBoxDiagonal * 0.25
        let goesAroundRatherThanBackAndForth = strokeLength >= boundingBoxDiagonal * 1.8

        if horizontalDirectionChangeCount(in: strokePoints) >= 6 && !endsNearStart {
            return .scribble
        }
        if coversAreaInBothDirections && endsNearStart && goesAroundRatherThanBackAndForth {
            return .circle
        }
        return .line
    }

    /// Counts left-right reversals, ignoring wobbles under 8 points.
    private static func horizontalDirectionChangeCount(in strokePoints: [CGPoint]) -> Int {
        var directionChangeCount = 0
        var currentHorizontalDirection: CGFloat = 0
        var lastTurningPointX = strokePoints.first?.x ?? 0
        for point in strokePoints {
            let horizontalTravel = point.x - lastTurningPointX
            guard abs(horizontalTravel) >= 8 else { continue }
            let newHorizontalDirection: CGFloat = horizontalTravel > 0 ? 1 : -1
            if currentHorizontalDirection != 0 && newHorizontalDirection != currentHorizontalDirection {
                directionChangeCount += 1
            }
            currentHorizontalDirection = newHorizontalDirection
            lastTurningPointX = point.x
        }
        return directionChangeCount
    }

    /// Names a point on a 3×3 grid of the display: "top-left", "top",
    /// "top-right", "left", "center", "right", "bottom-left", "bottom",
    /// "bottom-right". Point is in display points with a top-left origin.
    static func regionName(for point: CGPoint, displaySizeInPoints: CGSize) -> String {
        guard displaySizeInPoints.width > 0, displaySizeInPoints.height > 0 else { return "center" }
        let columnIndex = min(2, max(0, Int(point.x / (displaySizeInPoints.width / 3))))
        let rowIndex = min(2, max(0, Int(point.y / (displaySizeInPoints.height / 3))))
        let rowNames = ["top", "", "bottom"]
        let columnNames = ["left", "", "right"]
        let rowName = rowNames[rowIndex]
        let columnName = columnNames[columnIndex]
        switch (rowName.isEmpty, columnName.isEmpty) {
        case (true, true): return "center"
        case (true, false): return columnName
        case (false, true): return rowName
        case (false, false): return "\(rowName)-\(columnName)"
        }
    }

    /// Nonisolated so the Accessibility reader can use it off the main thread.
    nonisolated static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let firstPoint = points.first else { return .zero }
        var minimumX = firstPoint.x, maximumX = firstPoint.x
        var minimumY = firstPoint.y, maximumY = firstPoint.y
        for point in points {
            minimumX = min(minimumX, point.x)
            maximumX = max(maximumX, point.x)
            minimumY = min(minimumY, point.y)
            maximumY = max(maximumY, point.y)
        }
        return CGRect(x: minimumX, y: minimumY, width: maximumX - minimumX, height: maximumY - minimumY)
    }
}
