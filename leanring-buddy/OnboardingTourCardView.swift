//
//  OnboardingTourCardView.swift
//  leanring-buddy
//
//  The card of the first-run tour (see OnboardingTour.swift). Same light
//  style as the menu bar panel: translucent white, Clicky blue only for the
//  one action per step and Clicky's own marks, keycaps for the shortcut.
//  Each card opens with a "stage": a pale blue strip where a tiny scene
//  plays once (the cursor writing hi, switches flipping on, a password being
//  covered…) and then holds its last frame; hovering the stage plays it
//  again. Titles are in Clicky's display face, Shantell Sans.
//

import AVFoundation
import SwiftUI

struct OnboardingTourCardView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        stepContent
            .frame(width: cardWidth)
            .clickyLightSurface()
            .tint(ClickyPanelStyle.brandBlue)
            .onChange(of: companionManager.allPermissionsGranted) { allPermissionsGranted in
                if allPermissionsGranted {
                    onboardingTour.permissionsBecameGranted()
                }
            }
    }

    private var cardWidth: CGFloat {
        switch onboardingTour.currentStep {
        case .welcome, .showOff:
            return 400
        case .permissions:
            return 460
        case .practiceSayHi, .practiceCircleAndAsk, .practicePageTour:
            return 380
        default:
            return 420
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch onboardingTour.currentStep {
        case .welcome:
            if onboardingTour.isWaitingForVoiceBeforeOpening {
                OnboardingVoiceDownloadStepView(onboardingTour: onboardingTour, companionManager: companionManager)
            } else {
                OnboardingWelcomeStepView(onboardingTour: onboardingTour)
            }
        case .answers:
            OnboardingAnswersStepView(onboardingTour: onboardingTour, companionManager: companionManager)
        case .permissions:
            OnboardingPermissionsStepView(onboardingTour: onboardingTour, companionManager: companionManager)
        case .privacy:
            OnboardingPrivacyStepView(onboardingTour: onboardingTour, companionManager: companionManager)
        case .showOff:
            OnboardingShowOffStepView(onboardingTour: onboardingTour, companionManager: companionManager)
        case .practiceSayHi, .practiceCircleAndAsk, .practicePageTour:
            OnboardingPracticeStepView(onboardingTour: onboardingTour, companionManager: companionManager)
        case .finale:
            EmptyView()
        }
    }
}

// MARK: - Welcome

private struct OnboardingWelcomeStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(stageHeight: 128) {
                OnboardingWelcomeScene()
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingWelcomeTitle()
                OnboardingLeadText(text: "The little blue cursor that sees what you see, then points, draws and talks you through it.")
                    .padding(.top, 5)

                HStack(spacing: 6) {
                    Text("Hold")
                    ShortcutKeycap(keyText: "⌃ control")
                    ShortcutKeycap(keyText: "⌥ option")
                    Text("and just ask.")
                }
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .padding(.top, 12)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 18)

            OnboardingCardFooter {
                ClickyStripHintText(text: "Setup takes about a minute. I timed it.")
                Spacer(minLength: 8)
                OnboardingPrimaryButton(title: "Let's go") {
                    onboardingTour.continueToNextStep()
                }
            }
        }
    }
}

// MARK: - Voice Download (before the opening)

/// First launch: Clicky's voice (the Phonon model, about 171 MB) has to
/// download before the opening can talk. This card shows the download and
/// gets out of the way by itself once the voice is ready, so the "hi" is
/// spoken, not silent.
private struct OnboardingVoiceDownloadStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    /// The main voice's download size, for the "N of 171 MB" note: Phonon on
    /// macOS 15 and newer. On macOS 14 only the small Paradee voice (about
    /// 15 MB) downloads.
    private static var approximateVoiceDownloadSizeInMegabytes: Double {
        if #available(macOS 15.0, *) {
            return 171
        }
        return 15
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(stageHeight: 112) {
                OnboardingVoiceDownloadScene(hasFailed: hasFailed)
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingTitleText(text: hasFailed ? "I lost my voice on the way" : "Finding my voice")
                OnboardingLeadText(text: leadText)
                    .padding(.top, 5)

                OnboardingDownloadProgressBar(fractionCompleted: barFraction, isIndeterminate: isSettingUp, hasFailed: hasFailed)
                    .padding(.top, 16)

                HStack {
                    Text(statusText)
                        .foregroundColor(hasFailed ? ClickyPanelStyle.errorText : ClickyPanelStyle.secondaryText)
                    Spacer()
                    Text(sizeText)
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .monospacedDigit()
                }
                .font(.system(size: 12))
                .padding(.top, 7)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 18)

            OnboardingCardFooter {
                ClickyStripHintText(text: hasFailed ? "Files already downloaded are kept." : "One time only. Then I'm instant.")
                Spacer(minLength: 8)
                OnboardingTextButton(title: "Start without voice") {
                    onboardingTour.startOpeningWithoutWaitingForVoice()
                }
                if hasFailed {
                    OnboardingPrimaryButton(title: "Try again") {
                        companionManager.retryVoiceDownload()
                    }
                }
            }
        }
    }

    private var hasFailed: Bool {
        companionManager.voicePreparationState == .failed
    }

    private var isSettingUp: Bool {
        switch companionManager.voicePreparationState {
        case .notStarted, .settingUp:
            return true
        case .downloading, .ready, .failed:
            return false
        }
    }

    private var barFraction: Double {
        switch companionManager.voicePreparationState {
        case .downloading(let fractionCompleted):
            return fractionCompleted
        case .ready:
            return 1
        case .notStarted, .settingUp, .failed:
            return 0
        }
    }

    private var leadText: String {
        if hasFailed {
            return "The download stopped, probably the internet. Check your connection and try again."
        }
        return "I talk right here on your Mac, no cloud, so my voice downloads once first. I'll say hi the moment it lands."
    }

    private var statusText: String {
        switch companionManager.voicePreparationState {
        case .downloading(let fractionCompleted):
            return "Downloading, \(Int((fractionCompleted * 100).rounded(.down)))% done"
        case .notStarted:
            return "Starting the download"
        case .settingUp:
            return "Setting it up for your Mac"
        case .ready:
            return "Ready"
        case .failed:
            return "Download failed"
        }
    }

    private var sizeText: String {
        guard case .downloading(let fractionCompleted) = companionManager.voicePreparationState else {
            return "about \(Int(Self.approximateVoiceDownloadSizeInMegabytes)) MB"
        }
        let downloadedMegabytes = Int((fractionCompleted * Self.approximateVoiceDownloadSizeInMegabytes).rounded(.down))
        return "\(downloadedMegabytes) of ~\(Int(Self.approximateVoiceDownloadSizeInMegabytes)) MB"
    }
}

/// A thin rounded track with a Clicky blue fill. While nothing can be
/// measured (setting up), a short blue piece slides back and forth instead.
private struct OnboardingDownloadProgressBar: View {
    let fractionCompleted: Double
    let isIndeterminate: Bool
    let hasFailed: Bool

    private static let barHeight: CGFloat = 8
    private static let slidingPieceShareOfTrack: CGFloat = 0.28
    private static let slidingLoopLengthInSeconds: Double = 1.4

    var body: some View {
        GeometryReader { geometryProxy in
            let trackWidth = geometryProxy.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(ClickyPanelStyle.keycapFill)

                if isIndeterminate && !hasFailed {
                    TimelineView(.animation) { timeline in
                        let loopProgress = OnboardingSceneTiming.loopProgress(at: timeline.date, loopLengthInSeconds: Self.slidingLoopLengthInSeconds)
                        // There and back: 0 → 1 → 0 over one loop, eased.
                        let thereAndBackProgress = loopProgress < 0.5
                            ? OnboardingSceneTiming.stretch(loopProgress, from: 0, to: 0.5)
                            : 1 - OnboardingSceneTiming.stretch(loopProgress, from: 0.5, to: 1)
                        let slidingPieceWidth = trackWidth * Self.slidingPieceShareOfTrack
                        Capsule()
                            .fill(ClickyPanelStyle.brandBlue)
                            .frame(width: slidingPieceWidth)
                            .offset(x: (trackWidth - slidingPieceWidth) * thereAndBackProgress)
                    }
                } else {
                    Capsule()
                        .fill(hasFailed ? ClickyPanelStyle.errorText.opacity(0.55) : ClickyPanelStyle.brandBlue)
                        // Never thinner than a dot, so the bar shows it started.
                        .frame(width: max(Self.barHeight, trackWidth * CGFloat(min(1, max(0, fractionCompleted)))))
                        .animation(.easeOut(duration: 0.35), value: fractionCompleted)
                }
            }
        }
        .frame(height: Self.barHeight)
        .clipShape(Capsule())
    }
}

// MARK: - Where Answers Come From

private struct OnboardingAnswersStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    @State private var isAPIKeyEntryShown = false
    @State private var chosenAPIKeyProviderKind: BuddyChatProviderKind = .openAIAPIKey
    @State private var pastedAPIKeyInput = ""

    private let apiKeyProviderKinds: [BuddyChatProviderKind] = [.openAIAPIKey, .anthropicAPIKey, .geminiAPIKey]

    var body: some View {
        let chatGPTSignInManager = companionManager.chatGPTSignInManager

        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .answers) {
                OnboardingAnswersScene()
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingTitleText(text: "Lend me a brain")
                OnboardingLeadText(text: "I think with the ChatGPT plan you already pay for. No Clicky account, no extra bill.")
                    .padding(.top, 5)

                Group {
                    if companionManager.isSelectedChatProviderReady {
                        readyRow
                    } else if chatGPTSignInManager.isSigningIn {
                        HStack(spacing: 8) {
                            ClickyPenLoopLoader(loaderDiameter: 16)
                            Text("Finish signing in in your browser. I'll wait.")
                                .font(.system(size: 13))
                                .foregroundColor(ClickyPanelStyle.secondaryText)
                            Spacer()
                            OnboardingTextButton(title: "Cancel") {
                                chatGPTSignInManager.cancelSignIn()
                            }
                        }
                        .frame(height: 38)
                    } else if chatGPTSignInManager.isSignedIn && !chatGPTSignInManager.isPlanUsageEnabled {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ChatGPT plan usage isn't allowed for Clicky yet.")
                                .font(.system(size: 12))
                                .foregroundColor(ClickyPanelStyle.primaryText)
                            OnboardingWideButton(title: "Allow plan usage") {
                                chatGPTSignInManager.startSignIn(forceConsentScreen: true)
                            }
                        }
                    } else {
                        OnboardingWideButton(title: "Sign in with ChatGPT") {
                            companionManager.setSelectedChatProviderKind(.chatGPTSignIn)
                            chatGPTSignInManager.startSignIn()
                        }
                    }
                }
                .padding(.top, 14)

                if let lastSignInErrorMessage = chatGPTSignInManager.lastSignInErrorMessage,
                   !companionManager.isSelectedChatProviderReady {
                    Text(lastSignInErrorMessage)
                        .font(.system(size: 12))
                        .foregroundColor(ClickyPanelStyle.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }

                if !companionManager.isSelectedChatProviderReady {
                    apiKeySection
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 16)

            OnboardingCardFooter {
                OnboardingVoiceDownloadStatus(companionManager: companionManager)
                Spacer(minLength: 8)
                OnboardingTextButton(title: "Back") {
                    onboardingTour.goBack()
                }
                OnboardingPrimaryButton(title: "Continue", isEnabled: companionManager.isSelectedChatProviderReady) {
                    onboardingTour.continueToNextStep()
                }
            }
        }
    }

    private var readyRow: some View {
        HStack(spacing: 10) {
            OnboardingCheckCircle()
            VStack(alignment: .leading, spacing: 2) {
                Text(readyRowTitle)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text(readyRowSubtitle)
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
            }
            Spacer()
        }
        .frame(minHeight: 38)
    }

    private var readyRowTitle: String {
        if companionManager.selectedChatProviderKind == .chatGPTSignIn {
            return companionManager.chatGPTSignInManager.signedInAccountEmail ?? "Signed in"
        }
        return "\(companionManager.selectedChatProviderKind.displayName) saved"
    }

    private var readyRowSubtitle: String {
        if companionManager.selectedChatProviderKind == .chatGPTSignIn {
            return "Answers use your ChatGPT plan"
        }
        return "Stored in your Mac's Keychain"
    }

    @ViewBuilder
    private var apiKeySection: some View {
        if isAPIKeyEntryShown {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $chosenAPIKeyProviderKind) {
                    ForEach(apiKeyProviderKinds) { providerKind in
                        Text(Self.shortProviderName(for: providerKind)).tag(providerKind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)

                HStack(spacing: 8) {
                    SecureField(chosenAPIKeyProviderKind.apiKeyFieldPlaceholder, text: $pastedAPIKeyInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(ClickyPanelStyle.fieldFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(ClickyPanelStyle.fieldEdge, lineWidth: 1)
                        )
                        .onSubmit(saveAPIKey)

                    OnboardingPrimaryButton(
                        title: "Save",
                        isEnabled: !pastedAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        action: saveAPIKey
                    )
                }

                if let apiKeyCreationPageURL = chosenAPIKeyProviderKind.apiKeyCreationPageURL {
                    OnboardingTextButton(title: "Get a key", isBlue: true) {
                        NSWorkspace.shared.open(apiKeyCreationPageURL)
                    }
                }
            }
        } else {
            HStack {
                Spacer()
                OnboardingTextButton(title: "Or use an OpenAI, Claude or Gemini API key", isBlue: true) {
                    isAPIKeyEntryShown = true
                }
                Spacer()
            }
        }
    }

    private func saveAPIKey() {
        let trimmedAPIKey = pastedAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAPIKey.isEmpty else { return }
        companionManager.saveAPIKey(trimmedAPIKey, for: chosenAPIKeyProviderKind)
        companionManager.setSelectedChatProviderKind(chosenAPIKeyProviderKind)
        // The key never stays in the field.
        pastedAPIKeyInput = ""
    }

    private static func shortProviderName(for providerKind: BuddyChatProviderKind) -> String {
        switch providerKind {
        case .openAIAPIKey: return "OpenAI"
        case .anthropicAPIKey: return "Claude"
        case .geminiAPIKey: return "Gemini"
        case .chatGPTSignIn, .clickyWorker: return providerKind.displayName
        }
    }
}

// MARK: - Permissions

private struct OnboardingPermissionsStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    /// After the first Grant press, Screen Recording can only take effect
    /// once Clicky restarts, so the row offers "Quit and reopen".
    @State private var hasAskedForScreenRecording = false

    private enum PermissionKind: Int, CaseIterable {
        case microphone
        case accessibility
        case screenRecording
        case testScreenshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .permissions, stageHeight: 104) {
                OnboardingPermissionsScene(
                    canHear: isGranted(.microphone),
                    canPoint: isGranted(.accessibility),
                    canSee: isGranted(.screenRecording) && isGranted(.testScreenshot)
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingTitleText(text: "Let me hear, point and see")
                OnboardingLeadText(text: "Only while you hold the keys. Pinky promise.")
                    .padding(.top, 5)

                VStack(spacing: 1) {
                    ForEach(PermissionKind.allCases, id: \.rawValue) { permissionKind in
                        permissionRow(for: permissionKind)
                    }
                }
                .padding(.top, 10)
                .padding(.horizontal, -10)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            OnboardingCardFooter {
                OnboardingVoiceDownloadStatus(companionManager: companionManager)
                Spacer(minLength: 8)
                OnboardingTextButton(title: "Back") {
                    onboardingTour.goBack()
                }
                OnboardingPrimaryButton(title: "Continue", isEnabled: companionManager.allPermissionsGranted) {
                    onboardingTour.continueToNextStep()
                }
            }
        }
    }

    private func isGranted(_ permissionKind: PermissionKind) -> Bool {
        switch permissionKind {
        case .microphone: return companionManager.hasMicrophonePermission
        case .accessibility: return companionManager.hasAccessibilityPermission
        case .screenRecording: return companionManager.hasScreenRecordingPermission
        case .testScreenshot: return companionManager.hasScreenContentPermission
        }
    }

    /// The first permission not granted yet is the one the user works on;
    /// the rows after it wait, dimmed.
    private var currentPermissionKind: PermissionKind? {
        PermissionKind.allCases.first { !isGranted($0) }
    }

    private func title(for permissionKind: PermissionKind) -> String {
        switch permissionKind {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .testScreenshot: return "Test screenshot"
        }
    }

    private func explanation(for permissionKind: PermissionKind) -> String {
        switch permissionKind {
        case .microphone:
            return "So I can hear your question."
        case .accessibility:
            return "So I land on the exact button, not near it."
        case .screenRecording:
            if hasAskedForScreenRecording && !isGranted(.screenRecording) {
                return "Turned it on? macOS wants me to reopen.\nI'll pick up right here."
            }
            return "So I can see what you see, when you ask."
        case .testScreenshot:
            if companionManager.isRequestingScreenContent {
                return "Peeking…"
            }
            return "One quick peek to make sure it works."
        }
    }

    private func permissionRow(for permissionKind: PermissionKind) -> some View {
        let isGrantedNow = isGranted(permissionKind)
        let isCurrent = currentPermissionKind == permissionKind
        let isWaiting = !isGrantedNow && !isCurrent

        return HStack(alignment: .center, spacing: 12) {
            if isGrantedNow {
                OnboardingCheckCircle()
            } else {
                OnboardingNumberCircle(number: permissionKind.rawValue + 1, isCurrent: isCurrent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: permissionKind))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text(explanation(for: permissionKind))
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if isCurrent {
                permissionActions(for: permissionKind)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isCurrent ? ClickyPanelStyle.brandBlue.opacity(0.07) : Color.clear)
        )
        .opacity(isWaiting ? 0.45 : 1)
        .animation(.easeOut(duration: 0.2), value: isGrantedNow)
    }

    @ViewBuilder
    private func permissionActions(for permissionKind: PermissionKind) -> some View {
        switch permissionKind {
        case .microphone:
            OnboardingPrimaryButton(title: "Allow") {
                // The native prompt the first time; System Settings after
                // a denial.
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                } else if let microphoneSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(microphoneSettingsURL)
                }
            }
        case .accessibility:
            HStack(spacing: 4) {
                OnboardingTextButton(title: "Find app") {
                    // For dev builds that don't show up in the list on their
                    // own: the user drags the app in from Finder.
                    WindowPositionManager.revealAppInFinder()
                    WindowPositionManager.openAccessibilitySettings()
                }
                OnboardingPrimaryButton(title: "Grant") {
                    _ = WindowPositionManager.requestAccessibilityPermission()
                }
            }
        case .screenRecording:
            if hasAskedForScreenRecording {
                HStack(spacing: 4) {
                    OnboardingTextButton(title: "Settings") {
                        WindowPositionManager.openScreenRecordingSettings()
                        onboardingTour.pointAtScreenRecordingSwitchInSystemSettings()
                    }
                    OnboardingPrimaryButton(title: "Quit and reopen") {
                        onboardingTour.quitAndReopenToApplyScreenRecording()
                    }
                }
            } else {
                OnboardingPrimaryButton(title: "Grant") {
                    _ = WindowPositionManager.requestScreenRecordingPermission()
                    hasAskedForScreenRecording = true
                    onboardingTour.pointAtScreenRecordingSwitchInSystemSettings()
                }
            }
        case .testScreenshot:
            if companionManager.isRequestingScreenContent {
                ClickyPenLoopLoader(loaderDiameter: 16)
            } else {
                OnboardingPrimaryButton(title: "Check") {
                    companionManager.requestScreenContentPermission()
                }
            }
        }
    }
}

// MARK: - Privacy

private struct OnboardingPrivacyStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .privacy) {
                OnboardingPrivacyScene()
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingTitleText(text: "Nosy, but polite")
                OnboardingLeadText(text: "Your screen stays yours. Here's the deal:")
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 0) {
                    privacyPromise(
                        title: "Only when you hold the keys",
                        explanation: "Nothing is captured in the background."
                    )
                    privacyPromise(
                        title: "Only what the question needs",
                        explanation: "\"Who is Virat Kohli?\" sends no screenshot at all."
                    )
                    privacyPromise(
                        title: "Secrets covered first",
                        explanation: "Passwords, codes and card numbers get hidden on your Mac."
                    )
                }
                .padding(.top, 6)

                HStack {
                    Text("Show what Clicky sends")
                        .font(.system(size: 13))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                    Spacer()
                    Menu {
                        ForEach(SentScreenImagesReviewMode.allCases, id: \.rawValue) { reviewMode in
                            Button(reviewMode.displayNameForSettings) {
                                companionManager.setSentScreenImagesReviewMode(reviewMode)
                            }
                        }
                    } label: {
                        Text(companionManager.sentScreenImagesReviewMode.displayNameForSettings)
                            .font(.system(size: 12.5))
                    }
                    .fixedSize()
                    .pointerCursor()
                }
                .padding(.top, 14)
                .help(companionManager.sentScreenImagesReviewMode.explanationForSettings)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 14)

            OnboardingCardFooter {
                ClickyStripHintText(text: "You can change these in the menu bar anytime.")
                Spacer(minLength: 8)
                OnboardingTextButton(title: "Back") {
                    onboardingTour.goBack()
                }
                OnboardingPrimaryButton(title: "Continue") {
                    onboardingTour.continueToNextStep()
                }
            }
        }
    }

    private func privacyPromise(title: String, explanation: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(ClickyPanelStyle.brandBlue)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text(explanation)
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Show Off

private struct OnboardingShowOffStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(stageHeight: 120) {
                OnboardingShowOffScene()
            }

            VStack(alignment: .leading, spacing: 0) {
                OnboardingTitleText(text: "Okay. Can I show off a little?")
                OnboardingLeadText(text: "Give me ten seconds on the screen you're on. Voice, pen, the works.")
                    .padding(.top, 5)

                if !companionManager.isVoiceReadyToSpeak {
                    Text("My voice is still downloading, so this one's a silent movie.")
                        .font(.system(size: 12))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 18)

            OnboardingCardFooter {
                ClickyStripHintText(text: "One screenshot, secrets covered, nothing saved.")
                Spacer(minLength: 8)
                OnboardingTextButton(title: "Skip") {
                    onboardingTour.skipCurrentStep()
                }
                OnboardingPrimaryButton(title: "Show me") {
                    onboardingTour.startShowOff()
                }
            }
        }
    }
}

// MARK: - Practice

private struct OnboardingPracticeStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingStage(
                dotSteps: OnboardingTourStep.practiceStepsWithDots,
                currentStep: onboardingTour.currentStep,
                stageHeight: 92
            ) {
                // The keys themselves are the scene: they sink and turn
                // blue while held, with the mic level beside them.
                HStack(spacing: 8) {
                    OnboardingLargeKeycap(keyText: "⌃ control", isPressed: isListening)
                    OnboardingLargeKeycap(keyText: "⌥ option", isPressed: isListening)
                    if isListening {
                        OnboardingMicrophoneLevelMeter(audioPowerLevel: companionManager.currentAudioPowerLevel)
                            .padding(.leading, 6)
                    } else if onboardingTour.isCurrentPracticeStepDone {
                        OnboardingCheckCircle()
                            .padding(.leading, 6)
                    }
                }
                .padding(.top, 14)
                .animation(.easeOut(duration: 0.15), value: isListening)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(practiceTitle)
                    .font(ClickyFonts.display(size: 19))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                OnboardingLeadText(text: practiceExplanation)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)

            OnboardingCardFooter {
                ClickyStripHintText(text: footerStatusText)
                Spacer(minLength: 8)
                if onboardingTour.currentStep == .practicePageTour {
                    // This one is optional, so it can simply be finished.
                    OnboardingPrimaryButton(title: "Finish") {
                        onboardingTour.skipCurrentStep()
                    }
                } else {
                    OnboardingTextButton(title: "Skip") {
                        onboardingTour.skipCurrentStep()
                    }
                }
            }
        }
    }

    private var isListening: Bool {
        companionManager.voiceState == .listening
    }

    private var practiceTitle: String {
        switch onboardingTour.currentStep {
        case .practiceSayHi:
            return "Say hi. I don't bite."
        case .practiceCircleAndAsk:
            return "Circle something, then ask"
        default:
            return "Want the grand tour?"
        }
    }

    private var practiceExplanation: String {
        switch onboardingTour.currentStep {
        case .practiceSayHi:
            return "Hold both keys, talk, then let go."
        case .practiceCircleAndAsk:
            return "Hold the keys, draw around anything with your mouse, and ask about it. I'll look it up."
        default:
            return "Open any web page, hold the keys and say \"walk me through this page.\""
        }
    }

    private var footerStatusText: String {
        if onboardingTour.isCurrentPracticeStepDone {
            return "Nailed it."
        }
        switch companionManager.voiceState {
        case .listening:
            return "I'm all ears…"
        case .processing:
            return "Thinking really hard…"
        case .responding:
            return "Talking…"
        case .idle:
            return "Whenever you're ready"
        }
    }
}

// MARK: - Card Building Blocks

/// How the stage's scene is playing: when it started, and whether it has
/// finished (then the scene holds its last frame and stops redrawing).
private struct OnboardingScenePlayback {
    var startDate: Date
    var isPaused: Bool

    /// The last frame, shown at once when Reduce Motion is on.
    static let finished = OnboardingScenePlayback(startDate: .distantPast, isPaused: true)
}

private struct OnboardingScenePlaybackKey: EnvironmentKey {
    static let defaultValue = OnboardingScenePlayback.finished
}

private extension EnvironmentValues {
    var onboardingScenePlayback: OnboardingScenePlayback {
        get { self[OnboardingScenePlaybackKey.self] }
        set { self[OnboardingScenePlaybackKey.self] = newValue }
    }
}

/// The pale blue strip at the top of every card: a tiny scene that shows
/// what the step is about, and the step dots in the corner during setup.
/// The scene plays once and holds its last frame (no endless loop); moving
/// the pointer onto the stage plays it again.
private struct OnboardingStage<SceneContent: View>: View {
    var dotSteps: [OnboardingTourStep] = []
    var currentStep: OnboardingTourStep? = nil
    var stageHeight: CGFloat = 112
    @ViewBuilder let scene: () -> SceneContent

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn
    @State private var scenePlayback = OnboardingScenePlayback(startDate: Date(), isPaused: false)

    /// Every scene finishes within this time.
    private let longestSceneLengthInSeconds: Double = 6.5

    var body: some View {
        ZStack(alignment: .top) {
            scene()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.onboardingScenePlayback, isReduceMotionOn ? .finished : scenePlayback)

            if let currentStep, !dotSteps.isEmpty {
                HStack {
                    Spacer()
                    OnboardingStepDots(dotSteps: dotSteps, currentStep: currentStep)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
        }
        .frame(height: stageHeight)
        .frame(maxWidth: .infinity)
        .background(ClickyPanelStyle.paperTint)
        .contentShape(Rectangle())
        .onHover { isHovering in
            if isHovering && scenePlayback.isPaused {
                scenePlayback = OnboardingScenePlayback(startDate: Date(), isPaused: false)
            }
        }
        .task(id: scenePlayback.startDate) {
            try? await Task.sleep(nanoseconds: UInt64(longestSceneLengthInSeconds * 1_000_000_000))
            if !Task.isCancelled {
                scenePlayback.isPaused = true
            }
        }
    }
}

/// Step dots: the current step is a short bar, done steps pale blue.
private struct OnboardingStepDots: View {
    let dotSteps: [OnboardingTourStep]
    let currentStep: OnboardingTourStep

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(dotSteps.enumerated()), id: \.offset) { dotIndex, _ in
                let currentStepIndex = dotSteps.firstIndex(of: currentStep) ?? 0
                Capsule()
                    .fill(dotColor(dotIndex: dotIndex, currentStepIndex: currentStepIndex))
                    .frame(width: dotIndex == currentStepIndex ? 16 : 6, height: 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: currentStep)
    }

    private func dotColor(dotIndex: Int, currentStepIndex: Int) -> Color {
        if dotIndex == currentStepIndex {
            return ClickyPanelStyle.brandBlue
        }
        if dotIndex < currentStepIndex {
            return ClickyPanelStyle.brandBlue.opacity(0.45)
        }
        return Color.black.opacity(0.14)
    }
}

private struct OnboardingTitleText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ClickyFonts.display(size: 22))
            .foregroundColor(ClickyPanelStyle.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Hi, I'm Clicky." with Clicky's own pen stroke drawn once under its
/// name: the one in-text highlight of the app, the same mark Clicky draws
/// on screen when it underlines something for you.
private struct OnboardingWelcomeTitle: View {
    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn
    @State private var underlineProgress: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            Text("Hi, I\u{2019}m ")
            Text("Clicky")
                .overlay(alignment: .bottomLeading) {
                    OnboardingPenUnderlineShape()
                        .trim(from: 0, to: underlineProgress)
                        .stroke(ClickyPanelStyle.brandBlue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .frame(height: 6)
                        .offset(y: 5)
                }
            Text(".")
        }
        .font(ClickyFonts.display(size: 24))
        .foregroundColor(ClickyPanelStyle.primaryText)
        .accessibilityElement(children: .combine)
        .onAppear {
            if isReduceMotionOn {
                underlineProgress = 1
            } else {
                withAnimation(.easeOut(duration: 0.4).delay(0.3)) {
                    underlineProgress = 1
                }
            }
        }
    }
}

/// A quick hand-drawn underline: one stroke that dips a little and lifts
/// at the end, like a pen, not a ruler.
private struct OnboardingPenUnderlineShape: Shape {
    func path(in rect: CGRect) -> Path {
        var penPath = Path()
        penPath.move(to: CGPoint(x: rect.minX + 1, y: rect.midY + 1))
        penPath.addCurve(
            to: CGPoint(x: rect.maxX - 1, y: rect.minY + 1),
            control1: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.maxY),
            control2: CGPoint(x: rect.minX + rect.width * 0.7, y: rect.midY + 1)
        )
        return penPath
    }
}

private struct OnboardingLeadText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13.5))
            .foregroundColor(ClickyPanelStyle.secondaryText)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The bottom bar of the card: a hint or status on the left, buttons on
/// the right, like the panel's action bar. Its fill sets it apart; no rule.
private struct OnboardingCardFooter<FooterContent: View>: View {
    @ViewBuilder let content: () -> FooterContent

    var body: some View {
        HStack(spacing: 8) {
            content()
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ClickyPanelStyle.actionBarFill)
    }
}

/// The card's one filled button (Get started, Continue, Show me…).
private struct OnboardingPrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 7))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .pointerCursor(isEnabled: isEnabled)
    }
}

/// A full-width filled button for the one big choice of a step.
private struct OnboardingWideButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 9))
        .pointerCursor()
    }
}

/// A text-only button (Back, Skip, Cancel): grey, or Clicky blue for a
/// link-like choice. A soft fill shows it is clickable on hover.
private struct OnboardingTextButton: View {
    let title: String
    var isBlue: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: isBlue ? 12.5 : 13, weight: .medium))
                .foregroundColor(isBlue ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.secondaryText)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
    }
}

/// A granted step: a white check on a blue circle.
private struct OnboardingCheckCircle: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(ClickyPanelStyle.brandBlue)
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(.white)
        }
        .frame(width: 20, height: 20)
    }
}

/// A step still to do: its number in an outlined circle, blue when it is
/// the one to do now.
private struct OnboardingNumberCircle: View {
    let number: Int
    let isCurrent: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(isCurrent ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.tertiaryText)
            .frame(width: 20, height: 20)
            .overlay(
                Circle()
                    .strokeBorder(isCurrent ? ClickyPanelStyle.brandBlue : Color.black.opacity(0.2), lineWidth: 1.5)
            )
    }
}

/// A big keycap for the practice steps. Turns blue and sinks a little while
/// the user holds the shortcut, so they can see it working.
private struct OnboardingLargeKeycap: View {
    let keyText: String
    let isPressed: Bool

    var body: some View {
        Text(keyText)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(isPressed ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPressed ? ClickyPanelStyle.brandBlue.opacity(0.1) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isPressed ? ClickyPanelStyle.brandBlue : Color.black.opacity(0.14), lineWidth: isPressed ? 1.5 : 1)
            )
            .shadow(color: Color.black.opacity(isPressed ? 0 : 0.08), radius: 0, x: 0, y: 1)
            .offset(y: isPressed ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: isPressed)
    }
}

/// Little bars that follow the microphone level while the user talks.
private struct OnboardingMicrophoneLevelMeter: View {
    let audioPowerLevel: CGFloat

    /// Each bar's share of the level, so the bars look like a waveform.
    private let barHeightFactors: [CGFloat] = [0.35, 0.6, 0.9, 0.7, 1.0, 0.55, 0.8, 0.45]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(barHeightFactors.enumerated()), id: \.offset) { _, barHeightFactor in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(ClickyPanelStyle.brandBlue)
                    .frame(width: 4, height: max(5, 26 * barHeightFactor * min(1, audioPowerLevel * 2.5)))
            }
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.08), value: audioPowerLevel)
    }
}

/// The voice model (about 171 MB) downloads on first launch while the user
/// is busy with setup. Shows that it is happening, then that it is ready.
private struct OnboardingVoiceDownloadStatus: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        HStack(spacing: 7) {
            if companionManager.isVoiceReadyToSpeak {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(ClickyPanelStyle.brandBlue)
                ClickyStripHintText(text: "Clicky's voice is ready")
            } else if case .downloading(let fractionCompleted) = companionManager.voicePreparationState {
                ProgressView()
                    .controlSize(.mini)
                ClickyStripHintText(text: "Downloading Clicky's voice · \(Int((fractionCompleted * 100).rounded(.down)))%")
            } else if companionManager.voicePreparationState == .failed {
                ClickyStripHintText(text: "Clicky's voice didn't download")
            } else {
                ProgressView()
                    .controlSize(.mini)
                ClickyStripHintText(text: "Getting Clicky's voice ready")
            }
        }
    }
}

// MARK: - Stage Scenes

/// Shared timing for the stage scenes: each one plays once over a few
/// seconds and its parts come in at fixed moments, then it holds.
private enum OnboardingSceneTiming {
    /// How far through the scene `date` is, from 0 to 1 (1 once it ended).
    static func playProgress(at date: Date, playback: OnboardingScenePlayback, sceneLengthInSeconds: Double) -> Double {
        min(1, max(0, date.timeIntervalSince(playback.startDate) / sceneLengthInSeconds))
    }

    /// Only for "still working" indicators (the voice download), which keep
    /// moving while the work goes on, like a spinner, and stop when it ends
    /// or fails: how far into the current cycle `date` is, from 0 to 1.
    static func loopProgress(at date: Date, loopLengthInSeconds: Double) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: loopLengthInSeconds) / loopLengthInSeconds
    }

    /// 0 before `startProgress`, 1 after `endProgress`, eased in between.
    static func stretch(_ sceneProgress: Double, from startProgress: Double, to endProgress: Double) -> CGFloat {
        let linearProgress = CGFloat(min(1, max(0, (sceneProgress - startProgress) / (endProgress - startProgress))))
        return linearProgress * linearProgress * (3 - 2 * linearProgress)
    }
}

/// A small copy of Clicky's blue cursor for the scenes.
private struct OnboardingStageCursor: View {
    var body: some View {
        Triangle()
            .fill(ClickyPanelStyle.brandBlue)
            .overlay(Triangle().stroke(Color.white, lineWidth: 1.5))
            .frame(width: 15, height: 15)
            .rotationEffect(.degrees(-35))
            .shadow(color: Color.black.opacity(0.25), radius: 1.5, x: 0, y: 1)
    }
}

/// Clicky's speech pill, same look as the labels it draws on screen:
/// solid blue with white rounded text.
private struct OnboardingStagePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ClickyFonts.spoken(size: 13))
            .foregroundColor(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(ClickyPanelStyle.brandBlue))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
    }
}

/// Welcome: the cursor handwrites "hi", then whispers.
private struct OnboardingWelcomeScene: View {
    private static let sceneLengthInSeconds: Double = 5.5
    @Environment(\.onboardingScenePlayback) private var scenePlayback

    /// "hi" in three pen strokes (the h, the i's stem, its dot), in the
    /// scene's 300 × 84 point space.
    private static let handwrittenHiPath: Path = {
        func letterPoint(_ letterX: CGFloat, _ letterY: CGFloat) -> CGPoint {
            CGPoint(x: 72 + letterX, y: 8 + letterY)
        }
        var handwrittenPath = Path()
        handwrittenPath.move(to: letterPoint(0, 0))
        handwrittenPath.addLine(to: letterPoint(0, 66))
        handwrittenPath.move(to: letterPoint(0, 46))
        handwrittenPath.addCurve(to: letterPoint(33, 42), control1: letterPoint(6, 26), control2: letterPoint(31, 24))
        handwrittenPath.addLine(to: letterPoint(33, 66))
        handwrittenPath.move(to: letterPoint(54, 34))
        handwrittenPath.addLine(to: letterPoint(54, 66))
        handwrittenPath.move(to: letterPoint(53, 15))
        handwrittenPath.addLine(to: letterPoint(55, 19))
        return handwrittenPath
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: scenePlayback.isPaused)) { timeline in
            let sceneProgress = OnboardingSceneTiming.playProgress(at: timeline.date, playback: scenePlayback, sceneLengthInSeconds: Self.sceneLengthInSeconds)
            let penProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.05, to: 0.45)
            let pillProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.5, to: 0.58)
            let drawnPartOfHi = Self.handwrittenHiPath.trimmedPath(from: 0, to: max(0.001, penProgress))
            let penTip = drawnPartOfHi.currentPoint ?? CGPoint(x: 72, y: 8)

            ZStack(alignment: .topLeading) {
                drawnPartOfHi
                    .stroke(ClickyPanelStyle.brandBlue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                OnboardingStageCursor()
                    .position(x: penTip.x + 8, y: penTip.y + 9)
                OnboardingStagePill(text: "psst. over here.")
                    .opacity(pillProgress)
                    .offset(x: 150, y: 30)
            }
            .frame(width: 300, height: 84, alignment: .topLeading)
        }
        .padding(.top, 24)
        .allowsHitTesting(false)
    }
}

/// Voice download: the cursor clears its throat. Sound waves ripple out
/// from it one after another, and it tries a "testing, testing…". When the
/// download failed, the waves stop and it shrugs instead.
private struct OnboardingVoiceDownloadScene: View {
    let hasFailed: Bool

    private static let loopLengthInSeconds: Double = 2.4
    private static let soundWaveCount = 3

    var body: some View {
        // Moves only while the download is going; still after a failure.
        TimelineView(.animation(minimumInterval: nil, paused: hasFailed)) { timeline in
            let loopProgress = OnboardingSceneTiming.loopProgress(at: timeline.date, loopLengthInSeconds: Self.loopLengthInSeconds)

            HStack(spacing: 14) {
                ZStack(alignment: .leading) {
                    OnboardingStageCursor()
                        .frame(width: 20, height: 20)
                    ForEach(0..<Self.soundWaveCount, id: \.self) { soundWaveIndex in
                        OnboardingSoundWaveArc()
                            .stroke(
                                ClickyPanelStyle.brandBlue.opacity(soundWaveOpacity(soundWaveIndex: soundWaveIndex, loopProgress: loopProgress)),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round)
                            )
                            .frame(width: 12 + CGFloat(soundWaveIndex) * 11, height: 16 + CGFloat(soundWaveIndex) * 13)
                            .offset(x: 22)
                    }
                }
                .frame(width: 70, height: 50, alignment: .leading)

                OnboardingStagePill(text: hasFailed ? "uh. no signal?" : "testing, testing…")
            }
            .padding(.top, 22)
        }
        .allowsHitTesting(false)
    }

    /// Each wave lights up a little after the one before it, then they all
    /// fade together before the loop starts again. Pale and still after a
    /// failed download.
    private func soundWaveOpacity(soundWaveIndex: Int, loopProgress: Double) -> Double {
        if hasFailed {
            return 0.12
        }
        let waveStartProgress = Double(soundWaveIndex) * 0.18
        let waveLitAmount = Double(OnboardingSceneTiming.stretch(loopProgress, from: waveStartProgress, to: waveStartProgress + 0.25))
        let allWavesFadedAmount = Double(OnboardingSceneTiming.stretch(loopProgress, from: 0.75, to: 0.95))
        return 0.15 + 0.85 * waveLitAmount * (1 - allWavesFadedAmount)
    }
}

/// The right half of a circle: one ripple of sound.
private struct OnboardingSoundWaveArc: Shape {
    func path(in rect: CGRect) -> Path {
        var soundWavePath = Path()
        soundWavePath.addArc(
            center: CGPoint(x: rect.minX, y: rect.midY),
            radius: rect.height / 2,
            startAngle: .degrees(-50),
            endAngle: .degrees(50),
            clockwise: false
        )
        return soundWavePath
    }
}

/// Answers: a question, and Clicky typing a (slightly smug) answer.
private struct OnboardingAnswersScene: View {
    private static let sceneLengthInSeconds: Double = 6
    @Environment(\.onboardingScenePlayback) private var scenePlayback
    private static let questionText = "why is my code all red?"
    private static let answerText = "a missing bracket on line 42. classic."

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: scenePlayback.isPaused)) { timeline in
            let sceneProgress = OnboardingSceneTiming.playProgress(at: timeline.date, playback: scenePlayback, sceneLengthInSeconds: Self.sceneLengthInSeconds)
            let questionProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.04, to: 0.12)
            let typingProgress = min(1, max(0, (sceneProgress - 0.22) / 0.38))
            let typedCharacterCount = Int((Double(Self.answerText.count) * typingProgress).rounded(.up))

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Spacer()
                    Text(Self.questionText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.white))
                        .overlay(Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                        .opacity(questionProgress)
                        .offset(y: 6 * (1 - questionProgress))
                }
                HStack(spacing: 6) {
                    OnboardingStageCursor()
                    OnboardingStagePill(text: String(Self.answerText.prefix(typedCharacterCount)))
                        .opacity(typedCharacterCount > 0 ? 1 : 0)
                    Spacer()
                }
            }
            .frame(width: 330)
        }
        .padding(.top, 22)
        .allowsHitTesting(false)
    }
}

/// Permissions: three switches (hear, point, see) that follow the real
/// permissions, with the cursor tapping on the next one to flip.
private struct OnboardingPermissionsScene: View {
    let canHear: Bool
    let canPoint: Bool
    let canSee: Bool

    var body: some View {
        let switchStates = [("hear", canHear), ("point", canPoint), ("see", canSee)]
        let nextSwitchIndex = switchStates.firstIndex { !$0.1 }

        // The cursor waits beside the next switch to flip (no endless
        // bobbing) and moves over once that permission is granted.
        HStack(spacing: 30) {
            ForEach(Array(switchStates.enumerated()), id: \.offset) { switchIndex, switchState in
                VStack(spacing: 6) {
                    OnboardingMiniSwitch(isOn: switchState.1)
                        .overlay(alignment: .bottomTrailing) {
                            if switchIndex == nextSwitchIndex {
                                OnboardingStageCursor()
                                    .offset(x: 10, y: 11)
                                    .transition(.opacity)
                            }
                        }
                    Text(switchState.0)
                        .font(ClickyFonts.spoken(size: 12))
                        .foregroundColor(switchState.1 ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.secondaryText)
                }
            }
            if nextSwitchIndex == nil {
                OnboardingStagePill(text: "all ears. and eyes.")
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: nextSwitchIndex)
        .padding(.top, 22)
        .allowsHitTesting(false)
    }
}

/// A small on/off switch drawn for the scene (not a control).
private struct OnboardingMiniSwitch: View {
    let isOn: Bool

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? ClickyPanelStyle.brandBlue : Color.black.opacity(0.16))
            Circle()
                .fill(Color.white)
                .shadow(color: Color.black.opacity(0.18), radius: 1, x: 0, y: 0.5)
                .padding(2)
        }
        .frame(width: 36, height: 21)
        .animation(.easeOut(duration: 0.2), value: isOn)
    }
}

/// Privacy: a little login form whose password gets covered before
/// anything is sent. (hunter2, as tradition demands.)
private struct OnboardingPrivacyScene: View {
    private static let sceneLengthInSeconds: Double = 5
    @Environment(\.onboardingScenePlayback) private var scenePlayback

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: scenePlayback.isPaused)) { timeline in
            let sceneProgress = OnboardingSceneTiming.playProgress(at: timeline.date, playback: scenePlayback, sceneLengthInSeconds: Self.sceneLengthInSeconds)
            let coverProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.2, to: 0.45)
            let pillProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.5, to: 0.58)
            let coverWidth: CGFloat = 62

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 1)
                    .frame(width: 210, height: 54)
                    .offset(x: 20, y: 2)

                Text("username")
                    .offset(x: 36, y: 10)
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                Text("clicky_fan")
                    .offset(x: 116, y: 10)
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text("password")
                    .offset(x: 36, y: 31)
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                Text("hunter2")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .offset(x: 116, y: 31)
                    .foregroundColor(ClickyPanelStyle.primaryText)

                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(white: 0.13))
                    .frame(width: max(1, coverWidth * coverProgress), height: 17)
                    .offset(x: 113, y: 30)
                    .opacity(coverProgress > 0 ? 1 : 0)

                OnboardingStageCursor()
                    .offset(x: 108 + coverWidth * coverProgress, y: 38)

                OnboardingStagePill(text: "covered before sending")
                    .opacity(pillProgress)
                    .offset(x: 196, y: 40)
            }
            .font(.system(size: 12, weight: .medium))
            .frame(width: 340, height: 70, alignment: .topLeading)
        }
        .padding(.top, 24)
        .allowsHitTesting(false)
    }
}

/// Show off: a tiny screen where the cursor circles a line, highlights
/// another and takes a bow.
private struct OnboardingShowOffScene: View {
    private static let sceneLengthInSeconds: Double = 5
    @Environment(\.onboardingScenePlayback) private var scenePlayback

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: scenePlayback.isPaused)) { timeline in
            let sceneProgress = OnboardingSceneTiming.playProgress(at: timeline.date, playback: scenePlayback, sceneLengthInSeconds: Self.sceneLengthInSeconds)
            let ringProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.06, to: 0.4)
            let highlightProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.46, to: 0.62)
            let pillProgress = OnboardingSceneTiming.stretch(sceneProgress, from: 0.68, to: 0.76)

            let ringRect = CGRect(x: 52, y: 22, width: 150, height: 26)
            let drawnPartOfRing = Path(ellipseIn: ringRect).trimmedPath(from: 0, to: max(0.001, ringProgress))
            let highlightWidth: CGFloat = 96 * highlightProgress
            // The cursor rides the ring's pen, then slides along the highlight.
            let cursorPoint: CGPoint = highlightProgress > 0
                ? CGPoint(x: 64 + highlightWidth, y: 58)
                : (drawnPartOfRing.currentPoint ?? CGPoint(x: ringRect.maxX, y: ringRect.midY))

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 1)
                    .frame(width: 200, height: 66)
                    .offset(x: 28, y: 4)
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.1)).frame(width: 110, height: 7).offset(x: 64, y: 31)
                RoundedRectangle(cornerRadius: 3).fill(ClickyPanelStyle.brandBlue.opacity(0.3)).frame(width: max(1, highlightWidth), height: 12).offset(x: 62, y: 51)
                    .opacity(highlightProgress > 0 ? 1 : 0)
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.1)).frame(width: 92, height: 7).offset(x: 64, y: 54)

                drawnPartOfRing
                    .stroke(ClickyPanelStyle.brandBlue, style: StrokeStyle(lineWidth: 3, lineCap: .round))

                OnboardingStageCursor()
                    .position(x: cursorPoint.x + 8, y: cursorPoint.y + 9)

                OnboardingStagePill(text: "ta-da.")
                    .opacity(pillProgress)
                    .offset(x: 238, y: 18)
            }
            .frame(width: 300, height: 76, alignment: .topLeading)
        }
        .padding(.top, 26)
        .allowsHitTesting(false)
    }
}
