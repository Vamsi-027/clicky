//
//  ScreenDrawingScenes.swift
//  leanring-buddy
//
//  What makes a whiteboard explainer feel like a video rather than a
//  diagram: a camera that pushes into one picture and pulls back out
//  (zoom("lens") / zoomOut()), a question pill above the card
//  (ask("...")), pages that pan sideways instead of fading, a soft
//  blurred copy of the screen behind the card, and pictures that build
//  up layer by layer with a few parts that move once as they arrive (the
//  sun's rays turn in, the heron turns its head). One easing curve for
//  everything, nothing loops. Plain math here; the canvas draws it.
//

import CoreGraphics
import CoreImage
import Foundation

/// The one easing curve the explainer's motion uses, so every move feels
/// like the same hand: a smooth start and stop for camera moves, and its
/// second half (a soft stop, no overshoot) for things arriving.
nonisolated enum ScreenDrawingSceneEasing {

    /// 0 → 1 with a gentle start and stop (cubic), clamped.
    static func easeInOut(_ progress: Double) -> Double {
        let clampedProgress = min(1, max(0, progress))
        if clampedProgress < 0.5 {
            return 4 * clampedProgress * clampedProgress * clampedProgress
        }
        let fromEnd = -2 * clampedProgress + 2
        return 1 - fromEnd * fromEnd * fromEnd / 2
    }

    /// 0 → 1 that starts quickly and settles softly (cubic), clamped.
    static func easeOut(_ progress: Double) -> Double {
        let clampedProgress = min(1, max(0, progress))
        return 1 - pow(1 - clampedProgress, 3)
    }
}

// MARK: - Camera

/// One camera move on a board: push into a box (`targetRect`) or pull back
/// to the whole board (nil). Rects are AppKit global coordinates.
nonisolated struct ScreenDrawingBoardCameraMove: Equatable, Sendable {
    /// The board's drawing area (600x360 units), which identifies the board.
    let boardContentRect: CGRect
    let targetRect: CGRect?
    let startDate: Date
}

/// Where the camera is looking at one moment: content is scaled by
/// `scale` around `focusPoint`, which lands on the board's middle.
nonisolated struct ScreenDrawingBoardCameraShot: Equatable {
    let scale: CGFloat
    let focusPoint: CGPoint
    /// The box the camera is on (or leaving), drawn sharp while the rest
    /// blurs. Nil when the camera is on the whole board.
    let targetRect: CGRect?

    /// How far into a push the camera is, 0 (whole board) to 1 (as close
    /// as it gets): sets how much everything else blurs and fades.
    var closeness: CGFloat {
        min(1, max(0, (scale - 1) / 0.6))
    }

    var isPushedIn: Bool {
        scale > 1.001
    }
}

nonisolated enum ScreenDrawingBoardCamera {

    /// How long one push or pull takes, like the launch video's push into
    /// the aperture.
    static let moveDurationInSeconds: TimeInterval = 0.9
    /// The closest the camera gets.
    static let maximumPushScale: CGFloat = 2.5
    /// The box fills at most this much of the board when pushed in.
    static let targetFillFraction: CGFloat = 0.62
    /// How strongly the rest of the board blurs (points) and fades when
    /// the camera is all the way in.
    static let backgroundBlurRadiusInPoints: CGFloat = 5
    static let backgroundFadeAmount: Double = 0.55

    /// How close the camera goes for a box: as close as fits, at most 2.5x,
    /// never further out than the whole board.
    static func pushScale(forTargetRect targetRect: CGRect, boardContentRect: CGRect) -> CGFloat {
        guard targetRect.width > 0, targetRect.height > 0 else { return 1 }
        let widthLimitedScale = boardContentRect.width * targetFillFraction / targetRect.width
        let heightLimitedScale = boardContentRect.height * targetFillFraction / targetRect.height
        return max(1, min(maximumPushScale, widthLimitedScale, heightLimitedScale))
    }

    /// The camera settled after a move.
    static func settledShot(for move: ScreenDrawingBoardCameraMove?, boardContentRect: CGRect) -> ScreenDrawingBoardCameraShot {
        guard let move, let targetRect = move.targetRect else {
            return ScreenDrawingBoardCameraShot(
                scale: 1,
                focusPoint: CGPoint(x: boardContentRect.midX, y: boardContentRect.midY),
                targetRect: nil
            )
        }
        return ScreenDrawingBoardCameraShot(
            scale: pushScale(forTargetRect: targetRect, boardContentRect: boardContentRect),
            focusPoint: CGPoint(x: targetRect.midX, y: targetRect.midY),
            targetRect: targetRect
        )
    }

    /// The camera at `date`, given this board's moves in the order they
    /// were made (any coordinate space, as long as all rects share it).
    /// Each move eases from wherever the camera was when it started.
    static func shot(at date: Date, moves: [ScreenDrawingBoardCameraMove], boardContentRect: CGRect) -> ScreenDrawingBoardCameraShot {
        let startedMoves = moves.filter { $0.startDate <= date }
        guard let latestMove = startedMoves.last else {
            return settledShot(for: nil, boardContentRect: boardContentRect)
        }
        let earlierMoves = Array(startedMoves.dropLast())
        let shotWhenLatestMoveStarted = shot(at: latestMove.startDate, moves: earlierMoves, boardContentRect: boardContentRect)
        let shotAfterLatestMove = settledShot(for: latestMove, boardContentRect: boardContentRect)
        let moveProgress = CGFloat(ScreenDrawingSceneEasing.easeInOut(
            date.timeIntervalSince(latestMove.startDate) / moveDurationInSeconds
        ))
        let startFocus = shotWhenLatestMoveStarted.focusPoint
        let endFocus = shotAfterLatestMove.focusPoint
        return ScreenDrawingBoardCameraShot(
            scale: shotWhenLatestMoveStarted.scale + (shotAfterLatestMove.scale - shotWhenLatestMoveStarted.scale) * moveProgress,
            focusPoint: CGPoint(
                x: startFocus.x + (endFocus.x - startFocus.x) * moveProgress,
                y: startFocus.y + (endFocus.y - startFocus.y) * moveProgress
            ),
            // Pulling back, the box it leaves stays sharp until it is out.
            targetRect: shotAfterLatestMove.targetRect ?? (moveProgress < 1 ? shotWhenLatestMoveStarted.targetRect : nil)
        )
    }

    /// Where a point on the board appears through the camera.
    static func pointThroughCamera(_ point: CGPoint, shot: ScreenDrawingBoardCameraShot, boardContentRect: CGRect) -> CGPoint {
        CGPoint(
            x: boardContentRect.midX + (point.x - shot.focusPoint.x) * shot.scale,
            y: boardContentRect.midY + (point.y - shot.focusPoint.y) * shot.scale
        )
    }

    /// True when a mark's own box is the one the camera is on (so it stays
    /// sharp). Boxes match when their edges are within a point.
    static func isCameraTarget(markRect: CGRect?, targetRect: CGRect?) -> Bool {
        guard let markRect, let targetRect else { return false }
        return abs(markRect.minX - targetRect.minX) < 1
            && abs(markRect.minY - targetRect.minY) < 1
            && abs(markRect.width - targetRect.width) < 1
            && abs(markRect.height - targetRect.height) < 1
    }
}

// MARK: - Question Pill

/// ask("How does exposure work?"): the question in a navy pill above the
/// card, like the launch video's explainer.
nonisolated enum ScreenDrawingQuestionPillLayout {

    static let heightInPoints: CGFloat = 40
    static let gapAboveCardInPoints: CGFloat = 12
    static let fontSize: CGFloat = 17
    /// Rough width of one letter at that size, to size the pill before the
    /// overlay measures the real text.
    static let estimatedLetterWidthInPoints: CGFloat = 8.6
    static let sidePaddingInPoints: CGFloat = 22
    static let maximumLetterCount = 90

    /// The question as shown: trimmed, one line, at most 90 letters.
    static func cleanedQuestion(_ questionText: String) -> String {
        let oneLine = questionText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > maximumLetterCount else { return oneLine }
        return String(oneLine.prefix(maximumLetterCount - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The pill's frame (AppKit global): centered over the card, just above
    /// it; below the card when the display has no room above; inside the
    /// card's top edge when there's no room either way.
    static func frame(forQuestion questionText: String, cardFrame: CGRect, displayFrame: CGRect) -> CGRect {
        let estimatedWidth = CGFloat(questionText.count) * estimatedLetterWidthInPoints + sidePaddingInPoints * 2
        let pillWidth = min(cardFrame.width, max(120, estimatedWidth))
        let pillX = cardFrame.midX - pillWidth / 2
        let aboveY = cardFrame.maxY + gapAboveCardInPoints
        if aboveY + heightInPoints <= displayFrame.maxY - 8 {
            return CGRect(x: pillX, y: aboveY, width: pillWidth, height: heightInPoints)
        }
        let belowY = cardFrame.minY - gapAboveCardInPoints - heightInPoints
        if belowY >= displayFrame.minY + 8 {
            return CGRect(x: pillX, y: belowY, width: pillWidth, height: heightInPoints)
        }
        return CGRect(x: pillX, y: cardFrame.maxY - heightInPoints / 2, width: pillWidth, height: heightInPoints)
    }

    /// How long the pill takes: it opens, then the words are written in.
    static func revealDuration(forQuestion questionText: String) -> TimeInterval {
        min(2.4, max(0.6, 0.35 + 0.035 * Double(questionText.count)))
    }
}

// MARK: - Page Pan

/// page("...") pans: the old page slides off to the left while it fades,
/// and the new page's things slide in from the right as they arrive.
nonisolated enum ScreenDrawingBoardPagePan {

    static let slideInDurationInSeconds: TimeInterval = 0.55
    /// How far the old page travels while it fades (a share of the board's width).
    static let slideAwayFraction: CGFloat = 0.35
    /// How far a new page's thing starts to the right.
    static let slideInFraction: CGFloat = 0.18

    /// Horizontal offset of an old page's thing, `secondsSinceTurn` into the
    /// turn (negative is left).
    static func outgoingOffset(secondsSinceTurn: TimeInterval, eraseDurationInSeconds: TimeInterval, boardWidth: CGFloat) -> CGFloat {
        let progress = ScreenDrawingSceneEasing.easeInOut(secondsSinceTurn / max(0.01, eraseDurationInSeconds))
        return -boardWidth * slideAwayFraction * CGFloat(progress)
    }

    /// Horizontal offset and opacity of a new page's thing,
    /// `secondsSinceStart` after it starts drawing.
    static func incoming(secondsSinceStart: TimeInterval, boardWidth: CGFloat) -> (offset: CGFloat, opacity: Double) {
        let progress = ScreenDrawingSceneEasing.easeOut(secondsSinceStart / slideInDurationInSeconds)
        return (boardWidth * slideInFraction * CGFloat(1 - progress), min(1, progress * 1.5))
    }
}

// MARK: - Pictures Building Up

/// A part of a picture that moves once as it arrives.
nonisolated enum ScreenDrawingPicturePartMotion: Equatable {
    /// Turns in from `degrees` to rest around `anchor` (the 100x100 box),
    /// growing a little: the sun's rays, the heron's head.
    case turnIn(degrees: CGFloat, anchor: CGPoint)
    /// Falls the last `distance` units into place: rain, a drop.
    case dropIn(distance: CGFloat)
    /// Grows out of `anchor`: a tree's crown, a flame from its base.
    case growFrom(anchor: CGPoint)
    /// The default: rises a few units while it fades in.
    case rise(distance: CGFloat)
}

/// How a layered picture builds: back to front, each layer a short beat
/// after the one behind it, on the shared easing. A few hand-made pictures
/// have named parts with their own one-shot motion. Nothing loops.
nonisolated enum ScreenDrawingPictureBuild {

    /// The picture's share of its box's reveal; the name is written after.
    static let pictureShareOfReveal: Double = 0.7
    /// Space between two layers starting, as a share of the build (about
    /// 120 ms on a picture box's reveal), shrinking for many layers so the
    /// whole build still fits.
    static let layerStaggerShare: Double = 0.09
    /// Each layer's own arrival never gets shorter than this share.
    static let shortestLayerWindowShare: Double = 0.3

    /// How far layer `layerIndex` of `layerCount` has arrived, 0 to 1,
    /// when the whole picture is `buildProgress` built (eased).
    static func layerProgress(layerIndex: Int, layerCount: Int, buildProgress: Double) -> Double {
        guard layerCount > 1 else { return ScreenDrawingSceneEasing.easeOut(buildProgress) }
        let staggerShare = min(layerStaggerShare, (1 - shortestLayerWindowShare) / Double(layerCount - 1))
        let layerWindowShare = 1 - staggerShare * Double(layerCount - 1)
        let layerStart = staggerShare * Double(layerIndex)
        return ScreenDrawingSceneEasing.easeOut((buildProgress - layerStart) / layerWindowShare)
    }

    /// The named parts of the hand-made pictures (layer index ranges from
    /// the art source, drawing-precision/illustrations/art.py).
    static func partMotion(illustrationName: String?, layerIndex: Int) -> ScreenDrawingPicturePartMotion {
        switch (illustrationName, layerIndex) {
        case ("sun", 0...9):
            // The rays turn in around the sun.
            return .turnIn(degrees: -40, anchor: CGPoint(x: 50, y: 50))
        case ("bird", 8...12):
            // The heron turns its head into place.
            return .turnIn(degrees: 16, anchor: CGPoint(x: 34, y: 20))
        case ("bird", 4...5):
            // The wing settles against the body.
            return .turnIn(degrees: -10, anchor: CGPoint(x: 52, y: 48))
        case ("rain", 2...):
            return .dropIn(distance: 14)
        case ("drop", _):
            return .dropIn(distance: 18)
        case ("tree", 2...7):
            return .growFrom(anchor: CGPoint(x: 50, y: 62))
        case ("leaf", 1...2):
            return .growFrom(anchor: CGPoint(x: 52, y: 62))
        case ("fire", _):
            return .growFrom(anchor: CGPoint(x: 50, y: 94))
        default:
            return .rise(distance: 5)
        }
    }

    /// The transform and opacity for a layer `layerProgress` of the way in
    /// (in the picture's 100x100 box).
    static func transform(for partMotion: ScreenDrawingPicturePartMotion, layerProgress: Double) -> (transform: CGAffineTransform, opacity: Double) {
        let remaining = CGFloat(1 - layerProgress)
        let opacity = min(1, layerProgress * 1.6)
        switch partMotion {
        case .turnIn(let degrees, let anchor):
            let angle = degrees * remaining * .pi / 180
            let scale = 1 - 0.25 * remaining
            let transform = CGAffineTransform(translationX: anchor.x, y: anchor.y)
                .rotated(by: angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -anchor.x, y: -anchor.y)
            return (transform, opacity)
        case .dropIn(let distance):
            return (CGAffineTransform(translationX: 0, y: -distance * remaining), opacity)
        case .growFrom(let anchor):
            let scale = max(0.01, 1 - 0.6 * remaining)
            let transform = CGAffineTransform(translationX: anchor.x, y: anchor.y)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -anchor.x, y: -anchor.y)
            return (transform, opacity)
        case .rise(let distance):
            return (CGAffineTransform(translationX: 0, y: distance * remaining), opacity)
        }
    }
}

// MARK: - Soft Scene Behind The Card

/// A soft, blurred and slightly dimmed copy of the screen around the card,
/// drawn behind it so the card sits in depth instead of being pasted on.
/// Made once per board from the screenshot that was sent (nothing when no
/// screenshot was sent), with feathered edges so it has no hard border.
nonisolated enum ScreenDrawingBoardBackdrop {

    /// How far the soft scene reaches past the card.
    static let reachBeyondCardInPoints: CGFloat = 70
    static let blurRadiusInPixels: Double = 18
    /// The scene is dimmed toward Clicky's navy by this much.
    static let navyDimming: Double = 0.18
    static let navyHex = "#0E1C36"
    static let fadeInDurationInSeconds: TimeInterval = 0.5

    /// The area the scene covers (AppKit global): the card plus its reach,
    /// kept on the display.
    static func areaAroundCard(_ cardFrame: CGRect, displayFrame: CGRect) -> CGRect {
        cardFrame
            .insetBy(dx: -reachBeyondCardInPoints, dy: -reachBeyondCardInPoints)
            .intersection(displayFrame)
    }

    /// Blurs, dims and feathers a crop of the screenshot. Runs off the
    /// main thread (Core Image).
    static func softScenePicture(from croppedScreenPicture: CGImage) -> CGImage? {
        let inputImage = CIImage(cgImage: croppedScreenPicture)
        let extent = inputImage.extent
        guard extent.width > 8, extent.height > 8 else { return nil }
        let blurredImage = inputImage
            .clampedToExtent()
            .applyingGaussianBlur(sigma: blurRadiusInPixels)
            .cropped(to: extent)
        let dimmedImage = blurredImage.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.85,
            kCIInputBrightnessKey: -0.04,
        ])
        let navyLayer = CIImage(color: CIColor(red: 14 / 255, green: 28 / 255, blue: 54 / 255, alpha: CGFloat(navyDimming)))
            .cropped(to: extent)
        let tintedImage = navyLayer.composited(over: dimmedImage)

        // A white rounded area that fades out toward the edges, as the mask.
        let featherInPixels = min(extent.width, extent.height) * 0.12
        let maskImage = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            .cropped(to: extent.insetBy(dx: featherInPixels, dy: featherInPixels))
            .applyingGaussianBlur(sigma: Double(featherInPixels) / 2)
            .cropped(to: extent)
        let featheredImage = tintedImage.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent),
            kCIInputMaskImageKey: maskImage,
        ])
        return CIContext(options: nil).createCGImage(featheredImage, from: extent)
    }
}
