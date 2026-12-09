//
//  ScreenDrawingCanvas.swift
//  leanring-buddy
//
//  What screen drawing has on screen, and how it is drawn. Marks live in
//  AppKit global coordinates (bottom-left origin) so one list serves every
//  display: each display's overlay draws the marks that fall on it.
//
//  Each mark has a start date (when the voice reaches it) and a reveal
//  duration: the stroke is drawn like a pen moving along it (a trimmed
//  path), so no animation state lives in the view, just dates. The overlay
//  redraws only while something is being revealed or erased.
//

import AppKit
import Combine
import SwiftUI

/// The shape of one mark, in AppKit global coordinates.
nonisolated enum ScreenDrawingMarkShape: Equatable, Sendable {
    /// Small ring under the blue cursor when it points at something.
    case pointRing(center: CGPoint)
    case ring(rect: CGRect, label: String?)
    case highlight(rect: CGRect)
    /// `start` is the left end of the line (just under the text).
    case underline(start: CGPoint, width: CGFloat)
    case arrow(from: CGPoint, to: CGPoint, label: String?)
    /// `topLeft` is where the first letter starts.
    case label(topLeft: CGPoint, text: String)
    case stepNumber(center: CGPoint, number: Int)

    /// The same shape in a display overlay's view coordinates (top-left
    /// origin of that display).
    func convertedToView(ofScreenFrame screenFrame: CGRect) -> ScreenDrawingMarkShape {
        func viewPoint(_ appKitPoint: CGPoint) -> CGPoint {
            CGPoint(x: appKitPoint.x - screenFrame.minX, y: screenFrame.maxY - appKitPoint.y)
        }
        func viewRect(_ appKitRect: CGRect) -> CGRect {
            CGRect(
                x: appKitRect.minX - screenFrame.minX,
                y: screenFrame.maxY - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
        }
        switch self {
        case .pointRing(let center):
            return .pointRing(center: viewPoint(center))
        case .ring(let rect, let label):
            return .ring(rect: viewRect(rect), label: label)
        case .highlight(let rect):
            return .highlight(rect: viewRect(rect))
        case .underline(let start, let width):
            return .underline(start: viewPoint(start), width: width)
        case .arrow(let from, let to, let label):
            return .arrow(from: viewPoint(from), to: viewPoint(to), label: label)
        case .label(let topLeft, let text):
            return .label(topLeft: viewPoint(topLeft), text: text)
        case .stepNumber(let center, let number):
            return .stepNumber(center: viewPoint(center), number: number)
        }
    }

    /// A short note for the conversation history, so a follow-up like
    /// "what's the circled thing?" makes sense to the model.
    var descriptionForModel: String {
        switch self {
        case .pointRing:
            return "pointed"
        case .ring(_, let label):
            return label.map { "circled \"\($0)\"" } ?? "circled something"
        case .highlight:
            return "highlighted an area"
        case .underline:
            return "underlined text"
        case .arrow(_, _, let label):
            return label.map { "arrow to \"\($0)\"" } ?? "drew an arrow"
        case .label(_, let text):
            return "wrote \"\(text)\""
        case .stepNumber(_, let number):
            return "step \(number)"
        }
    }

    /// A box around everything the mark covers, in the same coordinates as
    /// the shape. Used to tell which display a mark is on.
    var approximateBounds: CGRect {
        switch self {
        case .pointRing(let center):
            return CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40)
        case .ring(let rect, _), .highlight(let rect):
            return rect.insetBy(dx: -12, dy: -12)
        case .underline(let start, let width):
            return CGRect(x: start.x, y: start.y - 4, width: width, height: 8)
        case .arrow(let from, let to, _):
            return CGRect(
                x: min(from.x, to.x), y: min(from.y, to.y),
                width: abs(to.x - from.x), height: abs(to.y - from.y)
            ).insetBy(dx: -16, dy: -16)
        case .label(let topLeft, let text):
            return CGRect(x: topLeft.x, y: topLeft.y - 26, width: CGFloat(text.count) * 11, height: 26)
        case .stepNumber(let center, _):
            return CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
        }
    }
}

nonisolated struct ScreenDrawingMark: Identifiable, Sendable {
    let id: Int
    let shape: ScreenDrawingMarkShape
    /// When the pen starts on this mark (may be in the future: marks are
    /// queued to start with the spoken line they belong to).
    let drawStartDate: Date
    let revealDurationInSeconds: TimeInterval
    /// Makes each mark's hand-drawn wobble different but stable between
    /// redraws.
    let wobbleSeed: UInt64

    var revealEndDate: Date {
        drawStartDate.addingTimeInterval(revealDurationInSeconds)
    }

    /// 0 before the pen reaches it, 1 once fully drawn.
    func revealProgress(at date: Date) -> Double {
        guard revealDurationInSeconds > 0 else { return date >= drawStartDate ? 1 : 0 }
        let elapsedSeconds = date.timeIntervalSince(drawStartDate)
        return min(1, max(0, elapsedSeconds / revealDurationInSeconds))
    }
}

/// Everything drawn on screen for the current answer.
@MainActor
final class ScreenDrawingCanvas: ObservableObject {
    @Published private(set) var marks: [ScreenDrawingMark] = []
    /// True while some mark is still being revealed or the drawing is being
    /// erased. The overlay redraws every frame only then.
    @Published private(set) var isAnimating = false
    /// Set while the drawing fades away.
    @Published private(set) var erasingStartDate: Date?

    static let eraseDurationInSeconds: TimeInterval = 0.45
    /// Marks erase themselves this long after the last one finished drawing
    /// Short, so the drawing never sits over what the user is working on.
    static let marksStayOnScreenInSeconds: TimeInterval = 3

    private var nextMarkIdentifier = 0
    private var stopAnimatingTask: Task<Void, Never>?
    private var automaticEraseTask: Task<Void, Never>?
    private var finishErasingTask: Task<Void, Never>?

    var hasMarks: Bool {
        !marks.isEmpty
    }

    func addMark(shape: ScreenDrawingMarkShape, drawStartDate: Date, revealDurationInSeconds: TimeInterval) {
        // A new mark while the old drawing is fading: drop the old one now.
        if erasingStartDate != nil {
            removeAllMarksNow()
        }

        nextMarkIdentifier += 1
        marks.append(ScreenDrawingMark(
            id: nextMarkIdentifier,
            shape: shape,
            drawStartDate: drawStartDate,
            revealDurationInSeconds: revealDurationInSeconds,
            wobbleSeed: UInt64(nextMarkIdentifier) &* 2_654_435_761 &+ UInt64(Date().timeIntervalSince1970 * 1000)
        ))
        animateUntil(marks.map(\.revealEndDate).max() ?? Date())
        scheduleAutomaticErase()
    }

    /// Fades out and removes every mark (a new question, "clear()", or the
    /// drawing sat unchanged for a minute).
    func eraseAllMarks() {
        guard hasMarks, erasingStartDate == nil else { return }
        automaticEraseTask?.cancel()
        let eraseStartDate = Date()
        erasingStartDate = eraseStartDate
        animateUntil(eraseStartDate.addingTimeInterval(Self.eraseDurationInSeconds))

        finishErasingTask?.cancel()
        finishErasingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.eraseDurationInSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.erasingStartDate == eraseStartDate else { return }
            self.removeAllMarksNow()
        }
    }

    func removeAllMarksNow() {
        automaticEraseTask?.cancel()
        finishErasingTask?.cancel()
        marks.removeAll()
        erasingStartDate = nil
    }

    private func animateUntil(_ animationEndDate: Date) {
        isAnimating = true
        stopAnimatingTask?.cancel()
        // A little past the end, so the last frame drawn is the finished one.
        let secondsUntilStop = max(0, animationEndDate.timeIntervalSinceNow) + 0.1
        stopAnimatingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secondsUntilStop * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.isAnimating = false
        }
    }

    private func scheduleAutomaticErase() {
        automaticEraseTask?.cancel()
        let lastRevealEndDate = marks.map(\.revealEndDate).max() ?? Date()
        let secondsUntilErase = max(0, lastRevealEndDate.timeIntervalSinceNow) + Self.marksStayOnScreenInSeconds
        automaticEraseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secondsUntilErase * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.eraseAllMarks()
        }
    }
}

// MARK: - Hand-Drawn Paths

/// Builds the pen paths for marks, in view coordinates. A little seeded
/// wobble makes them look drawn by hand without changing between frames.
nonisolated enum ScreenDrawingMarkPathBuilder {

    /// Space between a ring and the box it goes around.
    static let ringPaddingInPoints: CGFloat = 9
    static let pointRingRadiusInPoints: CGFloat = 18

    /// The pen path for a stroked mark. Nil for marks drawn as text or a
    /// filled badge (label, step number).
    static func strokePath(for viewShape: ScreenDrawingMarkShape, wobbleSeed: UInt64) -> Path? {
        var randomNumbers = SeededRandomNumbers(seed: wobbleSeed)
        switch viewShape {
        case .pointRing(let center):
            return loopPath(
                around: CGRect(
                    x: center.x - pointRingRadiusInPoints, y: center.y - pointRingRadiusInPoints,
                    width: pointRingRadiusInPoints * 2, height: pointRingRadiusInPoints * 2
                ),
                randomNumbers: &randomNumbers
            )
        case .ring(let rect, _):
            let paddedRect = rect.insetBy(dx: -ringPaddingInPoints, dy: -ringPaddingInPoints * 0.8)
            // Very flat boxes (a menu title, a line of text) still get a loop
            // you can see, not a squashed line.
            let minimumRingHeight: CGFloat = 26
            let ringRect = paddedRect.height >= minimumRingHeight
                ? paddedRect
                : paddedRect.insetBy(dx: 0, dy: -(minimumRingHeight - paddedRect.height) / 2)
            return loopPath(around: ringRect, randomNumbers: &randomNumbers)
        case .highlight(let rect):
            return wavyLinePath(
                from: CGPoint(x: rect.minX, y: rect.midY),
                to: CGPoint(x: rect.maxX, y: rect.midY),
                waveHeight: 0.8,
                randomNumbers: &randomNumbers
            )
        case .underline(let start, let width):
            return wavyLinePath(
                from: CGPoint(x: start.x, y: start.y + 3),
                to: CGPoint(x: start.x + width, y: start.y + 3 + randomNumbers.nextCGFloat(in: -2...2)),
                waveHeight: 1.4,
                randomNumbers: &randomNumbers
            )
        case .arrow(let from, let to, _):
            return arrowPath(from: from, to: to, randomNumbers: &randomNumbers)
        case .label, .stepNumber:
            return nil
        }
    }

    /// An oval loop around a box, started near the top-left and overshooting
    /// a little past where it began, like a circle drawn with a pen.
    static func loopPath(around rect: CGRect, randomNumbers: inout SeededRandomNumbers) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radiusX = rect.width / 2
        let radiusY = rect.height / 2
        let startAngle = -Double.pi * 0.62 + randomNumbers.nextValue(in: -0.2...0.2)
        let sweepAngle = Double.pi * 2 * 1.09
        let firstWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        let secondWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        // The loop ends a little outside where it started, so the overlap
        // shows instead of closing perfectly.
        let spiralGrowth = randomNumbers.nextValue(in: 0.03...0.07)

        var path = Path()
        let stepCount = 72
        for stepIndex in 0...stepCount {
            let stepFraction = Double(stepIndex) / Double(stepCount)
            let angle = startAngle + sweepAngle * stepFraction
            let wobble = 1
                + 0.025 * sin(3 * angle + firstWavePhase)
                + 0.015 * sin(5 * angle + secondWavePhase)
                + spiralGrowth * stepFraction
            let point = CGPoint(
                x: center.x + CGFloat(cos(angle) * wobble) * radiusX,
                y: center.y + CGFloat(sin(angle) * wobble) * radiusY
            )
            if stepIndex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    static func wavyLinePath(
        from startPoint: CGPoint,
        to endPoint: CGPoint,
        waveHeight: CGFloat,
        randomNumbers: inout SeededRandomNumbers
    ) -> Path {
        let lineLength = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
        let stepCount = max(2, Int(lineLength / 8))
        let wavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        // Perpendicular to the line, for the wobble.
        let normalX = lineLength > 0 ? -(endPoint.y - startPoint.y) / lineLength : 0
        let normalY = lineLength > 0 ? (endPoint.x - startPoint.x) / lineLength : 1

        var path = Path()
        for stepIndex in 0...stepCount {
            let stepFraction = CGFloat(stepIndex) / CGFloat(stepCount)
            let offset = waveHeight * CGFloat(sin(Double(stepFraction) * 9 + wavePhase))
            let point = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * stepFraction + normalX * offset,
                y: startPoint.y + (endPoint.y - startPoint.y) * stepFraction + normalY * offset
            )
            if stepIndex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    /// A gently curved shaft, then the two strokes of the head, in drawing
    /// order (so a trimmed path draws the head last).
    static func arrowPath(from startPoint: CGPoint, to endPoint: CGPoint, randomNumbers: inout SeededRandomNumbers) -> Path {
        let deltaX = endPoint.x - startPoint.x
        let deltaY = endPoint.y - startPoint.y
        let arrowLength = max(1, hypot(deltaX, deltaY))
        let bendDirection: CGFloat = randomNumbers.nextValue(in: 0.0...1.0) < 0.5 ? -1 : 1
        let bendAmount = min(arrowLength * 0.18, 60) * bendDirection
        let controlPoint = CGPoint(
            x: (startPoint.x + endPoint.x) / 2 - deltaY / arrowLength * bendAmount,
            y: (startPoint.y + endPoint.y) / 2 + deltaX / arrowLength * bendAmount
        )

        var path = Path()
        path.move(to: startPoint)
        path.addQuadCurve(to: endPoint, control: controlPoint)

        // The head follows the curve's direction where it arrives.
        let arrivalAngle = atan2(endPoint.y - controlPoint.y, endPoint.x - controlPoint.x)
        let headLength = min(15, arrowLength * 0.35)
        let headSpreadAngle: CGFloat = 0.5
        let firstHeadEnd = CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle - headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle - headSpreadAngle)
        )
        let secondHeadEnd = CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle + headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle + headSpreadAngle)
        )
        path.move(to: firstHeadEnd)
        path.addLine(to: endPoint)
        path.addLine(to: secondHeadEnd)
        return path
    }
}

/// Small deterministic random numbers (SplitMix64), so a mark's wobble is
/// the same on every frame.
nonisolated struct SeededRandomNumbers {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func nextValue(in range: ClosedRange<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        mixed = mixed ^ (mixed >> 31)
        let unitValue = Double(mixed >> 11) / Double(1 << 53)
        return range.lowerBound + (range.upperBound - range.lowerBound) * unitValue
    }

    mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat(nextValue(in: Double(range.lowerBound)...Double(range.upperBound)))
    }
}

// MARK: - Overlay View

/// Draws the marks on one display's overlay. Click-through, like the rest
/// of the overlay, and never in screenshots (Clicky leaves its own windows
/// out of captures).
struct ScreenDrawingMarksView: View {
    @ObservedObject var screenDrawingCanvas: ScreenDrawingCanvas
    let screenFrame: CGRect

    /// Handwriting that ships with macOS.
    private static let handwritingFontName = "Noteworthy-Bold"
    private static let penLineWidth: CGFloat = 3.5

    var body: some View {
        TimelineView(.animation(paused: !screenDrawingCanvas.isAnimating)) { timelineContext in
            Canvas { graphicsContext, canvasSize in
                // When nothing is animating, the timeline's date is stale;
                // every mark is finished by then anyway.
                let drawingDate = screenDrawingCanvas.isAnimating ? timelineContext.date : Date()
                let eraseOpacity: Double = {
                    guard let erasingStartDate = screenDrawingCanvas.erasingStartDate else { return 1 }
                    let erasedFraction = drawingDate.timeIntervalSince(erasingStartDate) / ScreenDrawingCanvas.eraseDurationInSeconds
                    return max(0, 1 - erasedFraction)
                }()
                guard eraseOpacity > 0 else { return }
                graphicsContext.opacity = eraseOpacity

                let visibleArea = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -40, dy: -40)
                for mark in screenDrawingCanvas.marks {
                    let revealProgress = mark.revealProgress(at: drawingDate)
                    guard revealProgress > 0 else { continue }
                    let viewShape = mark.shape.convertedToView(ofScreenFrame: screenFrame)
                    guard viewShape.approximateBounds.intersects(visibleArea) else { continue }
                    draw(viewShape, wobbleSeed: mark.wobbleSeed, revealProgress: revealProgress, canvasSize: canvasSize, in: graphicsContext)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(
        _ viewShape: ScreenDrawingMarkShape,
        wobbleSeed: UInt64,
        revealProgress: Double,
        canvasSize: CGSize,
        in graphicsContext: GraphicsContext
    ) {
        let penColor = DS.Colors.overlayCursorBlue

        if let strokePath = ScreenDrawingMarkPathBuilder.strokePath(for: viewShape, wobbleSeed: wobbleSeed) {
            let revealedPath = strokePath.trimmedPath(from: 0, to: revealProgress)
            if case .highlight(let rect) = viewShape {
                // A highlighter: a wide translucent band, no glow.
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(penColor.opacity(0.28)),
                    style: StrokeStyle(lineWidth: max(8, rect.height + 4), lineCap: .butt, lineJoin: .round)
                )
            } else {
                graphicsContext.drawLayer { glowContext in
                    glowContext.addFilter(.shadow(color: penColor.opacity(0.6), radius: 4))
                    glowContext.stroke(
                        revealedPath,
                        with: .color(penColor),
                        style: StrokeStyle(lineWidth: Self.penLineWidth, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }

        // Words appear once their shape is mostly drawn.
        let textOpacity = max(0, min(1, (revealProgress - 0.55) / 0.45))

        switch viewShape {
        case .ring(let rect, let label):
            guard let label, textOpacity > 0 else { return }
            let ringRightEdge = rect.maxX + ScreenDrawingMarkPathBuilder.ringPaddingInPoints + 8
            let fitsOnTheRight = ringRightEdge + estimatedHandwritingWidth(of: label) < canvasSize.width
            drawHandwriting(
                label,
                at: fitsOnTheRight
                    ? CGPoint(x: ringRightEdge, y: rect.midY)
                    : CGPoint(x: rect.minX - ScreenDrawingMarkPathBuilder.ringPaddingInPoints - 8, y: rect.midY),
                anchor: fitsOnTheRight ? .leading : .trailing,
                opacity: textOpacity,
                in: graphicsContext
            )

        case .arrow(let from, let to, let label):
            guard let label, textOpacity > 0 else { return }
            // The name sits at the arrow's tail, on the side away from where
            // the arrow goes.
            let deltaX = to.x - from.x
            let deltaY = to.y - from.y
            let labelAnchor: UnitPoint
            let labelPosition: CGPoint
            if abs(deltaX) >= abs(deltaY) {
                labelAnchor = deltaX >= 0 ? .trailing : .leading
                labelPosition = CGPoint(x: from.x + (deltaX >= 0 ? -8 : 8), y: from.y)
            } else {
                labelAnchor = deltaY >= 0 ? .bottom : .top
                labelPosition = CGPoint(x: from.x, y: from.y + (deltaY >= 0 ? -6 : 6))
            }
            drawHandwriting(label, at: labelPosition, anchor: labelAnchor, opacity: textOpacity, in: graphicsContext)

        case .label(let topLeft, let text):
            // Written words have no stroke, so they fade in over the reveal.
            drawHandwriting(text, at: topLeft, anchor: .topLeading, opacity: revealProgress, in: graphicsContext)

        case .stepNumber(let center, let number):
            // A badge that pops in.
            let badgeRadius: CGFloat = 13 * CGFloat(min(1, revealProgress * 1.15))
            let badgeRect = CGRect(x: center.x - badgeRadius, y: center.y - badgeRadius, width: badgeRadius * 2, height: badgeRadius * 2)
            graphicsContext.drawLayer { badgeContext in
                badgeContext.addFilter(.shadow(color: penColor.opacity(0.6), radius: 4))
                badgeContext.fill(Path(ellipseIn: badgeRect), with: .color(penColor))
            }
            var numberContext = graphicsContext
            numberContext.opacity *= revealProgress
            numberContext.draw(
                Text("\(number)").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundColor(.white),
                at: center,
                anchor: .center
            )

        case .pointRing, .highlight, .underline:
            return
        }
    }

    private func drawHandwriting(
        _ text: String,
        at position: CGPoint,
        anchor: UnitPoint,
        opacity: Double,
        in graphicsContext: GraphicsContext
    ) {
        var textContext = graphicsContext
        textContext.opacity *= opacity
        // A soft white halo keeps the words readable on busy or dark screens.
        textContext.addFilter(.shadow(color: .white.opacity(0.9), radius: 2.5))
        textContext.draw(
            Text(text)
                .font(.custom(Self.handwritingFontName, size: 20))
                .foregroundColor(DS.Colors.overlayCursorBlue),
            at: position,
            anchor: anchor
        )
    }

    private func estimatedHandwritingWidth(of text: String) -> CGFloat {
        CGFloat(text.count) * 11
    }
}
