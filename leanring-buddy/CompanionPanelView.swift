//
//  CompanionPanelView.swift
//  leanring-buddy
//
//  The SwiftUI content hosted inside the menu bar panel. Shows the companion
//  voice status, the push-to-talk shortcut, and quick settings.
//
//  Look: a light, translucent panel in the spirit of Raycast and Arc. Rows
//  are an inset list of plain words with a rounded hover highlight (no icon
//  on every row), native switches and pop-up menus, keycaps for the
//  shortcut, group titles in Clicky's hand, and a text-only action bar. Clicky blue is the only color: it marks
//  the brand cursor, switches that are on, links and the one primary button.
//  The panel is always drawn in the light appearance (set on the window in
//  MenuBarPanelManager) so it stays white and blue in dark mode too.
//

import AVFoundation
import SwiftUI

/// Colors, sizes and fonts for Clicky's light surfaces: the menu bar panel
/// and the strip of sent images with its editor. The rest of the app keeps
/// the dark `DS` tokens.
enum ClickyPanelStyle {
    static let panelWidth: CGFloat = 360
    static let panelCornerRadius: CGFloat = 14
    static let rowCornerRadius: CGFloat = 8
    static let rowMinimumHeight: CGFloat = 32
    /// The list is inset from the panel edge so the rounded hover highlight
    /// has room around it, like Raycast's result list.
    static let listInset: CGFloat = 6
    static let rowHorizontalPadding: CGFloat = 10

    /// Clicky's cursor blue (#3380FF), used for the cursor mark, switches
    /// and drawn marks: 3.7:1 on white, enough for a UI part.
    static let brandBlue = DS.Colors.overlayCursorBlue
    /// The site's accent (#076BE3) for blue text and the one filled button
    /// per screen: white on it is 4.97:1, it on white is 4.97:1.
    static let brandBlueForText = Color(hex: "#076BE3")
    /// Pressed filled button, the site's deep accent (white on it 8.16:1).
    static let brandBlueForTextPressed = Color(hex: "#0244BE")

    /// Cool navy inks from the download site instead of system greys, so
    /// every text color passes WCAG AA on the white panel (ratios on white):
    /// ink 16.96:1, ink-2 9.99:1, muted 6.00:1.
    static let primaryText = Color(hex: "#0E1C36")
    static let secondaryText = Color(hex: "#33435D")
    static let tertiaryText = Color(hex: "#56647A")
    /// Errors only (5.6:1 on white), always with words that say how to fix.
    static let errorText = Color(hex: "#C62828")

    /// A white wash over the translucent material, so the panel reads as
    /// white rather than tinted by whatever is behind it.
    static let panelWhiteWash = Color.white.opacity(0.8)
    /// Pale blue paper from the site (#EBF5FF), behind the intro's scenes.
    static let paperTint = Color(hex: "#EBF5FF")
    static let panelEdge = Color(hex: "#0E1C36").opacity(0.12)
    static let separator = Color(hex: "#0E1C36").opacity(0.08)
    static let rowHoverFill = Color(hex: "#0E1C36").opacity(0.05)
    static let rowPressedFill = Color(hex: "#0E1C36").opacity(0.09)
    /// The bottom bar is set apart by this fill alone, no rule above it.
    static let actionBarFill = Color(hex: "#0E1C36").opacity(0.04)
    static let keycapFill = Color(hex: "#0E1C36").opacity(0.06)
    static let fieldFill = Color.white
    /// Field and quiet button edges: 3:1 against white is not required for
    /// a field that also has a label, but this one is 3.1:1 anyway.
    static let fieldEdge = Color(hex: "#8592A6")

    static let rowTitleFont = Font.system(size: 13)
    static let rowSubtitleFont = Font.system(size: 11)
    /// Group titles ("Answers", "Privacy") in Clicky's hand, sentence case,
    /// so the groups read as Clicky's without icons or caps labels.
    static let sectionTitleFont = ClickyFonts.display(size: 13)
}

struct CompanionPanelView: View {
    @ObservedObject var companionManager: CompanionManager
    /// Text in the API key field. Cleared once the key is saved so the key
    /// is never left sitting in the panel.
    @State private var pastedAPIKeyInput: String = ""
    @State private var isNeverSendListExpanded: Bool = false
    @State private var neverSendEntryInput: String = ""

    private var isReadyToUse: Bool {
        companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted
    }

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn

    private var isShowingSettings: Bool {
        companionManager.menuBarPanelPage == .settings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isReadyToUse {
                // First run or a missing permission: setup comes before
                // anything else, as before.
                panelHeader
                panelSeparator
                setupSection
                actionBar
            } else if isShowingSettings {
                settingsPage
                    .transition(pageTransition(comingFromTrailingEdge: true))
            } else {
                chatPage
                    .transition(pageTransition(comingFromTrailingEdge: false))
            }
        }
        .frame(width: ClickyPanelStyle.panelWidth)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: ClickyPanelStyle.panelCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClickyPanelStyle.panelCornerRadius, style: .continuous)
                .strokeBorder(ClickyPanelStyle.panelEdge, lineWidth: 0.5)
        )
        .environment(\.colorScheme, .light)
        .tint(ClickyPanelStyle.brandBlue)
    }

    /// Settings slide in from the right and the chat slides back from the
    /// left, like a drill-in list. A plain fade with Reduce Motion.
    private func pageTransition(comingFromTrailingEdge: Bool) -> AnyTransition {
        if isReduceMotionOn {
            return .opacity
        }
        return .move(edge: comingFromTrailingEdge ? .trailing : .leading)
            .combined(with: .opacity)
    }

    private func showPanelPage(_ panelPage: MenuBarPanelPage) {
        withAnimation(.easeOut(duration: 0.22)) {
            companionManager.menuBarPanelPage = panelPage
        }
    }

    // MARK: - Chat page

    /// What clicking the menu bar icon opens: past questions and answers,
    /// the typing box, and a labeled Settings button in the header so
    /// settings are never hidden behind a right-click or an icon.
    private var chatPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            chatSection
        }
    }

    // MARK: - Settings page

    /// Every setting in one grouped list, most used first, Skills last,
    /// with Feedback and Quit at the bottom. "Chat" (or Escape) goes back.
    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            settingsHeader

            answersSection

            panelSeparator

            voiceSection

            panelSeparator

            privacySection

            panelSeparator

            generalSection

            panelSeparator

            tasksSection

            panelSeparator

            actionBar
        }
    }

    private var settingsHeader: some View {
        ZStack {
            Text("Settings")
                .font(ClickyFonts.display(size: 16))
                .foregroundColor(ClickyPanelStyle.primaryText)

            HStack(spacing: 0) {
                PanelHeaderTextButton(
                    title: "Chat",
                    systemImageName: "chevron.left",
                    helpText: "Back to the chat (Esc)"
                ) {
                    showPanelPage(.chat)
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                PanelIconButton(systemImageName: "xmark", helpText: "Close") {
                    NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - Header

    /// The mascot, the name and what Clicky is doing, then (once set up) a
    /// labeled Settings button and close.
    private var panelHeader: some View {
        HStack(spacing: 8) {
            ClickyBrandMark(voiceState: companionManager.voiceState)

            Text("Clicky")
                .font(ClickyFonts.display(size: 17))
                .foregroundColor(ClickyPanelStyle.primaryText)

            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isVoiceActive ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.tertiaryText)
                .animation(.easeOut(duration: 0.15), value: statusText)

            Spacer()

            if isReadyToUse {
                PanelHeaderTextButton(
                    title: "Settings",
                    systemImageName: "gearshape",
                    helpText: "Answers, voice, privacy, skills (\u{2318},)"
                ) {
                    showPanelPage(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            PanelIconButton(systemImageName: "xmark", helpText: "Close") {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var isVoiceActive: Bool {
        guard isReadyToUse && companionManager.isOverlayVisible else { return false }
        return companionManager.voiceState != .idle
    }

    // MARK: - Answers (chat provider)

    /// Where answers come from: the ChatGPT plan sign-in, a pasted API key,
    /// or the Clicky Worker, plus the model picker for that provider.
    private var answersSection: some View {
        PanelSection(title: "Answers") {
            chatProviderPickerRow

            switch companionManager.selectedChatProviderKind {
            case .chatGPTSignIn:
                chatGPTSignInContent
            case .openAIAPIKey, .anthropicAPIKey, .geminiAPIKey:
                pastedAPIKeyContent(for: companionManager.selectedChatProviderKind)
            case .clickyWorker:
                EmptyView()
            }

            if !companionManager.availableChatModelOptions.isEmpty {
                modelPickerRow
            }
        }
    }

    private var chatProviderPickerRow: some View {
        PanelRow(title: "Answers from") {
            Menu {
                ForEach(BuddyChatProviderKind.choicesShownInAnswersFromMenu) { providerKind in
                    Button(action: {
                        pastedAPIKeyInput = ""
                        companionManager.setSelectedChatProviderKind(providerKind)
                    }) {
                        if providerKind == companionManager.selectedChatProviderKind {
                            Label(providerKind.displayName, systemImage: "checkmark")
                        } else {
                            Text(providerKind.displayName)
                        }
                    }
                }
            } label: {
                PanelMenuLabel(text: companionManager.selectedChatProviderKind.displayName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
    }

    // MARK: - Sign in with ChatGPT

    @ViewBuilder
    private var chatGPTSignInContent: some View {
        let chatGPTSignInManager = companionManager.chatGPTSignInManager

        if chatGPTSignInManager.isSigningIn {
            PanelRow(
                title: "Finish signing in in your browser…"
            ) {
                HStack(spacing: 8) {
                    ClickyPenLoopLoader(loaderDiameter: 16)
                    PanelLinkButton(title: "Cancel") {
                        chatGPTSignInManager.cancelSignIn()
                    }
                }
            }
        } else if chatGPTSignInManager.isSignedIn {
            PanelRow(
                title: chatGPTSignInManager.signedInAccountEmail ?? "Signed in",
                subtitle: chatGPTSignInManager.isPlanUsageEnabled ? "Using your ChatGPT plan" : nil
            ) {
                HStack(spacing: 2) {
                    if chatGPTSignInManager.isPlanUsageEnabled {
                        PanelLinkButton(title: "Usage") {
                            NSWorkspace.shared.open(ChatGPTSignInManager.manageUsagePageURL)
                        }
                    }
                    PanelLinkButton(title: "Sign out", isQuiet: true) {
                        chatGPTSignInManager.signOut()
                    }
                }
            }

            if !chatGPTSignInManager.isPlanUsageEnabled {
                PanelNote(text: "ChatGPT plan usage isn't allowed for Clicky yet.", color: ClickyPanelStyle.primaryText)
                PanelPrimaryButton(title: "Allow plan usage") {
                    chatGPTSignInManager.startSignIn(forceConsentScreen: true)
                }
            }
        } else {
            PanelNote(text: "Use your ChatGPT Plus or Pro plan. No API key needed.")
            PanelPrimaryButton(title: "Continue with ChatGPT") {
                chatGPTSignInManager.startSignIn()
            }
        }

        if let lastSignInErrorMessage = chatGPTSignInManager.lastSignInErrorMessage {
            PanelNote(text: lastSignInErrorMessage, color: ClickyPanelStyle.errorText)
        }
    }

    // MARK: - Pasted API Key

    @ViewBuilder
    private func pastedAPIKeyContent(for providerKind: BuddyChatProviderKind) -> some View {
        if companionManager.providerKindsWithSavedAPIKey.contains(providerKind) {
            PanelRow(
                title: "Key saved ••••\(companionManager.savedAPIKeySuffix(for: providerKind) ?? "")",
                subtitle: "Stored in your Mac's Keychain"
            ) {
                PanelLinkButton(title: "Remove", isQuiet: true) {
                    companionManager.removeAPIKey(for: providerKind)
                }
            }
        } else {
            let isPastedAPIKeyEmpty = pastedAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            HStack(spacing: 6) {
                SecureField(providerKind.apiKeyFieldPlaceholder, text: $pastedAPIKeyInput)
                    .panelTextFieldStyle()
                    .onSubmit {
                        savePastedAPIKey(for: providerKind)
                    }

                PanelCompactButton(title: "Save", isEnabled: !isPastedAPIKeyEmpty) {
                    savePastedAPIKey(for: providerKind)
                }
            }
            .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
            .padding(.vertical, 4)

            HStack {
                Text("Stored in your Mac's Keychain.")
                    .font(ClickyPanelStyle.rowSubtitleFont)
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                Spacer()
                if let apiKeyCreationPageURL = providerKind.apiKeyCreationPageURL {
                    PanelLinkButton(title: "Get a key") {
                        NSWorkspace.shared.open(apiKeyCreationPageURL)
                    }
                }
            }
            .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
        }
    }

    private func savePastedAPIKey(for providerKind: BuddyChatProviderKind) {
        companionManager.saveAPIKey(pastedAPIKeyInput, for: providerKind)
        pastedAPIKeyInput = ""
    }

    // MARK: - Model Picker

    private var modelPickerRow: some View {
        let effectiveSelectedModelIdentifier = companionManager.effectiveSelectedModelIdentifier
        let selectedModelDisplayName = companionManager.availableChatModelOptions
            .first(where: { $0.modelIdentifier == effectiveSelectedModelIdentifier })?
            .displayName ?? effectiveSelectedModelIdentifier

        return PanelRow(title: "Model") {
            Menu {
                ForEach(companionManager.availableChatModelOptions) { modelOption in
                    Button(action: {
                        companionManager.setSelectedModel(modelOption.modelIdentifier)
                    }) {
                        if modelOption.modelIdentifier == effectiveSelectedModelIdentifier {
                            Label(modelOption.displayName, systemImage: "checkmark")
                        } else {
                            Text(modelOption.displayName)
                        }
                    }
                }
            } label: {
                PanelMenuLabel(text: selectedModelDisplayName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
    }

    // MARK: - Voice

    /// Which voice Clicky speaks in, made on this Mac. Phonon's English
    /// voices on macOS 15+ with Paradee as the backup; Paradee's voices on
    /// macOS 14. Picking a voice (even the one already checked) says a
    /// short line in it, so there is no separate sample button.
    private var voiceSection: some View {
        PanelSection(title: "Voice") {
            voicePickerRow(
                title: "Voice",
                spokenVoiceRole: .replyVoice,
                voiceOptions: companionManager.replyVoiceOptions,
                selectedVoiceIdentifier: companionManager.selectedReplyVoiceIdentifier,
                // Picking still works then; it's used once the voice has loaded.
                subtitle: companionManager.isVoiceReadyToSpeak ? nil : "Still downloading",
                helpText: "The voice Clicky answers in. Made on your Mac, nothing is sent anywhere. Pick one to hear it."
            )

            if companionManager.hasSeparateBackupVoice {
                voicePickerRow(
                    title: "Backup voice",
                    spokenVoiceRole: .backupVoice,
                    voiceOptions: companionManager.backupVoiceOptions,
                    selectedVoiceIdentifier: companionManager.selectedBackupVoiceIdentifier,
                    subtitle: nil,
                    helpText: "A smaller voice Clicky uses while the main voice downloads, or if it ever fails. Pick one to hear it."
                )
            }

            speakTypedAnswersToggleRow
        }
        .onAppear {
            companionManager.refreshVoiceSettings()
        }
    }

    /// A pop-up menu of voices grouped by accent, then gender ("American,
    /// Female", "American, Male", "British, Female", …), with a check next
    /// to the one in use. The options arrive already in that order.
    private func voicePickerRow(
        title: String,
        spokenVoiceRole: SpokenVoiceRole,
        voiceOptions: [SpokenVoiceOption],
        selectedVoiceIdentifier: String,
        subtitle: String?,
        helpText: String
    ) -> some View {
        let menuSectionTitlesInOrder = voiceOptions.reduce(into: [String]()) { menuSectionTitles, voiceOption in
            if !menuSectionTitles.contains(voiceOption.menuSectionTitle) {
                menuSectionTitles.append(voiceOption.menuSectionTitle)
            }
        }
        let selectedVoiceDisplayName = voiceOptions
            .first(where: { $0.voiceIdentifier == selectedVoiceIdentifier })?
            .displayName
            ?? PhononVoiceCatalog.englishVoiceOption(forVoiceIdentifier: selectedVoiceIdentifier)?.displayName
            ?? ParadeeVoiceEngine.englishVoiceOptions.first(where: { $0.voiceIdentifier == selectedVoiceIdentifier })?.displayName
            ?? ""

        return PanelRow(title: title, subtitle: subtitle) {
            Menu {
                ForEach(menuSectionTitlesInOrder, id: \.self) { menuSectionTitle in
                    Section(menuSectionTitle) {
                        ForEach(voiceOptions.filter { $0.menuSectionTitle == menuSectionTitle }) { voiceOption in
                            Button(action: {
                                companionManager.chooseVoice(voiceOption, for: spokenVoiceRole)
                            }) {
                                if voiceOption.voiceIdentifier == selectedVoiceIdentifier {
                                    Label(voiceOption.displayName, systemImage: "checkmark")
                                } else {
                                    Text(voiceOption.displayName)
                                }
                            }
                        }
                    }
                }
            } label: {
                PanelMenuLabel(text: selectedVoiceDisplayName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
        .help(helpText)
    }

    // MARK: - Privacy

    private var privacySection: some View {
        PanelSection(title: "Privacy") {
            // What you see, what's left out, what's covered, then the
            // one switch that sends more than usual.
            sentScreenImagesReviewModeRow
            neverSendListSection
            hideSensitiveInfoToggleRow
            alwaysSendAllScreensToggleRow
        }
    }

    /// Off, "Show while sending" (default: a strip of the images sent with
    /// each question, no added wait) or "Ask before sending" (nothing is
    /// uploaded until the user presses Send in the strip).
    private var sentScreenImagesReviewModeRow: some View {
        PanelRow(title: "Show what Clicky sends") {
            Menu {
                ForEach(SentScreenImagesReviewMode.allCases, id: \.self) { reviewMode in
                    Button(action: {
                        companionManager.setSentScreenImagesReviewMode(reviewMode)
                    }) {
                        if reviewMode == companionManager.sentScreenImagesReviewMode {
                            Label(reviewMode.displayNameForSettings, systemImage: "checkmark")
                        } else {
                            Text(reviewMode.displayNameForSettings)
                        }
                    }
                }
            } label: {
                PanelMenuLabel(text: companionManager.sentScreenImagesReviewMode.displayNameForSettings)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
        .help(companionManager.sentScreenImagesReviewMode.explanationForSettings)
    }

    /// On by default: card numbers, keys, codes, password manager windows
    /// and notification banners are covered on the Mac before any image is
    /// uploaded. See SensitiveScreenAreaDetector.swift.
    private var hideSensitiveInfoToggleRow: some View {
        PanelToggleRow(
            title: "Hide secrets before sending",
            helpText: companionManager.isHidingSensitiveInfoBeforeSending
                ? "Cards, keys, codes and password apps are covered on your Mac"
                : "Images are sent as captured",
            isOn: Binding(
                get: { companionManager.isHidingSensitiveInfoBeforeSending },
                set: { companionManager.setHidingSensitiveInfoBeforeSending($0) }
            )
        )
    }

    /// Off by default: Clicky decides on the Mac which screen or window each
    /// question needs and sends only that. On: every display is sent in
    /// full on every question, the way Clicky worked before.
    private var alwaysSendAllScreensToggleRow: some View {
        PanelToggleRow(
            title: "Always send all my screens",
            helpText: companionManager.isAlwaysSendingAllScreens
                ? "Every screen goes with every question"
                : "Only the screen or window a question needs",
            isOn: Binding(
                get: { companionManager.isAlwaysSendingAllScreens },
                set: { companionManager.setAlwaysSendingAllScreens($0) }
            )
        )
    }

    /// Apps and websites whose windows are left out of every screenshot
    /// (not just covered). Collapsed to one row; "Edit" shows the list.
    /// See ScreenCaptureExclusion.swift.
    @ViewBuilder
    private var neverSendListSection: some View {
        PanelRow(
            title: "Never send these apps or sites",
            subtitle: "\(companionManager.neverSendListEntries.count) left out, plus private windows"
        ) {
            PanelLinkButton(title: isNeverSendListExpanded ? "Done" : "Edit") {
                isNeverSendListExpanded.toggle()
            }
        }

        if isNeverSendListExpanded {
            neverSendListEditor
        }
    }

    private var neverSendListEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            let isNeverSendEntryInputEmpty = neverSendEntryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            HStack(spacing: 6) {
                TextField("App name or website, like chase.com", text: $neverSendEntryInput)
                    .panelTextFieldStyle()
                    .onSubmit {
                        addTypedNeverSendEntry()
                    }

                PanelCompactButton(title: "Add", isEnabled: !isNeverSendEntryInputEmpty) {
                    addTypedNeverSendEntry()
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(companionManager.neverSendListEntries, id: \.self) { neverSendEntry in
                        NeverSendListEntryRow(
                            neverSendEntry: neverSendEntry,
                            onRemove: {
                                companionManager.removeNeverSendListEntry(neverSendEntry)
                            }
                        )
                    }
                }
            }
            .frame(maxHeight: 150)

            HStack {
                Text("Browser tabs are matched by their address.")
                    .font(ClickyPanelStyle.rowSubtitleFont)
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                Spacer()
                PanelLinkButton(title: "Reset", isQuiet: true) {
                    companionManager.resetNeverSendListToDefaults()
                }
            }
        }
        .padding(.leading, ClickyPanelStyle.rowHorizontalPadding + 26)
        .padding(.trailing, ClickyPanelStyle.rowHorizontalPadding)
        .padding(.bottom, 4)
    }

    private func addTypedNeverSendEntry() {
        companionManager.addNeverSendListEntry(neverSendEntryInput)
        neverSendEntryInput = ""
    }

    // MARK: - Tasks

    /// Things Clicky can learn. Last group, just above the action bar.
    private var tasksSection: some View {
        PanelSection(title: "Skills") {
            teachClickyATaskRow
            yourTasksRow
            actInAppsToggleRow
            dictationKeyRow
            if companionManager.dictationKeyOption != .off {
                polishDictationWithAIToggleRow
            }
        }
    }

    /// Dictation into any text field: hold this key, talk, let go, and the
    /// words are typed where the text cursor is. See DictationAnywhere.swift.
    private var dictationKeyRow: some View {
        PanelRow(title: "Type what I say") {
            Menu {
                ForEach(DictationKeyOption.allCases, id: \.self) { dictationKeyOption in
                    Button(action: {
                        companionManager.setDictationKeyOption(dictationKeyOption)
                    }) {
                        if dictationKeyOption == companionManager.dictationKeyOption {
                            Label(dictationKeyOption.displayNameForSettings, systemImage: "checkmark")
                        } else {
                            Text(dictationKeyOption.displayNameForSettings)
                        }
                    }
                }
            } label: {
                PanelMenuLabel(text: companionManager.dictationKeyOption == .off
                    ? "Off"
                    : "Hold \(companionManager.dictationKeyOption.displayNameForSettings)")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
        .help("Hold the key and talk to type into any text field. Double-tap it to talk hands-free, tap again to type. Say \u{201C}write a reply to this\u{201D} and Clicky writes it from your screen.")
    }

    /// Off by default: dictation is cleaned up on this Mac only. On: the
    /// words also go to your chosen model (text only) to fix grammar.
    private var polishDictationWithAIToggleRow: some View {
        PanelToggleRow(
            title: "Polish dictation with AI",
            helpText: companionManager.isPolishingDictationWithAI
                ? "Your words go to your chosen model (text only) before typing"
                : "Cleaned up on this Mac only",
            isOn: Binding(
                get: { companionManager.isPolishingDictationWithAI },
                set: { companionManager.setPolishingDictationWithAI($0) }
            )
        )
    }

    // MARK: - General

    /// App-wide preferences and the intro replay.
    private var generalSection: some View {
        PanelSection(title: "General") {
            drawingSoundsToggleRow
            replayIntroRow
        }
    }

    private var replayIntroRow: some View {
        PanelActionRow(
            title: "Replay the intro",
            trailingHintText: nil,
            helpText: "Walk through Clicky's first-run tour again",
            action: {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
                companionManager.onboardingTour.replayFromStart()
            }
        )
    }

    // MARK: - Chat

    /// Past answers and the box to type a question. See TypedQuestionCard.swift.
    private var chatSection: some View {
        PanelChatSection(
            chatHistoryStore: companionManager.companionChatHistory,
            isSpeakingTypedAnswers: companionManager.isSpeakingTypedAnswers,
            typedQuestionFieldFocusRequestCount: companionManager.typedQuestionFieldFocusRequestCount,
            onSendPressed: { typedQuestionText in
                companionManager.askTypedQuestion(typedQuestionText)
            },
            onSpeakTypedAnswersToggled: { isEnabled in
                companionManager.setSpeakingTypedAnswers(isEnabled)
            },
            onClearHistoryPressed: {
                companionManager.clearChatHistory()
            },
            isRecordingTask: companionManager.isRecordingTask,
            onTeachATaskPressed: {
                if companionManager.isRecordingTask {
                    companionManager.stopRecordingTaskFromPanel()
                } else {
                    companionManager.startRecordingTaskFromPanel()
                }
            },
            onEscapePressed: {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
            }
        )
    }

    /// "Watch me do this" (Show me once): Clicky watches the user do a task
    /// once, then shows the steps to save. Saying "watch me…" starts it too.
    /// See TaskRecorder.swift.
    private var teachClickyATaskRow: some View {
        PanelActionRow(
            title: companionManager.isRecordingTask ? "Stop watching and review" : "Teach Clicky a task",
            trailingHintText: companionManager.isRecordingTask ? nil : "or say \u{201C}watch me\u{201D}",
            helpText: "Do a task once while Clicky watches. It keeps the steps (never what you type) on this Mac.",
            action: {
                if companionManager.isRecordingTask {
                    companionManager.stopRecordingTaskFromPanel()
                } else {
                    companionManager.startRecordingTaskFromPanel()
                }
            }
        )
    }

    /// Every task taught with "watch me…", to replay, rename or delete
    /// without remembering its name. See SavedTasksList.swift.
    private var yourTasksRow: some View {
        PanelActionRow(
            title: "Your tasks",
            trailingHintText: "or say \u{201C}replay\u{201D}",
            helpText: "The tasks you taught Clicky. Replay, rename or delete them.",
            action: {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
                companionManager.showSavedTasksListFromPanel()
            }
        )
    }

    /// On by default: "search for the Dune trailer and play it" makes
    /// Clicky click and type in your apps. See ComputerActions.swift.
    private var actInAppsToggleRow: some View {
        PanelToggleRow(
            title: "Let Clicky use my apps",
            helpText: companionManager.isActingInAppsAllowed
                ? "Say \u{201C}search for\u{2026}\u{201D} or \u{201C}reply to this\u{201D} and Clicky does it. It asks before sending, buying or deleting"
                : "Clicky only explains and points",
            isOn: Binding(
                get: { companionManager.isActingInAppsAllowed },
                set: { companionManager.setActingInAppsAllowed($0) }
            )
        )
    }

    /// Off by default: typed questions get quiet, text-only answers. The
    /// speaker button in the typing box flips the same setting.
    private var speakTypedAnswersToggleRow: some View {
        PanelToggleRow(
            title: "Read typed answers aloud",
            helpText: "Also speak the answers to questions you type in the chat",
            isOn: Binding(
                get: { companionManager.isSpeakingTypedAnswers },
                set: { companionManager.setSpeakingTypedAnswers($0) }
            )
        )
    }

    /// Off by default: soft sounds as Clicky draws on screen. See
    /// ScreenDrawingPenSound in ScreenDrawingConductor.swift.
    private var drawingSoundsToggleRow: some View {
        PanelToggleRow(
            title: "Drawing sounds",
            helpText: "Soft pen sounds while Clicky draws on screen",
            isOn: Binding(
                get: { companionManager.isPlayingDrawingSounds },
                set: { companionManager.setPlayingDrawingSounds($0) }
            )
        )
    }

    private var showClickyCursorToggleRow: some View {
        PanelSection(title: nil) {
            PanelToggleRow(
                title: "Show Clicky",
                helpText: nil,
                isOn: Binding(
                    get: { companionManager.isClickyCursorEnabled },
                    set: { companionManager.setClickyCursorEnabled($0) }
                )
            )
        }
    }

    private var speechToTextProviderRow: some View {
        PanelRow(title: "Speech to Text") {
            Text(companionManager.buddyDictationManager.transcriptionProviderDisplayName)
                .font(.system(size: 12))
                .foregroundColor(ClickyPanelStyle.secondaryText)
        }
    }

    // MARK: - Setup (onboarding and permissions)

    @ViewBuilder
    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            setupIntroText
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

            if companionManager.hasCompletedOnboarding && !companionManager.allPermissionsGranted {
                panelSeparator

                PanelSection(title: "Permissions") {
                    microphonePermissionRow
                    accessibilityPermissionRow
                    screenRecordingPermissionRow

                    if companionManager.hasScreenRecordingPermission {
                        screenContentPermissionRow
                    }
                }
            }

            if !companionManager.hasCompletedOnboarding {
                // Setup happens on the tour card; this reopens it where the
                // user left off.
                PanelPrimaryButton(title: "Continue setup") {
                    NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
                    companionManager.onboardingTour.startOrResume()
                }
                .padding(.horizontal, ClickyPanelStyle.listInset)
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private var setupIntroText: some View {
        if !companionManager.hasCompletedOnboarding {
            VStack(alignment: .leading, spacing: 4) {
                Text("Finish setting up Clicky")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text("A few quick steps: where answers come from, permissions, and a short tour.")
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            // Permissions were revoked after onboarding — tell user to re-grant
            VStack(alignment: .leading, spacing: 4) {
                Text("Permissions needed")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                Text("Some permissions were revoked. Grant all four below to keep using Clicky.")
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Permissions

    private var microphonePermissionRow: some View {
        PanelRow(title: "Microphone") {
            if companionManager.hasMicrophonePermission {
                PermissionGrantedLabel()
            } else {
                PanelCompactButton(title: "Grant") {
                    // Triggers the native macOS microphone permission dialog on
                    // first attempt. If already denied, opens System Settings.
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    if status == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private var accessibilityPermissionRow: some View {
        PanelRow(title: "Accessibility") {
            if companionManager.hasAccessibilityPermission {
                PermissionGrantedLabel()
            } else {
                HStack(spacing: 4) {
                    PanelLinkButton(title: "Find App", isQuiet: true) {
                        // Reveals the app in Finder so the user can drag it into
                        // the Accessibility list if it doesn't appear automatically
                        // (common with unsigned dev builds).
                        WindowPositionManager.revealAppInFinder()
                        WindowPositionManager.openAccessibilitySettings()
                    }
                    PanelCompactButton(title: "Grant") {
                        // Triggers the system accessibility prompt (AXIsProcessTrustedWithOptions)
                        // on first attempt, then opens System Settings on subsequent attempts.
                        WindowPositionManager.requestAccessibilityPermission()
                    }
                }
            }
        }
    }

    private var screenRecordingPermissionRow: some View {
        let isGranted = companionManager.hasScreenRecordingPermission
        return PanelRow(
            title: "Screen Recording",
            subtitle: isGranted
                ? "Only takes a screenshot when you use the hotkey"
                : "Quit and reopen after granting"
        ) {
            if isGranted {
                PermissionGrantedLabel()
            } else {
                PanelCompactButton(title: "Grant") {
                    // Triggers the native macOS screen recording prompt on first
                    // attempt (auto-adds app to the list), then opens System Settings
                    // on subsequent attempts.
                    WindowPositionManager.requestScreenRecordingPermission()
                }
            }
        }
    }

    private var screenContentPermissionRow: some View {
        PanelRow(title: "Screen Content") {
            if companionManager.hasScreenContentPermission {
                PermissionGrantedLabel()
            } else {
                PanelCompactButton(title: "Grant") {
                    companionManager.requestScreenContentPermission()
                }
            }
        }
    }

    // MARK: - Action Bar (footer)

    /// Raycast-style action bar: Feedback on the left, Quit on the right.
    private var actionBar: some View {
        HStack(spacing: 2) {
            if isReadyToUse {
                PanelActionBarButton(title: "Feedback") {
                    if let url = URL(string: "https://github.com/Vamsi-027/clicky/issues") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .help("Report a bug or share an idea on GitHub")
            }

            Spacer()

            PanelActionBarButton(title: "Quit") {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, ClickyPanelStyle.listInset)
        .padding(.vertical, 5)
        .background(ClickyPanelStyle.actionBarFill)
    }

    // MARK: - Visual Helpers

    /// Groups are set apart by space and their titles, not by rules.
    private var panelSeparator: some View {
        Color.clear
            .frame(height: 6)
    }

    /// Translucent system material under a white wash: it picks up a hint
    /// of the desktop like Raycast's window while staying white.
    private var panelBackground: some View {
        ZStack {
            PanelVisualEffectBackground()
            ClickyPanelStyle.panelWhiteWash
        }
    }

    private var statusText: String {
        if !companionManager.hasCompletedOnboarding || !companionManager.allPermissionsGranted {
            return "Setup"
        }
        if !companionManager.isOverlayVisible {
            return "Ready"
        }
        switch companionManager.voiceState {
        case .idle:
            return "Ready"
        case .listening:
            return "Listening"
        case .processing:
            return "Thinking"
        case .responding:
            return "Talking"
        }
    }

}

// MARK: - Panel Building Blocks

/// The two pages of the menu bar panel.
enum MenuBarPanelPage {
    /// Past questions and answers and the typing box. Always what opens.
    case chat
    /// Every setting, slid in over the chat from its Settings button.
    case settings
}

/// A small labeled button in the panel header ("Settings", "‹ Chat"):
/// words, not a lone icon, so it is easy to find. Quiet until hovered.
struct PanelHeaderTextButton: View {
    let title: String
    let systemImageName: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImageName)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(isHovering ? ClickyPanelStyle.primaryText : ClickyPanelStyle.secondaryText)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering ? ClickyPanelStyle.rowPressedFill : ClickyPanelStyle.rowHoverFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .pointerCursor()
        .help(helpText)
    }
}

/// Clicky's mascot: the blue cursor triangle with two eyes, the same
/// character as on the download site and in the menu bar. The eyes glance
/// up toward the pointer on hover and look up at you while Clicky listens
/// or answers. One short eased move, no bouncing and no endless pulse.
struct ClickyBrandMark: View {
    let voiceState: CompanionVoiceState
    var markSize: CGFloat = 17

    @State private var isHovering: Bool = false

    private var isVoiceBusy: Bool {
        voiceState != .idle
    }

    var body: some View {
        ClickyMascotFace(
            markSize: markSize,
            isLookingUp: isHovering || isVoiceBusy
        )
        .frame(width: markSize + 4, height: markSize + 4)
        .contentShape(Rectangle())
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .accessibilityHidden(true)
    }
}

/// The mascot drawing: a tilted blue triangle with white eyes and navy
/// pupils, placed like the site's mascot (eyes a little below the middle).
struct ClickyMascotFace: View {
    let markSize: CGFloat
    var isLookingUp: Bool = false

    var body: some View {
        // Same proportions as the menu bar icon's eyes.
        let eyeDiameter = markSize * 0.21
        let pupilDiameter = markSize * 0.1
        let eyeSpacing = markSize * 0.34
        // The triangle's centroid is the frame's center; the eyes sit just
        // below it, in the wide part of the shape.
        let eyesCenterY = markSize * 0.1
        let pupilLift = isLookingUp ? -eyeDiameter * 0.22 : 0

        ZStack {
            Triangle()
                .fill(ClickyPanelStyle.brandBlue)
            ForEach([-1.0, 1.0], id: \.self) { eyeSide in
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: eyeDiameter, height: eyeDiameter)
                    Circle()
                        .fill(ClickyPanelStyle.primaryText)
                        .frame(width: pupilDiameter, height: pupilDiameter)
                        .offset(y: pupilLift)
                }
                .offset(x: CGFloat(eyeSide) * eyeSpacing / 2, y: eyesCenterY)
            }
        }
        .frame(width: markSize, height: markSize)
        .rotationEffect(.degrees(-35))
        .animation(.easeOut(duration: 0.2), value: isLookingUp)
    }
}

/// Clicky's own highlighter stroke behind a group title: the same wobbly,
/// translucent band `highlight(...)` draws on screen, covering the whole
/// word like a real marker. It sweeps in once (0.35 s) when
/// the panel opens and is simply there with Reduce Motion. The title text
/// is navy on top of it (12.1:1 on the light blue band).
private struct PanelSectionTitleHighlighterMark: View {
    let title: String

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn
    @State private var highlighterRevealProgress: Double = 0

    /// The same title always gets the same wobble, so the mark doesn't
    /// change shape each time the panel opens.
    private var stableWobbleSeed: UInt64 {
        title.unicodeScalars.reduce(UInt64(7)) { runningSeed, unicodeScalar in
            runningSeed &* 31 &+ UInt64(unicodeScalar.value)
        }
    }

    var body: some View {
        GeometryReader { titleGeometry in
            // Covers the whole line of text, a little taller than it.
            let bandHeight = titleGeometry.size.height + 4
            PanelHighlighterBandShape(
                wobbleSeed: stableWobbleSeed,
                bandHeight: bandHeight,
                revealProgress: highlighterRevealProgress
            )
            .stroke(
                ClickyPanelStyle.brandBlue.opacity(0.28),
                style: StrokeStyle(lineWidth: bandHeight, lineCap: .butt, lineJoin: .round)
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            if isReduceMotionOn {
                highlighterRevealProgress = 1
            } else {
                highlighterRevealProgress = 0
                withAnimation(.easeOut(duration: 0.35)) {
                    highlighterRevealProgress = 1
                }
            }
        }
    }
}

/// The highlighter's center line, trimmed to how far it has been drawn.
/// A Shape (not a Canvas) so SwiftUI can animate `revealProgress`.
private struct PanelHighlighterBandShape: Shape {
    let wobbleSeed: UInt64
    let bandHeight: CGFloat
    var revealProgress: Double

    var animatableData: Double {
        get { revealProgress }
        set { revealProgress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let bandRect = CGRect(
            x: rect.minX - 5,
            y: rect.midY - bandHeight / 2,
            width: rect.width + 10,
            height: bandHeight
        )
        guard let highlighterPath = ScreenDrawingMarkPathBuilder.strokePath(
            for: .highlight(rect: bandRect),
            wobbleSeed: wobbleSeed
        ) else { return Path() }
        return highlighterPath.trimmedPath(from: 0, to: revealProgress)
    }
}

/// A small group of rows with an optional quiet title, inset from the panel
/// edge so row highlights float inside it.
private struct PanelSection<SectionContent: View>: View {
    let title: String?
    @ViewBuilder let content: () -> SectionContent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(ClickyPanelStyle.sectionTitleFont)
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .background(PanelSectionTitleHighlighterMark(title: title))
                    .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
                    .padding(.top, 2)
                    .padding(.bottom, 2)
            }
            content()
        }
        .padding(.horizontal, ClickyPanelStyle.listInset)
        .padding(.vertical, 6)
    }
}

/// One list row: a title (and an optional second
/// line), and a control on the right. The whole row gets a soft rounded
/// highlight on hover, like Raycast's list.
private struct PanelRow<TrailingAccessory: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let trailingAccessory: () -> TrailingAccessory

    @State private var isHovering: Bool = false

    var body: some View {
        PanelRowLayout(
            title: title,
            subtitle: subtitle,
            trailingAccessory: trailingAccessory
        )
        .background(
            RoundedRectangle(cornerRadius: ClickyPanelStyle.rowCornerRadius, style: .continuous)
                .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
        )
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

/// The shared layout of a row, used by plain rows and switch rows.
private struct PanelRowLayout<TrailingAccessory: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let trailingAccessory: () -> TrailingAccessory

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(ClickyPanelStyle.rowTitleFont)
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let subtitle {
                    Text(subtitle)
                        .font(ClickyPanelStyle.rowSubtitleFont)
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            trailingAccessory()
        }
        .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
        .padding(.vertical, 5)
        .frame(minHeight: ClickyPanelStyle.rowMinimumHeight)
        .contentShape(Rectangle())
    }
}

/// A row with a switch. Clicking anywhere on the row flips the switch, the
/// way Raycast and System Settings rows behave. The longer explanation that
/// used to sit under the title is a tooltip now, to keep the list calm.
private struct PanelToggleRow: View {
    let title: String
    let helpText: String?
    @Binding var isOn: Bool

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: {
            isOn.toggle()
        }) {
            PanelRowLayout(title: title, subtitle: nil) {
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .tint(ClickyPanelStyle.brandBlue)
                    // The row button handles every click, so the switch
                    // never flips twice from one click.
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isHovering: isHovering))
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .pointerCursor()
        .help(helpText ?? "")
    }
}

/// A row that does something when clicked, with an optional quiet hint on
/// the right.
private struct PanelActionRow: View {
    let title: String
    let trailingHintText: String?
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            PanelRowLayout(title: title, subtitle: nil) {
                if let trailingHintText {
                    Text(trailingHintText)
                        .font(.system(size: 11))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle(isHovering: isHovering))
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .pointerCursor()
        .help(helpText)
    }
}

/// Hover and pressed highlight for whole-row buttons.
private struct PanelRowButtonStyle: ButtonStyle {
    let isHovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: ClickyPanelStyle.rowCornerRadius, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? ClickyPanelStyle.rowPressedFill
                            : (isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
                    )
            )
    }
}

/// The current value of a pop-up menu, shown on the right of its row with
/// the up-and-down chevron macOS uses for pop-up buttons.
private struct PanelMenuLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(ClickyPanelStyle.secondaryText)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.tertiaryText)
        }
    }
}

/// One key of the push-to-talk shortcut, drawn as a small keycap.
struct ShortcutKeycap: View {
    let keyText: String

    var body: some View {
        Text(keyText)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(ClickyPanelStyle.primaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(ClickyPanelStyle.keycapFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5)
            )
    }
}

/// A short line of explanation inside a section.
private struct PanelNote: View {
    let text: String
    var color: Color = ClickyPanelStyle.tertiaryText

    var body: some View {
        Text(text)
            .font(ClickyPanelStyle.rowSubtitleFont)
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
            .padding(.vertical, 3)
    }
}

/// "Granted" on a permission row.
private struct PermissionGrantedLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
            Text("Granted")
                .font(.system(size: 12))
        }
        .foregroundColor(ClickyPanelStyle.tertiaryText)
    }
}

/// A text button in Clicky blue (or quiet grey) with a soft hover fill.
private struct PanelLinkButton: View {
    let title: String
    var isQuiet: Bool = false
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isQuiet ? ClickyPanelStyle.secondaryText : ClickyPanelStyle.brandBlueForText)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
    }
}

/// The one filled button a screen gets (Continue with ChatGPT, Start…):
/// Clicky blue, full width, slightly darker while pressed.
private struct PanelPrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 8))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .pointerCursor(isEnabled: isEnabled)
        .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding - ClickyPanelStyle.listInset)
        .padding(.vertical, 4)
    }
}

/// A small filled button that sits on the right of a row or next to a
/// field (Grant, Save, Add).
private struct PanelCompactButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 6))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .pointerCursor(isEnabled: isEnabled)
    }
}

struct PanelFilledButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(configuration.isPressed ? ClickyPanelStyle.brandBlueForTextPressed : ClickyPanelStyle.brandBlueForText)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A quiet text button in the bottom action bar.
private struct PanelActionBarButton: View {
    let title: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isHovering ? ClickyPanelStyle.primaryText : ClickyPanelStyle.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
    }
}

/// The round close button in the header.
struct PanelIconButton: View {
    let systemImageName: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImageName)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(isHovering ? ClickyPanelStyle.primaryText : ClickyPanelStyle.tertiaryText)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(isHovering ? ClickyPanelStyle.rowPressedFill : ClickyPanelStyle.rowHoverFill)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
        .help(helpText)
    }
}

private extension View {
    /// White field with a thin edge and a blue focus ring, used for the
    /// email, API key and never-send fields.
    func panelTextFieldStyle() -> some View {
        self
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(ClickyPanelStyle.primaryText)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(ClickyPanelStyle.fieldFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(ClickyPanelStyle.fieldEdge, lineWidth: 1)
            )
    }
}

/// NSVisualEffectView behind the panel so it is translucent like a native
/// menu or Raycast's window. Always the light appearance.
struct PanelVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let visualEffectView = NSVisualEffectView()
        visualEffectView.material = .popover
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.appearance = NSAppearance(named: .aqua)
        return visualEffectView
    }

    func updateNSView(_ visualEffectView: NSVisualEffectView, context: Context) {}
}

/// One entry of the "Never send these apps or sites" list, with a remove
/// button that darkens on hover.
private struct NeverSendListEntryRow: View {
    let neverSendEntry: String
    let onRemove: () -> Void

    @State private var isHoveringRemoveButton: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Text(neverSendEntry)
                .font(.system(size: 12))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(isHoveringRemoveButton ? ClickyPanelStyle.primaryText : ClickyPanelStyle.tertiaryText)
                    .frame(width: 18, height: 18)
                    .background(
                        Circle()
                            .fill(isHoveringRemoveButton ? ClickyPanelStyle.rowHoverFill : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { isHovering in
                isHoveringRemoveButton = isHovering
            }
            .pointerCursor()
            .help("Remove from the list")
        }
        .padding(.vertical, 2)
    }
}
