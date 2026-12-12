//
//  ClickyThinkingOrb.swift
//  leanring-buddy
//
//  Clicky's "thinking" loading indicator: a small orb made of dots spread
//  evenly over a sphere, turning slowly with a soft ripple running through
//  it, so it reads as "working on it" rather than a generic spinner. Near
//  dots are bigger and solid, far dots small and faint, which gives depth
//  with flat Clicky blue only (no gradient, no glow). Each dot sits on a
//  slightly bigger white dot so the orb stays visible on dark, blue or busy
//  screens. Inspired by the dotted "thinking orbs" loading animations;
//  written from scratch for Clicky.
//
//  It moves only while it is on screen and only while Clicky is working.
//  With Reduce Motion on it stands still and only fades gently in and out.
//

import SwiftUI

struct ClickyThinkingOrb: View {
    /// Width and height of the orb in points.
    var orbDiameter: CGFloat = 20
    var dotColor: Color = DS.Colors.overlayCursorBlue
    /// White under each dot so the orb reads on any background. Off on the
    /// light panels, where the white would only add noise.
    var drawsWhiteDotEdges: Bool = true
    /// False pauses the animation, for an orb that stays in the view tree
    /// but is faded out (the cursor overlay keeps it there to avoid a pop).
    var isThinking: Bool = true

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn

    /// Enough dots to read as a sphere at 20 pt without turning into a blob.
    private static let dotCount = 56
    /// One full turn of the orb, in seconds: calm, not frantic.
    private static let secondsPerTurn: Double = 3.2
    /// The ripple that runs over the surface, in seconds per cycle.
    private static let secondsPerRipple: Double = 1.6
    /// Tilts the turning axis toward the viewer so the top of the sphere
    /// shows, which makes the turn easier to read.
    private static let axisTiltInRadians: Double = 0.38

    /// Points spread evenly over a unit sphere (a Fibonacci sphere), worked
    /// out once. Each keeps its own angle around the axis for the ripple.
    private static let unitSpherePoints: [(x: Double, y: Double, z: Double, angleAroundAxis: Double)] = {
        let goldenAngle = Double.pi * (3 - sqrt(5))
        return (0..<dotCount).map { dotIndex in
            let heightOnSphere = 1 - 2 * (Double(dotIndex) + 0.5) / Double(dotCount)
            let ringRadius = sqrt(max(0, 1 - heightOnSphere * heightOnSphere))
            let angleAroundAxis = Double(dotIndex) * goldenAngle
            return (
                x: cos(angleAroundAxis) * ringRadius,
                y: heightOnSphere,
                z: sin(angleAroundAxis) * ringRadius,
                angleAroundAxis: angleAroundAxis
            )
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isThinking)) { timelineContext in
            let elapsedSeconds = timelineContext.date.timeIntervalSinceReferenceDate
            Canvas { graphicsContext, canvasSize in
                drawOrb(
                    elapsedSeconds: isReduceMotionOn ? 0 : elapsedSeconds,
                    canvasSize: canvasSize,
                    in: graphicsContext
                )
            }
            // Reduce Motion: the orb holds still; only its opacity breathes
            // so it still says "working".
            .opacity(isReduceMotionOn ? 0.65 + 0.35 * (0.5 + 0.5 * sin(elapsedSeconds * 2.2)) : 1)
        }
        .frame(width: orbDiameter, height: orbDiameter)
        .accessibilityElement()
        .accessibilityLabel("Thinking")
    }

    private func drawOrb(elapsedSeconds: Double, canvasSize: CGSize, in graphicsContext: GraphicsContext) {
        let orbCenter = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        // Leave room for the biggest dot and its white edge at the rim.
        let sphereRadius = Double(min(canvasSize.width, canvasSize.height)) / 2 * 0.78
        let largestDotRadius = Double(min(canvasSize.width, canvasSize.height)) * 0.065

        let turnAngle = elapsedSeconds / Self.secondsPerTurn * 2 * Double.pi
        let ripplePhase = elapsedSeconds / Self.secondsPerRipple * 2 * Double.pi
        let cosineOfTurn = cos(turnAngle)
        let sineOfTurn = sin(turnAngle)
        let cosineOfTilt = cos(Self.axisTiltInRadians)
        let sineOfTilt = sin(Self.axisTiltInRadians)

        // Turn every point, tilt it, and keep how near it is to the viewer.
        var placedDots: [(point: CGPoint, nearness: Double)] = []
        placedDots.reserveCapacity(Self.dotCount)
        for spherePoint in Self.unitSpherePoints {
            // The ripple: each dot moves slightly in and out along its own
            // direction, in a wave that travels around the sphere.
            let rippleScale = 1 + 0.07 * sin(3 * spherePoint.angleAroundAxis + 2.5 * spherePoint.y + ripplePhase)

            let turnedX = spherePoint.x * cosineOfTurn + spherePoint.z * sineOfTurn
            let turnedZ = -spherePoint.x * sineOfTurn + spherePoint.z * cosineOfTurn
            let tiltedY = spherePoint.y * cosineOfTilt - turnedZ * sineOfTilt
            let tiltedZ = spherePoint.y * sineOfTilt + turnedZ * cosineOfTilt

            let dotPoint = CGPoint(
                x: orbCenter.x + CGFloat(turnedX * sphereRadius * rippleScale),
                y: orbCenter.y - CGFloat(tiltedY * sphereRadius * rippleScale)
            )
            // 0 at the back of the sphere, 1 at the front.
            let nearness = (tiltedZ + 1) / 2
            placedDots.append((point: dotPoint, nearness: nearness))
        }

        // Far dots first, so near dots are drawn over them.
        placedDots.sort { $0.nearness < $1.nearness }

        for placedDot in placedDots {
            let dotRadius = largestDotRadius * (0.45 + 0.55 * placedDot.nearness)
            let dotOpacity = 0.28 + 0.72 * placedDot.nearness

            if drawsWhiteDotEdges {
                let edgeRadius = dotRadius + 0.7
                graphicsContext.fill(
                    Path(ellipseIn: CGRect(
                        x: placedDot.point.x - edgeRadius,
                        y: placedDot.point.y - edgeRadius,
                        width: edgeRadius * 2,
                        height: edgeRadius * 2
                    )),
                    with: .color(Color.white.opacity(0.85 * dotOpacity))
                )
            }
            graphicsContext.fill(
                Path(ellipseIn: CGRect(
                    x: placedDot.point.x - dotRadius,
                    y: placedDot.point.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )),
                with: .color(dotColor.opacity(dotOpacity))
            )
        }
    }
}
