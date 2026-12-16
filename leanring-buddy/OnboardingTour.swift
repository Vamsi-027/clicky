//
//  OnboardingTour.swift
//  leanring-buddy
//
//  The first-run tour. One light card floats over the user's real desktop
//  (the same white and blue style as the menu bar panel) and walks through:
//
//    0. First launch only: the voice download, with a progress bar, so
//       the opening "hi" is spoken instead of silent
//    1. Welcome
//    2. Where answers come from (Sign in with ChatGPT, or an API key)
//    3. Permissions, one at a time, with "Quit and reopen" for Screen
//       Recording that comes back to the same step
//    4. Privacy: what Clicky sends and when
//    5. Show off: Clicky performs on the real screen (voice + drawing)
//    6. Practice: say hi, circle and ask, an optional page tour
//    7. Finale: Clicky rings its own menu bar icon
//
//  HeyClicky's onboarding works the same way (a centered tour card with the
//  demos happening on the desktop around it); see
//  docs/research/heyclicky-onboarding.md. The plan and mockups are in
//  docs/architecture/onboarding-redesign-plan.md.
//
//  The step is saved in UserDefaults so the tour picks up where it left off
//  after the Screen Recording relaunch (or if the user quits half way).
//

import AppKit
import Combine
import SwiftUI

enum OnboardingTourStep: String, CaseIterable {
    case welcome
    case answers
    case permissions
    case privacy
    case showOff
    case practiceSayHi
    case practiceCircleAndAsk
    case practicePageTour
    case finale

    /// The three setup steps after the welcome, shown as dots on the card.
    static let setupStepsWithDots: [OnboardingTourStep] = [.answers, .permissions, .privacy]

    /// The hands-on steps, shown as dots on the practice card.
    static let practiceStepsWithDots: [OnboardingTourStep] = [.practiceSayHi, .practiceCircleAndAsk, .practicePageTour]

    var isSetupStep: Bool {
        self == .welcome || Self.setupStepsWithDots.contains(self)
    }

    var isPracticeStep: Bool {
        Self.practiceStepsWithDots.contains(self)
    }
}

@MainActor
final class OnboardingTourController: ObservableObject {

    /// The show-off step first waits for the user's "Show me" (so no
    /// screenshot is ever taken without them asking), then performs.
    enum ShowOffPhase {
        case waitingForUser
        case performing
    }

    @Published private(set) var currentStep: OnboardingTourStep = .welcome
    @Published private(set) var isTourRunning = false
    @Published private(set) var showOffPhase: ShowOffPhase = .waitingForUser
    /// True between a practice question's answer starting and the step
    /// moving on (after the voice finishes), so the card can say "Nice".
    @Published private(set) var isCurrentPracticeStepDone = false
    /// True while Clicky's opening (the handwritten "hi") plays, before
    /// the welcome card appears.
    @Published private(set) var isPerformingOpening = false
    /// True while the card shows the voice download (first launch), before
    /// the opening, so the opening's "hi" is spoken rather than silent.
    @Published private(set) var isWaitingForVoiceBeforeOpening = false
    /// Set by "Start without voice" on the download card.
    private var hasChosenToStartWithoutVoice = false

    /// A voice that is only loading (not downloading) is ready in well under
    /// a second, so the download card waits this long before it appears
    /// rather than flashing up on every later launch.
    private static let quietWaitForVoiceBeforeShowingDownloadInSeconds: Double = 0.8
    /// A moment between the download card closing and the cursor appearing.
    private static let pauseAfterVoiceDownloadInSeconds: Double = 0.5

    private unowned let companionManager: CompanionManager
    private let cardPanelManager = OnboardingTourCardPanelManager()
    private var showOffTask: Task<Void, Never>?
    private var practiceAdvanceTask: Task<Void, Never>?
    private var finaleTask: Task<Void, Never>?
    private var openingTask: Task<Void, Never>?
    private var systemSettingsPointingTask: Task<Void, Never>?

    private var chatGPTSignInObservation: AnyCancellable?

    private static let savedStepUserDefaultsKey = "onboardingTourSavedStep"

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        // While the ChatGPT sign-in page is open in the browser, the card
        // steps behind other windows so it doesn't cover the page, and
        // comes back to the front once the sign-in ends.
        chatGPTSignInObservation = companionManager.chatGPTSignInManager.$isSigningIn
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isSigningIn in
                guard let self, self.isTourRunning else { return }
                self.cardPanelManager.setCardStaysBehindOtherWindows(isSigningIn)
            }
    }

    /// Push-to-talk is held back while the user is reading setup pages or
    /// watching the show-off, so a stray press can't interrupt them.
    /// Practice steps are exactly where it should work.
    var isBlockingPushToTalk: Bool {
        guard isTourRunning else { return false }
        return currentStep.isSetupStep || currentStep == .showOff || currentStep == .finale
    }

    // MARK: - Starting

    /// Called at launch when onboarding isn't finished: opens the card on
    /// the saved step (after the Screen Recording relaunch, that is the
    /// permissions step), or on the welcome.
    func startOrResume() {
        // Already open (for example "Continue setup" in the panel while the
        // card is up): bring the card back without restarting the step.
        if isTourRunning {
            updateCard()
            return
        }

        let savedStep = UserDefaults.standard.string(forKey: Self.savedStepUserDefaultsKey)
            .flatMap { OnboardingTourStep(rawValue: $0) }
        var stepToOpen = savedStep ?? .welcome

        // Never resume past a step whose requirements went missing.
        let stepsAfterAnswers: [OnboardingTourStep] = [.permissions, .privacy, .showOff, .practiceSayHi, .practiceCircleAndAsk, .practicePageTour, .finale]
        if stepsAfterAnswers.contains(stepToOpen) && !companionManager.isSelectedChatProviderReady {
            stepToOpen = .answers
        }
        let stepsAfterPermissions: [OnboardingTourStep] = [.privacy, .showOff, .practiceSayHi, .practiceCircleAndAsk, .practicePageTour, .finale]
        if stepsAfterPermissions.contains(stepToOpen) && !companionManager.allPermissionsGranted {
            stepToOpen = .permissions
        }
        // The finale only makes sense right after the practice.
        if stepToOpen == .finale {
            stepToOpen = .practicePageTour
        }

        if savedStep == nil {
            ClickyAnalytics.trackOnboardingStarted()
        }
        print("🎓 Onboarding tour: opening on \(stepToOpen.rawValue)")
        isTourRunning = true
        // Hidden from the start, so the card doesn't flash before the opening.
        isPerformingOpening = stepToOpen == .welcome
        go(to: stepToOpen)
        if stepToOpen == .welcome {
            playOpeningThenShowWelcomeCard()
        }
    }

    /// "Replay intro" in the panel: the whole tour from the welcome. Steps
    /// already done (signed in, permissions granted) show as done.
    func replayFromStart() {
        ClickyAnalytics.trackOnboardingReplayed()
        UserDefaults.standard.removeObject(forKey: Self.savedStepUserDefaultsKey)
        cancelRunningTasks()
        isTourRunning = true
        isPerformingOpening = true
        go(to: .welcome)
        playOpeningThenShowWelcomeCard()
    }

    /// Clicky's opening: the card stays hidden while Clicky handwrites
    /// "hi" and draws on the screen, then the welcome card appears. On
    /// first launch the voice is still downloading, so the card shows the
    /// download first and the opening starts once the voice is ready.
    private func playOpeningThenShowWelcomeCard() {
        openingTask?.cancel()
        isPerformingOpening = true
        isWaitingForVoiceBeforeOpening = false
        hasChosenToStartWithoutVoice = false
        updateCard()
        openingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.waitForVoiceBeforeOpening()
            guard !Task.isCancelled else { return }
            await self.companionManager.performOnboardingOpening()
            // A cancelled opening was replaced or left behind; whoever
            // cancelled it already set the card's state.
            guard !Task.isCancelled else { return }
            self.isPerformingOpening = false
            guard self.isTourRunning, self.currentStep == .welcome else { return }
            self.updateCard()
        }
    }

    /// Returns once the voice is ready, or the user pressed "Start without
    /// voice". The download card only appears if the voice isn't ready
    /// after a short quiet wait (later launches just load it from disk).
    private func waitForVoiceBeforeOpening() async {
        let quietWaitEndDate = Date().addingTimeInterval(Self.quietWaitForVoiceBeforeShowingDownloadInSeconds)
        while !companionManager.isVoiceReadyToSpeak && Date() < quietWaitEndDate {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
        if companionManager.isVoiceReadyToSpeak {
            return
        }

        print("🎓 Onboarding tour: waiting for the voice to download before the opening")
        isWaitingForVoiceBeforeOpening = true
        updateCard()
        while !companionManager.isVoiceReadyToSpeak && !hasChosenToStartWithoutVoice {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
        }
        print("🎓 Onboarding tour: \(hasChosenToStartWithoutVoice ? "starting without the voice" : "the voice is ready, starting the opening")")
        isWaitingForVoiceBeforeOpening = false
        updateCard()
        try? await Task.sleep(nanoseconds: UInt64(Self.pauseAfterVoiceDownloadInSeconds * 1_000_000_000))
    }

    /// "Start without voice" on the download card: the opening plays
    /// silently now (the drawings carry the words) while the download
    /// keeps going; the card footers show when the voice arrives.
    func startOpeningWithoutWaitingForVoice() {
        guard isWaitingForVoiceBeforeOpening else { return }
        hasChosenToStartWithoutVoice = true
    }

    // MARK: - Moving Between Steps

    func continueToNextStep() {
        switch currentStep {
        case .welcome:
            go(to: .answers)
        case .answers:
            go(to: .permissions)
        case .permissions:
            go(to: .privacy)
        case .privacy:
            go(to: .showOff)
        case .showOff:
            go(to: .practiceSayHi)
        case .practiceSayHi:
            go(to: .practiceCircleAndAsk)
        case .practiceCircleAndAsk:
            go(to: .practicePageTour)
        case .practicePageTour:
            startFinale()
        case .finale:
            break
        }
    }

    func goBack() {
        switch currentStep {
        case .answers:
            go(to: .welcome)
        case .permissions:
            go(to: .answers)
        case .privacy:
            go(to: .permissions)
        default:
            break
        }
    }

    /// "Skip" on the show-off card or a practice card.
    func skipCurrentStep() {
        practiceAdvanceTask?.cancel()
        continueToNextStep()
    }

    /// Called when every permission has just been granted while the card
    /// shows the permissions step: moves on by itself, like HeyClicky.
    func permissionsBecameGranted() {
        guard isTourRunning, currentStep == .permissions else { return }
        Task { @MainActor [weak self] in
            // A moment to see the last check mark turn blue.
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, self.currentStep == .permissions, self.companionManager.allPermissionsGranted else { return }
            self.continueToNextStep()
        }
    }

    private func go(to newStep: OnboardingTourStep) {
        if newStep != currentStep {
            systemSettingsPointingTask?.cancel()
        }
        if newStep != .welcome {
            openingTask?.cancel()
            isPerformingOpening = false
            isWaitingForVoiceBeforeOpening = false
        }
        currentStep = newStep
        isCurrentPracticeStepDone = false
        if newStep == .showOff {
            showOffPhase = .waitingForUser
        }
        UserDefaults.standard.set(newStep.rawValue, forKey: Self.savedStepUserDefaultsKey)

        // From the show-off on, the blue cursor is part of the tour.
        if !newStep.isSetupStep {
            companionManager.showCursorOverlayForOnboarding()
        }
        updateCard()
    }

    private func updateCard() {
        guard isTourRunning else {
            cardPanelManager.hideCard()
            return
        }
        let isCardHiddenForPerformance = (currentStep == .showOff && showOffPhase == .performing)
            || currentStep == .finale
            || (currentStep == .welcome && isPerformingOpening && !isWaitingForVoiceBeforeOpening)
        if isCardHiddenForPerformance {
            cardPanelManager.hideCard()
            return
        }

        let cardPlacement: OnboardingTourCardPanelManager.CardPlacement
        if currentStep == .permissions {
            // System Settings opens in the middle of the screen, so the card
            // moves to the right where it doesn't cover the switches.
            cardPlacement = .rightSide
        } else if currentStep.isPracticeStep {
            // Out of the way of the answer, and of the strip of sent images
            // at the bottom middle.
            cardPlacement = .bottomRightCorner
        } else {
            cardPlacement = .center
        }
        cardPanelManager.showCard(
            rootView: OnboardingTourCardView(onboardingTour: self, companionManager: companionManager),
            placement: cardPlacement
        )
    }

    // MARK: - Screen Recording Relaunch

    /// macOS applies the Screen Recording switch only after the app
    /// restarts. Saves the step, starts a fresh copy of Clicky a moment
    /// after this one quits, and quits. The new copy reopens the card on
    /// the permissions step.
    func quitAndReopenToApplyScreenRecording() {
        UserDefaults.standard.set(OnboardingTourStep.permissions.rawValue, forKey: Self.savedStepUserDefaultsKey)
        let applicationBundlePath = Bundle.main.bundlePath
        let relaunchProcess = Process()
        relaunchProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `open -n` starts a new copy even while this one is still quitting.
        relaunchProcess.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", applicationBundlePath]
        do {
            try relaunchProcess.run()
            print("🎓 Onboarding tour: quitting and reopening so Screen Recording applies")
            NSApp.terminate(nil)
        } catch {
            print("⚠️ Onboarding tour: couldn't schedule the relaunch: \(error)")
        }
    }

    // MARK: - Pointing in System Settings

    /// After "Grant" or "Settings" for Screen Recording: once System
    /// Settings shows Clicky's row, Clicky circles the switch and flies the
    /// cursor onto it. Needs Accessibility, which comes before it.
    func pointAtScreenRecordingSwitchInSystemSettings() {
        guard isTourRunning, currentStep == .permissions, AXIsProcessTrusted() else { return }
        systemSettingsPointingTask?.cancel()
        systemSettingsPointingTask = Task { @MainActor [weak self] in
            await self?.companionManager.pointAtClickySwitchInSystemSettings(
                spokenLine: "flip the switch next to clicky, right here."
            )
        }
    }

    // MARK: - Show Off

    /// "Show me": the card steps aside and Clicky performs on the screen
    /// the user is on (see CompanionManager.performOnboardingShowOff), then
    /// the practice card appears.
    func startShowOff() {
        guard currentStep == .showOff, showOffPhase == .waitingForUser else { return }
        showOffPhase = .performing
        updateCard()
        showOffTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.companionManager.performOnboardingShowOff()
            guard !Task.isCancelled, self.currentStep == .showOff else { return }
            self.go(to: .practiceSayHi)
        }
    }

    // MARK: - Practice

    /// Called by CompanionManager when the answer to a question has started
    /// playing. Completes the practice step it fits, then moves on once
    /// the voice is done (so the answer isn't cut off by the next card).
    func companionQuestionWasAnswered(wasHighlightQuestion: Bool, wasPageTour: Bool) {
        guard isTourRunning, currentStep.isPracticeStep, !isCurrentPracticeStepDone else { return }

        let completesCurrentStep: Bool
        switch currentStep {
        case .practiceSayHi:
            completesCurrentStep = true
        case .practiceCircleAndAsk:
            completesCurrentStep = wasHighlightQuestion
        case .practicePageTour:
            completesCurrentStep = wasPageTour
        default:
            completesCurrentStep = false
        }
        guard completesCurrentStep else { return }

        print("🎓 Onboarding tour: \(currentStep.rawValue) done")
        isCurrentPracticeStepDone = true
        let stepThatWasDone = currentStep
        practiceAdvanceTask?.cancel()
        practiceAdvanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.companionManager.waitUntilVoiceFinishesSpeaking()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, self.currentStep == stepThatWasDone else { return }
            self.continueToNextStep()
        }
    }

    // MARK: - Finale

    private func startFinale() {
        go(to: .finale)
        companionManager.hasCompletedOnboarding = true
        finaleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.companionManager.performOnboardingFinale()
            guard !Task.isCancelled else { return }
            self.endTour()
        }
    }

    private func endTour() {
        print("🎓 Onboarding tour: finished")
        UserDefaults.standard.removeObject(forKey: Self.savedStepUserDefaultsKey)
        isTourRunning = false
        cardPanelManager.hideCard()
    }

    private func cancelRunningTasks() {
        openingTask?.cancel()
        isPerformingOpening = false
        isWaitingForVoiceBeforeOpening = false
        systemSettingsPointingTask?.cancel()
        showOffTask?.cancel()
        practiceAdvanceTask?.cancel()
        finaleTask?.cancel()
    }
}

// MARK: - Card Window

/// The floating card window. A borderless, non-activating panel (it can
/// still take keyboard focus for the API key field) that the user can drag
/// by its background. It sits above normal windows; the blue cursor
/// overlay (screen saver level) draws above it.
@MainActor
final class OnboardingTourCardPanelManager {

    enum CardPlacement {
        case center
        case rightSide
        case bottomRightCorner
    }

    private var cardPanel: NSPanel?
    private var cardHostingView: NSHostingView<AnyView>?
    private var currentPlacement: CardPlacement = .center
    /// The screen the tour started on, so the card doesn't jump between
    /// displays as the mouse moves.
    private var tourScreen: NSScreen?
    private let edgeMarginInPoints: CGFloat = 40
    /// Where the user dragged the card (its top-left corner, AppKit
    /// coordinates), kept until the card moves to another placement, so
    /// a resize for the next step doesn't throw it back.
    private var cardTopLeftChosenByUser: CGPoint?
    private var mouseLocationWhenDragStarted: CGPoint?
    private var cardOriginWhenDragStarted: CGPoint?

    func showCard<CardContent: View>(rootView: CardContent, placement: CardPlacement) {
        if tourScreen == nil {
            tourScreen = Self.screenUnderMouse()
        }
        if placement != currentPlacement {
            cardTopLeftChosenByUser = nil
        }
        currentPlacement = placement

        let sizeReportingRootView = AnyView(
            rootView
                .fixedSize()
                .background(
                    GeometryReader { geometryProxy in
                        Color.clear.preference(key: OnboardingTourCardSizePreferenceKey.self, value: geometryProxy.size)
                    }
                )
                .onPreferenceChange(OnboardingTourCardSizePreferenceKey.self) { [weak self] newCardSize in
                    Task { @MainActor in
                        self?.placeCard(sized: newCardSize)
                    }
                }
                // Drag anywhere on the card (buttons still click; a drag
                // that starts on one is the button's). Window background
                // dragging doesn't work here because the SwiftUI hosting
                // view takes every mouse down. The mouse's screen position
                // is used instead of the gesture's own values, since those
                // shift as the window moves under it.
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { [weak self] _ in
                            self?.moveCardWithMouse()
                        }
                        .onEnded { [weak self] _ in
                            self?.finishMovingCard()
                        }
                )
        )

        if let cardHostingView {
            cardHostingView.rootView = sizeReportingRootView
        } else {
            createCardPanel(rootView: sizeReportingRootView)
        }

        if let cardHostingView {
            placeCard(sized: cardHostingView.fittingSize)
        }
        cardPanel?.alphaValue = 1
        cardPanel?.orderFrontRegardless()
    }

    func hideCard() {
        cardPanel?.orderOut(nil)
    }

    /// Normal window level while another app needs the screen (the
    /// ChatGPT sign-in page), floating again afterwards.
    func setCardStaysBehindOtherWindows(_ staysBehindOtherWindows: Bool) {
        guard let cardPanel else { return }
        cardPanel.level = staysBehindOtherWindows ? .normal : .floating
        if !staysBehindOtherWindows && cardPanel.isVisible {
            cardPanel.orderFrontRegardless()
        }
    }

    private func moveCardWithMouse() {
        guard let cardPanel else { return }
        let currentMouseLocation = NSEvent.mouseLocation
        if mouseLocationWhenDragStarted == nil {
            mouseLocationWhenDragStarted = currentMouseLocation
            cardOriginWhenDragStarted = cardPanel.frame.origin
        }
        guard let mouseLocationWhenDragStarted, let cardOriginWhenDragStarted else { return }
        let newCardOrigin = CGPoint(
            x: cardOriginWhenDragStarted.x + (currentMouseLocation.x - mouseLocationWhenDragStarted.x),
            y: cardOriginWhenDragStarted.y + (currentMouseLocation.y - mouseLocationWhenDragStarted.y)
        )
        cardPanel.setFrameOrigin(newCardOrigin)
        cardTopLeftChosenByUser = CGPoint(x: newCardOrigin.x, y: newCardOrigin.y + cardPanel.frame.height)
    }

    private func finishMovingCard() {
        mouseLocationWhenDragStarted = nil
        cardOriginWhenDragStarted = nil
    }

    private func createCardPanel(rootView: AnyView) {
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let panel = OnboardingTourCardPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .aqua)
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Moving is done by the drag gesture on the card (see showCard).
        panel.contentView = hostingView

        cardPanel = panel
        cardHostingView = hostingView
    }

    private func placeCard(sized cardSize: CGSize) {
        guard let cardPanel, cardSize.width > 0, cardSize.height > 0 else { return }
        let visibleFrame = (tourScreen ?? NSScreen.main)?.visibleFrame ?? .zero

        var cardOrigin: CGPoint
        switch currentPlacement {
        case .center:
            cardOrigin = CGPoint(
                x: visibleFrame.midX - cardSize.width / 2,
                y: visibleFrame.midY - cardSize.height / 2
            )
        case .rightSide:
            cardOrigin = CGPoint(
                x: visibleFrame.maxX - cardSize.width - edgeMarginInPoints,
                y: visibleFrame.midY - cardSize.height / 2
            )
        case .bottomRightCorner:
            cardOrigin = CGPoint(
                x: visibleFrame.maxX - cardSize.width - edgeMarginInPoints,
                y: visibleFrame.minY + edgeMarginInPoints
            )
        }

        // Where the user put it wins, keeping its top edge in place.
        if let cardTopLeftChosenByUser {
            cardOrigin = CGPoint(x: cardTopLeftChosenByUser.x, y: cardTopLeftChosenByUser.y - cardSize.height)
        }

        cardPanel.setFrame(NSRect(origin: cardOrigin, size: cardSize), display: true)
        // Recompute the shadow for the new size once SwiftUI has drawn it.
        DispatchQueue.main.async {
            cardPanel.invalidateShadow()
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
    }
}

/// Can become key (for the API key field) even though it is non-activating.
private final class OnboardingTourCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct OnboardingTourCardSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}
