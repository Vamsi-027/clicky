//
//  ClickyCursorMoods.swift
//  leanring-buddy
//
//  Clicky's cursor, the blue triangle with eyes, shows how it feels:
//  calm while it waits, turns an ear to listen, looks up curious while
//  it thinks, bounces when something worked, shrugs when unsure, jumps
//  when stopped, shakes its head and droops when something failed, and
//  types on a tiny keyboard while it works in the user's apps. Each mood
//  changes the color, the eyes and the shape itself (rounder, pinched,
//  squashed, tilted), and moods blend into each other quickly (reactions snap in).
//
//  Everything here is plain math in a 32x32 "cursor unit" space (y down,
//  the tip at the top, the body around (16, 18)): the pose for a mood at
//  a moment, the blend between two poses, and the body outline. The view
//  (ClickyCursorMoodView.swift) only draws a pose.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Moods

enum ClickyCursorMood: String, CaseIterable, Sendable {
    /// Waiting beside the mouse: soft breathing, eyes wander a little.
    case calm
    /// Push-to-talk held: turns sideways and holds an ear out, sound
    /// waves follow the user's voice level.
    case listening
    /// Waiting for the answer: raised curious brows, looks up, three dots.
    case thinking
    /// Flying to or pointing at something: sharp tip, eyes on the tip.
    case pointing
    /// A walkthrough or task finished: bounces with ^ ^ eyes, coral pink.
    case happy
    /// Couldn't tell what to do: shrugs with two little round hands, "?".
    case unsure
    /// Stopped by Escape or "stop": a quick jump with big eyes.
    case startled
    /// Something failed: shakes its head, droopy lids, hangs its head.
    case sorry
    /// Doing a task in the user's apps: types on a tiny keyboard.
    case working

    /// A reaction plays once for this long, then the cursor goes back to
    /// the mood of what Clicky is doing. Moods that follow a state (calm,
    /// listening, thinking, pointing, working) last as long as the state.
    var reactionLengthInSeconds: Double? {
        switch self {
        case .happy: return 1.2
        case .unsure: return 1.6
        case .startled: return 0.8
        case .sorry: return 2.4
        case .calm, .listening, .thinking, .pointing, .working: return nil
        }
    }
}

/// Which mood the cursor shows for what Clicky is doing right now.
enum ClickyCursorMoodRules {
    /// - Parameters:
    ///   - isListening: push-to-talk is held.
    ///   - isWaitingForAnswer: the question went out and nothing is spoken yet.
    ///   - isWorkingInApps: Do it for me is running, or a page is being read ahead.
    ///   - reactionMood: a reaction still playing (happy, unsure, startled, sorry).
    static func moodToShow(
        isListening: Bool,
        isWaitingForAnswer: Bool,
        isWorkingInApps: Bool,
        reactionMood: ClickyCursorMood?
    ) -> ClickyCursorMood {
        // The user talking always wins: a new press starts a new turn.
        if isListening { return .listening }
        if let reactionMood { return reactionMood }
        if isWorkingInApps { return .working }
        if isWaitingForAnswer { return .thinking }
        return .calm
    }
}

// MARK: - Colors

struct ClickyCursorMoodColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    /// "#RRGGBB" only; anything else is Clicky blue.
    init(hex hexString: String) {
        let hexDigits = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard hexDigits.count == 6, let packedValue = UInt32(hexDigits, radix: 16) else {
            self.init(red: 0.2, green: 0.5, blue: 1.0)
            return
        }
        self.init(
            red: Double((packedValue >> 16) & 0xFF) / 255.0,
            green: Double((packedValue >> 8) & 0xFF) / 255.0,
            blue: Double(packedValue & 0xFF) / 255.0
        )
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    func blended(toward otherColor: ClickyCursorMoodColor, fraction: Double) -> ClickyCursorMoodColor {
        ClickyCursorMoodColor(
            red: ClickyCursorMoodMath.lerp(red, otherColor.red, fraction),
            green: ClickyCursorMoodMath.lerp(green, otherColor.green, fraction),
            blue: ClickyCursorMoodMath.lerp(blue, otherColor.blue, fraction)
        )
    }
}

// MARK: - Pose

/// One eye: a white oval with a navy pupil, an optional lid that covers
/// its top part (tilted for sad eyes), squeezed narrower when the head
/// turns.
struct ClickyCursorEyePose: Equatable, Sendable {
    var radius: Double = 2.55
    /// Narrower than round when the head turns away (listening).
    var widthScale: Double = 1
    /// 1 open, 0 shut (blinks).
    var openness: Double = 1
    /// Share of the eye's height covered from the top by a lid.
    var lidAmount: Double = 0
    /// Lid edge tilt in degrees; the outer corner goes down for sad eyes.
    var lidTiltDegrees: Double = 0
    var pupilOffsetX: Double = 0
    var pupilOffsetY: Double = -0.6
    var pupilRadius: Double = 1.2
    /// Moves the whole eye sideways (looking away, shaking the head).
    var shiftX: Double = 0

    static func blended(from startEye: ClickyCursorEyePose, to endEye: ClickyCursorEyePose, fraction: Double) -> ClickyCursorEyePose {
        let lerp = ClickyCursorMoodMath.lerp
        return ClickyCursorEyePose(
            radius: lerp(startEye.radius, endEye.radius, fraction),
            widthScale: lerp(startEye.widthScale, endEye.widthScale, fraction),
            openness: lerp(startEye.openness, endEye.openness, fraction),
            lidAmount: lerp(startEye.lidAmount, endEye.lidAmount, fraction),
            lidTiltDegrees: lerp(startEye.lidTiltDegrees, endEye.lidTiltDegrees, fraction),
            pupilOffsetX: lerp(startEye.pupilOffsetX, endEye.pupilOffsetX, fraction),
            pupilOffsetY: lerp(startEye.pupilOffsetY, endEye.pupilOffsetY, fraction),
            pupilRadius: lerp(startEye.pupilRadius, endEye.pupilRadius, fraction),
            shiftX: lerp(startEye.shiftX, endEye.shiftX, fraction)
        )
    }
}

/// The body: a triangle (three corners) turned into a softer shape.
struct ClickyCursorBodyShape: Equatable, Sendable {
    static let restingCorners = [CGPoint(x: 16, y: 3), CGPoint(x: 29, y: 26), CGPoint(x: 3, y: 26)]

    /// Tip, bottom right, bottom left.
    var corners: [CGPoint] = ClickyCursorBodyShape.restingCorners
    /// 0 a triangle, 1 a circle.
    var roundness: Double = 0.04
    /// Pulls the middle of each side in (startled spikiness).
    var pinch: Double = 0
    /// Pulls the lower half down, like a sigh.
    var sag: Double = 0
    /// Smoothing passes over the outline; more passes, softer corners.
    var softeningPasses: Double = 2

    static func blended(from startShape: ClickyCursorBodyShape, to endShape: ClickyCursorBodyShape, fraction: Double) -> ClickyCursorBodyShape {
        let lerp = ClickyCursorMoodMath.lerp
        let blendedCorners = (0..<3).map { cornerIndex in
            CGPoint(
                x: lerp(Double(startShape.corners[cornerIndex].x), Double(endShape.corners[cornerIndex].x), fraction),
                y: lerp(Double(startShape.corners[cornerIndex].y), Double(endShape.corners[cornerIndex].y), fraction)
            )
        }
        return ClickyCursorBodyShape(
            corners: blendedCorners,
            roundness: lerp(startShape.roundness, endShape.roundness, fraction),
            pinch: lerp(startShape.pinch, endShape.pinch, fraction),
            sag: lerp(startShape.sag, endShape.sag, fraction),
            softeningPasses: lerp(startShape.softeningPasses, endShape.softeningPasses, fraction)
        )
    }
}

/// Everything the view needs to draw the cursor at one moment. The extra
/// bits (ear, brows, dots, cheeks, hands, keyboard…) carry an amount from
/// 0 to 1 that fades them in and out while moods blend.
struct ClickyCursorMoodPose: Equatable, Sendable {
    /// The point the body turns and squashes around.
    static let rotationCenter = CGPoint(x: 16, y: 18)
    /// The cursor's resting tilt, like a mouse pointer.
    static let restingRotationDegrees: Double = -35

    var body = ClickyCursorBodyShape()
    var rotationDegrees: Double = ClickyCursorMoodPose.restingRotationDegrees
    var offsetX: Double = 0
    var offsetY: Double = 0
    /// Squash of the whole cursor around the rotation center.
    var squashX: Double = 1
    var squashY: Double = 1

    var eyeCenterY: Double = 19.6
    var leftEye = ClickyCursorEyePose()
    var rightEye = ClickyCursorEyePose()
    /// Above 0.5 the eyes are drawn as happy ^ ^ arcs.
    var happyEyesAmount: Double = 0

    var topColor = ClickyCursorMoodColor(hex: "#6FB1FF")
    var bottomColor = ClickyCursorMoodColor(hex: "#2F6FE8")
    /// 0 is top to bottom; thinking slowly turns it.
    var gradientAngleDegrees: Double = 0

    // Listening: ear on the side, waves that follow the voice.
    var listeningAmount: Double = 0
    var headTurnAmount: Double = 0
    var voiceLevel: Double = 0
    // Thinking: curious brows and three dots up by the tip.
    var thinkingAmount: Double = 0
    // Happy: soft cheeks.
    var happyAmount: Double = 0
    // Unsure: shrug hands, one raised brow, a question mark.
    var unsureAmount: Double = 0
    var shrugAmount: Double = 0
    // Startled: short lines bursting out while it jumps.
    var startledAmount: Double = 0
    var jumpAmount: Double = 0
    // Working: keyboard, typing hands, sparkles.
    var workingAmount: Double = 0
    var leftHandTapAmount: Double = 0
    var rightHandTapAmount: Double = 0

    /// Clock for the bits that keep moving (waves, dots, sparkles). Not
    /// blended: the newer pose's clock is used.
    var clockSeconds: Double = 0

    static func blended(from startPose: ClickyCursorMoodPose, to endPose: ClickyCursorMoodPose, fraction: Double) -> ClickyCursorMoodPose {
        let lerp = ClickyCursorMoodMath.lerp
        var blendedPose = ClickyCursorMoodPose()
        blendedPose.body = ClickyCursorBodyShape.blended(from: startPose.body, to: endPose.body, fraction: fraction)
        blendedPose.rotationDegrees = lerp(startPose.rotationDegrees, endPose.rotationDegrees, fraction)
        blendedPose.offsetX = lerp(startPose.offsetX, endPose.offsetX, fraction)
        blendedPose.offsetY = lerp(startPose.offsetY, endPose.offsetY, fraction)
        blendedPose.squashX = lerp(startPose.squashX, endPose.squashX, fraction)
        blendedPose.squashY = lerp(startPose.squashY, endPose.squashY, fraction)
        blendedPose.eyeCenterY = lerp(startPose.eyeCenterY, endPose.eyeCenterY, fraction)
        blendedPose.leftEye = ClickyCursorEyePose.blended(from: startPose.leftEye, to: endPose.leftEye, fraction: fraction)
        blendedPose.rightEye = ClickyCursorEyePose.blended(from: startPose.rightEye, to: endPose.rightEye, fraction: fraction)
        blendedPose.happyEyesAmount = lerp(startPose.happyEyesAmount, endPose.happyEyesAmount, fraction)
        blendedPose.topColor = startPose.topColor.blended(toward: endPose.topColor, fraction: fraction)
        blendedPose.bottomColor = startPose.bottomColor.blended(toward: endPose.bottomColor, fraction: fraction)
        blendedPose.gradientAngleDegrees = lerp(startPose.gradientAngleDegrees, endPose.gradientAngleDegrees, fraction)
        blendedPose.listeningAmount = lerp(startPose.listeningAmount, endPose.listeningAmount, fraction)
        blendedPose.headTurnAmount = lerp(startPose.headTurnAmount, endPose.headTurnAmount, fraction)
        blendedPose.voiceLevel = lerp(startPose.voiceLevel, endPose.voiceLevel, fraction)
        blendedPose.thinkingAmount = lerp(startPose.thinkingAmount, endPose.thinkingAmount, fraction)
        blendedPose.happyAmount = lerp(startPose.happyAmount, endPose.happyAmount, fraction)
        blendedPose.unsureAmount = lerp(startPose.unsureAmount, endPose.unsureAmount, fraction)
        blendedPose.shrugAmount = lerp(startPose.shrugAmount, endPose.shrugAmount, fraction)
        blendedPose.startledAmount = lerp(startPose.startledAmount, endPose.startledAmount, fraction)
        blendedPose.jumpAmount = lerp(startPose.jumpAmount, endPose.jumpAmount, fraction)
        blendedPose.workingAmount = lerp(startPose.workingAmount, endPose.workingAmount, fraction)
        blendedPose.leftHandTapAmount = lerp(startPose.leftHandTapAmount, endPose.leftHandTapAmount, fraction)
        blendedPose.rightHandTapAmount = lerp(startPose.rightHandTapAmount, endPose.rightHandTapAmount, fraction)
        blendedPose.clockSeconds = endPose.clockSeconds
        return blendedPose
    }

    /// The body color part way down (used for eyelids so they look like
    /// skin over the eye).
    var lidColor: ClickyCursorMoodColor {
        topColor.blended(toward: bottomColor, fraction: 0.55)
    }
}

// MARK: - Pose Maker

enum ClickyCursorMoodPoseMaker {
    /// The pose of a mood at a moment.
    /// - Parameters:
    ///   - secondsSinceMoodStarted: reactions (happy, unsure, startled,
    ///     sorry) play once from here; listening turns its head from here.
    ///   - clockSeconds: for motion that just keeps going (breathing,
    ///     blinking, typing).
    ///   - voiceLevel: the microphone level, 0 to 1, while listening.
    ///   - isReduceMotionOn: holds each mood's most telling still frame.
    static func pose(
        for mood: ClickyCursorMood,
        secondsSinceMoodStarted: Double,
        clockSeconds: Double,
        voiceLevel: Double,
        isReduceMotionOn: Bool
    ) -> ClickyCursorMoodPose {
        let moodSeconds = isReduceMotionOn ? stillFrameSeconds(for: mood) : max(0, secondsSinceMoodStarted)
        let clock = isReduceMotionOn ? 0 : clockSeconds
        let clampedVoiceLevel = min(1, max(0, voiceLevel))
        var pose: ClickyCursorMoodPose
        switch mood {
        case .calm: pose = calmPose(clock: clock)
        case .pointing: pose = pointingPose()
        case .listening: pose = listeningPose(moodSeconds: moodSeconds, clock: clock, voiceLevel: clampedVoiceLevel)
        case .thinking: pose = thinkingPose(clock: clock)
        case .happy: pose = happyPose(moodSeconds: moodSeconds)
        case .unsure: pose = unsurePose(moodSeconds: moodSeconds)
        case .startled: pose = startledPose(moodSeconds: moodSeconds)
        case .sorry: pose = sorryPose(moodSeconds: moodSeconds)
        case .working: pose = workingPose(clock: clock)
        }
        pose.clockSeconds = clock

        // Blinks only for moods with plain open eyes.
        let blinksInThisMood: Bool = [.calm, .listening, .working, .unsure].contains(mood)
        if blinksInThisMood && !isReduceMotionOn {
            let blinkOpenness = ClickyCursorMoodMath.blinkOpenness(atClockSeconds: clockSeconds, blinkEverySeconds: 3.2)
            pose.leftEye.openness *= blinkOpenness
            pose.rightEye.openness *= blinkOpenness
        }
        return pose
    }

    /// With Reduce Motion each mood is held still at its clearest moment.
    static func stillFrameSeconds(for mood: ClickyCursorMood) -> Double {
        switch mood {
        case .listening: return 1.0       // head fully turned
        case .happy: return 0.262         // top of the first bounce
        case .unsure: return 0.7          // shoulders up
        case .startled: return 0.2        // top of the jump
        case .sorry: return 1.6           // head hanging down
        case .calm, .pointing, .thinking, .working: return 0
        }
    }

    private static func calmPose(clock: Double) -> ClickyCursorMoodPose {
        var pose = ClickyCursorMoodPose()
        pose.offsetY = sin(2 * clock) * 0.5
        pose.body.roundness = 0.04
        pose.body.softeningPasses = 2
        let wanderingPupilX = sin(0.7 * clock) * 0.6
        pose.leftEye.pupilOffsetX = wanderingPupilX
        pose.rightEye.pupilOffsetX = wanderingPupilX
        pose.leftEye.pupilOffsetY = -0.4
        pose.rightEye.pupilOffsetY = -0.4
        return pose
    }

    /// Sharp and still, eyes on the tip: "looks at what it points at".
    private static func pointingPose() -> ClickyCursorMoodPose {
        var pose = ClickyCursorMoodPose()
        pose.body.roundness = 0
        pose.body.softeningPasses = 1
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].pupilOffsetX = -1
            pose[keyPath: eyeKeyPath].pupilOffsetY = -1
        }
        return pose
    }

    /// Turns sideways like a person putting their ear toward a voice: the
    /// face narrows, the eyes slide to the far side, an ear shows on the
    /// near side, and waves come in at the voice's level.
    private static func listeningPose(moodSeconds: Double, clock: Double, voiceLevel: Double) -> ClickyCursorMoodPose {
        let headTurn = ClickyCursorMoodMath.easeInOut(min(1, moodSeconds / 0.35))
        let heardVoice = voiceLevel * headTurn
        var pose = ClickyCursorMoodPose()
        pose.headTurnAmount = headTurn
        pose.listeningAmount = headTurn
        pose.voiceLevel = voiceLevel
        pose.rotationDegrees = -35 + 12 * headTurn + sin(1.4 * clock) * 1.5 * headTurn
        pose.offsetY = heardVoice * 0.7
        pose.squashX = 1 - 0.22 * headTurn
        pose.body.corners = [CGPoint(x: 16, y: 2), CGPoint(x: 29, y: 26), CGPoint(x: 3, y: 26)]
        pose.body.roundness = 0.12 + 0.05 * heardVoice
        pose.body.softeningPasses = 3
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].radius = 2.75
            pose[keyPath: eyeKeyPath].pupilRadius = 1.2
            pose[keyPath: eyeKeyPath].pupilOffsetX = -0.6 * headTurn
            pose[keyPath: eyeKeyPath].pupilOffsetY = -0.5
        }
        // The eye on the turned-away side looks narrower and smaller.
        pose.leftEye.widthScale = 1 - 0.4 * headTurn
        pose.leftEye.radius *= 1 - 0.1 * headTurn
        pose.leftEye.shiftX = 2 * headTurn
        pose.rightEye.shiftX = 2 * headTurn * 0.8
        pose.topColor = ClickyCursorMoodColor(hex: "#56D0FF")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#2F7BFF")
        return pose
    }

    /// Curious, not cross: raised round brows, eyes up and to the side,
    /// three dots by the tip, and a slowly turning purple gradient.
    private static func thinkingPose(clock: Double) -> ClickyCursorMoodPose {
        let lookAmount: Double = sin(0.7 * clock) > -0.3 ? 1 : 0.4
        var pose = ClickyCursorMoodPose()
        pose.thinkingAmount = 1
        pose.body.corners = [CGPoint(x: 16, y: 2), CGPoint(x: 28, y: 26), CGPoint(x: 4, y: 26)]
        pose.body.roundness = 0.14
        pose.body.softeningPasses = 3
        pose.rotationDegrees = -29 + sin(0.9 * clock) * 2
        pose.offsetY = sin(0.9 * clock) * 0.4
        pose.gradientAngleDegrees = (30 * clock).truncatingRemainder(dividingBy: 360)
        pose.eyeCenterY = 18.6
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].radius = 2.7
            pose[keyPath: eyeKeyPath].pupilRadius = 1.15
            pose[keyPath: eyeKeyPath].pupilOffsetX = 0.9 * lookAmount
            pose[keyPath: eyeKeyPath].pupilOffsetY = -1.4
        }
        pose.topColor = ClickyCursorMoodColor(hex: "#B8AEFF")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#6A6CF0")
        return pose
    }

    /// Bounces, squashing round on each landing, with ^ ^ eyes and cheeks.
    private static func happyPose(moodSeconds: Double) -> ClickyCursorMoodPose {
        let bounceHeight = abs(sin(6 * moodSeconds))
        let landingSquash = bounceHeight < 0.2 ? (0.2 - bounceHeight) * 5 : 0
        var pose = ClickyCursorMoodPose()
        pose.happyAmount = 1
        pose.happyEyesAmount = 1
        pose.offsetY = -2.6 * bounceHeight
        pose.body.corners = [
            CGPoint(x: 16, y: 3 + 3 * landingSquash - 1.5 * bounceHeight),
            CGPoint(x: 29 + 2 * landingSquash, y: 26),
            CGPoint(x: 3 - 2 * landingSquash, y: 26)
        ]
        pose.body.roundness = 0.5 + 0.15 * landingSquash
        pose.body.softeningPasses = 3
        pose.rotationDegrees = -35 + sin(6 * moodSeconds) * 3
        pose.topColor = ClickyCursorMoodColor(hex: "#FFB37A")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#FF6FA8")
        return pose
    }

    /// A shrug: shoulders (the bottom corners) come up with two little
    /// round hands, one brow goes up, the eyes glance side to side.
    private static func unsurePose(moodSeconds: Double) -> ClickyCursorMoodPose {
        let shrug = shrugAmount(atMoodSeconds: moodSeconds)
        var pose = ClickyCursorMoodPose()
        pose.unsureAmount = 1
        pose.shrugAmount = shrug
        pose.rotationDegrees = -18 + 4 * shrug
        pose.offsetY = 0.8 * shrug
        pose.body.corners = [
            CGPoint(x: 16, y: 3 + 1.6 * shrug),
            CGPoint(x: 29 + 1.0 * shrug, y: 26 - 2.4 * shrug),
            CGPoint(x: 3 - 1.0 * shrug, y: 26 - 2.4 * shrug)
        ]
        pose.body.roundness = 0.14
        pose.body.softeningPasses = 3
        pose.eyeCenterY = 19.4 + 0.4 * shrug
        let glanceX: Double = sin(2.6 * moodSeconds) >= 0 ? 0.8 : -0.8
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].radius = 2.65
            pose[keyPath: eyeKeyPath].pupilOffsetX = glanceX
            pose[keyPath: eyeKeyPath].pupilOffsetY = -0.4
        }
        pose.topColor = ClickyCursorMoodColor(hex: "#7FE0CF")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#2E9CB8")
        return pose
    }

    /// Shoulders go up right away (up by 0.25 s), stay up until 1.2 s,
    /// and are down again by 1.55 s.
    static func shrugAmount(atMoodSeconds moodSeconds: Double) -> Double {
        let easeInOut = ClickyCursorMoodMath.easeInOut
        if moodSeconds < 0 { return 0 }
        if moodSeconds < 0.25 { return easeInOut(moodSeconds / 0.25) }
        if moodSeconds < 1.2 { return 1 }
        if moodSeconds < 1.55 { return 1 - easeInOut((moodSeconds - 1.2) / 0.35) }
        return 0
    }

    /// One quick jump with a little shake and big eyes, the sides pinched
    /// in while it's in the air.
    private static func startledPose(moodSeconds: Double) -> ClickyCursorMoodPose {
        let jump = startledJumpAmount(atMoodSeconds: moodSeconds)
        var pose = ClickyCursorMoodPose()
        pose.startledAmount = 1
        pose.jumpAmount = jump
        pose.offsetY = -3 * jump
        pose.offsetX = sin(45 * moodSeconds) * 0.5 * max(0, 1 - moodSeconds / 0.5)
        pose.body.corners = [
            CGPoint(x: 16, y: 3 - 4 * jump),
            CGPoint(x: 29 + 1.5 * jump, y: 26),
            CGPoint(x: 3 - 1.5 * jump, y: 26)
        ]
        pose.body.roundness = 0
        pose.body.pinch = 0.3 + 0.7 * jump
        pose.body.softeningPasses = 1
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].radius = 3.3
            pose[keyPath: eyeKeyPath].pupilRadius = 0.75
            pose[keyPath: eyeKeyPath].pupilOffsetY = -0.2
        }
        pose.topColor = ClickyCursorMoodColor(hex: "#FFE16B")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#FF9B3D")
        return pose
    }

    static func startledJumpAmount(atMoodSeconds moodSeconds: Double) -> Double {
        guard moodSeconds >= 0, moodSeconds < 0.4 else { return 0 }
        return sin(moodSeconds / 0.4 * .pi)
    }

    /// Shakes its head in disappointment, sighs, and hangs its head, with
    /// droopy lids that slope down at the outer corners.
    private static func sorryPose(moodSeconds: Double) -> ClickyCursorMoodPose {
        let headShake = sorryHeadShake(atMoodSeconds: moodSeconds)
        let sigh = (moodSeconds >= 1.25 && moodSeconds < 1.95) ? sin((moodSeconds - 1.25) / 0.7 * .pi) : 0
        let headDown = sorryHeadDownAmount(atMoodSeconds: moodSeconds)
        var pose = ClickyCursorMoodPose()
        pose.body.corners = [CGPoint(x: 16, y: 6), CGPoint(x: 29, y: 27), CGPoint(x: 3, y: 27)]
        pose.body.roundness = 0.18
        pose.body.softeningPasses = 4
        pose.body.sag = 0.35 + 0.25 * sigh
        pose.offsetY = 1.0 + 0.8 * sigh + 2.2 * headDown
        pose.rotationDegrees = -41 + 3 * headShake
        pose.squashX = 1 - 0.18 * abs(headShake)
        pose.squashY = 1 - 0.14 * headDown
        pose.eyeCenterY = 21 + 1.8 * headDown
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].lidAmount = 0.42 + 0.1 * headDown
            pose[keyPath: eyeKeyPath].lidTiltDegrees = 16
            pose[keyPath: eyeKeyPath].pupilOffsetX = -0.2 + 0.5 * headShake
            pose[keyPath: eyeKeyPath].pupilOffsetY = 0.5 + 0.5 * headDown
            pose[keyPath: eyeKeyPath].shiftX = 1.8 * headShake
        }
        pose.topColor = ClickyCursorMoodColor(hex: "#B3BED3")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#5B6A86")
        return pose
    }

    /// Side to side from 0.1 s to 1.25 s, strongest in the middle.
    static func sorryHeadShake(atMoodSeconds moodSeconds: Double) -> Double {
        guard moodSeconds >= 0.1, moodSeconds < 1.25 else { return 0 }
        let shakeEnvelope = sin((moodSeconds - 0.1) / 1.15 * .pi)
        return sin((moodSeconds - 0.1) * 11) * shakeEnvelope
    }

    /// The head goes down by 0.25 s, stays down until 1.95 s, and is
    /// back up at 2.35 s.
    static func sorryHeadDownAmount(atMoodSeconds moodSeconds: Double) -> Double {
        let easeInOut = ClickyCursorMoodMath.easeInOut
        if moodSeconds < 0 { return 0 }
        if moodSeconds < 0.25 { return easeInOut(moodSeconds / 0.25) }
        if moodSeconds < 1.95 { return 1 }
        if moodSeconds < 2.35 { return 1 - easeInOut((moodSeconds - 1.95) / 0.4) }
        return 0
    }

    /// Nearly upright, eyes down on a tiny keyboard, round hands taking
    /// turns tapping keys.
    private static func workingPose(clock: Double) -> ClickyCursorMoodPose {
        let leftTap = max(0, sin(11 * clock))
        let rightTap = max(0, -sin(11 * clock))
        var pose = ClickyCursorMoodPose()
        pose.workingAmount = 1
        pose.leftHandTapAmount = leftTap
        pose.rightHandTapAmount = rightTap
        pose.rotationDegrees = -4
        pose.offsetY = -0.3 * (leftTap + rightTap)
        pose.body.corners = [CGPoint(x: 16, y: 3), CGPoint(x: 28.5, y: 24.5), CGPoint(x: 3.5, y: 24.5)]
        pose.body.roundness = 0.12
        pose.body.softeningPasses = 3
        pose.eyeCenterY = 17.8
        for eyeKeyPath in [\ClickyCursorMoodPose.leftEye, \ClickyCursorMoodPose.rightEye] {
            pose[keyPath: eyeKeyPath].radius = 2.6
            pose[keyPath: eyeKeyPath].pupilRadius = 1.2
            pose[keyPath: eyeKeyPath].pupilOffsetX = 0.2 * sin(0.9 * clock)
            pose[keyPath: eyeKeyPath].pupilOffsetY = 1.2
        }
        pose.topColor = ClickyCursorMoodColor(hex: "#4FE6C4")
        pose.bottomColor = ClickyCursorMoodColor(hex: "#2F7BFF")
        return pose
    }
}

// MARK: - Blending Between Moods

/// Remembers which mood is showing and when it started, and blends from
/// whatever was on screen into a new mood, so a mood change mid-blend
/// never jumps. Reactions snap in fast (they answer something that just
/// happened, so a slow fade reads as lag); other moods blend a bit softer.
final class ClickyCursorMoodAnimator {
    static let blendLengthInSeconds: Double = 0.25
    static let reactionBlendLengthInSeconds: Double = 0.12

    private(set) var currentMood: ClickyCursorMood?
    private var currentMoodStartDate = Date.distantPast
    private var poseShownWhenMoodChanged: ClickyCursorMoodPose?
    private var lastPoseShown: ClickyCursorMoodPose?

    func pose(
        showing mood: ClickyCursorMood,
        at date: Date,
        voiceLevel: Double,
        isReduceMotionOn: Bool
    ) -> ClickyCursorMoodPose {
        if mood != currentMood {
            poseShownWhenMoodChanged = lastPoseShown
            currentMood = mood
            currentMoodStartDate = date
        }

        let secondsSinceMoodStarted = date.timeIntervalSince(currentMoodStartDate)
        let targetPose = ClickyCursorMoodPoseMaker.pose(
            for: mood,
            secondsSinceMoodStarted: secondsSinceMoodStarted,
            clockSeconds: date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000),
            voiceLevel: voiceLevel,
            isReduceMotionOn: isReduceMotionOn
        )

        var poseToShow = targetPose
        if let poseShownWhenMoodChanged {
            let isReaction = mood.reactionLengthInSeconds != nil
            let blendLengthInSeconds = isReaction ? Self.reactionBlendLengthInSeconds : Self.blendLengthInSeconds
            let blendProgress = min(1, max(0, secondsSinceMoodStarted / blendLengthInSeconds))
            // Ease out: most of the change shows in the first frames.
            let blendFraction = 1 - (1 - blendProgress) * (1 - blendProgress)
            if blendFraction >= 1 {
                self.poseShownWhenMoodChanged = nil
            } else {
                poseToShow = ClickyCursorMoodPose.blended(from: poseShownWhenMoodChanged, to: targetPose, fraction: blendFraction)
            }
        }
        lastPoseShown = poseToShow
        return poseToShow
    }
}

// MARK: - Body Outline

/// Turns the body shape into a closed outline: rays from the middle of
/// the triangle find its edge, then each point moves toward a circle
/// (roundness), the middle of each side is pulled in (pinch), the lower
/// half is pulled down (sag), and neighbors are averaged (softening).
/// Working along rays keeps any blend of triangle and circle a clean
/// shape (rounding the corners with curves gave stars at high roundness).
enum ClickyCursorBodyOutline {
    static let outlinePointCount = 96

    static func outlinePoints(for bodyShape: ClickyCursorBodyShape) -> [CGPoint] {
        let corners = bodyShape.corners
        guard corners.count == 3 else { return [] }
        let centerX = Double(corners[0].x + corners[1].x + corners[2].x) / 3
        let centerY = Double(corners[0].y + corners[1].y + corners[2].y) / 3

        // Distance from the middle to the triangle's edge along each ray.
        var edgeDistances: [Double] = []
        edgeDistances.reserveCapacity(outlinePointCount)
        for rayIndex in 0..<outlinePointCount {
            let rayAngle = Double(rayIndex) / Double(outlinePointCount) * 2 * .pi
            let rayDirectionX = cos(rayAngle)
            let rayDirectionY = sin(rayAngle)
            var nearestEdgeDistance = Double.greatestFiniteMagnitude
            for edgeIndex in 0..<3 {
                let edgeStart = corners[edgeIndex]
                let edgeEnd = corners[(edgeIndex + 1) % 3]
                if let hitDistance = rayHitDistance(
                    fromX: centerX, fromY: centerY,
                    directionX: rayDirectionX, directionY: rayDirectionY,
                    edgeStart: edgeStart, edgeEnd: edgeEnd
                ) {
                    nearestEdgeDistance = min(nearestEdgeDistance, hitDistance)
                }
            }
            edgeDistances.append(nearestEdgeDistance == .greatestFiniteMagnitude ? 0 : nearestEdgeDistance)
        }

        let averageEdgeDistance = edgeDistances.reduce(0, +) / Double(edgeDistances.count)
        let longestEdgeDistance = edgeDistances.max() ?? 0
        let shortestEdgeDistance = edgeDistances.min() ?? 0
        let edgeDistanceRange = max(0.0001, longestEdgeDistance - shortestEdgeDistance)
        let lowestPointBelowCenter = max(0.0001, Double(corners.map(\.y).max() ?? 0) - centerY)
        let roundness = min(1, max(0, bodyShape.roundness))

        var outlinePoints: [CGPoint] = []
        outlinePoints.reserveCapacity(outlinePointCount)
        for rayIndex in 0..<outlinePointCount {
            let rayAngle = Double(rayIndex) / Double(outlinePointCount) * 2 * .pi
            var pointDistance = ClickyCursorMoodMath.lerp(edgeDistances[rayIndex], averageEdgeDistance, roundness)
            // 1 in the middle of a side, 0 at a corner.
            let middleOfSideAmount = (longestEdgeDistance - edgeDistances[rayIndex]) / edgeDistanceRange
            pointDistance -= bodyShape.pinch * 2.5 * middleOfSideAmount
            pointDistance = max(0.5, pointDistance)
            let pointX = centerX + cos(rayAngle) * pointDistance
            var pointY = centerY + sin(rayAngle) * pointDistance
            if pointY > centerY {
                let shareOfLowerHalf = (pointY - centerY) / lowestPointBelowCenter
                pointY += bodyShape.sag * 1.6 * shareOfLowerHalf * (1 - abs(cos(rayAngle)) * 0.5)
            }
            outlinePoints.append(CGPoint(x: pointX, y: pointY))
        }

        let softeningPassCount = max(0, Int(bodyShape.softeningPasses.rounded()))
        for _ in 0..<softeningPassCount {
            outlinePoints = softened(outlinePoints)
        }
        return outlinePoints
    }

    /// Each point becomes a quarter of each neighbor plus half itself.
    static func softened(_ points: [CGPoint]) -> [CGPoint] {
        let pointCount = points.count
        guard pointCount > 2 else { return points }
        return (0..<pointCount).map { pointIndex in
            let previousPoint = points[(pointIndex - 1 + pointCount) % pointCount]
            let thisPoint = points[pointIndex]
            let nextPoint = points[(pointIndex + 1) % pointCount]
            return CGPoint(
                x: (previousPoint.x + 2 * thisPoint.x + nextPoint.x) / 4,
                y: (previousPoint.y + 2 * thisPoint.y + nextPoint.y) / 4
            )
        }
    }

    /// How far along the ray it meets the edge, if it does.
    private static func rayHitDistance(
        fromX originX: Double, fromY originY: Double,
        directionX: Double, directionY: Double,
        edgeStart: CGPoint, edgeEnd: CGPoint
    ) -> Double? {
        let edgeVectorX = Double(edgeEnd.x - edgeStart.x)
        let edgeVectorY = Double(edgeEnd.y - edgeStart.y)
        let determinant = directionX * edgeVectorY - directionY * edgeVectorX
        guard abs(determinant) > 1e-9 else { return nil }
        let originToEdgeStartX = Double(edgeStart.x) - originX
        let originToEdgeStartY = Double(edgeStart.y) - originY
        let distanceAlongRay = (originToEdgeStartX * edgeVectorY - originToEdgeStartY * edgeVectorX) / determinant
        let shareAlongEdge = (originToEdgeStartX * directionY - originToEdgeStartY * directionX) / determinant
        guard distanceAlongRay > 0, shareAlongEdge >= -1e-9, shareAlongEdge <= 1 + 1e-9 else { return nil }
        return distanceAlongRay
    }
}

// MARK: - Math

enum ClickyCursorMoodMath {
    static func lerp(_ startValue: Double, _ endValue: Double, _ fraction: Double) -> Double {
        // Written this way so fraction 0 and 1 give exactly the ends.
        startValue * (1 - fraction) + endValue * fraction
    }

    /// Smoothstep: starts and ends gently, never overshoots.
    static func easeInOut(_ fraction: Double) -> Double {
        let clampedFraction = min(1, max(0, fraction))
        return clampedFraction * clampedFraction * (3 - 2 * clampedFraction)
    }

    /// The microphone's power level is small (speech is mostly under
    /// 0.35), so it is lifted to 0...1 the way the old listening waveform
    /// did: a little floor for room noise, then a gentle curve.
    static func voiceLevel(fromAudioPowerLevel audioPowerLevel: Double) -> Double {
        let levelAboveRoomNoise = max(audioPowerLevel - 0.008, 0)
        return pow(min(levelAboveRoomNoise * 2.85, 1), 0.76)
    }

    /// 1 open, dipping to 0 for a 0.16 s blink once per period.
    static func blinkOpenness(atClockSeconds clockSeconds: Double, blinkEverySeconds: Double) -> Double {
        let blinkLengthInSeconds = 0.16
        var secondsIntoPeriod = clockSeconds.truncatingRemainder(dividingBy: blinkEverySeconds)
        if secondsIntoPeriod < 0 { secondsIntoPeriod += blinkEverySeconds }
        guard secondsIntoPeriod < blinkLengthInSeconds else { return 1 }
        return 1 - sin(secondsIntoPeriod / blinkLengthInSeconds * .pi)
    }
}
