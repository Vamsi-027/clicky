//
//  ClickyCursorMoodView.swift
//  leanring-buddy
//
//  Draws Clicky's cursor (the blue triangle with eyes) in its current
//  mood. The poses, blends and outline come from ClickyCursorMoods.swift;
//  this file only paints them in a Canvas, about 60 times a second while
//  the cursor is on this screen.
//

import SwiftUI

struct ClickyCursorMoodView: View {
    let mood: ClickyCursorMood
    let audioPowerLevel: CGFloat
    /// False when the cursor is hidden on this screen, so nothing redraws.
    let isAnimating: Bool

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn
    @State private var moodAnimator = ClickyCursorMoodAnimator()

    /// Screen points per cursor unit. The resting triangle is 26 units
    /// wide, so about 20 pt, a little bigger than the old 16 pt triangle
    /// so the eyes read.
    static let pointsPerCursorUnit: CGFloat = 0.78
    /// The canvas is bigger than the body so the ear, waves, dots, hands
    /// and the "?" fit around it.
    static let canvasSizeInCursorUnits: CGFloat = 60

    var body: some View {
        let canvasSideInPoints = Self.canvasSizeInCursorUnits * Self.pointsPerCursorUnit
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isAnimating)) { _ in
            Canvas { graphicsContext, canvasSize in
                // Date() rather than the timeline's date, so a mood change
                // while paused still starts its blend at the right time.
                let pose = moodAnimator.pose(
                    showing: mood,
                    at: Date(),
                    voiceLevel: ClickyCursorMoodMath.voiceLevel(fromAudioPowerLevel: Double(audioPowerLevel)),
                    isReduceMotionOn: isReduceMotionOn
                )
                ClickyCursorMoodDrawing.draw(
                    pose,
                    in: graphicsContext,
                    canvasSize: canvasSize,
                    pointsPerCursorUnit: Self.pointsPerCursorUnit
                )
            }
        }
        .frame(width: canvasSideInPoints, height: canvasSideInPoints)
        // A thin white edge and a small soft shadow keep it visible on
        // blue, dark or busy screens, instead of a glow.
        .shadow(color: Color.black.opacity(0.3), radius: 2, x: 0, y: 1)
        .allowsHitTesting(false)
    }
}

/// Paints one pose. The canvas center is the body's turning point
/// (16, 18), so `.position(cursorPosition)` puts the body where the old
/// triangle was, and the overlay's flight rotation (a `rotationEffect`
/// around the view's center) turns the body around that same point.
enum ClickyCursorMoodDrawing {
    private static let pupilNavy = Color(red: 14 / 255, green: 28 / 255, blue: 54 / 255)
    private static let outlineWhite = Color.white

    static func draw(
        _ pose: ClickyCursorMoodPose,
        in graphicsContext: GraphicsContext,
        canvasSize: CGSize,
        pointsPerCursorUnit: CGFloat
    ) {
        let rotationCenter = ClickyCursorMoodPose.rotationCenter

        // Cursor units, centered on the turning point.
        var unitContext = graphicsContext
        unitContext.translateBy(x: canvasSize.width / 2, y: canvasSize.height / 2)
        unitContext.scaleBy(x: pointsPerCursorUnit, y: pointsPerCursorUnit)
        unitContext.translateBy(x: -rotationCenter.x, y: -rotationCenter.y)

        // Things that stay level even when the body tilts (ear, waves,
        // dots, "?", sparkles) move with the body's bob.
        var levelContext = unitContext
        levelContext.translateBy(x: pose.offsetX, y: pose.offsetY)

        // The body: bob, squash around the turning point, then tilt.
        var bodyContext = levelContext
        bodyContext.translateBy(x: rotationCenter.x, y: rotationCenter.y)
        bodyContext.scaleBy(x: pose.squashX, y: pose.squashY)
        bodyContext.rotate(by: .degrees(pose.rotationDegrees))
        bodyContext.translateBy(x: -rotationCenter.x, y: -rotationCenter.y)

        drawSoundWaves(pose, in: levelContext)
        drawKeyboard(pose, in: bodyContext)
        drawBody(pose, in: bodyContext)
        drawEyes(pose, in: bodyContext)
        drawThinkingBrows(pose, in: bodyContext)
        drawUnsureBrows(pose, in: bodyContext)
        drawHappyCheeks(pose, in: bodyContext)
        drawShrugHands(pose, in: bodyContext)
        drawTypingHands(pose, in: bodyContext)
        drawStartledBurst(pose, in: bodyContext)
        drawEar(pose, in: levelContext)
        drawThinkingDots(pose, in: levelContext)
        drawQuestionMark(pose, in: levelContext)
        drawWorkSparkles(pose, in: levelContext)
    }

    private static func color(_ moodColor: ClickyCursorMoodColor, opacity: Double = 1) -> Color {
        Color(red: moodColor.red, green: moodColor.green, blue: moodColor.blue).opacity(opacity)
    }

    // MARK: Body and eyes

    private static func drawBody(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        let outlinePoints = ClickyCursorBodyOutline.outlinePoints(for: pose.body)
        guard let firstOutlinePoint = outlinePoints.first else { return }
        var bodyPath = Path()
        bodyPath.move(to: firstOutlinePoint)
        for outlinePoint in outlinePoints.dropFirst() {
            bodyPath.addLine(to: outlinePoint)
        }
        bodyPath.closeSubpath()

        // The gradient runs top to bottom, turned by the pose's angle
        // around the middle of the body.
        let gradientAngleInRadians = pose.gradientAngleDegrees * .pi / 180
        let gradientDirection = CGPoint(x: sin(gradientAngleInRadians), y: cos(gradientAngleInRadians))
        let gradientMiddle = CGPoint(x: 16, y: 15)
        let gradientHalfLength: CGFloat = 12
        bodyContext.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [color(pose.topColor), color(pose.bottomColor)]),
                startPoint: CGPoint(
                    x: gradientMiddle.x - gradientDirection.x * gradientHalfLength,
                    y: gradientMiddle.y - gradientDirection.y * gradientHalfLength
                ),
                endPoint: CGPoint(
                    x: gradientMiddle.x + gradientDirection.x * gradientHalfLength,
                    y: gradientMiddle.y + gradientDirection.y * gradientHalfLength
                )
            )
        )
        bodyContext.stroke(bodyPath, with: .color(outlineWhite), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
    }

    private static func drawEyes(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        let eyesToDraw: [(eye: ClickyCursorEyePose, restingCenterX: Double, side: Double)] = [
            (pose.leftEye, 12.9, -1),
            (pose.rightEye, 19.1, 1)
        ]
        for (eye, restingCenterX, side) in eyesToDraw {
            let eyeCenter = CGPoint(x: restingCenterX + eye.shiftX, y: pose.eyeCenterY)
            if pose.happyEyesAmount > 0.5 {
                drawHappyEye(at: eyeCenter, in: bodyContext)
            } else {
                drawOpenEye(eye, at: eyeCenter, side: side, lidColor: color(pose.lidColor), in: bodyContext)
            }
        }
    }

    /// A white ^ arc.
    private static func drawHappyEye(at eyeCenter: CGPoint, in bodyContext: GraphicsContext) {
        let arcHalfWidth: CGFloat = 1.85
        var happyEyePath = Path()
        happyEyePath.move(to: CGPoint(x: eyeCenter.x - arcHalfWidth, y: eyeCenter.y + 0.6))
        happyEyePath.addQuadCurve(
            to: CGPoint(x: eyeCenter.x + arcHalfWidth, y: eyeCenter.y + 0.6),
            control: CGPoint(x: eyeCenter.x, y: eyeCenter.y - arcHalfWidth)
        )
        bodyContext.stroke(happyEyePath, with: .color(outlineWhite), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
    }

    private static func drawOpenEye(
        _ eye: ClickyCursorEyePose,
        at eyeCenter: CGPoint,
        side: Double,
        lidColor: Color,
        in bodyContext: GraphicsContext
    ) {
        let eyeHalfWidth = eye.radius * eye.widthScale
        let eyeHalfHeight = eye.radius * max(0.08, eye.openness)
        let eyeRect = CGRect(
            x: eyeCenter.x - eyeHalfWidth,
            y: eyeCenter.y - eyeHalfHeight,
            width: eyeHalfWidth * 2,
            height: eyeHalfHeight * 2
        )
        let eyeWhitePath = Path(ellipseIn: eyeRect)
        bodyContext.fill(eyeWhitePath, with: .color(.white))

        var insideEyeContext = bodyContext
        insideEyeContext.clip(to: eyeWhitePath)

        let pupilCenter = CGPoint(x: eyeCenter.x + eye.pupilOffsetX, y: eyeCenter.y + eye.pupilOffsetY)
        insideEyeContext.fill(
            Path(ellipseIn: CGRect(
                x: pupilCenter.x - eye.pupilRadius,
                y: pupilCenter.y - eye.pupilRadius,
                width: eye.pupilRadius * 2,
                height: eye.pupilRadius * 2
            )),
            with: .color(pupilNavy)
        )
        let highlightRadius: CGFloat = 0.42
        insideEyeContext.fill(
            Path(ellipseIn: CGRect(
                x: pupilCenter.x + 0.45 - highlightRadius,
                y: pupilCenter.y - 0.45 - highlightRadius,
                width: highlightRadius * 2,
                height: highlightRadius * 2
            )),
            with: .color(.white)
        )

        // Droopy lid: body-colored, covering the top of the eye, its edge
        // sloping down toward the outer corner.
        if eye.lidAmount > 0.01 {
            var lidContext = insideEyeContext
            lidContext.translateBy(x: eyeCenter.x, y: eyeCenter.y)
            lidContext.rotate(by: .degrees(side < 0 ? -eye.lidTiltDegrees : eye.lidTiltDegrees))
            let lidEdgeY = -eyeHalfHeight + eye.lidAmount * eyeHalfHeight * 2
            let lidRect = CGRect(
                x: -eyeHalfWidth * 2,
                y: -eyeHalfHeight * 3,
                width: eyeHalfWidth * 4,
                height: lidEdgeY + eyeHalfHeight * 3
            )
            lidContext.fill(Path(lidRect), with: .color(lidColor))
        }
    }

    // MARK: Listening

    private static func listeningEarCenterX(_ pose: ClickyCursorMoodPose) -> CGFloat {
        CGFloat(16 - 7.2 * (1 - 0.22 * pose.headTurnAmount))
    }

    private static func drawEar(_ pose: ClickyCursorMoodPose, in levelContext: GraphicsContext) {
        guard pose.listeningAmount > 0.01 else { return }
        let earCenter = CGPoint(x: listeningEarCenterX(pose), y: 20)
        let earHalfWidth = 2.1 * pose.headTurnAmount
        let earHalfHeight: CGFloat = 3
        var earContext = levelContext
        earContext.opacity = pose.listeningAmount
        let earPath = Path(ellipseIn: CGRect(
            x: earCenter.x - earHalfWidth,
            y: earCenter.y - earHalfHeight,
            width: earHalfWidth * 2,
            height: earHalfHeight * 2
        ))
        earContext.fill(earPath, with: .color(color(pose.bottomColor)))
        earContext.stroke(earPath, with: .color(outlineWhite), lineWidth: 1)
        // The inner curve of the ear.
        var innerEarPath = Path()
        innerEarPath.move(to: CGPoint(x: earCenter.x + earHalfWidth * 0.2, y: earCenter.y - 1.4))
        innerEarPath.addQuadCurve(
            to: CGPoint(x: earCenter.x + earHalfWidth * 0.2, y: earCenter.y + 1.4),
            control: CGPoint(x: earCenter.x - earHalfWidth * 0.7, y: earCenter.y)
        )
        earContext.stroke(innerEarPath, with: .color(outlineWhite.opacity(0.85)), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
    }

    /// Three arcs moving in toward the ear, as strong as the voice.
    private static func drawSoundWaves(_ pose: ClickyCursorMoodPose, in levelContext: GraphicsContext) {
        guard pose.listeningAmount > 0.01 else { return }
        let wavesCenter = CGPoint(x: 16 - 7.5 * (1 - 0.22 * pose.headTurnAmount), y: 20)
        let voiceStrength = 0.25 + 0.75 * min(1, pose.voiceLevel)
        for waveIndex in 0..<3 {
            let wavePhase = (pose.clockSeconds * 0.9 + Double(waveIndex) / 3).truncatingRemainder(dividingBy: 1)
            let waveRadius = 10 - wavePhase * 7
            var wavePath = Path()
            wavePath.addArc(
                center: wavesCenter,
                radius: waveRadius,
                startAngle: .degrees(150),
                endAngle: .degrees(210),
                clockwise: false
            )
            let waveOpacity = (1 - wavePhase) * voiceStrength * pose.listeningAmount
            levelContext.stroke(
                wavePath,
                with: .color(color(pose.bottomColor, opacity: waveOpacity)),
                style: StrokeStyle(lineWidth: 1, lineCap: .round)
            )
        }
    }

    // MARK: Thinking

    private static func drawThinkingBrows(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        guard pose.thinkingAmount > 0.01 else { return }
        var browPath = Path()
        browPath.move(to: CGPoint(x: 11.2, y: 15.0))
        browPath.addQuadCurve(to: CGPoint(x: 14.6, y: 14.6), control: CGPoint(x: 12.9, y: 13.2))
        browPath.move(to: CGPoint(x: 17.6, y: 14.2))
        browPath.addQuadCurve(to: CGPoint(x: 21.0, y: 13.8), control: CGPoint(x: 19.4, y: 12.4))
        bodyContext.stroke(
            browPath,
            with: .color(outlineWhite.opacity(pose.thinkingAmount)),
            style: StrokeStyle(lineWidth: 0.9, lineCap: .round)
        )
    }

    private static func drawThinkingDots(_ pose: ClickyCursorMoodPose, in levelContext: GraphicsContext) {
        guard pose.thinkingAmount > 0.01 else { return }
        for dotIndex in 0..<3 {
            let dotCenter = CGPoint(x: 24 + 2.6 * Double(dotIndex), y: 1 - 1.4 * Double(dotIndex))
            let dotRadius = 0.6 + 0.25 * max(0, sin(4 * pose.clockSeconds - Double(dotIndex)))
            levelContext.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotRadius, y: dotCenter.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)),
                with: .color(color(pose.bottomColor, opacity: pose.thinkingAmount))
            )
        }
    }

    // MARK: Happy

    private static func drawHappyCheeks(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        guard pose.happyAmount > 0.01 else { return }
        for cheekCenterX in [9.4, 22.6] {
            bodyContext.fill(
                Path(ellipseIn: CGRect(x: cheekCenterX - 1.6, y: 22.4 - 0.9, width: 3.2, height: 1.8)),
                with: .color(outlineWhite.opacity(0.45 * pose.happyAmount))
            )
        }
    }

    // MARK: Unsure

    private static func drawUnsureBrows(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        guard pose.unsureAmount > 0.01 else { return }
        let shrug = pose.shrugAmount
        let eyeY = pose.eyeCenterY
        var browPath = Path()
        // One brow raised in a curve, the other flat and a little tilted.
        browPath.move(to: CGPoint(x: 11.0, y: eyeY - 3.4 - 1.2 * shrug))
        browPath.addQuadCurve(
            to: CGPoint(x: 14.7, y: eyeY - 3.8 - 1.2 * shrug),
            control: CGPoint(x: 12.9, y: eyeY - 5.0 - 1.6 * shrug)
        )
        browPath.move(to: CGPoint(x: 17.4, y: eyeY - 3.6))
        browPath.addLine(to: CGPoint(x: 20.9, y: eyeY - 3.6 + 0.4 * shrug))
        bodyContext.stroke(
            browPath,
            with: .color(outlineWhite.opacity(pose.unsureAmount)),
            style: StrokeStyle(lineWidth: 0.9, lineCap: .round)
        )
    }

    /// Two little round hands that come up beside the shoulders.
    private static func drawShrugHands(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        let shrug = pose.shrugAmount * pose.unsureAmount
        guard shrug > 0.01 else { return }
        for handCenterX in [3.4 - 0.8 * shrug, 28.6 + 0.8 * shrug] {
            let handPath = Path(ellipseIn: CGRect(
                x: handCenterX - 2.2 * shrug,
                y: 24.2 - 3.4 * shrug - 1.9 * shrug,
                width: 4.4 * shrug,
                height: 3.8 * shrug
            ))
            bodyContext.fill(handPath, with: .color(color(pose.bottomColor)))
            bodyContext.stroke(handPath, with: .color(outlineWhite), lineWidth: 0.8)
        }
    }

    private static func drawQuestionMark(_ pose: ClickyCursorMoodPose, in levelContext: GraphicsContext) {
        guard pose.unsureAmount > 0.01 else { return }
        let questionMark = Text("?")
            .font(.system(size: 7, weight: .bold, design: .rounded))
            .foregroundColor(color(pose.bottomColor, opacity: pose.unsureAmount))
        levelContext.draw(questionMark, at: CGPoint(x: 25, y: 3))
    }

    // MARK: Startled

    /// Short lines bursting out from the corners and the sides.
    private static func drawStartledBurst(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        let burst = pose.jumpAmount * pose.startledAmount
        guard burst > 0.01 else { return }
        let burstCenter = CGPoint(x: 16, y: 18)
        let burstStartPoints = [
            CGPoint(x: 16, y: -3), CGPoint(x: 31, y: 27), CGPoint(x: 1, y: 27),
            CGPoint(x: 24, y: 10), CGPoint(x: 8, y: 10)
        ]
        var burstPath = Path()
        for burstStartPoint in burstStartPoints {
            let outwardX = burstStartPoint.x - burstCenter.x
            let outwardY = burstStartPoint.y - burstCenter.y
            burstPath.move(to: burstStartPoint)
            burstPath.addLine(to: CGPoint(
                x: burstStartPoint.x + outwardX * 0.25 * burst,
                y: burstStartPoint.y + outwardY * 0.25 * burst
            ))
        }
        bodyContext.stroke(
            burstPath,
            with: .color(color(pose.bottomColor, opacity: burst)),
            style: StrokeStyle(lineWidth: 1.1, lineCap: .round)
        )
    }

    // MARK: Working

    private static func drawKeyboard(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        guard pose.workingAmount > 0.01 else { return }
        var keyboardContext = bodyContext
        keyboardContext.opacity = pose.workingAmount
        let keyboardPath = Path(roundedRect: CGRect(x: 5.5, y: 28.4, width: 21, height: 3.6), cornerRadius: 1.4)
        keyboardContext.fill(keyboardPath, with: .color(pupilNavy.opacity(0.85)))
        for keyIndex in 0..<6 {
            let isLitByLeftHand = keyIndex == 1 && pose.leftHandTapAmount > 0.6
            let isLitByRightHand = keyIndex == 4 && pose.rightHandTapAmount > 0.6
            let keyOpacity = (isLitByLeftHand || isLitByRightHand) ? 1.0 : 0.45
            keyboardContext.fill(
                Path(roundedRect: CGRect(x: 7.4 + 3 * Double(keyIndex), y: 29.4, width: 2.4, height: 1.2), cornerRadius: 0.4),
                with: .color(outlineWhite.opacity(keyOpacity))
            )
        }
    }

    private static func drawTypingHands(_ pose: ClickyCursorMoodPose, in bodyContext: GraphicsContext) {
        guard pose.workingAmount > 0.01 else { return }
        var handsContext = bodyContext
        handsContext.opacity = pose.workingAmount
        let handCenters = [
            CGPoint(x: 11, y: 27.6 - 1.6 * pose.leftHandTapAmount),
            CGPoint(x: 21, y: 27.6 - 1.6 * pose.rightHandTapAmount)
        ]
        for handCenter in handCenters {
            let handPath = Path(ellipseIn: CGRect(x: handCenter.x - 2.4, y: handCenter.y - 2, width: 4.8, height: 4))
            handsContext.fill(handPath, with: .color(color(pose.bottomColor)))
            handsContext.stroke(handPath, with: .color(outlineWhite), lineWidth: 0.8)
        }
    }

    /// Two small diamonds drifting up beside the tip.
    private static func drawWorkSparkles(_ pose: ClickyCursorMoodPose, in levelContext: GraphicsContext) {
        guard pose.workingAmount > 0.01 else { return }
        for sparkleIndex in 0..<2 {
            let risePhase = (pose.clockSeconds * 0.9 + Double(sparkleIndex) * 0.5).truncatingRemainder(dividingBy: 1)
            let sparkleCenter = CGPoint(x: 25 + 2 * Double(sparkleIndex), y: 9 - risePhase * 8)
            let sparkleHalfSize = 0.9 + 0.4 * sin(risePhase * .pi)
            var sparklePath = Path()
            sparklePath.move(to: CGPoint(x: sparkleCenter.x, y: sparkleCenter.y - sparkleHalfSize))
            sparklePath.addLine(to: CGPoint(x: sparkleCenter.x + sparkleHalfSize * 0.6, y: sparkleCenter.y))
            sparklePath.addLine(to: CGPoint(x: sparkleCenter.x, y: sparkleCenter.y + sparkleHalfSize))
            sparklePath.addLine(to: CGPoint(x: sparkleCenter.x - sparkleHalfSize * 0.6, y: sparkleCenter.y))
            sparklePath.closeSubpath()
            levelContext.fill(
                sparklePath,
                with: .color(color(pose.topColor, opacity: sin(risePhase * .pi) * pose.workingAmount))
            )
        }
    }
}
