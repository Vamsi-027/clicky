//
//  OnboardingTourCardView.swift
//  leanring-buddy
//
//  The card of the first-run tour (see OnboardingTour.swift). Same light
//  style as the menu bar panel: translucent white, Clicky blue as the only
//  color, keycaps for the shortcut, one filled button per step. Plain words,
//  no icon tiles or badges.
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
        case .welcome:
            return 460
        case .permissions:
            return 520
        case .practiceSayHi, .practiceCircleAndAsk, .practicePageTour:
            return 420
        default:
            return 500
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch onboardingTour.currentStep {
        case .welcome:
            OnboardingWelcomeStepView(onboardingTour: onboardingTour)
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
            VStack(alignment: .leading, spacing: 0) {
                ClickyBrandMark(voiceState: .idle)
                    .scaleEffect(2.2, anchor: .topLeading)
                    .frame(width: 40, height: 40, alignment: .topLeading)
                    .padding(.bottom, 14)

                Text("Meet Clicky")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(ClickyPanelStyle.primaryText)

                OnboardingLeadText(text: "Clicky sees your screen when you ask, and talks you through it.")
                    .padding(.top, 6)

                HStack(spacing: 6) {
                    Text("Hold")
                    ShortcutKeycap(keyText: "⌃ control")
                    ShortcutKeycap(keyText: "⌥ option")
                    Text("and just ask.")
                }
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .padding(.top, 18)
            }
            .padding(.horizontal, 32)
            .padding(.top, 34)
            .padding(.bottom, 26)

            OnboardingCardFooter {
                ClickyStripHintText(text: "Free and open source. Your voice stays on your Mac.")
                Spacer(minLength: 8)
                OnboardingPrimaryButton(title: "Get started") {
                    onboardingTour.continueToNextStep()
                }
            }
        }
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
            VStack(alignment: .leading, spacing: 0) {
                OnboardingCardHeader(label: "Setup", dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .answers)

                OnboardingTitleText(text: "Where should answers come from?")
                    .padding(.top, 16)
                OnboardingLeadText(text: "Use the ChatGPT plan you already pay for. No Clicky account, no extra bill.")
                    .padding(.top, 6)

                Group {
                    if companionManager.isSelectedChatProviderReady {
                        readyRow
                    } else if chatGPTSignInManager.isSigningIn {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Finish signing in in your browser…")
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
                                .foregroundColor(ClickyPanelStyle.warningText)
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
                .padding(.top, 20)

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
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 22)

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
                OnboardingTextButton(title: "Use an OpenAI, Claude or Gemini API key instead", isBlue: true) {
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
            VStack(alignment: .leading, spacing: 0) {
                OnboardingCardHeader(label: "Setup", dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .permissions)

                OnboardingTitleText(text: "Let Clicky hear and see")
                    .padding(.top, 16)
                OnboardingLeadText(text: "Clicky only looks and listens while you hold the keys.")
                    .padding(.top, 6)

                VStack(spacing: 2) {
                    ForEach(PermissionKind.allCases, id: \.rawValue) { permissionKind in
                        permissionRow(for: permissionKind)
                    }
                }
                .padding(.top, 14)
                .padding(.horizontal, -10)
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 16)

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
            return "So Clicky can hear your question."
        case .accessibility:
            return "So the cursor lands on the exact button you need."
        case .screenRecording:
            if hasAskedForScreenRecording && !isGranted(.screenRecording) {
                return "Turned it on? macOS needs Clicky to reopen.\nIt picks up right here."
            }
            return "So Clicky can see your screen when you ask."
        case .testScreenshot:
            if companionManager.isRequestingScreenContent {
                return "Checking that Clicky can see your screen…"
            }
            return "One quick check that Clicky can see your screen."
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
        .padding(.vertical, 10)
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
                ProgressView()
                    .controlSize(.small)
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
            VStack(alignment: .leading, spacing: 0) {
                OnboardingCardHeader(label: "Setup", dotSteps: OnboardingTourStep.setupStepsWithDots, currentStep: .privacy)

                OnboardingTitleText(text: "Your screen stays yours")
                    .padding(.top, 16)

                VStack(alignment: .leading, spacing: 0) {
                    privacyPromise(
                        title: "Only when you hold the keys",
                        explanation: "Nothing is captured in the background."
                    )
                    OnboardingHairline()
                    privacyPromise(
                        title: "Only what the question needs",
                        explanation: "\"Who is Virat Kohli?\" sends no screenshot at all."
                    )
                    OnboardingHairline()
                    privacyPromise(
                        title: "Secrets covered first",
                        explanation: "Passwords, codes and card numbers are hidden on your Mac."
                    )
                }
                .padding(.top, 10)

                OnboardingHairline()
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
                .padding(.top, 12)
                .help(companionManager.sentScreenImagesReviewMode.explanationForSettings)
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 20)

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
        .padding(.vertical, 10)
    }
}

// MARK: - Show Off

private struct OnboardingShowOffStepView: View {
    @ObservedObject var onboardingTour: OnboardingTourController
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    ClickyBrandMark(voiceState: .idle)
                    Text("All set")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                }

                OnboardingTitleText(text: "Watch what I can do")
                    .padding(.top, 16)
                OnboardingLeadText(text: "I'll look at the screen you're on and show you around, with my voice and a pen.")
                    .padding(.top, 6)

                if !companionManager.isVoiceReadyToSpeak {
                    Text("My voice is still downloading, so I may take a moment to start.")
                        .font(.system(size: 12))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 22)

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
            VStack(alignment: .leading, spacing: 0) {
                OnboardingCardHeader(
                    label: "Try it",
                    dotSteps: OnboardingTourStep.practiceStepsWithDots,
                    currentStep: onboardingTour.currentStep
                )

                Text(practiceTitle)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .padding(.top, 14)
                OnboardingLeadText(text: practiceExplanation)
                    .padding(.top, 6)

                HStack(spacing: 8) {
                    OnboardingLargeKeycap(keyText: "⌃ control", isPressed: isListening)
                    OnboardingLargeKeycap(keyText: "⌥ option", isPressed: isListening)
                    Spacer()
                    if isListening {
                        OnboardingMicrophoneLevelMeter(audioPowerLevel: companionManager.currentAudioPowerLevel)
                    }
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 20)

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
            return "Hold the keys and say hi"
        case .practiceCircleAndAsk:
            return "Circle anything, then ask"
        default:
            return "Get a tour of a whole page"
        }
    }

    private var practiceExplanation: String {
        switch onboardingTour.currentStep {
        case .practiceSayHi:
            return "Keep holding while you talk, then let go."
        case .practiceCircleAndAsk:
            return "Hold the keys, move the mouse around something on your screen, and ask about it."
        default:
            return "Open any web page, hold the keys and say \"walk me through this page.\""
        }
    }

    private var footerStatusText: String {
        if onboardingTour.isCurrentPracticeStepDone {
            return "Nice, that's it."
        }
        switch companionManager.voiceState {
        case .listening:
            return "Listening…"
        case .processing:
            return "Thinking…"
        case .responding:
            return "Talking…"
        case .idle:
            return "Try it now"
        }
    }
}

// MARK: - Card Building Blocks

/// "Setup" or "Try it" with the brand mark on the left and step dots on
/// the right (the current step is a short bar).
private struct OnboardingCardHeader: View {
    let label: String
    let dotSteps: [OnboardingTourStep]
    let currentStep: OnboardingTourStep

    var body: some View {
        HStack(spacing: 7) {
            ClickyBrandMark(voiceState: .idle)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(ClickyPanelStyle.tertiaryText)
            Spacer()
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
            .font(.system(size: 20, weight: .semibold))
            .foregroundColor(ClickyPanelStyle.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OnboardingLeadText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundColor(ClickyPanelStyle.secondaryText)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OnboardingHairline: View {
    var body: some View {
        Rectangle()
            .fill(ClickyPanelStyle.separator)
            .frame(height: 1)
    }
}

/// The bottom bar of the card: a hint or status on the left, buttons on
/// the right, like the panel's action bar.
private struct OnboardingCardFooter<FooterContent: View>: View {
    @ViewBuilder let content: () -> FooterContent

    var body: some View {
        VStack(spacing: 0) {
            OnboardingHairline()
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

/// The voice model (about 330 MB) downloads on first launch while the user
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
            } else {
                ProgressView()
                    .controlSize(.mini)
                ClickyStripHintText(text: "Getting Clicky's voice ready")
            }
        }
    }
}
