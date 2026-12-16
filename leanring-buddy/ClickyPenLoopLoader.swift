//
//  ClickyPenLoopLoader.swift
//  leanring-buddy
//
//  Clicky's loading indicator, drawn in Clicky's own pen: the same
//  hand-drawn loop that `ring(...)` draws on screen (ScreenDrawingCanvas's
//  `loopPath`, same cursor blue, same white casing on the overlay), drawn
//  in and then lifted off, over and over, with a slightly different loop
//  each time, like someone circling while they think. It replaces the
//  generic spinner so waiting looks like the rest of Clicky's drawing.
//
//  It moves only while Clicky is working. With Reduce Motion on it shows
//  one finished loop and stays still.
//

import SwiftUI

struct ClickyPenLoopLoader: View {
    /// Width and height of the loop in points.
    var loaderDiameter: CGFloat = 20
    /// White casing under the ink, like the screen drawing marks, so the loop
    /// reads on any background. Off on the light panels, which use the
    /// deeper text blue instead.
    var drawsOnScreenWithCasing: Bool = false
    /// False freezes the loader, for a loader that stays in the view tree
    /// but is faded out (the cursor overlay keeps it there to avoid a pop).
    var isThinking: Bool = true

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn

    /// One full draw-in and lift-off, in seconds: calm, not frantic.
    private static let secondsPerLoop: Double = 1.5
    /// Share of each loop spent drawing in; the rest lifts the pen off.
    private static let drawInShareOfLoop: Double = 0.55
    /// Every loader counts from the same moment, so cursors on several
    /// displays draw in step.
    private static let sharedStartDate = Date()

    private var penLineWidth: CGFloat {
        // 3.5 pt like the screen marks at their size; thinner when small.
        return max(1.8, loaderDiameter * 0.15)
    }

    private var inkColor: Color {
        drawsOnScreenWithCasing ? DS.Colors.overlayCursorBlue : ClickyPanelStyle.brandBlueForText
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isThinking || isReduceMotionOn)) { timelineContext in
            Canvas { graphicsContext, canvasSize in
                drawLoop(at: timelineContext.date, canvasSize: canvasSize, in: graphicsContext)
            }
        }
        .frame(width: loaderDiameter, height: loaderDiameter)
        .accessibilityElement()
        .accessibilityLabel("Thinking")
    }

    private func drawLoop(at date: Date, canvasSize: CGSize, in graphicsContext: GraphicsContext) {
        let elapsedSeconds = date.timeIntervalSince(Self.sharedStartDate)
        let loopNumber = Int((elapsedSeconds / Self.secondsPerLoop).rounded(.down))
        let progressThroughLoop = elapsedSeconds / Self.secondsPerLoop - Double(loopNumber)

        // Reduce Motion: one finished loop, still.
        let drawnFrom: Double
        let drawnTo: Double
        if isReduceMotionOn {
            drawnFrom = 0
            drawnTo = 1
        } else if progressThroughLoop < Self.drawInShareOfLoop {
            drawnFrom = 0
            drawnTo = Self.easeInOut(progressThroughLoop / Self.drawInShareOfLoop)
        } else {
            drawnFrom = Self.easeInOut((progressThroughLoop - Self.drawInShareOfLoop) / (1 - Self.drawInShareOfLoop))
            drawnTo = 1
        }
        guard drawnTo - drawnFrom > 0.01 else { return }

        // Leave room for the casing and the loop's overshoot at the edges.
        let loopBox = CGRect(
            x: canvasSize.width * 0.14,
            y: canvasSize.height * 0.17,
            width: canvasSize.width * 0.72,
            height: canvasSize.height * 0.66
        )
        // A new seed every loop, so each circle is hand-drawn a little
        // differently, like the marks on screen.
        var randomNumbers = SeededRandomNumbers(seed: UInt64(truncatingIfNeeded: (isReduceMotionOn ? 3 : loopNumber) &* 7919 &+ 11))
        let fullLoopPath = ScreenDrawingMarkPathBuilder.loopPath(around: loopBox, randomNumbers: &randomNumbers)
        let visibleLoopPath = fullLoopPath.trimmedPath(from: drawnFrom, to: drawnTo)

        if drawsOnScreenWithCasing {
            graphicsContext.stroke(
                visibleLoopPath,
                with: .color(Color.white.opacity(0.95)),
                style: StrokeStyle(lineWidth: penLineWidth + 2.4, lineCap: .round, lineJoin: .round)
            )
        }
        graphicsContext.stroke(
            visibleLoopPath,
            with: .color(inkColor),
            style: StrokeStyle(lineWidth: penLineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private static func easeInOut(_ fraction: Double) -> Double {
        let clampedFraction = min(1, max(0, fraction))
        return clampedFraction < 0.5
            ? 2 * clampedFraction * clampedFraction
            : 1 - pow(-2 * clampedFraction + 2, 2) / 2
    }
}
