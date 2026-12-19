//
//  OverlayWindow.swift
//  leanring-buddy
//
//  System-wide transparent overlay window for the blue cursor.
//  One OverlayWindow is created per screen so the cursor buddy
//  seamlessly follows the cursor across multiple monitors.
//

import AppKit
import AVFoundation
import SwiftUI

class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        // Create window covering entire screen
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )

        // Make window transparent and non-interactive
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .screenSaver  // Always on top, above submenus and popups
        self.ignoresMouseEvents = true  // Click-through
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        self.isReleasedWhenClosed = false
        self.hasShadow = false

        // Important: Allow the window to appear even when app is not active
        self.hidesOnDeactivate = false

        // Cover the entire screen
        self.setFrame(screen.frame, display: true)

        // Make sure it's on the right screen
        if let screenForWindow = NSScreen.screens.first(where: { $0.frame == screen.frame }) {
            self.setFrameOrigin(screenForWindow.frame.origin)
        }
    }

    // Prevent window from becoming key (no focus stealing)
    override var canBecomeKey: Bool {
        return false
    }

    override var canBecomeMain: Bool {
        return false
    }
}

// Cursor-like triangle shape (equilateral)
struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let size = min(rect.width, rect.height)
        let height = size * sqrt(3.0) / 2.0

        // Top vertex
        path.move(to: CGPoint(x: rect.midX, y: rect.midY - height / 1.5))
        // Bottom left vertex
        path.addLine(to: CGPoint(x: rect.midX - size / 2, y: rect.midY + height / 3))
        // Bottom right vertex
        path.addLine(to: CGPoint(x: rect.midX + size / 2, y: rect.midY + height / 3))
        path.closeSubpath()
        return path
    }
}

struct NavigationBubbleSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

/// The buddy's behavioral mode. Controls whether it follows the cursor,
/// is flying toward a detected UI element, or is pointing at an element.
enum BuddyNavigationMode {
    /// Default — buddy follows the mouse cursor with spring animation
    case followingCursor
    /// Buddy is animating toward a detected UI element location
    case navigatingToTarget
    /// Buddy has arrived at the target and is pointing at it with a speech bubble
    case pointingAtTarget
}

// SwiftUI view for the blue cursor pointer.
// Each screen gets its own BlueCursorView. The view checks whether
// the cursor is currently on THIS screen and only shows the buddy
// triangle when it is. During voice interaction, the triangle is
// replaced by a waveform (listening), pen loop (processing), or
// streaming text bubble (responding).
struct BlueCursorView: View {
    let screenFrame: CGRect
    /// Frames of every display that has an overlay, so all overlays agree
    /// on which single display shows the buddy.
    let allOverlayScreenFrames: [CGRect]
    let isFirstAppearance: Bool
    @ObservedObject var companionManager: CompanionManager

    @State private var cursorPosition: CGPoint
    @State private var isCursorOnThisScreen: Bool

    init(screenFrame: CGRect, allOverlayScreenFrames: [CGRect], isFirstAppearance: Bool, companionManager: CompanionManager) {
        self.screenFrame = screenFrame
        self.allOverlayScreenFrames = allOverlayScreenFrames
        self.isFirstAppearance = isFirstAppearance
        self.companionManager = companionManager

        // Seed the cursor position from the current mouse location so the
        // buddy doesn't flash at (0,0) before onAppear fires.
        let mouseLocation = NSEvent.mouseLocation
        let localX = mouseLocation.x - screenFrame.origin.x
        let localY = screenFrame.height - (mouseLocation.y - screenFrame.origin.y)
        _cursorPosition = State(initialValue: CGPoint(x: localX + 35, y: localY + 25))
        _isCursorOnThisScreen = State(initialValue: BuddyDisplayChooser.screenFrameThatShowsBuddy(
            mouseLocation: mouseLocation,
            allOverlayScreenFrames: allOverlayScreenFrames
        ) == screenFrame)
    }
    @State private var timer: Timer?
    @State private var cursorOpacity: Double = 0.0

    // MARK: - Buddy Navigation State

    /// The buddy's current behavioral mode (following cursor, navigating, or pointing).
    @State private var buddyNavigationMode: BuddyNavigationMode = .followingCursor

    /// The rotation angle of the triangle in degrees. Default is -35° (cursor-like).
    /// Changes to face the direction of travel when navigating to a target.
    @State private var triangleRotationDegrees: Double = -35.0

    /// Speech bubble text shown when pointing at a detected element.
    @State private var navigationBubbleText: String = ""
    /// Counts flights to a target. A whiteboard explanation sends the
    /// cursor from thing to thing a second or two apart, so the "fly back
    /// to the mouse" timer of an earlier stop must not cut the next one short.
    @State private var pointingFlightNumber = 0
    @State private var navigationBubbleOpacity: Double = 0.0
    @State private var navigationBubbleSize: CGSize = .zero

    /// The cursor position at the moment navigation started, used to detect
    /// if the user moves the cursor enough to cancel the navigation.
    @State private var cursorPositionWhenNavigationStarted: CGPoint = .zero

    /// Timer driving the frame-by-frame bezier arc flight animation.
    /// Invalidated when the flight completes, is canceled, or the view disappears.
    @State private var navigationAnimationTimer: Timer?

    /// Scale factor applied to the buddy triangle during flight. Grows to ~1.3x
    /// at the midpoint of the arc and shrinks back to 1.0x on landing, creating
    /// an energetic "swooping" feel.
    @State private var buddyFlightScale: CGFloat = 1.0

    /// Scale factor for the navigation speech bubble's pop-in entrance.
    /// Starts at 0.92 and eases to 1.0 when the first character appears.
    @State private var navigationBubbleScale: CGFloat = 1.0

    /// True when the buddy is flying BACK to the cursor after pointing.
    /// Only during the return flight can cursor movement cancel the animation.
    @State private var isReturningToCursor: Bool = false

    private let navigationPointerPhrases = [
        "right here",
        "this one",
        "over here",
        "click this",
        "here it is",
        "found it"
    ]

    var body: some View {
        ZStack {
            // Nearly transparent background (helps with compositing)
            Color.black.opacity(0.001)

            // Highlight to search: the paint trail left by moving the mouse
            // while Ctrl+Option is held.
            ScreenHighlightTrailView(
                screenHighlightGestureRecorder: companionManager.screenHighlightGestureRecorder,
                screenFrame: screenFrame
            )

            // Screen drawing: rings, arrows, highlights and words the model
            // draws while it talks (under the blue cursor).
            ScreenDrawingMarksView(
                screenDrawingCanvas: companionManager.screenDrawingCanvas,
                screenFrame: screenFrame
            )

            // Navigation pointer bubble, shown when buddy arrives at a detected element.
            // Fades in with a small eased grow (0.92x to 1x, no overshoot). The
            // deeper accent blue keeps the white words at 4.97:1, and a thin
            // white edge lifts it off blue or busy screens without a glow.
            if buddyNavigationMode == .pointingAtTarget && !navigationBubbleText.isEmpty {
                Text(navigationBubbleText)
                    .font(ClickyFonts.spoken(size: 13))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ClickyPanelStyle.brandBlueForText)
                            .shadow(color: Color.black.opacity(0.22), radius: 3, x: 0, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                    )
                    .fixedSize()
                    .overlay(
                        GeometryReader { geo in
                            Color.clear
                                .preference(key: NavigationBubbleSizePreferenceKey.self, value: geo.size)
                        }
                    )
                    .scaleEffect(navigationBubbleScale)
                    .opacity(navigationBubbleOpacity)
                    .position(x: cursorPosition.x + 10 + (navigationBubbleSize.width / 2), y: cursorPosition.y + 18)
                    .animation(.spring(response: 0.2, dampingFraction: 1.0, blendDuration: 0), value: cursorPosition)
                    .animation(.easeOut(duration: 0.2), value: navigationBubbleScale)
                    .animation(.easeOut(duration: 0.5), value: navigationBubbleOpacity)
                    .onPreferenceChange(NavigationBubbleSizePreferenceKey.self) { newSize in
                        navigationBubbleSize = newSize
                    }
            }

            // Blue triangle cursor — shown when idle or while TTS is playing (responding).
            // All three states (triangle, waveform, pen loop) stay in the view tree
            // permanently and cross-fade via opacity so SwiftUI doesn't remove/re-insert
            // them (which caused a visible cursor "pop").
            //
            // During cursor following: a fast, critically damped spring, so it
            // tracks snappily without overshooting the mouse.
            // During navigation: NO implicit animation — the frame-by-frame bezier
            // timer controls position directly at 60fps for a smooth arc flight.
            // A thin white edge and a small soft shadow keep it visible on
            // blue, dark or busy screens, instead of a blue glow.
            Triangle()
                .fill(DS.Colors.overlayCursorBlue)
                .overlay(Triangle().stroke(Color.white, lineWidth: 1.5))
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(triangleRotationDegrees))
                .shadow(color: Color.black.opacity(0.3), radius: 2, x: 0, y: 1)
                .scaleEffect(buddyFlightScale)
                .opacity(buddyIsVisibleOnThisScreen && (companionManager.voiceState == .idle || companionManager.voiceState == .responding) ? cursorOpacity : 0)
                .position(cursorPosition)
                .animation(
                    buddyNavigationMode == .followingCursor
                        ? .spring(response: 0.2, dampingFraction: 1.0, blendDuration: 0)
                        : nil,
                    value: cursorPosition
                )
                .animation(.easeIn(duration: 0.25), value: companionManager.voiceState)
                .animation(
                    buddyNavigationMode == .navigatingToTarget ? nil : .easeInOut(duration: 0.3),
                    value: triangleRotationDegrees
                )

            // Blue waveform — replaces the triangle while listening
            BlueCursorWaveformView(audioPowerLevel: companionManager.currentAudioPowerLevel)
                .opacity(buddyIsVisibleOnThisScreen && companionManager.voiceState == .listening ? cursorOpacity : 0)
                .position(cursorPosition)
                .animation(.spring(response: 0.2, dampingFraction: 1.0, blendDuration: 0), value: cursorPosition)
                .animation(.easeIn(duration: 0.15), value: companionManager.voiceState)

            // Pen loop — shown while the AI is processing (transcription + model + waiting for TTS).
            // Stays in the tree like the other two states; its animation pauses while hidden.
            ClickyPenLoopLoader(
                loaderDiameter: 22,
                drawsOnScreenWithCasing: true,
                isThinking: buddyIsVisibleOnThisScreen && companionManager.voiceState == .processing
            )
                .opacity(buddyIsVisibleOnThisScreen && companionManager.voiceState == .processing ? cursorOpacity : 0)
                .position(cursorPosition)
                .animation(.spring(response: 0.2, dampingFraction: 1.0, blendDuration: 0), value: cursorPosition)
                .animation(.easeIn(duration: 0.15), value: companionManager.voiceState)

        }
        .frame(width: screenFrame.width, height: screenFrame.height)
        .ignoresSafeArea()
        .onAppear {
            // Set initial cursor position immediately before starting animation
            let mouseLocation = NSEvent.mouseLocation
            isCursorOnThisScreen = isBuddyShownOnThisScreen(mouseLocation: mouseLocation)

            let swiftUIPosition = convertScreenPointToSwiftUICoordinates(mouseLocation)
            self.cursorPosition = CGPoint(x: swiftUIPosition.x + 35, y: swiftUIPosition.y + 25)

            startTrackingCursor()

            // The very first time the cursor appears, it fades in slowly.
            if isFirstAppearance && isCursorOnThisScreen {
                withAnimation(.easeIn(duration: 2.0)) {
                    self.cursorOpacity = 1.0
                }
            } else {
                self.cursorOpacity = 1.0
            }
        }
        .onDisappear {
            timer?.invalidate()
            navigationAnimationTimer?.invalidate()
        }
        .onChange(of: companionManager.detectedElementScreenLocation) { newLocation in
            // When a UI element location is detected, navigate the buddy to
            // that position so it points at the element.
            guard let screenLocation = newLocation,
                  let displayFrame = companionManager.detectedElementDisplayFrame else {
                return
            }

            // Only navigate if the target is on THIS screen
            guard screenFrame.contains(CGPoint(x: displayFrame.midX, y: displayFrame.midY))
                  || displayFrame == screenFrame else {
                return
            }

            startNavigatingToElement(screenLocation: screenLocation)
        }
    }

    /// Whether the buddy triangle should be visible on this screen.
    /// True when cursor is on this screen during normal following, or
    /// when navigating/pointing at a target on this screen. When another
    /// screen is navigating (detectedElementScreenLocation is set but this
    /// screen isn't the one animating), hide the cursor so only one buddy
    /// is ever visible at a time.
    private var buddyIsVisibleOnThisScreen: Bool {
        switch buddyNavigationMode {
        case .followingCursor:
            // If another screen's BlueCursorView is navigating to an element,
            // hide the cursor on this screen to prevent a duplicate buddy
            if companionManager.detectedElementScreenLocation != nil {
                return false
            }
            // macOS most likely hid the mouse pointer (typing, or a still
            // mouse over a full-screen video), so the buddy that follows it
            // hides too. Pointing at a target (below)
            // still shows, because that's an answer the user is waiting on.
            if companionManager.isSystemPointerLikelyHidden {
                return false
            }
            return isCursorOnThisScreen
        case .navigatingToTarget, .pointingAtTarget:
            return true
        }
    }

    // MARK: - Cursor Tracking

    private func startTrackingCursor() {
        // Added in the common run loop modes (not scheduledTimer's default
        // mode) so the buddy keeps following while the user drags a window
        // or a scroll bar, which runs the run loop in event-tracking mode.
        let cursorTrackingTimer = Timer(timeInterval: 0.016, repeats: true) { _ in
            let mouseLocation = NSEvent.mouseLocation
            self.isCursorOnThisScreen = self.isBuddyShownOnThisScreen(mouseLocation: mouseLocation)

            // During forward flight or pointing, the buddy is NOT interrupted by
            // mouse movement — it completes its full animation and return flight.
            // Only during the RETURN flight do we allow cursor movement to cancel
            // (so the buddy snaps to following if the user moves while it's flying back).
            if self.buddyNavigationMode == .navigatingToTarget && self.isReturningToCursor {
                let currentMouseInSwiftUI = self.convertScreenPointToSwiftUICoordinates(mouseLocation)
                let distanceFromNavigationStart = hypot(
                    currentMouseInSwiftUI.x - self.cursorPositionWhenNavigationStarted.x,
                    currentMouseInSwiftUI.y - self.cursorPositionWhenNavigationStarted.y
                )
                if distanceFromNavigationStart > 100 {
                    cancelNavigationAndResumeFollowing()
                }
                return
            }

            // During forward navigation or pointing, just skip cursor tracking
            if self.buddyNavigationMode != .followingCursor {
                return
            }

            // Normal cursor following
            let swiftUIPosition = self.convertScreenPointToSwiftUICoordinates(mouseLocation)
            let buddyX = swiftUIPosition.x + 35
            let buddyY = swiftUIPosition.y + 25
            self.cursorPosition = CGPoint(x: buddyX, y: buddyY)
        }
        RunLoop.main.add(cursorTrackingTimer, forMode: .common)
        timer = cursorTrackingTimer
    }

    /// Whether this display is the one that draws the following buddy.
    /// Every overlay runs the same choice over the same frames, so exactly
    /// one display shows it, even on the seam between two displays.
    private func isBuddyShownOnThisScreen(mouseLocation: CGPoint) -> Bool {
        BuddyDisplayChooser.screenFrameThatShowsBuddy(
            mouseLocation: mouseLocation,
            allOverlayScreenFrames: allOverlayScreenFrames
        ) == screenFrame
    }

    /// Converts a macOS screen point (AppKit, bottom-left origin) to SwiftUI
    /// coordinates (top-left origin) relative to this screen's overlay window.
    private func convertScreenPointToSwiftUICoordinates(_ screenPoint: CGPoint) -> CGPoint {
        let x = screenPoint.x - screenFrame.origin.x
        let y = (screenFrame.origin.y + screenFrame.height) - screenPoint.y
        return CGPoint(x: x, y: y)
    }

    // MARK: - Element Navigation

    /// Starts animating the buddy toward a detected UI element location.
    private func startNavigatingToElement(screenLocation: CGPoint) {
        // Convert the AppKit screen location to SwiftUI coordinates for this screen
        let targetInSwiftUI = convertScreenPointToSwiftUICoordinates(screenLocation)

        // Offset the target so the buddy sits beside the element rather than
        // directly on top of it — 8px to the right, 12px below.
        let offsetTarget = CGPoint(
            x: targetInSwiftUI.x + 8,
            y: targetInSwiftUI.y + 12
        )

        // Clamp target to screen bounds with padding
        let clampedTarget = CGPoint(
            x: max(20, min(offsetTarget.x, screenFrame.width - 20)),
            y: max(20, min(offsetTarget.y, screenFrame.height - 20))
        )

        // Record the current cursor position so we can detect if the user
        // moves the mouse enough to cancel the return flight
        let mouseLocation = NSEvent.mouseLocation
        cursorPositionWhenNavigationStarted = convertScreenPointToSwiftUICoordinates(mouseLocation)

        // Enter navigation mode — stop cursor following
        buddyNavigationMode = .navigatingToTarget
        isReturningToCursor = false
        pointingFlightNumber += 1

        animateBezierFlightArc(to: clampedTarget) {
            guard self.buddyNavigationMode == .navigatingToTarget else { return }
            self.startPointingAtElement()
        }
    }

    /// Animates the buddy along a quadratic bezier arc from its current position
    /// to the specified destination. The triangle rotates to face its direction
    /// of travel (tangent to the curve) each frame, scales up at the midpoint
    /// for a "swooping" feel, and it grows a little during flight.
    private func animateBezierFlightArc(
        to destination: CGPoint,
        onComplete: @escaping () -> Void
    ) {
        navigationAnimationTimer?.invalidate()

        let startPosition = cursorPosition
        let endPosition = destination

        let deltaX = endPosition.x - startPosition.x
        let deltaY = endPosition.y - startPosition.y
        let distance = hypot(deltaX, deltaY)

        // Flight duration scales with distance: short hops are quick, long
        // flights are more dramatic. Clamped to 0.6s–1.4s. While Clicky
        // does a task for the user in the Fast pace, flights are short hops
        // (0.12s–0.25s) so the click isn't kept waiting.
        let flightDurationSeconds = companionManager.isComputerActionCursorFlightFast
            ? CursorFlightTiming.fastFlightDurationInSeconds(distanceInPoints: Double(distance))
            : CursorFlightTiming.normalFlightDurationInSeconds(distanceInPoints: Double(distance))
        let frameInterval: Double = 1.0 / 60.0
        let totalFrames = Int(flightDurationSeconds / frameInterval)
        var currentFrame = 0

        // Control point for the quadratic bezier arc. Offset the midpoint
        // upward (negative Y in SwiftUI) so the buddy flies in a parabolic arc.
        let midPoint = CGPoint(
            x: (startPosition.x + endPosition.x) / 2.0,
            y: (startPosition.y + endPosition.y) / 2.0
        )
        let arcHeight = min(distance * 0.2, 80.0)
        let controlPoint = CGPoint(x: midPoint.x, y: midPoint.y - arcHeight)

        navigationAnimationTimer = Timer.scheduledTimer(withTimeInterval: frameInterval, repeats: true) { _ in
            currentFrame += 1

            if currentFrame > totalFrames {
                self.navigationAnimationTimer?.invalidate()
                self.navigationAnimationTimer = nil
                self.cursorPosition = endPosition
                self.buddyFlightScale = 1.0
                onComplete()
                return
            }

            // Linear progress 0→1 over the flight duration
            let linearProgress = Double(currentFrame) / Double(totalFrames)

            // Smoothstep easeInOut: 3t² - 2t³ (Hermite interpolation)
            let t = linearProgress * linearProgress * (3.0 - 2.0 * linearProgress)

            // Quadratic bezier: B(t) = (1-t)²·P0 + 2(1-t)t·P1 + t²·P2
            let oneMinusT = 1.0 - t
            let bezierX = oneMinusT * oneMinusT * startPosition.x
                        + 2.0 * oneMinusT * t * controlPoint.x
                        + t * t * endPosition.x
            let bezierY = oneMinusT * oneMinusT * startPosition.y
                        + 2.0 * oneMinusT * t * controlPoint.y
                        + t * t * endPosition.y

            self.cursorPosition = CGPoint(x: bezierX, y: bezierY)

            // Rotation: face the direction of travel by computing the tangent
            // to the bezier curve. B'(t) = 2(1-t)(P1-P0) + 2t(P2-P1)
            let tangentX = 2.0 * oneMinusT * (controlPoint.x - startPosition.x)
                         + 2.0 * t * (endPosition.x - controlPoint.x)
            let tangentY = 2.0 * oneMinusT * (controlPoint.y - startPosition.y)
                         + 2.0 * t * (endPosition.y - controlPoint.y)
            // +90° offset because the triangle's "tip" points up at 0° rotation,
            // and atan2 returns 0° for rightward movement
            self.triangleRotationDegrees = atan2(tangentY, tangentX) * (180.0 / .pi) + 90.0

            // Scale pulse: sin curve peaks at midpoint of the flight.
            // Buddy grows to ~1.3x at the apex, then shrinks back to 1.0x on landing.
            let scalePulse = sin(linearProgress * .pi)
            self.buddyFlightScale = 1.0 + scalePulse * 0.3
        }
    }

    /// Transitions to pointing mode — shows a speech bubble with a bouncy
    /// scale-in entrance and variable-speed character streaming.
    private func startPointingAtElement() {
        buddyNavigationMode = .pointingAtTarget

        // Rotate back to default pointer angle now that we've arrived
        triangleRotationDegrees = -35.0

        // Reset navigation bubble state, slightly small for the eased entrance
        navigationBubbleText = ""
        navigationBubbleOpacity = 1.0
        navigationBubbleSize = .zero
        navigationBubbleScale = 0.92

        // Use custom bubble text from the companion manager (e.g. a label the model gave)
        // if available, otherwise fall back to a random pointer phrase
        let pointerPhrase = companionManager.detectedElementBubbleText
            ?? navigationPointerPhrases.randomElement()
            ?? "right here"

        let flightNumberOfThisStop = pointingFlightNumber
        streamNavigationBubbleCharacter(phrase: pointerPhrase, characterIndex: 0) {
            // All characters streamed — hold for 3 seconds, then fly back
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                guard self.buddyNavigationMode == .pointingAtTarget,
                      self.pointingFlightNumber == flightNumberOfThisStop else { return }
                self.navigationBubbleOpacity = 0.0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard self.buddyNavigationMode == .pointingAtTarget,
                          self.pointingFlightNumber == flightNumberOfThisStop else { return }
                    self.startFlyingBackToCursor()
                }
            }
        }
    }

    /// Streams the navigation bubble text one character at a time with variable
    /// delays (30–60ms) for a natural "speaking" rhythm.
    private func streamNavigationBubbleCharacter(
        phrase: String,
        characterIndex: Int,
        onComplete: @escaping () -> Void
    ) {
        guard buddyNavigationMode == .pointingAtTarget else { return }
        guard characterIndex < phrase.count else {
            onComplete()
            return
        }

        let charIndex = phrase.index(phrase.startIndex, offsetBy: characterIndex)
        navigationBubbleText.append(phrase[charIndex])

        // On the first character, trigger the eased entrance
        if characterIndex == 0 {
            navigationBubbleScale = 1.0
        }

        let characterDelay = Double.random(in: 0.03...0.06)
        DispatchQueue.main.asyncAfter(deadline: .now() + characterDelay) {
            self.streamNavigationBubbleCharacter(
                phrase: phrase,
                characterIndex: characterIndex + 1,
                onComplete: onComplete
            )
        }
    }

    /// Flies the buddy back to the current cursor position after pointing is done.
    private func startFlyingBackToCursor() {
        let mouseLocation = NSEvent.mouseLocation
        let cursorInSwiftUI = convertScreenPointToSwiftUICoordinates(mouseLocation)
        let cursorWithTrackingOffset = CGPoint(x: cursorInSwiftUI.x + 35, y: cursorInSwiftUI.y + 25)

        cursorPositionWhenNavigationStarted = cursorInSwiftUI

        buddyNavigationMode = .navigatingToTarget
        isReturningToCursor = true

        animateBezierFlightArc(to: cursorWithTrackingOffset) {
            self.finishNavigationAndResumeFollowing()
        }
    }

    /// Cancels an in-progress navigation because the user moved the cursor.
    private func cancelNavigationAndResumeFollowing() {
        navigationAnimationTimer?.invalidate()
        navigationAnimationTimer = nil
        navigationBubbleText = ""
        navigationBubbleOpacity = 0.0
        navigationBubbleScale = 1.0
        buddyFlightScale = 1.0
        finishNavigationAndResumeFollowing()
    }

    /// Returns the buddy to normal cursor-following mode after navigation completes.
    private func finishNavigationAndResumeFollowing() {
        navigationAnimationTimer?.invalidate()
        navigationAnimationTimer = nil
        buddyNavigationMode = .followingCursor
        isReturningToCursor = false
        triangleRotationDegrees = -35.0
        buddyFlightScale = 1.0
        navigationBubbleText = ""
        navigationBubbleOpacity = 0.0
        navigationBubbleScale = 1.0
        companionManager.clearDetectedElementLocation()
    }
}

// MARK: - Blue Cursor Waveform

/// A small blue waveform that replaces the triangle cursor while
/// the user is holding the push-to-talk shortcut and speaking.
/// Draws the highlight paint trail on this screen. Observes only the
/// recorder, so redrawing the trail 60 times a second doesn't re-render the
/// rest of the cursor overlay. Click-through like the rest of the overlay.
/// The overlay is never in screenshots (Clicky excludes its own windows), so
/// CompanionManager draws the trail into the screenshot separately.
private struct ScreenHighlightTrailView: View {
    @ObservedObject var screenHighlightGestureRecorder: ScreenHighlightGestureRecorder
    let screenFrame: CGRect

    var body: some View {
        // Redraws every frame while there is paint on screen, so each piece
        // of the trail fades by its own age (a comet tail that follows the
        // mouse), even after the mouse stops or the shortcut is released.
        TimelineView(.animation(paused: screenHighlightGestureRecorder.visibleTrailStrokes.isEmpty)) { timelineContext in
            Canvas { graphicsContext, _ in
                let fadeDurationInSeconds = ScreenHighlightGestureRecorder.trailPaintFadeDurationInSeconds
                for strokeTrailPoints in screenHighlightGestureRecorder.visibleTrailStrokes {
                    guard strokeTrailPoints.count >= 2 else { continue }
                    for pointIndex in 1..<strokeTrailPoints.count {
                        let segmentStartPoint = strokeTrailPoints[pointIndex - 1]
                        let segmentEndPoint = strokeTrailPoints[pointIndex]
                        let segmentAgeInSeconds = timelineContext.date.timeIntervalSince(segmentEndPoint.drawnAt)
                        let remainingPaintFraction = 1 - segmentAgeInSeconds / fadeDurationInSeconds
                        guard remainingPaintFraction > 0 else { continue }

                        var segmentPath = Path()
                        segmentPath.move(to: pointInThisView(segmentStartPoint.locationInAppKitCoordinates))
                        segmentPath.addLine(to: pointInThisView(segmentEndPoint.locationInAppKitCoordinates))
                        graphicsContext.stroke(
                            segmentPath,
                            with: .color(DS.Colors.overlayCursorBlue.opacity(0.75 * remainingPaintFraction)),
                            // The tail also thins as it fades, like drying paint.
                            style: StrokeStyle(lineWidth: 2 + 4 * remainingPaintFraction, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// AppKit (bottom-left origin, global) → this view (top-left origin).
    private func pointInThisView(_ appKitPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: appKitPoint.x - screenFrame.minX,
            y: screenFrame.maxY - appKitPoint.y
        )
    }
}

private struct BlueCursorWaveformView: View {
    let audioPowerLevel: CGFloat

    private let barCount = 5
    private let listeningBarProfile: [CGFloat] = [0.4, 0.7, 1.0, 0.7, 0.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 36.0)) { timelineContext in
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { barIndex in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(DS.Colors.overlayCursorBlue)
                        .frame(
                            width: 2,
                            height: barHeight(
                                for: barIndex,
                                timelineDate: timelineContext.date
                            )
                        )
                }
            }
            .shadow(color: Color.black.opacity(0.3), radius: 2, x: 0, y: 1)
            .animation(.linear(duration: 0.08), value: audioPowerLevel)
        }
    }

    private func barHeight(for barIndex: Int, timelineDate: Date) -> CGFloat {
        let animationPhase = CGFloat(timelineDate.timeIntervalSinceReferenceDate * 3.6) + CGFloat(barIndex) * 0.35
        let normalizedAudioPowerLevel = max(audioPowerLevel - 0.008, 0)
        let easedAudioPowerLevel = pow(min(normalizedAudioPowerLevel * 2.85, 1), 0.76)
        let reactiveHeight = easedAudioPowerLevel * 10 * listeningBarProfile[barIndex]
        let idlePulse = (sin(animationPhase) + 1) / 2 * 1.5
        return 3 + reactiveHeight + idlePulse
    }
}

/// Picks the one display whose overlay draws the buddy that follows the mouse.
///
/// The buddy sits 35 pt right of and 25 pt below the mouse, so near a seam
/// between two displays it belongs on the display it is actually over, not
/// the one the mouse is on. Otherwise it is cut off at the edge of one
/// display and pops into the next only once the mouse crosses.
/// `NSRect.contains` leaves out the top and right edges, but
/// `NSEvent.mouseLocation` reaches them (the top row of a display reports
/// y == maxY), so the checks here include every edge, and a point between
/// displays falls back to the nearest one instead of to no display at all.
enum BuddyDisplayChooser {
    static let buddyOffsetRightOfMouse: CGFloat = 35
    static let buddyOffsetBelowMouse: CGFloat = 25

    static func screenFrameThatShowsBuddy(mouseLocation: CGPoint, allOverlayScreenFrames: [CGRect]) -> CGRect? {
        // AppKit coordinates grow upward, so "below the mouse" is minus.
        let buddyLocation = CGPoint(
            x: mouseLocation.x + buddyOffsetRightOfMouse,
            y: mouseLocation.y - buddyOffsetBelowMouse
        )
        if let screenFrameUnderBuddy = allOverlayScreenFrames.first(where: { screenFrame in
            frameIncludingEdges(screenFrame, contains: buddyLocation)
        }) {
            return screenFrameUnderBuddy
        }
        // Past the outer edge of the desktop, the buddy stays on the
        // display the mouse is on (or the nearest one).
        return allOverlayScreenFrames.min(by: { firstScreenFrame, secondScreenFrame in
            distance(from: mouseLocation, to: firstScreenFrame) < distance(from: mouseLocation, to: secondScreenFrame)
        })
    }

    private static func frameIncludingEdges(_ frame: CGRect, contains point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX
            && point.y >= frame.minY && point.y <= frame.maxY
    }

    /// Zero when the point is on or inside the frame.
    private static func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        let horizontalDistance = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let verticalDistance = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return hypot(horizontalDistance, verticalDistance)
    }
}

// Manager for overlay windows — creates one per screen so the cursor
// buddy seamlessly follows the cursor across multiple monitors.
@MainActor
class OverlayWindowManager {
    private var overlayWindows: [OverlayWindow] = []
    var hasShownOverlayBefore = false

    /// The manager the visible overlays were built for, kept so they can be
    /// rebuilt when the display setup changes.
    private weak var companionManagerShowingOverlay: CompanionManager?
    private var screenParametersChangeObserver: NSObjectProtocol?

    init() {
        // The overlays are one window per display, sized when they are
        // created. Plugging in or unplugging a monitor, changing the
        // arrangement or resolution, or a display waking late (common at
        // login) leaves them on stale frames, so the buddy stops following
        // on some displays. Rebuild them for the current displays.
        screenParametersChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildOverlayForCurrentDisplays()
            }
        }
    }

    private func rebuildOverlayForCurrentDisplays() {
        guard isShowingOverlay(), let companionManagerShowingOverlay else { return }
        let currentScreenFrames = NSScreen.screens.map(\.frame)
        let overlayScreenFrames = overlayWindows.map(\.frame)
        guard currentScreenFrames != overlayScreenFrames else { return }
        print("🖥️ Displays changed, rebuilding the cursor overlay for \(currentScreenFrames.count) display(s)")
        // Not the first appearance, so no slow fade-in again.
        hasShownOverlayBefore = true
        showOverlay(onScreens: NSScreen.screens, companionManager: companionManagerShowingOverlay)
    }

    func showOverlay(onScreens screens: [NSScreen], companionManager: CompanionManager) {
        // Hide any existing overlays
        hideOverlay()
        companionManagerShowingOverlay = companionManager

        // Track if this is the first time showing overlay (slow fade-in)
        let isFirstAppearance = !hasShownOverlayBefore
        hasShownOverlayBefore = true

        let allOverlayScreenFrames = screens.map(\.frame)

        // Create one overlay window per screen
        for screen in screens {
            let window = OverlayWindow(screen: screen)

            let contentView = BlueCursorView(
                screenFrame: screen.frame,
                allOverlayScreenFrames: allOverlayScreenFrames,
                isFirstAppearance: isFirstAppearance,
                companionManager: companionManager
            )

            let hostingView = NSHostingView(rootView: contentView)
            hostingView.frame = screen.frame
            window.contentView = hostingView

            overlayWindows.append(window)
            window.orderFrontRegardless()
        }
    }

    func hideOverlay() {
        for window in overlayWindows {
            window.orderOut(nil)
            window.contentView = nil
        }
        overlayWindows.removeAll()
    }

    /// Fades out overlay windows over `duration` seconds, then removes them.
    func fadeOutAndHideOverlay(duration: TimeInterval = 0.4) {
        let windowsToFade = overlayWindows
        overlayWindows.removeAll()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for window in windowsToFade {
                window.animator().alphaValue = 0
            }
        }, completionHandler: {
            for window in windowsToFade {
                window.orderOut(nil)
                window.contentView = nil
            }
        })
    }

    func isShowingOverlay() -> Bool {
        return !overlayWindows.isEmpty
    }

    /// The overlay lets clicks through to the apps below, except while the
    /// pointer is over a whiteboard picture that can be clicked to ask
    /// about it (ScreenDrawingBoardClickWatcher).
    func setTakesClicks(_ takesClicks: Bool) {
        for window in overlayWindows where window.ignoresMouseEvents == takesClicks {
            window.ignoresMouseEvents = !takesClicks
        }
    }
}
