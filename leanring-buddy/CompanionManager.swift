//
//  CompanionManager.swift
//  leanring-buddy
//
//  Central state manager for the companion voice mode. Owns the push-to-talk
//  pipeline (dictation manager + global shortcut monitor + overlay) and
//  exposes observable voice state for the panel UI.
//

import ApplicationServices
import AVFoundation
import Combine
import Foundation
import PostHog
import ScreenCaptureKit
import SwiftUI

enum CompanionVoiceState {
    case idle
    case listening
    case processing
    case responding
}

@MainActor
final class CompanionManager: ObservableObject {
    @Published private(set) var voiceState: CompanionVoiceState = .idle {
        didSet {
            // A new press starts a new turn: drop a reaction still playing.
            if voiceState == .listening {
                cursorReactionMood = nil
            }
        }
    }
    /// A short reaction the cursor plays once (happy, unsure, startled,
    /// sorry), then cleared; see `showCursorReaction`.
    @Published private(set) var cursorReactionMood: ClickyCursorMood?
    /// Do it for me is running, or a page is being read ahead for a tour.
    @Published private(set) var isCursorWorkingInApps = false
    private var isReadingPageAheadForCursorMood = false {
        didSet { refreshCursorWorkingInApps() }
    }
    private var cursorReactionNumber = 0

    /// The mood Clicky's cursor shows (ClickyCursorMoods.swift). The
    /// overlay shows pointing on its own while the cursor flies.
    var cursorMood: ClickyCursorMood {
        ClickyCursorMoodRules.moodToShow(
            isListening: voiceState == .listening,
            isWaitingForAnswer: voiceState == .processing,
            isWorkingInApps: isCursorWorkingInApps,
            reactionMood: cursorReactionMood
        )
    }
    @Published private(set) var lastTranscript: String?
    @Published private(set) var currentAudioPowerLevel: CGFloat = 0
    @Published private(set) var hasAccessibilityPermission = false
    @Published private(set) var hasScreenRecordingPermission = false
    @Published private(set) var hasMicrophonePermission = false
    @Published private(set) var hasScreenContentPermission = false

    /// Screen location (global AppKit coords) of a detected UI element the
    /// buddy should fly to and point at. Parsed from Claude's response;
    /// observed by BlueCursorView to trigger the flight animation.
    @Published var detectedElementScreenLocation: CGPoint?
    /// The display frame (global AppKit coords) of the screen the detected
    /// element is on, so BlueCursorView knows which screen overlay should animate.
    @Published var detectedElementDisplayFrame: CGRect?
    /// Custom speech bubble text for the pointing animation. When set,
    /// BlueCursorView uses this instead of a random pointer phrase.
    @Published var detectedElementBubbleText: String?

    // MARK: - Onboarding Tour

    /// The first-run tour: a card over the desktop for setup, then Clicky
    /// shows off on the real screen and coaches a few practice questions.
    /// See OnboardingTour.swift.
    lazy var onboardingTour = OnboardingTourController(companionManager: self)

    /// Where the menu bar icon is (AppKit global coordinates), so the tour's
    /// finale can circle it. Set by the menu bar panel manager.
    var menuBarIconFrameProvider: (@MainActor () -> CGRect?)?

    /// Whether the on-device voice model has finished downloading and
    /// loading. Shown on the tour card while it downloads (about 171 MB).
    @Published private(set) var isVoiceReadyToSpeak = false

    /// Where the voice download stands, for the tour's download bar.
    @Published private(set) var voicePreparationState: BuddySpeechPreparationState = .notStarted

    let buddyDictationManager = BuddyDictationManager()
    let globalPushToTalkShortcutMonitor = GlobalPushToTalkShortcutMonitor()
    let overlayWindowManager = OverlayWindowManager()
    // Response text is now displayed inline on the cursor overlay via
    // streamingResponseText, so no separate response overlay manager is needed.

    /// Base URL for the Cloudflare Worker proxy. All API requests route
    /// through this so keys never ship in the app binary.
    private static let workerBaseURL = "https://your-worker-name.your-subdomain.workers.dev"

    /// Claude through the Cloudflare Worker. Only used when the user picks
    /// "Clicky Worker" as their provider.
    private lazy var workerClaudeAPI: ClaudeAPI = {
        return ClaudeAPI(
            proxyURL: "\(Self.workerBaseURL)/chat",
            model: Self.loadSelectedModel(for: .clickyWorker)
        )
    }()

    // MARK: - Chat Provider Selection

    /// Owns the "Sign in with ChatGPT" flow and its tokens. The default way
    /// to power Clicky, since it needs no API key or Worker.
    let chatGPTSignInManager = ChatGPTSignInManager()
    private var chatGPTSignInStateCancellable: AnyCancellable?

    /// Answers questions with the user's ChatGPT plan. Asks the sign-in
    /// manager for a fresh access token on every request.
    private lazy var chatGPTPlanChatProvider: OpenAIResponsesAPI = {
        return OpenAIResponsesAPI(model: "", isUsingChatGPTPlan: true) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.chatGPTSignInManager.validAccessToken()
        }
    }()

    /// Clients for pasted API keys, built on first use and dropped when the
    /// user changes or removes that key.
    private var cachedAPIKeyChatProvidersByKind: [BuddyChatProviderKind: any BuddyChatProvider] = [:]

    private static let selectedChatProviderKindUserDefaultsKey = "selectedChatProviderKind"

    /// Which service answers questions. Persisted to UserDefaults.
    @Published private(set) var selectedChatProviderKind: BuddyChatProviderKind = CompanionManager.loadSelectedChatProviderKind()

    /// Providers whose API key is saved in the Keychain, so the panel can
    /// show "Key saved" without reading the secret itself.
    @Published private(set) var providerKindsWithSavedAPIKey: Set<BuddyChatProviderKind> = CompanionManager.loadProviderKindsWithSavedAPIKey()

    private static func loadSelectedChatProviderKind() -> BuddyChatProviderKind {
        guard let savedRawValue = UserDefaults.standard.string(forKey: selectedChatProviderKindUserDefaultsKey),
              let savedProviderKind = BuddyChatProviderKind(rawValue: savedRawValue),
              // Someone who had picked the Clicky Worker before it left the
              // menu moves to the default instead of a choice they can't see.
              BuddyChatProviderKind.choicesShownInAnswersFromMenu.contains(savedProviderKind) else {
            return BuddyChatProviderKind.defaultProviderKind
        }
        return savedProviderKind
    }

    private static func loadSelectedModel(for providerKind: BuddyChatProviderKind) -> String {
        if let savedModelIdentifier = UserDefaults.standard.string(forKey: providerKind.selectedModelUserDefaultsKey) {
            return savedModelIdentifier
        }
        return providerKind.builtInModelOptions.first?.modelIdentifier ?? ""
    }

    private static func loadProviderKindsWithSavedAPIKey() -> Set<BuddyChatProviderKind> {
        let providerKindsWithKeys = BuddyChatProviderKind.allCases.filter { providerKind in
            guard let keychainAccountName = providerKind.apiKeyKeychainAccountName else { return false }
            return ClickyKeychainStore.readSecret(forAccountName: keychainAccountName) != nil
        }
        return Set(providerKindsWithKeys)
    }

    func setSelectedChatProviderKind(_ providerKind: BuddyChatProviderKind) {
        selectedChatProviderKind = providerKind
        UserDefaults.standard.set(providerKind.rawValue, forKey: Self.selectedChatProviderKindUserDefaultsKey)
        selectedModel = Self.loadSelectedModel(for: providerKind)

        if providerKind == .chatGPTSignIn && chatGPTSignInManager.availableModelOptions.isEmpty {
            Task { await chatGPTSignInManager.refreshAvailableModels() }
        }
    }

    /// The models the panel offers for the selected provider.
    var availableChatModelOptions: [BuddyChatModelOption] {
        if selectedChatProviderKind == .chatGPTSignIn {
            return chatGPTSignInManager.availableModelOptions
        }
        return selectedChatProviderKind.builtInModelOptions
    }

    /// The model that will actually be used. For the ChatGPT plan, a saved
    /// choice the account can no longer use falls back to the first model
    /// OpenAI lists for it.
    var effectiveSelectedModelIdentifier: String {
        let modelOptions = availableChatModelOptions
        if modelOptions.contains(where: { $0.modelIdentifier == selectedModel }) {
            return selectedModel
        }
        if selectedChatProviderKind == .chatGPTSignIn {
            return modelOptions.first?.modelIdentifier ?? ""
        }
        return selectedModel
    }

    /// Saves a pasted API key to the Keychain for `providerKind`.
    func saveAPIKey(_ pastedAPIKey: String, for providerKind: BuddyChatProviderKind) {
        let trimmedAPIKey = pastedAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAPIKey.isEmpty,
              let keychainAccountName = providerKind.apiKeyKeychainAccountName else { return }

        if ClickyKeychainStore.saveSecret(trimmedAPIKey, forAccountName: keychainAccountName) {
            providerKindsWithSavedAPIKey.insert(providerKind)
            cachedAPIKeyChatProvidersByKind[providerKind] = nil
        }
    }

    func removeAPIKey(for providerKind: BuddyChatProviderKind) {
        guard let keychainAccountName = providerKind.apiKeyKeychainAccountName else { return }
        ClickyKeychainStore.deleteSecret(forAccountName: keychainAccountName)
        providerKindsWithSavedAPIKey.remove(providerKind)
        cachedAPIKeyChatProvidersByKind[providerKind] = nil
    }

    /// The last four characters of a saved key, for "Key saved ••••abcd".
    func savedAPIKeySuffix(for providerKind: BuddyChatProviderKind) -> String? {
        guard let keychainAccountName = providerKind.apiKeyKeychainAccountName,
              let savedAPIKey = ClickyKeychainStore.readSecret(forAccountName: keychainAccountName) else {
            return nil
        }
        return String(savedAPIKey.suffix(4))
    }

    /// Returns the client for the selected provider with the selected model
    /// set. Throws a `BuddyChatProviderSetupError` the user can act on when
    /// that provider isn't set up yet.
    private func makeChatProviderForCurrentSelection() throws -> any BuddyChatProvider {
        let chatProvider: any BuddyChatProvider

        switch selectedChatProviderKind {
        case .clickyWorker:
            chatProvider = workerClaudeAPI
        case .chatGPTSignIn:
            guard chatGPTSignInManager.isSignedIn else {
                throw BuddyChatProviderSetupError.chatGPTNotSignedIn
            }
            chatProvider = chatGPTPlanChatProvider
        case .openAIAPIKey, .anthropicAPIKey, .geminiAPIKey:
            chatProvider = try makeAPIKeyChatProvider(for: selectedChatProviderKind)
        }

        chatProvider.model = effectiveSelectedModelIdentifier
        return chatProvider
    }

    private func makeAPIKeyChatProvider(for providerKind: BuddyChatProviderKind) throws -> any BuddyChatProvider {
        if let cachedChatProvider = cachedAPIKeyChatProvidersByKind[providerKind] {
            return cachedChatProvider
        }

        guard let keychainAccountName = providerKind.apiKeyKeychainAccountName,
              let savedAPIKey = ClickyKeychainStore.readSecret(forAccountName: keychainAccountName) else {
            throw BuddyChatProviderSetupError.missingAPIKey(providerDisplayName: providerKind.displayName)
        }

        let newChatProvider: any BuddyChatProvider
        switch providerKind {
        case .openAIAPIKey:
            newChatProvider = OpenAIResponsesAPI(model: selectedModel, isUsingChatGPTPlan: false) {
                return savedAPIKey
            }
        case .anthropicAPIKey:
            newChatProvider = ClaudeAPI(anthropicAPIKey: savedAPIKey, model: selectedModel)
        case .geminiAPIKey:
            newChatProvider = GeminiAPI(apiKey: savedAPIKey, model: selectedModel)
        case .chatGPTSignIn, .clickyWorker:
            throw BuddyChatProviderSetupError.missingAPIKey(providerDisplayName: providerKind.displayName)
        }

        cachedAPIKeyChatProvidersByKind[providerKind] = newChatProvider
        return newChatProvider
    }

    /// The panel reads the sign-in manager's state through this manager, so
    /// forward its changes to redraw the panel.
    private func bindChatGPTSignInStateObservation() {
        chatGPTSignInStateCancellable = chatGPTSignInManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    /// Speaks Claude's replies aloud. On-device (Phonon, Paradee as backup), so no proxy route.
    private lazy var speechSynthesisProvider: any BuddySpeechSynthesisProvider = {
        return BuddySpeechSynthesisProviderFactory.makeDefaultProvider()
    }()

    /// Conversation history so Claude remembers prior exchanges within a session.
    /// Each entry is the user's transcript and Claude's response.
    private var conversationHistory: [(userTranscript: String, assistantResponse: String)] = []

    /// The currently running AI response task, if any. Cancelled when the user
    /// speaks again so a new response can begin immediately.
    private var currentResponseTask: Task<Void, Never>?

    private var shortcutTransitionCancellable: AnyCancellable?
    private var dictationKeyboardEventCancellable: AnyCancellable?
    private lazy var dictationKeyStateMachine = DictationKeyStateMachine(keyOption: dictationKeyOption)
    /// The field the text cursor was in when dictation started, read in
    /// the background (Accessibility can be slow in some apps).
    private var dictationFocusedFieldTask: Task<FocusedTextFieldInfo?, Never>?
    /// Finding and pressing a Reply button before writing.
    private var replyBoxOpeningTask: Task<Void, Never>?
    private var pendingDictationStartTask: Task<Void, Never>?
    /// Writing the text (AI polish or "write it for me").
    private var dictationTextWritingTask: Task<Void, Never>?
    /// Ends a forgotten hands-free dictation.
    private var handsFreeDictationTimeLimitTask: Task<Void, Never>?
    private var voiceStateCancellable: AnyCancellable?
    private var audioPowerCancellable: AnyCancellable?
    private var accessibilityCheckTimer: Timer?
    private var pendingKeyboardShortcutStartTask: Task<Void, Never>?
    /// Scheduled hide for transient cursor mode — cancelled if the user
    /// speaks again before the delay elapses.
    private var transientHideTask: Task<Void, Never>?

    /// Decides on the Mac which screens or windows a question needs, so
    /// only those are uploaded. See ScreenContextDecider.swift.
    private let screenContextDecider = ScreenContextDecider()

    /// Screens and window list captured the moment the user lets go of the
    /// shortcut, while speech-to-text is still finishing, so the capture
    /// isn't added to the wait for an answer. Nothing in it is uploaded
    /// until the decider picks what the question needs.
    private var pendingScreenContextSnapshotTask: Task<ScreenContextSnapshot, Error>?
    /// Times each stage of the question being answered, from letting go of
    /// the keys (or sending a typed question) to the first word spoken.
    /// One console line per question (QuestionTimingLog.swift).
    private var currentQuestionTimingLog: QuestionTimingLog?

    /// Looks for secrets (card numbers, keys, codes, password manager
    /// windows, notification banners) on the screens captured at key
    /// release, while speech-to-text finishes. See SensitiveScreenAreaDetector.swift.
    private var pendingSensitiveScreenAreasTask: Task<[SensitiveScreenArea], Never>?

    private static let hideSensitiveInfoBeforeSendingUserDefaultsKey = "hideSensitiveInfoBeforeSending"

    /// On by default: anything that looks like a secret is covered with a
    /// solid box on the Mac before an image is uploaded.
    @Published private(set) var isHidingSensitiveInfoBeforeSending: Bool =
        UserDefaults.standard.object(forKey: CompanionManager.hideSensitiveInfoBeforeSendingUserDefaultsKey) as? Bool ?? true

    func setHidingSensitiveInfoBeforeSending(_ isEnabled: Bool) {
        isHidingSensitiveInfoBeforeSending = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.hideSensitiveInfoBeforeSendingUserDefaultsKey)
    }

    /// "Never send these apps or sites": windows of these apps, and browser
    /// tabs on these sites, are left out of every capture (see
    /// ScreenCaptureExclusion.swift). Starts with password managers, web
    /// vaults and banks; applies whether or not auto-hide is on.
    @Published private(set) var neverSendListEntries: [String] =
        UserDefaults.standard.stringArray(forKey: NeverSendList.userDefaultsKey) ?? NeverSendList.defaultEntries

    func addNeverSendListEntry(_ typedEntry: String) {
        guard let normalizedEntry = NeverSendList.normalizedEntry(typedEntry),
              !neverSendListEntries.contains(where: { $0.lowercased() == normalizedEntry.lowercased() }) else { return }
        neverSendListEntries.insert(normalizedEntry, at: 0)
        UserDefaults.standard.set(neverSendListEntries, forKey: NeverSendList.userDefaultsKey)
    }

    func removeNeverSendListEntry(_ entryToRemove: String) {
        neverSendListEntries.removeAll { $0 == entryToRemove }
        UserDefaults.standard.set(neverSendListEntries, forKey: NeverSendList.userDefaultsKey)
    }

    func resetNeverSendListToDefaults() {
        neverSendListEntries = NeverSendList.defaultEntries
        UserDefaults.standard.removeObject(forKey: NeverSendList.userDefaultsKey)
    }

    /// Follows the mouse while the shortcut is held, so the user can circle
    /// or underline what they're asking about (highlight to search). The
    /// overlay draws its trail. See ScreenHighlightGesture.swift.
    let screenHighlightGestureRecorder = ScreenHighlightGestureRecorder()

    /// Marks the model draws on screen (rings, arrows, highlights...) while
    /// it talks. Observed by every display's overlay.
    let screenDrawingCanvas = ScreenDrawingCanvas()
    /// Clicking a picture on a whiteboard asks about it.
    private var boardClickWatcher: ScreenDrawingBoardClickWatcher?

    /// Plays the drawing script of the reply being spoken, if any.
    private var activeScreenDrawingConductor: ScreenDrawingConductor?
    /// The page tour of the current answer, if it is one: scrolls the page
    /// for scrollTo(n), and stops the answer if the user scrolls.
    private var activePageTour: PageTourController?
    /// A click-along walkthrough in progress, if any: waits for the user's
    /// click on each step's target and asks for the next step (see
    /// ClickAlongWalkthrough.swift). Survives push-to-talk, so "next" or
    /// "i can't find it" go to the same walkthrough.
    private var activeClickAlongWalkthrough: ClickAlongWalkthrough?
    /// Replaying a saved task (Show me once, PR 3), if any. Rides on
    /// `activeClickAlongWalkthrough` for click and key watching; each
    /// click goes to the next recorded step instead of to the model.
    private var activeTaskReplay: TaskReplay?
    /// Set just before a replay step's model look, used by the next send.
    private var pendingReplayReferencePicture: CompanionScreenCapture?
    /// Skills v2: notices files created while a skill is guided, so "a
    /// new .pdf file" can finish a step however it was made.
    private var replayFileCreationWatcher: FileCreationWatcher?
    /// Skills v2: the "look for this" card with the recorded picture.
    private let skillReferencePicturePanelManager = SkillReferencePicturePanelManager()
    /// Skills v2: how many steps past the current one the guide watches for
    /// results, so a shortcut that skips a menu still counts.
    private static let replayStepsWatchedAhead = 3

    /// "Watch me do this" (Show me once, PR 2): the recording in progress,
    /// if any. While it runs, push-to-talk is for notes and "done" (see
    /// TaskRecorder.swift).
    private var activeTaskRecorder: TaskRecorder?
    /// While recording, the microphone stays on and each sentence becomes
    /// a note (TaskRecordingNarration.swift).
    private var taskRecordingNarrationListener: TaskRecordingNarrationListener?
    /// The recording being reviewed after "done": its folder, events and
    /// automatic steps, until the user saves or discards it.
    private var taskRecordingAwaitingReview: TaskRecordingAwaitingReview?
    private struct TaskRecordingAwaitingReview {
        let recorder: TaskRecorder
        let recordedEvents: [RecordedTaskEvent]
        /// The automatic steps, replaced by the tidied ones once ready.
        var steps: [RecordedTaskStep]
        /// Skills v2, from the clean-up: what is true when the task is
        /// done, and ways someone might ask for it.
        var goal: String? = nil
        var exampleAsks: [String]? = nil
    }
    private var taskRecordingCleanUpTask: Task<Void, Never>?
    /// The recording pill and the review card.
    let taskRecordingPanelManager = TaskRecordingPanelManager()
    /// True while Clicky is watching; the panel's row shows Stop then.
    @Published private(set) var isRecordingTask: Bool = false {
        didSet {
            // A replay would talk over the recording, so the "Your tasks"
            // card greys out Replay while Clicky watches.
            savedTasksListPanelManager.setReplayAvailable(!isRecordingTask)
        }
    }
    /// The "Your tasks" card (Show me once, part 4). See SavedTasksList.swift.
    let savedTasksListPanelManager = SavedTasksListPanelManager()
    private var hasWiredSavedTasksListCallbacks = false

    private static let playDrawingSoundsUserDefaultsKey = "playDrawingSounds"

    /// Off by default: soft sounds as marks are drawn on screen.
    @Published private(set) var isPlayingDrawingSounds: Bool =
        UserDefaults.standard.bool(forKey: CompanionManager.playDrawingSoundsUserDefaultsKey)

    func setPlayingDrawingSounds(_ isEnabled: Bool) {
        isPlayingDrawingSounds = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.playDrawingSoundsUserDefaultsKey)
    }

    // MARK: Voice settings (settings panel, Voice section)

    /// The voice replies are spoken in ("en_us_Zoey" for Phonon, or a
    /// Paradee voice on macOS 14), and Paradee's backup voice. Each voice
    /// engine saves its own choice in UserDefaults.
    @Published private(set) var selectedReplyVoiceIdentifier: String = ""
    @Published private(set) var selectedBackupVoiceIdentifier: String = ""
    @Published private(set) var replyVoiceOptions: [SpokenVoiceOption] = []
    @Published private(set) var backupVoiceOptions: [SpokenVoiceOption] = []

    /// macOS 15+: Phonon speaks and Paradee is the backup, so there are two
    /// voices to pick. macOS 14: Paradee is the only voice.
    var hasSeparateBackupVoice: Bool {
        speechSynthesisProvider.hasSeparateBackupVoice
    }

    /// Reads the chosen voices and the lists to pick from. Called when the
    /// Voice section appears and when the voice finishes loading (Phonon's
    /// full list is only known then).
    func refreshVoiceSettings() {
        selectedReplyVoiceIdentifier = speechSynthesisProvider.selectedVoiceIdentifier(for: .replyVoice)
        selectedBackupVoiceIdentifier = speechSynthesisProvider.selectedVoiceIdentifier(for: .backupVoice)
        Task { [weak self] in
            guard let self else { return }
            let latestReplyVoiceOptions = await self.speechSynthesisProvider.availableVoiceOptions(for: .replyVoice)
            let latestBackupVoiceOptions = await self.speechSynthesisProvider.availableVoiceOptions(for: .backupVoice)
            if self.replyVoiceOptions != latestReplyVoiceOptions {
                self.replyVoiceOptions = latestReplyVoiceOptions
            }
            if self.backupVoiceOptions != latestBackupVoiceOptions {
                self.backupVoiceOptions = latestBackupVoiceOptions
            }
            // Loading may have reset a saved voice the model doesn't have.
            self.selectedReplyVoiceIdentifier = self.speechSynthesisProvider.selectedVoiceIdentifier(for: .replyVoice)
        }
    }

    /// Picking a voice in the menu uses it from the next sentence on and
    /// says a short line in it, so the choice can be heard right away.
    func chooseVoice(_ spokenVoiceOption: SpokenVoiceOption, for spokenVoiceRole: SpokenVoiceRole) {
        speechSynthesisProvider.setSelectedVoiceIdentifier(spokenVoiceOption.voiceIdentifier, for: spokenVoiceRole)
        refreshVoiceSettings()
        playVoiceSample(for: spokenVoiceRole)
    }

    /// Says a short line in that voice. Skipped while Clicky is listening or
    /// answering, so a sample never cuts off a reply.
    func playVoiceSample(for spokenVoiceRole: SpokenVoiceRole) {
        guard voiceState == .idle else {
            print("🔊 TTS: voice sample skipped, Clicky is busy (\(voiceState))")
            return
        }
        speechSynthesisProvider.playVoiceSample(for: spokenVoiceRole)
    }

    // MARK: Do it for me settings (ComputerActions.swift)

    private static let allowActingInAppsUserDefaultsKey = "allowClickyToUseApps"

    /// On by default: "search for the Dune trailer and play it" makes
    /// Clicky click and type in the user's apps. Off: such requests are
    /// answered out loud like any question.
    @Published private(set) var isActingInAppsAllowed: Bool =
        UserDefaults.standard.object(forKey: CompanionManager.allowActingInAppsUserDefaultsKey) as? Bool ?? true

    func setActingInAppsAllowed(_ isEnabled: Bool) {
        isActingInAppsAllowed = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.allowActingInAppsUserDefaultsKey)
        if !isEnabled {
            stopComputerActionRun(reason: "turned off in the panel", spokenGoodbye: nil)
        }
    }

    /// Fast (the default) or Watch, switched with the pill's pace button
    /// while Clicky works and kept for later runs. See ComputerActionSpeed.swift.
    private(set) var computerActionPace: ComputerActionPace = ComputerActionPace.savedPace()

    /// Read by the overlay when a flight starts: Do it for me in the Fast
    /// pace flies the cursor in about 0.2 s instead of 0.6 to 1.4 s.
    private(set) var isComputerActionCursorFlightFast = false

    func switchComputerActionPace() {
        let switchedPace: ComputerActionPace = computerActionPace == .fast ? .watch : .fast
        computerActionPace = switchedPace
        UserDefaults.standard.set(switchedPace.rawValue, forKey: ComputerActionPace.userDefaultsKey)
        activeComputerActionRun?.pace = switchedPace
        computerActionPanelManager.panelState.paceButtonTitle = switchedPace.switchButtonTitle
        print("🤖 Do it: pace is now \(switchedPace.nameForLogs)")
    }

    /// The request Clicky is carrying out in the user's apps, if any.
    private var activeComputerActionRun: ComputerActionRun? {
        didSet { refreshCursorWorkingInApps() }
    }
    /// The pill at the top of the screen with Stop / Do it.
    private let computerActionPanelManager = ComputerActionPanelManager()
    /// Escape stops a run.
    private var computerActionEscapeKeyMonitor: Any?

    // MARK: Dictation settings (DictationAnywhere.swift)

    /// Which key types what you say into any text field. Right Option by
    /// default; Off turns dictation off.
    @Published private(set) var dictationKeyOption: DictationKeyOption =
        UserDefaults.standard.string(forKey: DictationKeyOption.userDefaultsKey)
            .flatMap(DictationKeyOption.init(rawValue:)) ?? DictationKeyOption.defaultOption

    func setDictationKeyOption(_ newDictationKeyOption: DictationKeyOption) {
        cancelDictationIntoField(reasonForLogs: "dictation key changed")
        dictationKeyOption = newDictationKeyOption
        dictationKeyStateMachine = DictationKeyStateMachine(keyOption: newDictationKeyOption)
        UserDefaults.standard.set(newDictationKeyOption.rawValue, forKey: DictationKeyOption.userDefaultsKey)
    }

    private static let polishDictationWithAIUserDefaultsKey = "polishDictationWithAI"

    /// Off by default: plain dictation is cleaned up on the Mac only. On:
    /// the words also go to the chosen model (text only) to fix grammar
    /// and drop false starts before they are typed.
    @Published private(set) var isPolishingDictationWithAI: Bool =
        UserDefaults.standard.bool(forKey: CompanionManager.polishDictationWithAIUserDefaultsKey)

    func setPolishingDictationWithAI(_ isEnabled: Bool) {
        isPolishingDictationWithAI = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.polishDictationWithAIUserDefaultsKey)
    }

    /// True from the moment the dictation key starts listening until the
    /// text is typed (or the dictation is dropped).
    @Published private(set) var isDictatingIntoField: Bool = false

    // MARK: - Typed Questions And Chat History (state)

    /// Every question and answer, spoken or typed, shown at the top of the
    /// menu bar panel. Text only, kept on this Mac. See CompanionChatHistory.swift.
    let companionChatHistory = CompanionChatHistoryStore()

    /// Bumped to put the cursor in the panel's typing box (a double tap of
    /// the left Control key). See TypedQuestionCard.swift.
    @Published private(set) var typedQuestionFieldFocusRequestCount: Int = 0

    private var leftControlDoubleTapCancellable: AnyCancellable?

    private static let speakTypedAnswersUserDefaultsKey = "speakTypedAnswersAloud"

    /// Off by default: typing usually means Clicky shouldn't talk (a
    /// meeting, a call), so typed answers only show in the panel. Spoken
    /// questions are always answered out loud.
    @Published private(set) var isSpeakingTypedAnswers: Bool =
        UserDefaults.standard.bool(forKey: CompanionManager.speakTypedAnswersUserDefaultsKey)

    /// True from a typed question until the next push-to-talk press.
    private var lastQuestionWasTyped: Bool = false

    /// Which page the menu bar panel shows: the chat (always what opens
    /// when the icon is clicked) or Settings, which slides in over it.
    /// MenuBarPanelManager puts it back to the chat when the panel closes.
    @Published var menuBarPanelPage: MenuBarPanelPage = .chat

    /// The highlight drawn during the last push-to-talk, waiting for its
    /// transcript. Nil when the mouse barely moved (a normal question).
    private var pendingScreenHighlightGesture: ScreenHighlightGesture?

    /// Accessibility text read under the highlight right at key release,
    /// before the user moves on, off the main thread.
    private var pendingHighlightAccessibilityTextTask: Task<[String], Never>?

    private static let alwaysSendAllScreensUserDefaultsKey = "alwaysSendAllScreens"

    /// When on, every display is sent in full on every question, the way
    /// Clicky worked before the screen decision step. Off by default.
    @Published private(set) var isAlwaysSendingAllScreens: Bool = UserDefaults.standard.bool(forKey: CompanionManager.alwaysSendAllScreensUserDefaultsKey)

    func setAlwaysSendingAllScreens(_ isEnabled: Bool) {
        isAlwaysSendingAllScreens = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.alwaysSendAllScreensUserDefaultsKey)
    }

    /// The strip at the bottom of the screen that shows the images sent
    /// with each question. See SentScreenImagesPreviewPanelManager.swift.
    let sentScreenImagesPreviewPanelManager = SentScreenImagesPreviewPanelManager()

    private static let sentScreenImagesReviewModeUserDefaultsKey = "sentScreenImagesReviewMode"

    /// Whether the strip of sent images is shown, and whether it waits for
    /// the user's Send. "Show while sending" by default.
    @Published private(set) var sentScreenImagesReviewMode: SentScreenImagesReviewMode = CompanionManager.loadSentScreenImagesReviewMode()

    func setSentScreenImagesReviewMode(_ reviewMode: SentScreenImagesReviewMode) {
        sentScreenImagesReviewMode = reviewMode
        UserDefaults.standard.set(reviewMode.rawValue, forKey: Self.sentScreenImagesReviewModeUserDefaultsKey)
        if reviewMode == .off {
            sentScreenImagesPreviewPanelManager.hidePreviewNow()
        }
    }

    private static func loadSentScreenImagesReviewMode() -> SentScreenImagesReviewMode {
        guard let savedRawValue = UserDefaults.standard.string(forKey: sentScreenImagesReviewModeUserDefaultsKey),
              let savedReviewMode = SentScreenImagesReviewMode(rawValue: savedRawValue) else {
            return .showWhileSending
        }
        return savedReviewMode
    }

    /// "Ask before sending": the question waiting for the user's Send in
    /// the strip, resumed with the images they approved.
    private var pendingScreenImagesApprovalContinuation: CheckedContinuation<PreparedCompanionQuestion, Error>?

    /// The question whose answer is the last entry in the conversation
    /// history, so asking it again with other images replaces that answer.
    private var lastAnsweredCompanionQuestionIdentifier: UUID?

    /// True when all three required permissions (accessibility, screen recording,
    /// microphone) are granted. Used by the panel to show a single "all good" state.
    var allPermissionsGranted: Bool {
        hasAccessibilityPermission && hasScreenRecordingPermission && hasMicrophonePermission && hasScreenContentPermission
    }

    /// Whether the blue cursor overlay is currently visible on screen.
    /// Used by the panel to show accurate status text ("Active" vs "Ready").
    @Published private(set) var isOverlayVisible: Bool = false

    /// The model chosen for the selected provider. Each provider remembers
    /// its own choice in UserDefaults.
    @Published var selectedModel: String = CompanionManager.loadSelectedModel(for: CompanionManager.loadSelectedChatProviderKind())

    func setSelectedModel(_ model: String) {
        selectedModel = model
        UserDefaults.standard.set(model, forKey: selectedChatProviderKind.selectedModelUserDefaultsKey)
    }

    /// True while macOS has hidden the mouse pointer because the user is
    /// typing. The blue cursor hides too, so it doesn't sit over the text
    /// on its own. macOS has no public way to ask whether the pointer is
    /// hidden (CGCursorIsVisible is deprecated and no longer works), so
    /// Clicky follows the same rule macOS uses: a typed key hides the
    /// pointer, and the next mouse movement shows it again.
    @Published private(set) var isSystemPointerHiddenWhileTyping = false

    /// Global key and mouse monitors behind isSystemPointerHiddenWhileTyping.
    /// Reading other apps' key presses needs the Accessibility permission,
    /// which Clicky already requires. Only the fact that a key was pressed
    /// is used; which key it was is never read or stored.
    private var systemPointerHidingMonitors: [Any] = []

    /// True while a full-screen app (a full-screen YouTube or QuickTime
    /// video, for example) has most likely hidden the pointer because the
    /// mouse sat still. Video players hide it after about 2 to 3 seconds,
    /// and again there's no API to ask, so Clicky applies the same rule but
    /// only when the window under the mouse fills its whole display. In
    /// normal windows the blue cursor stays, so it doesn't vanish while the
    /// user is just reading.
    @Published private(set) var isSystemPointerHiddenWhileIdleInFullScreen = false

    /// The blue cursor hides whenever macOS has most likely hidden the
    /// pointer, for either reason.
    var isSystemPointerLikelyHidden: Bool {
        isSystemPointerHiddenWhileTyping || isSystemPointerHiddenWhileIdleInFullScreen
    }

    private static let mouseStillDurationBeforeFullScreenHideInSeconds: TimeInterval = 3
    private var lastMouseMovementDate = Date()
    private var fullScreenIdleCheckTimer: Timer?

    private func startFollowingSystemPointerHiding() {
        guard systemPointerHidingMonitors.isEmpty else { return }

        if let keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] keyDownEvent in
            // Shortcuts like Command+Tab or Control+arrow don't hide the
            // pointer in macOS, so they don't hide the blue cursor either.
            let shortcutModifiers: NSEvent.ModifierFlags = [.command, .control]
            guard keyDownEvent.modifierFlags.intersection(shortcutModifiers).isEmpty else { return }
            // Keys Clicky presses itself while acting in an app don't count.
            guard keyDownEvent.cgEvent?.getIntegerValueField(.eventSourceUserData) != ComputerActionPerformer.syntheticEventTag else { return }
            guard let self, !self.isSystemPointerHiddenWhileTyping else { return }
            self.isSystemPointerHiddenWhileTyping = true
        }) {
            systemPointerHidingMonitors.append(keyDownMonitor)
        }

        let mouseMovementEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let mouseMovedMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMovementEvents, handler: { [weak self] _ in
            guard let self else { return }
            self.lastMouseMovementDate = Date()
            if self.isSystemPointerHiddenWhileTyping {
                self.isSystemPointerHiddenWhileTyping = false
            }
            if self.isSystemPointerHiddenWhileIdleInFullScreen {
                self.isSystemPointerHiddenWhileIdleInFullScreen = false
            }
        }) {
            systemPointerHidingMonitors.append(mouseMovedMonitor)
        }

        // Twice a second, check whether the mouse has been still long enough
        // over a full-screen window for a video player to hide the pointer.
        lastMouseMovementDate = Date()
        let newFullScreenIdleCheckTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkWhetherFullScreenAppHidThePointer()
            }
        }
        RunLoop.main.add(newFullScreenIdleCheckTimer, forMode: .common)
        fullScreenIdleCheckTimer = newFullScreenIdleCheckTimer
    }

    private func checkWhetherFullScreenAppHidThePointer() {
        guard !isSystemPointerHiddenWhileIdleInFullScreen else { return }
        // Only while Clicky is idle, so it never vanishes mid-answer.
        guard voiceState == .idle else { return }
        let mouseStillDuration = Date().timeIntervalSince(lastMouseMovementDate)
        guard mouseStillDuration >= Self.mouseStillDurationBeforeFullScreenHideInSeconds else { return }

        // Check (and log) once per still period, not twice a second.
        guard lastFullScreenCheckMouseMovementDate != lastMouseMovementDate else { return }
        lastFullScreenCheckMouseMovementDate = lastMouseMovementDate

        let fullScreenCheck = Self.checkForFullScreenWindowUnderMouse()
        print("🙈 Pointer hide check after \(Int(mouseStillDuration)) s still: \(fullScreenCheck.descriptionForLogs)")
        guard fullScreenCheck.isFullScreen else { return }
        isSystemPointerHiddenWhileIdleInFullScreen = true
    }

    /// The mouse-movement time the full-screen check last ran for.
    private var lastFullScreenCheckMouseMovementDate: Date?

    private struct FullScreenWindowCheck {
        let isFullScreen: Bool
        let descriptionForLogs: String
    }

    /// Whether the topmost normal app window under the mouse is full screen.
    /// First asks the app through Accessibility ("AXFullScreen", true for
    /// macOS full-screen mode, which is what YouTube full screen in a
    /// browser uses). Falls back to comparing the window's size with its
    /// display, allowing for the camera notch: on notched MacBooks a
    /// full-screen window starts below the notch, not at the very top.
    private static func checkForFullScreenWindowUnderMouse() -> FullScreenWindowCheck {
        // Core Graphics global coordinates (top-left origin), the same
        // space the window list uses.
        guard let mouseLocationInCoreGraphicsCoordinates = CGEvent(source: nil)?.location else {
            return FullScreenWindowCheck(isFullScreen: false, descriptionForLogs: "no mouse location")
        }

        var displayUnderMouse: CGDirectDisplayID = 0
        var matchingDisplayCount: UInt32 = 0
        guard CGGetDisplaysWithPoint(mouseLocationInCoreGraphicsCoordinates, 1, &displayUnderMouse, &matchingDisplayCount) == .success,
              matchingDisplayCount > 0 else {
            return FullScreenWindowCheck(isFullScreen: false, descriptionForLogs: "no display under the mouse")
        }
        let displayBounds = CGDisplayBounds(displayUnderMouse)

        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return FullScreenWindowCheck(isFullScreen: false, descriptionForLogs: "no window list")
        }
        let clickyProcessIdentifier = ProcessInfo.processInfo.processIdentifier

        // The list is ordered front to back, so the first normal window
        // under the mouse is the one the user sees there.
        for windowInfo in windowInfoList {
            guard let windowLayer = windowInfo[kCGWindowLayer as String] as? Int, windowLayer == 0 else { continue }
            guard let owningProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? Int32,
                  owningProcessIdentifier != clickyProcessIdentifier else { continue }
            guard let windowBoundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let windowBounds = CGRect(dictionaryRepresentation: windowBoundsDictionary as CFDictionary),
                  windowBounds.contains(mouseLocationInCoreGraphicsCoordinates) else { continue }

            let owningApplicationName = windowInfo[kCGWindowOwnerName as String] as? String ?? "unknown app"
            let isInMacOSFullScreenMode = isFocusedWindowInFullScreenMode(ofApplicationWithProcessIdentifier: owningProcessIdentifier)

            // Height the camera notch takes at the top of this display (0
            // on displays without one).
            let notchHeightInPoints = NSScreen.screens.first(where: { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayUnderMouse
            })?.safeAreaInsets.top ?? 0
            let toleranceInPoints: CGFloat = 2
            let coversWholeDisplay = windowBounds.minX <= displayBounds.minX + toleranceInPoints
                && windowBounds.minY <= displayBounds.minY + notchHeightInPoints + toleranceInPoints
                && windowBounds.maxX >= displayBounds.maxX - toleranceInPoints
                && windowBounds.maxY >= displayBounds.maxY - toleranceInPoints

            let descriptionForLogs = "\(owningApplicationName), AXFullScreen=\(isInMacOSFullScreenMode.map { String($0) } ?? "unknown"), window \(Int(windowBounds.width))x\(Int(windowBounds.height)) at y=\(Int(windowBounds.minY)), display \(Int(displayBounds.width))x\(Int(displayBounds.height)), notch \(Int(notchHeightInPoints))"
            // A notch-sized gap only counts in full-screen mode, because a
            // maximized normal window also starts below the menu bar there.
            let isFullScreen = (isInMacOSFullScreenMode ?? false)
                || (coversWholeDisplay && (notchHeightInPoints == 0 || isInMacOSFullScreenMode == nil))
            return FullScreenWindowCheck(isFullScreen: isFullScreen, descriptionForLogs: descriptionForLogs)
        }
        return FullScreenWindowCheck(isFullScreen: false, descriptionForLogs: "no app window under the mouse")
    }

    /// Reads "AXFullScreen" from the app's focused window. Nil when the app
    /// doesn't answer (no Accessibility permission, or it doesn't support it).
    private static func isFocusedWindowInFullScreenMode(ofApplicationWithProcessIdentifier processIdentifier: Int32) -> Bool? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, 0.1)

        var focusedWindowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXFocusedWindowAttribute as CFString, &focusedWindowValue) == .success,
              let focusedWindowValue,
              CFGetTypeID(focusedWindowValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let focusedWindowElement = focusedWindowValue as! AXUIElement

        var fullScreenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedWindowElement, "AXFullScreen" as CFString, &fullScreenValue) == .success else {
            return nil
        }
        return (fullScreenValue as? Bool) ?? (fullScreenValue as? NSNumber)?.boolValue
    }

    /// User preference for whether the Clicky cursor should be shown.
    /// When toggled off, the overlay is hidden and push-to-talk is disabled.
    /// Persisted to UserDefaults so the choice survives app restarts.
    @Published var isClickyCursorEnabled: Bool = UserDefaults.standard.object(forKey: "isClickyCursorEnabled") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "isClickyCursorEnabled")

    func setClickyCursorEnabled(_ enabled: Bool) {
        isClickyCursorEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "isClickyCursorEnabled")
        transientHideTask?.cancel()
        transientHideTask = nil

        if enabled {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        } else {
            overlayWindowManager.hideOverlay()
            isOverlayVisible = false
        }
    }

    /// Whether the user has completed onboarding at least once. Persisted
    /// to UserDefaults so the Start button only appears on first launch.
    var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") }
        set { UserDefaults.standard.set(newValue, forKey: "hasCompletedOnboarding") }
    }

    /// True when the selected provider can answer right now: signed in to
    /// ChatGPT with plan usage allowed, or an API key saved. The tour's
    /// "Continue" waits for this.
    var isSelectedChatProviderReady: Bool {
        switch selectedChatProviderKind {
        case .chatGPTSignIn:
            return chatGPTSignInManager.isSignedIn && chatGPTSignInManager.isPlanUsageEnabled
        case .openAIAPIKey, .anthropicAPIKey, .geminiAPIKey:
            return providerKindsWithSavedAPIKey.contains(selectedChatProviderKind)
        case .clickyWorker:
            return true
        }
    }

    func start() {
        refreshAllPermissions()
        print("🔑 Clicky start — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), screenContent: \(hasScreenContentPermission), onboarded: \(hasCompletedOnboarding)")
        startPermissionPolling()
        bindVoiceStateObservation()
        bindAudioPowerLevel()
        bindShortcutTransitions()
        bindDictationKeyboardEvents()
        bindChatGPTSignInStateObservation()
        startFollowingSystemPointerHiding()
        bindLeftControlDoubleTaps()
        startWatchingBoardPictureClicks()
        // Eagerly touch the Worker client so its TLS warmup handshake
        // completes before the first question. Only needed when the Worker
        // is the selected provider.
        if selectedChatProviderKind == .clickyWorker {
            _ = workerClaudeAPI
        }

        // Start loading the on-device voice model now (downloading it on
        // first launch) so the first spoken reply doesn't wait on it.
        speechSynthesisProvider.onPreparationStateChanged = { [weak self] in
            self?.mirrorVoicePreparationState()
        }
        speechSynthesisProvider.prepareInBackground()

        // Embed the screen decision example phrases now, right after launch,
        // instead of during the first question.
        Task {
            screenContextDecider.intentClassifier.prepareIfNeeded()
        }

        // If the user already completed onboarding AND all permissions are
        // still granted, show the cursor overlay immediately. If permissions
        // were revoked (e.g. signing change), don't show the cursor — the
        // panel will show the permissions UI instead.
        if hasCompletedOnboarding && allPermissionsGranted && isClickyCursorEnabled {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
    }

    /// Shows the blue cursor overlay for the tour's show-off and practice,
    /// before onboarding is marked finished.
    func showCursorOverlayForOnboarding() {
        guard !isOverlayVisible || !overlayWindowManager.isShowingOverlay() else { return }
        overlayWindowManager.hasShownOverlayBefore = true
        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
        isOverlayVisible = true
    }

    /// Stops the drawing of the current reply and fades out its marks
    /// (a new question is starting).
    func stopScreenDrawingAndEraseMarks() {
        activeScreenDrawingConductor?.cancel()
        activeScreenDrawingConductor = nil
        // A walkthrough target kept its ring up; let this erase go through.
        screenDrawingCanvas.keepsMarksUntilErased = false
        screenDrawingCanvas.eraseAllMarks()
        activePageTour?.stopWatchingForUserScrolls()
        activePageTour = nil
    }

    /// Spoken while the page is read ahead (several seconds with nothing
    /// else happening). The answer's own voice replaces it.
    private func speakPageTourReadingNotice() {
        let noticeSpeechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: {})
        noticeSpeechStream.pushText("one sec, i'm scrolling through the whole page first.")
        noticeSpeechStream.finishInput()
    }

    /// The user scrolled during a page tour: the marks would no longer sit
    /// on what they point at, so the tour stops (like pressing the hotkey).
    private func stopPageTourBecauseUserScrolled() {
        print("📜 Page tour: you scrolled, so the tour stopped")
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        clearDetectedElementLocation()
        stopScreenDrawingAndEraseMarks()
        voiceState = .idle
        scheduleTransientHideIfNeeded()
    }

    func clearDetectedElementLocation() {
        detectedElementScreenLocation = nil
        detectedElementDisplayFrame = nil
        detectedElementBubbleText = nil
    }

    func stop() {
        globalPushToTalkShortcutMonitor.stop()
        buddyDictationManager.cancelCurrentDictation()
        overlayWindowManager.hideOverlay()
        transientHideTask?.cancel()

        currentResponseTask?.cancel()
        currentResponseTask = nil
        shortcutTransitionCancellable?.cancel()
        voiceStateCancellable?.cancel()
        audioPowerCancellable?.cancel()
        accessibilityCheckTimer?.invalidate()
        accessibilityCheckTimer = nil
    }

    func refreshAllPermissions() {
        let previouslyHadAccessibility = hasAccessibilityPermission
        let previouslyHadScreenRecording = hasScreenRecordingPermission
        let previouslyHadMicrophone = hasMicrophonePermission
        let previouslyHadAll = allPermissionsGranted

        let currentlyHasAccessibility = WindowPositionManager.hasAccessibilityPermission()
        hasAccessibilityPermission = currentlyHasAccessibility

        if currentlyHasAccessibility {
            globalPushToTalkShortcutMonitor.start()
        } else {
            globalPushToTalkShortcutMonitor.stop()
        }

        hasScreenRecordingPermission = WindowPositionManager.hasScreenRecordingPermission()

        let micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMicrophonePermission = micAuthStatus == .authorized

        // Also checked on the same timer, in case a change was missed.
        mirrorVoicePreparationState()

        // Debug: log permission state on changes
        if previouslyHadAccessibility != hasAccessibilityPermission
            || previouslyHadScreenRecording != hasScreenRecordingPermission
            || previouslyHadMicrophone != hasMicrophonePermission {
            print("🔑 Permissions — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), screenContent: \(hasScreenContentPermission)")
        }

        // Track individual permission grants as they happen
        if !previouslyHadAccessibility && hasAccessibilityPermission {
            ClickyAnalytics.trackPermissionGranted(permission: "accessibility")
        }
        if !previouslyHadScreenRecording && hasScreenRecordingPermission {
            ClickyAnalytics.trackPermissionGranted(permission: "screen_recording")
        }
        if !previouslyHadMicrophone && hasMicrophonePermission {
            ClickyAnalytics.trackPermissionGranted(permission: "microphone")
        }
        // Screen content permission is persisted — once the user has approved the
        // SCShareableContent picker, we don't need to re-check it.
        if !hasScreenContentPermission {
            hasScreenContentPermission = UserDefaults.standard.bool(forKey: "hasScreenContentPermission")
        }

        if !previouslyHadAll && allPermissionsGranted {
            ClickyAnalytics.trackAllPermissionsGranted()
        }
    }

    /// Triggers the macOS screen content picker by performing a dummy
    /// screenshot capture. Once the user approves, we persist the grant
    /// so they're never asked again during onboarding.
    @Published private(set) var isRequestingScreenContent = false

    func requestScreenContentPermission() {
        guard !isRequestingScreenContent else { return }
        isRequestingScreenContent = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    await MainActor.run { isRequestingScreenContent = false }
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = 320
                config.height = 240
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                // Verify the capture actually returned real content — a 0x0 or
                // fully-empty image means the user denied the prompt.
                let didCapture = image.width > 0 && image.height > 0
                print("🔑 Screen content capture result — width: \(image.width), height: \(image.height), didCapture: \(didCapture)")
                await MainActor.run {
                    isRequestingScreenContent = false
                    guard didCapture else { return }
                    hasScreenContentPermission = true
                    UserDefaults.standard.set(true, forKey: "hasScreenContentPermission")
                    ClickyAnalytics.trackPermissionGranted(permission: "screen_content")

                    // If onboarding was already completed, show the cursor overlay now
                    if hasCompletedOnboarding && allPermissionsGranted && !isOverlayVisible && isClickyCursorEnabled {
                        overlayWindowManager.hasShownOverlayBefore = true
                        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
                        isOverlayVisible = true
                    }
                }
            } catch {
                print("⚠️ Screen content permission request failed: \(error)")
                await MainActor.run { isRequestingScreenContent = false }
            }
        }
    }

    // MARK: - Private

    /// Polls all permissions frequently so the UI updates live after the
    /// user grants them in System Settings. Screen Recording is the exception —
    /// macOS requires an app restart for that one to take effect.
    private func startPermissionPolling() {
        accessibilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    private func bindAudioPowerLevel() {
        audioPowerCancellable = buddyDictationManager.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] powerLevel in
                self?.currentAudioPowerLevel = powerLevel
            }
    }

    private func bindVoiceStateObservation() {
        voiceStateCancellable = buddyDictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(
                buddyDictationManager.$isFinalizingTranscript,
                buddyDictationManager.$isPreparingToRecord
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording, isFinalizing, isPreparing in
                guard let self else { return }
                // Don't override .responding — the AI response pipeline
                // manages that state directly until streaming finishes.
                guard self.voiceState != .responding else { return }

                if isFinalizing {
                    self.voiceState = .processing
                } else if isRecording {
                    self.voiceState = .listening
                } else if isPreparing {
                    self.voiceState = .processing
                } else {
                    self.voiceState = .idle
                    // If the user pressed and released the hotkey without
                    // saying anything, no response task runs — schedule the
                    // transient hide here so the overlay doesn't get stuck.
                    // Only do this when no response is in flight, otherwise
                    // the brief idle gap between recording and processing
                    // would prematurely hide the overlay.
                    if self.currentResponseTask == nil {
                        self.scheduleTransientHideIfNeeded()
                    }
                }
            }
    }

    private func bindShortcutTransitions() {
        shortcutTransitionCancellable = globalPushToTalkShortcutMonitor
            .shortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                self?.handleShortcutTransition(transition)
            }
    }

    private func handleShortcutTransition(_ transition: BuddyPushToTalkShortcut.ShortcutTransition) {
        switch transition {
        case .pressed:
            guard !buddyDictationManager.isDictationInProgress else { return }
            // Not while the user is reading a setup step of the tour or
            // watching Clicky show off (the practice steps do use it).
            guard !onboardingTour.isBlockingPushToTalk else { return }
            // While teaching a task, this speech comes through push-to-talk,
            // so the always-on listener skips it (no double notes).
            taskRecordingNarrationListener?.setPushToTalkHeld(true)

            // Cancel any pending transient hide so the overlay stays visible
            transientHideTask?.cancel()
            transientHideTask = nil

            // If the cursor is hidden, bring it back transiently for this interaction
            if !isClickyCursorEnabled && !isOverlayVisible {
                overlayWindowManager.hasShownOverlayBefore = true
                overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
                isOverlayVisible = true
            }

            // Dismiss the menu bar panel so it doesn't cover the screen
            NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)

            // Cancel any in-progress response and TTS from a previous utterance
            currentResponseTask?.cancel()
            companionChatHistory.markUnfinishedAnswersStopped()
            lastQuestionWasTyped = false
            sentScreenImagesPreviewPanelManager.hidePreviewNow()
            pendingScreenContextSnapshotTask?.cancel()
            pendingScreenContextSnapshotTask = nil
            pendingSensitiveScreenAreasTask?.cancel()
            pendingSensitiveScreenAreasTask = nil
            pendingScreenHighlightGesture = nil
            pendingHighlightAccessibilityTextTask?.cancel()
            pendingHighlightAccessibilityTextTask = nil
            speechSynthesisProvider.stopPlayback()
            clearDetectedElementLocation()
            stopScreenDrawingAndEraseMarks()

            // Talking to Clicky means the blue cursor (and its waveform)
            // must show, even if the user was typing just before.
            isSystemPointerHiddenWhileTyping = false
            isSystemPointerHiddenWhileIdleInFullScreen = false

            // Follow the mouse while the shortcut is held, so moving it
            // around something marks it (no click needed). Also clears the
            // previous question's trail.
            screenHighlightGestureRecorder.startRecording()

            // Open the connection to the chat model now, while the user
            // talks, so the question doesn't wait on a TLS handshake after
            // they let go (an idea from Freefall; ChatRequestSpeedups.swift).
            currentQuestionTimingLog = nil
            (try? makeChatProviderForCurrentSelection())?.warmUpConnection()

            ClickyAnalytics.trackPushToTalkStarted()

            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = Task {
                await buddyDictationManager.startPushToTalkFromKeyboardShortcut(
                    currentDraftText: "",
                    updateDraftText: { _ in
                        // Partial transcripts are hidden (waveform-only UI)
                    },
                    submitDraftText: { [weak self] finalTranscript in
                        self?.currentQuestionTimingLog?.markStageFinished("transcript")
                        self?.lastTranscript = finalTranscript
                        print("🗣️ Companion received transcript: \(finalTranscript)")
                        ClickyAnalytics.trackUserMessageSent(transcript: finalTranscript)
                        self?.answerOrWriteIntoFocusedField(transcript: finalTranscript)
                    }
                )
            }
        case .released:
            // Cancel the pending start task in case the user released the shortcut
            // before the async startPushToTalk had a chance to begin recording.
            // Without this, a quick press-and-release drops the release event and
            // leaves the waveform overlay stuck on screen indefinitely.
            ClickyAnalytics.trackPushToTalkReleased()
            taskRecordingNarrationListener?.setPushToTalkHeld(false)
            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = nil

            // Capture the screens and window list now, while speech-to-text
            // finishes, so the answer doesn't wait on the capture. Only when
            // a recording is actually running (a quick tap produces no
            // transcript, so nothing would use the capture).
            let screenHighlightGesture = screenHighlightGestureRecorder.stopRecording()
            if buddyDictationManager.isDictationInProgress {
                let questionTimingLog = QuestionTimingLog(startDescription: "letting go of the keys")
                currentQuestionTimingLog = questionTimingLog
                let neverSendEntries = neverSendListEntries
                let screenContextSnapshotTask = Task {
                    let screenContextSnapshot = try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendEntries)
                    questionTimingLog.markStageFinished("screens captured")
                    return screenContextSnapshot
                }
                pendingScreenContextSnapshotTask = screenContextSnapshotTask

                // Look for secrets on those screens right away too.
                if isHidingSensitiveInfoBeforeSending {
                    pendingSensitiveScreenAreasTask = Task {
                        guard let screenContextSnapshot = try? await screenContextSnapshotTask.value else { return [] }
                        let sensitiveScreenAreas = await Self.findSensitiveScreenAreas(in: screenContextSnapshot)
                        questionTimingLog.markStageFinished("secrets check")
                        return sensitiveScreenAreas
                    }
                }

                // If the user marked something, read the text under the
                // mark now, while that window is still in front.
                pendingScreenHighlightGesture = screenHighlightGesture
                if let screenHighlightGesture {
                    print("🖍️ Highlight: \(screenHighlightGesture.gestureSentence)")
                    // The mark goes into the screenshot, so on screen it is
                    // only a fading paint trail, like HeyClicky: let the last
                    // bit fade out instead of holding it.
                    screenHighlightGestureRecorder.clearTrailAfterItFades()
                    let trailPointsInCoreGraphicsCoordinates = screenHighlightGesture.samplePointsInCoreGraphicsCoordinates
                    pendingHighlightAccessibilityTextTask = Task {
                        // Never read text out of a window that was left out
                        // of the capture (never send list, private window),
                        // so wait for the capture to know which those are.
                        let leftOutWindowFrames = (try? await screenContextSnapshotTask.value)?
                            .windowsLeftOutOfCapture
                            .map(\.frameInCoreGraphicsCoordinates) ?? []
                        return await Task.detached(priority: .userInitiated) {
                            let accessibilitySamplePoints = ScreenHighlightTextReader.makeAccessibilitySamplePoints(
                                trailPointsInCoreGraphicsCoordinates: trailPointsInCoreGraphicsCoordinates
                            ).filter { samplePoint in
                                !leftOutWindowFrames.contains { leftOutWindowFrame in leftOutWindowFrame.contains(samplePoint) }
                            }
                            return ScreenHighlightTextReader.readAccessibilityText(
                                atSamplePointsInCoreGraphicsCoordinates: accessibilitySamplePoints
                            )
                        }.value
                    }
                }
            } else if screenHighlightGesture != nil {
                // A quick tap produces no question, so drop the trail.
                screenHighlightGestureRecorder.clearTrailNow()
            }

            buddyDictationManager.stopPushToTalkFromKeyboardShortcut()
        case .none:
            break
        }
    }

    // MARK: - Dictation Into Any Text Field (DictationAnywhere.swift)

    private func bindDictationKeyboardEvents() {
        dictationKeyboardEventCancellable = globalPushToTalkShortcutMonitor
            .dictationKeyboardEventPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dictationKeyboardEvent in
                self?.handleDictationKeyboardEvent(dictationKeyboardEvent)
            }
    }

    private func handleDictationKeyboardEvent(_ dictationKeyboardEvent: DictationKeyboardEvent) {
        guard dictationKeyOption != .off else { return }

        let dictationKeyAction = dictationKeyStateMachine.handle(dictationKeyboardEvent)
        switch dictationKeyAction {
        case .none:
            break
        case .startListening:
            startDictationIntoField()
        case .finishListening:
            finishDictationIntoField(reasonForLogs: "key released")
        case .cancelListening:
            cancelDictationIntoField(reasonForLogs: "quick tap or shortcut")
        case .startHandsFreeListening:
            print("⌨️ Dictation: hands-free (tap \(dictationKeyOption.spokenOrWrittenName) again to type it)")
            startDictationIntoField()
            handsFreeDictationTimeLimitTask?.cancel()
            handsFreeDictationTimeLimitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self, self.dictationKeyStateMachine.isListeningHandsFree else { return }
                self.dictationKeyStateMachine.reset()
                self.finishDictationIntoField(reasonForLogs: "hands-free time limit (2 min)")
            }
        case .finishHandsFreeListening:
            handsFreeDictationTimeLimitTask?.cancel()
            handsFreeDictationTimeLimitTask = nil
            finishDictationIntoField(reasonForLogs: "hands-free tap")
        }
    }

    private func startDictationIntoField() {
        // Push-to-talk, a walkthrough's voice command or another dictation
        // already has the microphone.
        guard !buddyDictationManager.isDictationInProgress else { return }
        guard !onboardingTour.isBlockingPushToTalk else { return }
        guard !isRecordingTask else { return }

        dictationTextWritingTask?.cancel()
        dictationTextWritingTask = nil
        isDictatingIntoField = true

        // Clicky's voice would be heard and typed.
        speechSynthesisProvider.stopPlayback()

        // Show the blue cursor's waveform while listening, like push-to-talk.
        transientHideTask?.cancel()
        transientHideTask = nil
        if !isClickyCursorEnabled && !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
        isSystemPointerHiddenWhileTyping = false

        dictationFocusedFieldTask = Task.detached(priority: .userInitiated) {
            FocusedTextFieldReader.readFocusedTextField()
        }

        pendingDictationStartTask?.cancel()
        pendingDictationStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.buddyDictationManager.startPushToTalkFromKeyboardShortcut(
                currentDraftText: "",
                updateDraftText: { _ in },
                submitDraftText: { [weak self] finalTranscript in
                    self?.typeDictatedTranscript(finalTranscript)
                }
            )
        }
    }

    private func finishDictationIntoField(reasonForLogs: String) {
        guard isDictatingIntoField else { return }
        pendingDictationStartTask = nil
        print("⌨️ Dictation: listening ended (\(reasonForLogs))")
        buddyDictationManager.stopPushToTalkFromKeyboardShortcut()
        // Nothing heard means no transcript and no callback.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.isDictatingIntoField,
                  !self.buddyDictationManager.isDictationInProgress,
                  self.dictationTextWritingTask == nil else { return }
            self.isDictatingIntoField = false
        }
    }

    private func cancelDictationIntoField(reasonForLogs: String) {
        guard isDictatingIntoField else { return }
        print("⌨️ Dictation: dropped (\(reasonForLogs))")
        replyBoxOpeningTask?.cancel()
        replyBoxOpeningTask = nil
        pendingDictationStartTask?.cancel()
        pendingDictationStartTask = nil
        handsFreeDictationTimeLimitTask?.cancel()
        handsFreeDictationTimeLimitTask = nil
        dictationTextWritingTask?.cancel()
        dictationTextWritingTask = nil
        dictationFocusedFieldTask?.cancel()
        dictationFocusedFieldTask = nil
        buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        isDictatingIntoField = false
    }

    /// "Write a reply to this email" said with push-to-talk while a text
    /// field has focus is written into that field, like the dictation key
    /// does, instead of being answered out loud. Anything else, or no
    /// text field in focus, is a normal question.
    private func answerOrWriteIntoFocusedField(transcript: String, checksInstantCommands: Bool = true) {
        // While Clicky is acting in an app, what the user says belongs to
        // that run: "yes", "stop", or a correction.
        if let activeComputerActionRun {
            discardPendingKeyReleaseCaptures()
            handleSpeechDuringComputerActionRun(transcript, run: activeComputerActionRun)
            return
        }

        let isNotBusyWithAnotherMode = activeTaskRecorder == nil
            && activeClickAlongWalkthrough == nil
            && activeTaskReplay == nil

        // "Scroll down", "next tab", "open Safari": done right away, with
        // no model call and nothing uploaded (InstantCommands.swift, from
        // Freefall). If it can't be done here (no such app, not a
        // browser, no recent scroll), the words go on as usual below.
        if checksInstantCommands,
           isNotBusyWithAnotherMode,
           isActingInAppsAllowed,
           pendingScreenHighlightGesture == nil,
           let instantCommand = InstantCommandParser.instantCommand(forTranscript: transcript) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if await self.performInstantCommand(instantCommand) {
                    self.finishInstantCommand(instantCommand, transcript: transcript)
                } else {
                    print("⚡ Instant command: couldn't \(instantCommand.shortDescription) here, asking the model instead")
                    self.answerOrWriteIntoFocusedField(transcript: transcript, checksInstantCommands: false)
                }
            }
            return
        }

        let mightBeWriteRequest = isNotBusyWithAnotherMode
            && DictationWriteRequestDetector.isPushToTalkWriteRequest(transcript)
        // "Search for the Dune trailer and play it": do it in the apps.
        // Never with a highlight (that's a question about the marked part).
        let mightBeActionRequest = isNotBusyWithAnotherMode
            && isActingInAppsAllowed
            && pendingScreenHighlightGesture == nil
            && !TaskRecordingVoiceCommand.isAskingToStartRecording(transcript)
            && ComputerActionRequestDetector.isActionRequest(transcript)
        guard mightBeWriteRequest || mightBeActionRequest else {
            sendTranscriptToClaudeWithScreenshot(transcript: transcript)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let focusedField = await Task.detached(priority: .userInitiated) {
                FocusedTextFieldReader.readFocusedTextField()
            }.value
            let isWritingIntoFocusedField = mightBeWriteRequest
                && focusedField?.acceptsText == true
                && focusedField?.isSecureTextField != true
            if !isWritingIntoFocusedField, mightBeActionRequest || ReplyRequestDetector.isReplyRequest(transcript) {
                if self.isActingInAppsAllowed {
                    // Do it like a person would: open the reply box, search
                    // box or app, then type, one look at the screen at a time.
                    self.startComputerActionRun(goal: transcript)
                } else {
                    // Acting in apps is off: only the reply shortcut.
                    self.discardPendingKeyReleaseCaptures()
                    self.currentResponseTask?.cancel()
                    self.speechSynthesisProvider.stopPlayback()
                    self.openReplyBoxThenWrite(instruction: transcript)
                }
                return
            }
            guard let focusedField, focusedField.acceptsText, !focusedField.isSecureTextField, mightBeWriteRequest else {
                print("⌨️ Dictation: \"\(transcript)\" sounds like a writing request but no text field has focus (\(focusedField?.role ?? "no role")), answering out loud")
                self.sendTranscriptToClaudeWithScreenshot(transcript: transcript)
                return
            }
            print("⌨️ Dictation: push-to-talk writing request, writing into the \(focusedField.role ?? "field") in \(focusedField.applicationName ?? "unknown app")")
            self.discardPendingKeyReleaseCaptures()
            self.currentResponseTask?.cancel()
            self.speechSynthesisProvider.stopPlayback()
            self.isDictatingIntoField = true
            self.dictationFocusedFieldTask = Task.detached { () -> FocusedTextFieldInfo? in focusedField }
            self.typeDictatedTranscript(transcript)
        }
    }

    /// "Write a reply to this email" with no reply box open: find the
    /// Reply button, fly the cursor to it, press it, wait for the reply
    /// box to take focus, then write into it. Never presses Send.
    private func openReplyBoxThenWrite(instruction: String) {
        replyBoxOpeningTask?.cancel()
        replyBoxOpeningTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.replyBoxOpeningTask = nil }
            let wantsReplyAll = ReplyRequestDetector.wantsReplyAll(instruction)
            self.voiceState = .processing

            let foundReplyButton = await Task.detached(priority: .userInitiated) {
                ReplyButtonFinder.findReplyButton(wantsReplyAll: wantsReplyAll)
            }.value
            guard !Task.isCancelled else { return }
            guard let foundReplyButton else {
                self.voiceState = .idle
                self.speakWalkthroughLine("i couldn't find a reply button here. open the reply box and ask me again.")
                self.scheduleTransientHideIfNeeded()
                return
            }

            // Show it first, like a person reaching for the button.
            let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
            let buttonFrame = foundReplyButton.frameInCoreGraphicsCoordinates
            let buttonCenterInAppKitCoordinates = CGPoint(x: buttonFrame.midX, y: primaryDisplayHeight - buttonFrame.midY)
            let buttonScreen = NSScreen.screens.first(where: { $0.frame.contains(buttonCenterInAppKitCoordinates) }) ?? Self.screenUnderMouse()
            if !self.isOverlayVisible {
                self.overlayWindowManager.hasShownOverlayBefore = true
                self.overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
                self.isOverlayVisible = true
            }
            self.voiceState = .idle
            self.detectedElementBubbleText = wantsReplyAll ? "reply all" : "reply"
            self.detectedElementDisplayFrame = buttonScreen.frame
            self.detectedElementScreenLocation = buttonCenterInAppKitCoordinates
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }

            let didPress = await Task.detached(priority: .userInitiated) {
                ReplyButtonFinder.press(foundReplyButton)
            }.value
            print("⌨️ Dictation: pressed \"\(foundReplyButton.name)\" (\(didPress ? "ok" : "failed"))")
            self.voiceState = .processing

            // The reply box usually takes focus by itself; give it 4 s. If
            // nothing opened after 1.2 s, the app ignored the Accessibility
            // press (some web apps only listen for real mouse presses), so
            // click it for real once.
            var replyBoxField: FocusedTextFieldInfo?
            for attemptIndex in 0..<20 {
                try? await Task.sleep(for: .seconds(0.2))
                guard !Task.isCancelled else { return }
                if attemptIndex == 6, foundReplyButton.isInWebBrowser {
                    let didClick = await Task.detached(priority: .userInitiated) {
                        ReplyButtonFinder.clickCenter(of: foundReplyButton)
                    }.value
                    print("⌨️ Dictation: no reply box yet, clicked \"\(foundReplyButton.name)\" (\(didClick ? "ok" : "failed"))")
                }
                let focusedField = await Task.detached(priority: .userInitiated) {
                    FocusedTextFieldReader.readFocusedTextField()
                }.value
                if let focusedField, focusedField.acceptsText, !focusedField.isSecureTextField {
                    replyBoxField = focusedField
                    break
                }
            }
            guard let replyBoxField else {
                self.voiceState = .idle
                self.speakWalkthroughLine("i opened the reply, but couldn't find where to type. click into it and ask me again.")
                self.scheduleTransientHideIfNeeded()
                return
            }
            print("⌨️ Dictation: the reply box is open (\(replyBoxField.role ?? "field") in \(replyBoxField.applicationName ?? "unknown app")), writing")
            self.isDictatingIntoField = true
            self.dictationFocusedFieldTask = Task.detached { () -> FocusedTextFieldInfo? in replyBoxField }
            self.typeDictatedTranscript(instruction)
        }
    }

    /// Plain dictation is cleaned up and typed; an instruction like "write
    /// a reply to this email" is written by the model from the screen.
    private func typeDictatedTranscript(_ finalTranscript: String) {
        let focusedFieldTask = dictationFocusedFieldTask
        dictationFocusedFieldTask = nil

        dictationTextWritingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isDictatingIntoField = false
                self.dictationTextWritingTask = nil
                if self.voiceState == .processing { self.voiceState = .idle }
                self.scheduleTransientHideIfNeeded()
            }

            let focusedField = await focusedFieldTask?.value
            print("⌨️ Dictation: heard \(finalTranscript.count) characters, field: \(focusedField?.role ?? "unknown") in \(focusedField?.applicationName ?? "unknown app")")

            if focusedField?.isSecureTextField == true {
                print("⌨️ Dictation: the text cursor is in a password field, so nothing was typed")
                NSSound.beep()
                return
            }

            if focusedField?.acceptsText != true, ReplyRequestDetector.isReplyRequest(finalTranscript) {
                // No reply box yet: open it like a person would, then come
                // back here with the box in focus.
                self.openReplyBoxThenWrite(instruction: finalTranscript)
                return
            }

            let textToType: String
            if DictationWriteRequestDetector.isWriteRequest(finalTranscript) {
                guard let writtenText = await self.writeTextFromScreen(instruction: finalTranscript, focusedField: focusedField) else {
                    self.speakWalkthroughLine("sorry, i couldn't write that one. try again?")
                    return
                }
                textToType = writtenText
            } else {
                var cleanedText = DictationTextCleanup.cleanedTextForTyping(
                    finalTranscript,
                    textBeforeInsertionPoint: focusedField?.textBeforeInsertionPoint
                )
                if self.isPolishingDictationWithAI,
                   let polishedText = await self.polishDictatedText(cleanedText.trimmingCharacters(in: .whitespaces)) {
                    // Keep the leading space the field needs.
                    cleanedText = (cleanedText.hasPrefix(" ") ? " " : "") + polishedText
                }
                textToType = cleanedText
            }

            guard !Task.isCancelled, !textToType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

            if let focusedField, !focusedField.acceptsText {
                // No text field: keep the words on the clipboard.
                DictationTextInserter.copyToClipboard(textToType.trimmingCharacters(in: .whitespaces))
                print("⌨️ Dictation: no text field in focus (\(focusedField.role ?? "no role")), copied \(textToType.count) characters to the clipboard")
                self.speakWalkthroughLine("no text box there, so i copied it for you")
                return
            }

            DictationTextInserter.pasteIntoFocusedField(textToType)
            print("⌨️ Dictation: typed \(textToType.count) characters")
        }
    }

    /// "Polish with AI": a text-only request with the chosen model. Nil
    /// when it fails or takes over 6 s (the on-device clean-up is typed).
    private func polishDictatedText(_ cleanedText: String) async -> String? {
        guard let chatProvider = try? makeChatProviderForCurrentSelection() else { return nil }
        voiceState = .processing
        let polishStartDate = Date()
        let polishTask = Task<String, Error> { @MainActor in
            let (polishedReply, _) = try await chatProvider.analyzeImageStreaming(
                images: [],
                systemPrompt: DictationPolishPrompt.systemPrompt,
                conversationHistory: [],
                userPrompt: DictationPolishPrompt.userPrompt(dictatedText: cleanedText),
                onTextChunk: { _ in }
            )
            return polishedReply
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            polishTask.cancel()
        }
        defer { timeoutTask.cancel() }
        do {
            let polishedReply = try await polishTask.value
            let polishedText = DictationWriteRequestDetector.textToType(fromModelReply: polishedReply)
            print("⌨️ Dictation: polished with AI in \(Int(Date().timeIntervalSince(polishStartDate) * 1000)) ms")
            return polishedText.isEmpty ? nil : polishedText
        } catch {
            print("⚠️ Dictation: AI polish failed or took too long, typing the on-device clean-up: \(error)")
            return nil
        }
    }

    /// "Write a reply to this email": sends the display under the mouse
    /// (never-send apps left out, secrets covered) with the instruction,
    /// the selected text and the text before the cursor, and returns only
    /// the text to type.
    private func writeTextFromScreen(instruction: String, focusedField: FocusedTextFieldInfo?) async -> String? {
        guard let chatProvider = try? makeChatProviderForCurrentSelection() else {
            print("⚠️ Dictation: no chat provider ready for \"write it for me\"")
            return nil
        }
        voiceState = .processing
        let writeStartDate = Date()

        // The whole thread (or page), read through Accessibility while the
        // screen is captured, so the reply covers what's scrolled away.
        let neverSendEntriesForWindowText = neverSendListEntries
        let windowTextTask: Task<String?, Never>? = focusedField.map { focusedField in
            Task.detached(priority: .userInitiated) {
                WritingContextTextReader.readTextOfFrontWindow(
                    processIdentifier: focusedField.applicationProcessIdentifier,
                    neverSendEntries: neverSendEntriesForWindowText
                )
            }
        }

        var images: [(data: Data, label: String)] = []
        do {
            let screenContextSnapshot = try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries)
            let cursorDisplayTarget = [ScreenContextTarget.wholeDisplay(displayIndex: screenContextSnapshot.cursorDisplayIndex)]
            var sensitiveScreenAreas: [SensitiveScreenArea] = screenContextSnapshot.leftOutWindowAreas
            if isHidingSensitiveInfoBeforeSending {
                sensitiveScreenAreas += await Self.findSensitiveScreenAreas(in: screenContextSnapshot)
            }
            let screenCaptures = SensitiveScreenAreaHiding.coveringSensitiveAreas(
                sensitiveScreenAreas,
                in: ScreenContextImageBuilder.makeImagesToSend(for: cursorDisplayTarget, from: screenContextSnapshot),
                snapshot: screenContextSnapshot
            )
            Self.saveSentImagesForDebugging(
                screenCaptures,
                question: instruction,
                reasonForLogs: "dictation \"write it for me\": the display under the mouse"
            )
            images = screenCaptures.map { screenCapture in
                (data: screenCapture.imageData, label: screenCapture.label)
            }
        } catch {
            print("⚠️ Dictation: couldn't capture the screen for \"write it for me\", writing without it: \(error)")
        }
        let textOfWindow = await windowTextTask?.value
        print("⌨️ Dictation: read \(textOfWindow?.count ?? 0) characters of the window's text for \"write it for me\"")
        guard !Task.isCancelled else { return nil }

        do {
            let (modelReply, _) = try await chatProvider.analyzeImageStreaming(
                images: images,
                systemPrompt: DictationWriteRequestDetector.systemPrompt(appName: focusedField?.applicationName),
                conversationHistory: [],
                userPrompt: DictationWriteRequestDetector.userPrompt(
                    instruction: instruction,
                    selectedText: focusedField?.selectedText,
                    textBeforeInsertionPoint: focusedField?.textBeforeInsertionPoint,
                    textOfWindow: textOfWindow
                ),
                onTextChunk: { _ in }
            )
            guard !Task.isCancelled else { return nil }
            let writtenText = DictationWriteRequestDetector.textToType(fromModelReply: modelReply)
            print("⌨️ Dictation: wrote \(writtenText.count) characters from the screen in \(Int(Date().timeIntervalSince(writeStartDate) * 1000)) ms (\(images.count) image(s) sent)")
            return writtenText.isEmpty ? nil : writtenText
        } catch {
            print("⚠️ Dictation: \"write it for me\" request failed: \(error)")
            return nil
        }
    }

    // MARK: - Do It For Me (ComputerActions.swift, ComputerActionPerformer.swift)

    /// Starts carrying out a request in the user's apps: each turn reads
    /// the front window and the screen, asks the model for the next action
    /// or two, and does them with the blue cursor showing where.
    private func startComputerActionRun(goal: String) {
        if let previousComputerActionRun = activeComputerActionRun {
            finishComputerActionRun(previousComputerActionRun, spokenLine: nil, reasonForLogs: "a new request came in")
        }
        discardPendingKeyReleaseCaptures()
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()
        sentScreenImagesPreviewPanelManager.hidePreviewNow()

        if !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }

        let computerActionRun = ComputerActionRun(goal: goal, pace: computerActionPace)
        activeComputerActionRun = computerActionRun
        print("🤖 Do it: starting \"\(goal)\" (\(computerActionPace.nameForLogs) pace)")

        computerActionPanelManager.panelState.onStopPressed = { [weak self, weak computerActionRun] in
            guard let self, let computerActionRun else { return }
            self.finishComputerActionRun(computerActionRun, spokenLine: "okay, stopped.", reasonForLogs: "Stop pressed", cursorReactionAfterwards: .startled)
        }
        computerActionPanelManager.panelState.onConfirmPressed = { [weak self, weak computerActionRun] in
            guard let self, let computerActionRun else { return }
            self.performConfirmedComputerAction(in: computerActionRun)
        }
        computerActionPanelManager.panelState.onDeclinePressed = { [weak self, weak computerActionRun] in
            guard let self, let computerActionRun else { return }
            self.finishComputerActionRun(computerActionRun, spokenLine: "okay, i left it for you.", reasonForLogs: "Don't pressed")
        }
        computerActionPanelManager.panelState.onPaceButtonPressed = { [weak self] in
            self?.switchComputerActionPace()
        }
        computerActionPanelManager.panelState.paceButtonTitle = computerActionPace.switchButtonTitle
        computerActionPanelManager.show(goalText: goal)
        startWatchingForEscapeDuringComputerAction()
        continueComputerActionRun(computerActionRun)
    }

    private func continueComputerActionRun(_ computerActionRun: ComputerActionRun) {
        computerActionRun.loopTask?.cancel()
        computerActionRun.waitingState = .notWaiting
        computerActionRun.loopTask = Task { @MainActor [weak self] in
            await self?.runComputerActionTurns(computerActionRun)
        }
    }

    private func isStillRunning(_ computerActionRun: ComputerActionRun) -> Bool {
        !Task.isCancelled && activeComputerActionRun === computerActionRun
    }

    /// Look, ask, act, until the model says done, asks something, needs a
    /// yes, or the limits are reached.
    private func runComputerActionTurns(_ computerActionRun: ComputerActionRun) async {
        guard let chatProvider = try? makeChatProviderForCurrentSelection() else {
            finishComputerActionRun(computerActionRun, spokenLine: "i need a chat model first. pick one in the menu bar panel.", reasonForLogs: "no chat provider")
            return
        }
        // One open connection for the whole task, when the provider has
        // one (Clicky Drive phase 2). It starts connecting now, while the
        // first look is taken.
        if computerActionRun.linkedModelConversation == nil && !computerActionRun.linkedModelConversationGaveUp {
            computerActionRun.linkedModelConversation = chatProvider.makeLinkedModelConversation()
            computerActionRun.linkedModelConversation?.openConnectionAhead()
        }

        while isStillRunning(computerActionRun) {
            let secondsSinceStart = Date().timeIntervalSince(computerActionRun.startDate)
            guard computerActionRun.modelTurnCount < ComputerActionRun.maximumModelTurnCount,
                  secondsSinceStart < ComputerActionRun.maximumDurationInSeconds else {
                finishComputerActionRun(computerActionRun, spokenLine: "that's taking a lot of steps, so i stopped here. tell me if i should keep going.", reasonForLogs: "step or time limit")
                return
            }
            computerActionRun.modelTurnCount += 1
            computerActionRun.timingLog.startTurn(turnNumber: computerActionRun.modelTurnCount)
            voiceState = .processing
            computerActionPanelManager.updateStatus("Looking at the screen", stepCount: computerActionRun.modelTurnCount)

            // The screen is captured while the window's Accessibility outline
            // is read, instead of after it (Clicky Drive, phase 1). The
            // capture already leaves never-send windows out; nothing is sent
            // if the front window turns out to be one.
            let lookStartDate = Date()
            let neverSendEntriesForCapture = neverSendListEntries
            var screenSnapshotTask = Task { @MainActor in
                try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendEntriesForCapture)
            }
            var firstWindowReading = await readFrontWindowForComputerAction(elementNumbering: computerActionRun.elementNumbering)
            if firstWindowReading == nil, isStillRunning(computerActionRun) {
                // Right after opening a page in a full-screen browser, macOS
                // is still sliding to that Space and the browser has no
                // window to report yet. Try again for a moment, then capture
                // the screen afresh, since the first capture caught the slide.
                screenSnapshotTask.cancel()
                firstWindowReading = await readFrontWindowAfterItAppears(elementNumbering: computerActionRun.elementNumbering)
                screenSnapshotTask = Task { @MainActor in
                    try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendEntriesForCapture)
                }
            }
            guard let windowReading = firstWindowReading,
                  isStillRunning(computerActionRun) else {
                screenSnapshotTask.cancel()
                if isStillRunning(computerActionRun) {
                    finishComputerActionRun(computerActionRun, spokenLine: "i couldn't read that window. is accessibility still on for me?", reasonForLogs: "no window reading")
                }
                return
            }
            let readWindowMilliseconds = Int((Date().timeIntervalSince(lookStartDate) * 1000).rounded())
            if let leftOutReason = windowReading.leftOutReason {
                screenSnapshotTask.cancel()
                finishComputerActionRun(computerActionRun, spokenLine: "i won't touch that window. \(leftOutReason).", reasonForLogs: "never-send window")
                return
            }
            let screenCaptures = await captureScreenForComputerAction(
                screenSnapshotTask: screenSnapshotTask,
                windowReading: windowReading,
                computerActionRun: computerActionRun
            )
            guard isStillRunning(computerActionRun) else { return }
            computerActionRun.timingLog.noteLooking(
                readWindowMilliseconds: readWindowMilliseconds,
                captureMilliseconds: Int((Date().timeIntervalSince(lookStartDate) * 1000).rounded()) - readWindowMilliseconds
            )
            computerActionRun.latestWindowReading = windowReading
            computerActionRun.elementNumbering = windowReading.elementNumbering
            computerActionRun.screenCapturesOfThisLook = screenCaptures

            let screenshotNote = screenCaptures.isEmpty
                ? "No screenshot this turn; go by the outline."
                : "The screenshot is \(screenCaptures[0].screenshotWidthInPixels)x\(screenCaptures[0].screenshotHeightInPixels) pixels."
            // Everything, for a turn that can't build on the last reply.
            let wholeUserPrompt = ComputerActionPrompt.stepPrompt(
                goal: computerActionRun.goal,
                windowOutline: windowReading.outlineText,
                stepsSoFar: computerActionRun.stepsSoFar,
                userNotes: computerActionRun.userNotes,
                stepNumber: computerActionRun.modelTurnCount,
                maximumStepCount: ComputerActionRun.maximumModelTurnCount,
                screenshotNote: screenshotNote
            )
            // Only what's new, when the model still has the earlier turns
            // on the open connection.
            var linkedRequestPlan: LinkedComputerActionRequestPlan?
            if let linkedModelConversation = computerActionRun.linkedModelConversation {
                let canBuildOnLastReply = computerActionRun.outlineOfTheModelsLastLook != nil
                    ? await linkedModelConversation.waitUntilReadyToContinue()
                    : false
                guard isStillRunning(computerActionRun) else { return }
                if canBuildOnLastReply {
                    let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
                        previousOutlineSeenByModel: computerActionRun.outlineOfTheModelsLastLook,
                        currentOutline: windowReading.outlineText,
                        changeOnlyLooksInARow: computerActionRun.changeOnlyOutlineLooksInARow
                    )
                    // The picture only when the outline isn't enough.
                    let screenshotDecision = ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(
                        outlineToSend: outlineToSend,
                        numberedControlCount: windowReading.elements.count,
                        modelAskedToSeeTheScreen: computerActionRun.modelAskedToSeeTheScreen,
                        lastTurnClickedByPixels: computerActionRun.lastTurnClickedByPixels
                    )
                    let sendsScreenshot = screenshotDecision.needsScreenshot && !screenCaptures.isEmpty
                    let linkedUserPrompt = ComputerActionPrompt.linkedStepPrompt(
                        newStepsSinceLastReply: Array(computerActionRun.stepsSoFar.dropFirst(computerActionRun.stepCountTheModelWasTold)),
                        newUserNotesSinceLastReply: Array(computerActionRun.userNotes.dropFirst(computerActionRun.userNoteCountTheModelWasTold)),
                        outlineToSend: outlineToSend,
                        stepNumber: computerActionRun.modelTurnCount,
                        maximumStepCount: ComputerActionRun.maximumModelTurnCount,
                        screenshotNote: sendsScreenshot
                            ? screenshotNote
                            : nil
                    )
                    linkedRequestPlan = LinkedComputerActionRequestPlan(
                        linkedModelConversation: linkedModelConversation,
                        linkedUserPrompt: linkedUserPrompt,
                        outlineToSend: outlineToSend,
                        sendsScreenshotWithLinkedPrompt: sendsScreenshot,
                        screenshotReasonForLogs: screenshotDecision.reason
                    )
                } else {
                    linkedRequestPlan = LinkedComputerActionRequestPlan(
                        linkedModelConversation: linkedModelConversation,
                        linkedUserPrompt: nil,
                        outlineToSend: nil,
                        sendsScreenshotWithLinkedPrompt: true,
                        screenshotReasonForLogs: "new chain"
                    )
                }
            }
            computerActionPanelManager.updateStatus("Thinking about the next step")

            // Each action runs as soon as its line arrives, while the model
            // is still writing the next ones (an idea from Freefall). When
            // an action changes the screen, the rest of the reply is
            // dropped and the stream stopped, as before.
            let modelRequestStartDate = Date()
            let streamingComputerActions = startStreamingComputerActions(
                chatProvider: chatProvider,
                screenCaptures: screenCaptures,
                wholeUserPrompt: wholeUserPrompt,
                linkedRequestPlan: linkedRequestPlan,
                thinking: computerActionRun.pace.modelThinking
            )
            // What the model is told this turn counts as told, whichever
            // prompt goes out (the whole one tells everything too).
            computerActionRun.stepCountTheModelWasTold = computerActionRun.stepsSoFar.count
            computerActionRun.userNoteCountTheModelWasTold = computerActionRun.userNotes.count
            computerActionRun.outlineOfTheModelsLastLook = windowReading.outlineText
            computerActionRun.modelAskedToSeeTheScreen = false
            computerActionRun.lastTurnClickedByPixels = false
            var performedActionCount = 0
            var replyEndedTheRun = false
            // Set once an action of this reply changed the screen: the next
            // one runs only if its spot still looks as the model saw it.
            var screenMayHaveChangedSinceTheLook = false
            do {
                actionLoop: for try await computerAction in streamingComputerActions.actions {
                    guard isStillRunning(computerActionRun) else { break actionLoop }
                    if screenMayHaveChangedSinceTheLook {
                        let mayGoOn = await nextComputerActionStillFitsTheScreen(computerAction, in: computerActionRun)
                        guard isStillRunning(computerActionRun) else { break actionLoop }
                        if !mayGoOn { break actionLoop }
                    }
                    if performedActionCount == 0 {
                        computerActionRun.timingLog.noteFirstActionLine(
                            millisecondsAfterRequest: Int((Date().timeIntervalSince(modelRequestStartDate) * 1000).rounded())
                        )
                        // Pixel clicks map onto the picture the model last
                        // saw: this turn's, only if it went with the turn.
                        if streamingComputerActions.replyTextHolder.screenshotWasSent {
                            computerActionRun.latestScreenCaptures = screenCaptures
                        }
                    }
                    if case .click(target: .screenshotPoint, clickCount: _) = computerAction {
                        computerActionRun.lastTurnClickedByPixels = true
                    }
                    if computerActionRun.modelTurnCount == 1 && performedActionCount == 0 {
                        currentQuestionTimingLog?.markStageFinished("first action")
                        currentQuestionTimingLog?.printSummaryOnce()
                    }
                    performedActionCount += 1
                    let stepOutcome = await performComputerAction(computerAction, in: computerActionRun, userAlreadyConfirmed: false)
                    switch stepOutcome {
                    case .keepGoing:
                        continue
                    case .lookAgain:
                        // Several actions per look: a click, key or scroll
                        // may be followed by more of the same reply, each
                        // checked first. Anything else looks again now.
                        guard ComputerActionChaining.replyMayGoOn(after: computerAction),
                              performedActionCount < ComputerActionReplyParser.maximumActionsPerReply else {
                            break actionLoop
                        }
                        screenMayHaveChangedSinceTheLook = true
                        continue
                    case .waitForUser, .finished:
                        replyEndedTheRun = true
                        break actionLoop
                    }
                }
            } catch {
                streamingComputerActions.stop()
                noteHowTheModelRequestWent(streamingComputerActions, in: computerActionRun)
                guard isStillRunning(computerActionRun) else { return }
                print("⚠️ Do it: the model request failed: \(error)")
                if performedActionCount == 0 {
                    finishComputerActionRun(computerActionRun, spokenLine: "sorry, i couldn't reach the model just now.", reasonForLogs: "model request failed", cursorReactionAfterwards: .sorry)
                    return
                }
                // Some of the reply was already done: look again and go on.
                continue
            }
            streamingComputerActions.stop()
            noteHowTheModelRequestWent(streamingComputerActions, in: computerActionRun)
            print("🤖 Do it: turn \(computerActionRun.modelTurnCount) reply (\(performedActionCount) action(s) done):\n\(streamingComputerActions.replyTextSoFar())")
            // A finished run prints its last turn with the run summary.
            if activeComputerActionRun === computerActionRun,
               let turnTimingLine = computerActionRun.timingLog.summaryLine(forTurnNumber: computerActionRun.modelTurnCount) {
                print(turnTimingLine)
            }
            if replyEndedTheRun { return }
            guard isStillRunning(computerActionRun) else { return }

            if performedActionCount == 0 {
                computerActionRun.unusableReplyCount += 1
                if computerActionRun.unusableReplyCount >= 2 {
                    finishComputerActionRun(computerActionRun, spokenLine: "i'm not sure how to do that one here.", reasonForLogs: "no usable actions twice", cursorReactionAfterwards: .unsure)
                    return
                }
                computerActionRun.stepsSoFar.append("(your last reply had no action lines; answer with a ```act block)")
                continue
            }
        }
    }

    /// After an action of this reply changed the screen: whether the next
    /// action may still run on the model's look (its target's spot looks
    /// the same, ComputerActionSpotCheck), like Open Voice Cursor's check
    /// before each click. When it may not, the step is noted for the model
    /// and Clicky looks again.
    private func nextComputerActionStillFitsTheScreen(
        _ nextComputerAction: ComputerAction,
        in computerActionRun: ComputerActionRun
    ) async -> Bool {
        switch ComputerActionChaining.check(forNextAction: nextComputerAction) {
        case .runWithoutCheck:
            return true
        case .lookAgainFirst:
            computerActionRun.stepsSoFar.append("(stopped before your next planned step to look at the screen again)")
            print("🔗 Do it chain: looking again before the next action")
            return false
        case .checkItsSpot:
            break
        }
        let actionTarget: ComputerActionTarget?
        switch nextComputerAction {
        case .click(let target, _): actionTarget = target
        case .type(let target, _): actionTarget = target
        case .scroll(let target, _): actionTarget = target
        default: actionTarget = nil
        }
        guard let actionTarget,
              let resolvedTarget = resolveComputerActionTarget(actionTarget, in: computerActionRun) else {
            computerActionRun.stepsSoFar.append("(stopped before your next planned step: its control isn't on this screen any more)")
            print("🔗 Do it chain: the next target is gone, looking again")
            return false
        }
        let targetFrame = resolvedTarget.frameInCoreGraphicsCoordinates
        let targetPoint = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
        // The look the model got: the sharp picture of the display it
        // was on (sent or not this turn).
        let lookPatch: [UInt8]? = computerActionRun.screenCapturesOfThisLook.lazy.compactMap { screenCapture -> [UInt8]? in
            guard let displayPicture = screenCapture.sourceImageForEditing,
                  screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin == nil else { return nil }
            let displayFrameInCoreGraphicsCoordinates = CGRect(
                x: screenCapture.displayFrame.minX,
                y: primaryDisplayHeight - screenCapture.displayFrame.maxY,
                width: screenCapture.displayFrame.width,
                height: screenCapture.displayFrame.height
            )
            return ScreenSettleWatcher.grayscalePatch(
                aroundCoreGraphicsPoint: targetPoint,
                inDisplayPicture: displayPicture,
                displayFrameInCoreGraphicsCoordinates: displayFrameInCoreGraphicsCoordinates
            )
        }.first
        guard let lookPatch,
              let patchNow = await ScreenSettleWatcher.grayscalePatchNow(aroundCoreGraphicsPoint: targetPoint) else {
            computerActionRun.stepsSoFar.append("(stopped before your next planned step to look at the screen again)")
            print("🔗 Do it chain: couldn't compare the next target's spot, looking again")
            return false
        }
        let changedFraction = ComputerActionSpotCheck.changedFraction(between: lookPatch, and: patchNow)
        let changedPercentText = String(format: "%.0f%%", changedFraction * 100)
        if ComputerActionSpotCheck.spotLooksTheSame(changedFraction: changedFraction) {
            print("🔗 Do it chain: next target \(resolvedTarget.descriptionForModel) looks the same (\(changedPercentText) changed), going on without a new look")
            return true
        }
        computerActionRun.stepsSoFar.append("(stopped before your next planned step on \(resolvedTarget.descriptionForModel): the screen there changed)")
        print("🔗 Do it chain: next target \(resolvedTarget.descriptionForModel) changed (\(changedPercentText)), looking again")
        return false
    }

    /// Reads the front window off the main thread.
    /// Reads the front window again every 0.15 s, for up to about 1.2 s,
    /// until the front app reports one (an app on its way to the front,
    /// or a full-screen window whose Space is still sliding in).
    private func readFrontWindowAfterItAppears(elementNumbering: ComputerActionElementNumbering) async -> ComputerActionWindowReading? {
        let waitStartDate = Date()
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(0.15))
            if let windowReading = await readFrontWindowForComputerAction(elementNumbering: elementNumbering) {
                print("🤖 Do it: the front window appeared after \(Int((Date().timeIntervalSince(waitStartDate) * 1000).rounded())) ms")
                return windowReading
            }
        }
        return nil
    }

    private func readFrontWindowForComputerAction(elementNumbering: ComputerActionElementNumbering) async -> ComputerActionWindowReading? {
        let neverSendEntries = neverSendListEntries
        return await Task.detached(priority: .userInitiated) {
            ComputerActionScreenReader.readFrontWindow(neverSendEntries: neverSendEntries, elementNumbering: elementNumbering)
        }.value
    }

    /// Keeps the run's linked-turn state in step with how the request
    /// really went, and notes it for the ⏱️ line.
    private func noteHowTheModelRequestWent(_ streamingComputerActions: StreamingComputerActions, in computerActionRun: ComputerActionRun) {
        let replyTextHolder = streamingComputerActions.replyTextHolder
        if replyTextHolder.linkedRouteGaveUp {
            computerActionRun.linkedModelConversation?.close()
            computerActionRun.linkedModelConversation = nil
            computerActionRun.linkedModelConversationGaveUp = true
        }
        if replyTextHolder.sentOnlyOutlineChanges {
            computerActionRun.changeOnlyOutlineLooksInARow += 1
        } else {
            computerActionRun.changeOnlyOutlineLooksInARow = 0
        }
        if let requestNoteForLogs = replyTextHolder.requestNoteForLogs {
            computerActionRun.timingLog.noteModelRequest(requestNoteForLogs)
        }
    }

    /// The display with the front window (else the one under the mouse),
    /// never-send windows left out and secrets covered, like a question.
    private func captureScreenForComputerAction(
        screenSnapshotTask: Task<ScreenContextSnapshot, Error>,
        windowReading: ComputerActionWindowReading,
        computerActionRun: ComputerActionRun
    ) async -> [CompanionScreenCapture] {
        let goal = computerActionRun.goal
        let turnNumber = computerActionRun.modelTurnCount
        do {
            let screenContextSnapshot = try await screenSnapshotTask.value
            let frontWindowDisplayIndex = screenContextSnapshot.visibleWindows
                .first(where: { $0.owningProcessIdentifier == windowReading.processIdentifier })?
                .displayIndex
            let displayIndex = frontWindowDisplayIndex ?? screenContextSnapshot.cursorDisplayIndex
            var sensitiveScreenAreas: [SensitiveScreenArea] = screenContextSnapshot.leftOutWindowAreas
            if isHidingSensitiveInfoBeforeSending {
                let sensitiveAreasFound = await Self.findSensitiveScreenAreasForComputerAction(
                    in: screenContextSnapshot,
                    sentDisplayIndex: displayIndex,
                    lastSensitiveTextReading: computerActionRun.lastSensitiveTextReading
                )
                sensitiveScreenAreas += sensitiveAreasFound.sensitiveScreenAreas
                computerActionRun.lastSensitiveTextReading = sensitiveAreasFound.readingToKeep
            } else {
                computerActionRun.lastSensitiveTextReading = nil
            }
            let screenCaptures = SensitiveScreenAreaHiding.coveringSensitiveAreas(
                sensitiveScreenAreas,
                in: ScreenContextImageBuilder.makeImagesToSend(for: [.wholeDisplay(displayIndex: displayIndex)], from: screenContextSnapshot),
                snapshot: screenContextSnapshot
            )
            Self.saveSentImagesForDebugging(
                screenCaptures,
                question: goal,
                reasonForLogs: "do it for me, turn \(turnNumber): the display with \(windowReading.applicationName)"
            )
            return screenCaptures
        } catch {
            print("⚠️ Do it: couldn't capture the screen, going by the outline only: \(error)")
            return []
        }
    }

    /// One model turn of a Do it for me run, streaming: its actions come
    /// out one by one as their lines arrive. `stop()` ends the request
    /// (and its 45 second limit) early.
    private struct StreamingComputerActions {
        let actions: AsyncThrowingStream<ComputerAction, Error>
        let modelRequestTask: Task<String, Error>
        let timeoutTask: Task<Void, Never>
        let replyTextHolder: ComputerActionReplyTextHolder

        func stop() {
            modelRequestTask.cancel()
            timeoutTask.cancel()
        }

        @MainActor func replyTextSoFar() -> String {
            replyTextHolder.accumulatedReplyText
        }
    }

    /// The reply so far and the splitter that hands out its lines, kept on
    /// the main actor while the stream comes in.
    @MainActor private final class ComputerActionReplyTextHolder {
        var accumulatedReplyText = ""
        var streamingSplitter = ComputerActionReplyStreamingSplitter()
        /// How the request went out, for the ⏱️ line, e.g. "WebSocket,
        /// builds on the last reply, outline changes (4 lines)".
        var requestNoteForLogs: String?
        var sentOnlyOutlineChanges = false
        /// The linked route couldn't connect; the run goes on over HTTP.
        var linkedRouteGaveUp = false
        /// Whether the turn really went with its screenshot, so pixel
        /// clicks map onto the picture the model last saw.
        var screenshotWasSent = true
    }

    /// How a turn goes out on the linked route: only what's new
    /// (`linkedUserPrompt`), or the whole prompt on a fresh chain when the
    /// last reply can't be built on (`linkedUserPrompt` nil).
    private struct LinkedComputerActionRequestPlan {
        let linkedModelConversation: any LinkedModelConversation
        let linkedUserPrompt: String?
        let outlineToSend: ComputerActionOutlineToSend?
        /// False when the linked prompt goes without the picture (the
        /// outline is enough). A full resend always takes the picture.
        let sendsScreenshotWithLinkedPrompt: Bool
        let screenshotReasonForLogs: String
    }

    private func startStreamingComputerActions(
        chatProvider: any BuddyChatProvider,
        screenCaptures: [CompanionScreenCapture],
        wholeUserPrompt: String,
        linkedRequestPlan: LinkedComputerActionRequestPlan?,
        thinking: ChatRequestThinking
    ) -> StreamingComputerActions {
        let images = screenCaptures.map { screenCapture in
            (data: screenCapture.imageData, label: screenCapture.label)
        }
        let (actionStream, actionContinuation) = AsyncThrowingStream<ComputerAction, Error>.makeStream()
        let replyTextHolder = ComputerActionReplyTextHolder()

        let handleReplyTextChunk: @MainActor @Sendable (String) -> Void = { accumulatedReplyText in
            replyTextHolder.accumulatedReplyText = accumulatedReplyText
            let newActions = replyTextHolder.streamingSplitter.takeNewActions(
                fromAccumulatedReplyText: accumulatedReplyText,
                isReplyComplete: false
            )
            for newAction in newActions {
                actionContinuation.yield(newAction)
            }
        }

        let modelRequestTask = Task<String, Error> { @MainActor in
            do {
                let modelReply = try await Self.requestComputerActionReply(
                    chatProvider: chatProvider,
                    images: images,
                    wholeUserPrompt: wholeUserPrompt,
                    linkedRequestPlan: linkedRequestPlan,
                    thinking: thinking,
                    replyTextHolder: replyTextHolder,
                    onTextChunk: handleReplyTextChunk
                )
                replyTextHolder.accumulatedReplyText = modelReply
                let lastActions = replyTextHolder.streamingSplitter.takeNewActions(
                    fromAccumulatedReplyText: modelReply,
                    isReplyComplete: true
                )
                for lastAction in lastActions {
                    actionContinuation.yield(lastAction)
                }
                actionContinuation.finish()
                return modelReply
            } catch {
                actionContinuation.finish(throwing: error)
                throw error
            }
        }
        // A run stopped mid-reply (Escape, Stop) stops the request too.
        actionContinuation.onTermination = { _ in
            modelRequestTask.cancel()
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled else { return }
            modelRequestTask.cancel()
        }

        return StreamingComputerActions(
            actions: actionStream,
            modelRequestTask: modelRequestTask,
            timeoutTask: timeoutTask,
            replyTextHolder: replyTextHolder
        )
    }

    /// Sends one turn: on the linked route when there is one (only what's
    /// new when it can build on the last reply), else the usual request.
    /// A linked turn whose earlier turns were lost is sent once more in
    /// full on a fresh chain; when the linked route can't connect, the
    /// turn (and the rest of the run) goes over HTTP.
    private static func requestComputerActionReply(
        chatProvider: any BuddyChatProvider,
        images: [(data: Data, label: String)],
        wholeUserPrompt: String,
        linkedRequestPlan: LinkedComputerActionRequestPlan?,
        thinking: ChatRequestThinking,
        replyTextHolder: ComputerActionReplyTextHolder,
        onTextChunk: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        if let linkedRequestPlan {
            let linkedModelConversation = linkedRequestPlan.linkedModelConversation
            let routeName = linkedModelConversation.routeNameForLogs
            do {
                if let linkedUserPrompt = linkedRequestPlan.linkedUserPrompt {
                    do {
                        replyTextHolder.sentOnlyOutlineChanges = {
                            if case .changesOnly = linkedRequestPlan.outlineToSend { return true }
                            return false
                        }()
                        replyTextHolder.screenshotWasSent = linkedRequestPlan.sendsScreenshotWithLinkedPrompt
                        replyTextHolder.requestNoteForLogs = "\(routeName), builds on the last reply, \(linkedRequestPlan.outlineToSend?.noteForLogs ?? "whole outline"), \(linkedRequestPlan.sendsScreenshotWithLinkedPrompt ? "screenshot (\(linkedRequestPlan.screenshotReasonForLogs))" : "no screenshot")"
                        return try await linkedModelConversation.streamReply(
                            images: linkedRequestPlan.sendsScreenshotWithLinkedPrompt ? images : [],
                            instructions: ComputerActionPrompt.systemPrompt(),
                            userPrompt: linkedUserPrompt,
                            continuesFromLastReply: true,
                            thinking: thinking,
                            onTextChunk: onTextChunk
                        )
                    } catch LinkedModelConversationError.lostEarlierTurns(let reason) where replyTextHolder.accumulatedReplyText.isEmpty {
                        print("🔌 Do it link: sending this turn again in full (\(reason))")
                    }
                }
                replyTextHolder.sentOnlyOutlineChanges = false
                replyTextHolder.screenshotWasSent = true
                replyTextHolder.requestNoteForLogs = "\(routeName), new chain, whole outline"
                do {
                    return try await linkedModelConversation.streamReply(
                        images: images,
                        instructions: ComputerActionPrompt.systemPrompt(),
                        userPrompt: wholeUserPrompt,
                        continuesFromLastReply: false,
                        thinking: thinking,
                        onTextChunk: onTextChunk
                    )
                } catch LinkedModelConversationError.lostEarlierTurns(let reason) where replyTextHolder.accumulatedReplyText.isEmpty {
                    // Twice in a row: something is off with the link, so
                    // this turn and the rest go over HTTP.
                    print("🔌 Do it link: giving up on the link for this run (\(reason))")
                    replyTextHolder.linkedRouteGaveUp = true
                }
            } catch LinkedModelConversationError.couldNotConnect(let reason) {
                print("🔌 Do it link: couldn't connect (\(reason)); using the usual request for this launch")
                replyTextHolder.linkedRouteGaveUp = true
            }
        }

        replyTextHolder.sentOnlyOutlineChanges = false
        replyTextHolder.screenshotWasSent = true
        replyTextHolder.requestNoteForLogs = "HTTP, whole prompt"
        let (modelReply, _) = try await chatProvider.analyzeImageStreaming(
            images: images,
            systemPrompt: ComputerActionPrompt.systemPrompt(),
            conversationHistory: [],
            userPrompt: wholeUserPrompt,
            allowWebSearch: false,
            thinking: thinking,
            onTextChunk: onTextChunk
        )
        return modelReply
    }

    /// Does one action. Anything that can't be undone waits for a yes
    /// first, whatever the model asked for.
    private func performComputerAction(
        _ computerAction: ComputerAction,
        in computerActionRun: ComputerActionRun,
        userAlreadyConfirmed: Bool
    ) async -> ComputerActionStepOutcome {
        let windowReading = computerActionRun.latestWindowReading

        switch computerAction {
        case .say(let spokenText):
            speakWalkthroughLine(spokenText)
            return .keepGoing

        case .look:
            computerActionRun.modelAskedToSeeTheScreen = true
            computerActionRun.stepsSoFar.append("asked to see the screen")
            return .lookAgain

        case .done(let summary):
            computerActionRun.stepsSoFar.append("finished: \(summary)")
            finishComputerActionRun(computerActionRun, spokenLine: summary, reasonForLogs: "the model said done", cursorReactionAfterwards: .happy)
            return .finished

        case .ask(let question):
            computerActionRun.waitingState = .answer(question: question)
            computerActionRun.stepsSoFar.append("asked the user: \(question)")
            voiceState = .idle
            computerActionPanelManager.waitForAnswer(question + " Answer with Control+Option.")
            speakWalkthroughLine(question)
            endComputerActionRunIfStillWaiting(computerActionRun, afterSeconds: 120)
            return .waitForUser

        case .wait(let seconds):
            computerActionPanelManager.updateStatus("Waiting for the page")
            await settleAfterComputerAction(
                .modelRequestedWait(seconds: seconds),
                actionNameForLogs: nil,
                actingStartDate: Date(),
                nearCoreGraphicsPoint: nil,
                in: computerActionRun
            )
            computerActionRun.stepsSoFar.append("waited \(String(format: "%.1f", seconds)) s")
            return .keepGoing

        case .openApp(let applicationName):
            computerActionPanelManager.updateStatus("Opening \(applicationName)")
            let openingStartDate = Date()
            let openedApplicationName = await ComputerActionAppOpener.openApplication(named: applicationName)
            if let openedApplicationName {
                computerActionRun.stepsSoFar.append("opened the app \(openedApplicationName)")
                // Go on once the app is in front and its window has stopped
                // moving, not after a fixed 1.5 s.
                await settleAfterComputerAction(
                    .openApp,
                    actionNameForLogs: "open \(openedApplicationName)",
                    actingStartDate: openingStartDate,
                    nearCoreGraphicsPoint: nil,
                    in: computerActionRun,
                    extraConditionToGoOn: {
                        NSWorkspace.shared.frontmostApplication?.localizedName?.localizedCaseInsensitiveCompare(openedApplicationName) == .orderedSame
                    }
                )
            } else {
                computerActionRun.stepsSoFar.append("couldn't find an app called \"\(applicationName)\" on this Mac")
            }
            return .lookAgain

        case .openURL(let addressText):
            guard let webAddress = ComputerActionAddressRules.webAddress(from: addressText) else {
                computerActionRun.stepsSoFar.append("didn't open \"\(addressText.prefix(80))\": only http and https web addresses can be opened")
                return .lookAgain
            }
            let isOnNeverSendList = neverSendListEntries.contains { neverSendEntry in
                NeverSendList.isWebsiteEntry(neverSendEntry) && NeverSendList.websiteEntry(neverSendEntry, matchesAddress: webAddress)
            }
            if isOnNeverSendList {
                computerActionRun.stepsSoFar.append("didn't open \(webAddress.host ?? "that site"): it's on the user's never-send list")
                return .lookAgain
            }
            computerActionPanelManager.updateStatus("Opening \(webAddress.host ?? "the page")")
            let openingStartDate = Date()
            let didOpen = await ComputerActionAppOpener.openWebAddress(webAddress)
            computerActionRun.stepsSoFar.append(didOpen ? "opened \(webAddress.absoluteString.prefix(200))" : "couldn't open \(webAddress.absoluteString.prefix(200))")
            // A full-screen browser's Space slides in a moment after it
            // becomes the front app, so a still screen only counts once its
            // window is really showing.
            await settleAfterComputerAction(
                .openPage,
                actionNameForLogs: "open \(webAddress.host ?? "page")",
                actingStartDate: openingStartDate,
                nearCoreGraphicsPoint: nil,
                in: computerActionRun,
                extraConditionToGoOn: {
                    ScreenSettleWatcher.frontApplicationHasWindowOnScreen()
                }
            )
            return .lookAgain

        case .click(let actionTarget, let clickCount):
            guard let resolvedTarget = resolveComputerActionTarget(actionTarget, in: computerActionRun) else {
                computerActionRun.stepsSoFar.append("tried to click \(describe(actionTarget)), but it isn't on this screen any more")
                return .lookAgain
            }
            if !userAlreadyConfirmed,
               let confirmationReason = ComputerActionSafety.confirmationReason(forClickOnControlNamed: resolvedTarget.controlName, role: resolvedTarget.controlRole) {
                return askToConfirmComputerAction(computerAction, reason: confirmationReason, in: computerActionRun)
            }
            let shortLabel = resolvedTarget.controlName.map { String($0.prefix(30)) } ?? "here"
            computerActionPanelManager.updateStatus("Clicking \u{201C}\(shortLabel)\u{201D}")
            var clickFrame = resolvedTarget.frameInCoreGraphicsCoordinates
            if let numberedElement = resolvedTarget.numberedElement, !numberedElement.isOnScreen {
                clickFrame = await Task.detached(priority: .userInitiated) {
                    ComputerActionPerformer.scrollIntoViewIfNeeded(numberedElement)
                }.value
            }
            await flyCursorForComputerAction(toCoreGraphicsPoint: CGPoint(x: clickFrame.midX, y: clickFrame.midY), label: shortLabel, in: computerActionRun)
            guard isStillRunning(computerActionRun) else { return .finished }

            let isInWebBrowser = windowReading?.isWebBrowser ?? false
            let finalClickFrame = clickFrame
            // A click on a page by pixels (or on a nameless control) may
            // still be a link, like a video thumbnail. Ask Accessibility
            // before clicking, while the page is still the one the model saw.
            var isClickOnLink = resolvedTarget.controlRole == "AXLink"
            if isInWebBrowser && !isClickOnLink {
                let clickCenter = CGPoint(x: finalClickFrame.midX, y: finalClickFrame.midY)
                isClickOnLink = await Task.detached(priority: .userInitiated) {
                    ScreenSettleWatcher.isLinkUnderPoint(clickCenter)
                }.value
            }
            let clickingStartDate = Date()
            computerActionPanelManager.setLettingClicksThrough(true)
            let didClick: Bool
            if let numberedElement = resolvedTarget.numberedElement {
                didClick = await Task.detached(priority: .userInitiated) {
                    ComputerActionPerformer.press(numberedElement, frameInCoreGraphicsCoordinates: finalClickFrame, clickCount: clickCount, isInWebBrowser: isInWebBrowser)
                }.value
            } else {
                let clickPoint = CGPoint(x: finalClickFrame.midX, y: finalClickFrame.midY)
                didClick = await Task.detached(priority: .userInitiated) {
                    ComputerActionPerformer.clickRealMouse(atCoreGraphicsPoint: clickPoint, clickCount: clickCount)
                }.value
            }
            computerActionPanelManager.setLettingClicksThrough(false)
            let clickWord = clickCount > 1 ? "double-clicked" : "clicked"
            computerActionRun.stepsSoFar.append(didClick ? "\(clickWord) \(resolvedTarget.descriptionForModel)" : "tried to click \(resolvedTarget.descriptionForModel), but it didn't respond")
            // A link in a browser usually brings a new page or view after a
            // network wait, so it gets a longer quiet period.
            let clickSettleKind: ComputerActionSettleKind = (isInWebBrowser && isClickOnLink) ? .openLink : .click
            await settleAfterComputerAction(
                clickSettleKind,
                actionNameForLogs: "click \u{201C}\(shortLabel)\u{201D}",
                actingStartDate: clickingStartDate,
                nearCoreGraphicsPoint: CGPoint(x: finalClickFrame.midX, y: finalClickFrame.midY),
                in: computerActionRun
            )
            return .lookAgain

        case .type(let actionTarget, let typedText):
            if !userAlreadyConfirmed, let confirmationReason = ComputerActionSafety.confirmationReason(forTypedText: typedText) {
                return askToConfirmComputerAction(computerAction, reason: confirmationReason, in: computerActionRun)
            }
            var typedIntoDescription = "the focused field"
            var typingStartDate = Date()
            var typedFieldCenter: CGPoint?
            if let actionTarget {
                guard let resolvedTarget = resolveComputerActionTarget(actionTarget, in: computerActionRun) else {
                    computerActionRun.stepsSoFar.append("tried to type into \(describe(actionTarget)), but it isn't on this screen any more")
                    return .lookAgain
                }
                if resolvedTarget.numberedElement?.isSecureTextField == true {
                    computerActionRun.stepsSoFar.append("did not type into \(resolvedTarget.descriptionForModel): Clicky never types into password fields")
                    return .lookAgain
                }
                typedIntoDescription = resolvedTarget.descriptionForModel
                computerActionPanelManager.updateStatus("Typing into \(resolvedTarget.controlName.map { "\u{201C}\($0.prefix(30))\u{201D}" } ?? "the field")")
                var fieldFrame = resolvedTarget.frameInCoreGraphicsCoordinates
                if let numberedElement = resolvedTarget.numberedElement, !numberedElement.isOnScreen {
                    fieldFrame = await Task.detached(priority: .userInitiated) {
                        ComputerActionPerformer.scrollIntoViewIfNeeded(numberedElement)
                    }.value
                }
                await flyCursorForComputerAction(toCoreGraphicsPoint: CGPoint(x: fieldFrame.midX, y: fieldFrame.midY), label: "typing", in: computerActionRun)
                typingStartDate = Date()
                typedFieldCenter = CGPoint(x: fieldFrame.midX, y: fieldFrame.midY)
                computerActionPanelManager.setLettingClicksThrough(true)
                let isInWebBrowser = windowReading?.isWebBrowser ?? false
                if let numberedElement = resolvedTarget.numberedElement {
                    let finalFieldFrame = fieldFrame
                    await Task.detached(priority: .userInitiated) {
                        ComputerActionPerformer.focusTextField(numberedElement, frameInCoreGraphicsCoordinates: finalFieldFrame, isInWebBrowser: isInWebBrowser)
                    }.value
                } else {
                    let clickPoint = CGPoint(x: fieldFrame.midX, y: fieldFrame.midY)
                    _ = await Task.detached(priority: .userInitiated) {
                        ComputerActionPerformer.clickRealMouse(atCoreGraphicsPoint: clickPoint, clickCount: 1)
                    }.value
                }
                computerActionPanelManager.setLettingClicksThrough(false)
                // The field takes focus (a search box may open wider).
                await settleAfterComputerAction(
                    .focusField,
                    actionNameForLogs: nil,
                    actingStartDate: Date(),
                    nearCoreGraphicsPoint: typedFieldCenter,
                    in: computerActionRun
                )
                // A one-line field (a search box) is cleared first, like a
                // person selecting the old query; a message box is not.
                if resolvedTarget.numberedElement?.isMultiLineTextInput == false,
                   let selectAllKeys = ComputerActionKeyCombination.parse("cmd+a") {
                    ComputerActionPerformer.pressKeys(selectAllKeys)
                    try? await Task.sleep(for: .seconds(0.1))
                }
            } else {
                computerActionPanelManager.updateStatus("Typing")
            }

            let focusedField = await Task.detached(priority: .userInitiated) {
                FocusedTextFieldReader.readFocusedTextField()
            }.value
            if focusedField?.isSecureTextField == true {
                computerActionRun.stepsSoFar.append("did not type: the focused field is a password field")
                return .lookAgain
            }
            DictationTextInserter.pasteIntoFocusedField(typedText)
            await settleAfterComputerAction(
                .afterTyping,
                actionNameForLogs: "type \(typedText.count) characters",
                actingStartDate: typingStartDate,
                nearCoreGraphicsPoint: typedFieldCenter,
                in: computerActionRun
            )
            computerActionRun.stepsSoFar.append("typed \(typedText.count) characters into \(typedIntoDescription): \u{201C}\(typedText.prefix(80))\(typedText.count > 80 ? "…" : "")\u{201D}")
            return .keepGoing

        case .press(let keyCombinationText):
            guard let keyCombination = ComputerActionKeyCombination.parse(keyCombinationText) else {
                computerActionRun.stepsSoFar.append("didn't press \"\(keyCombinationText)\": not a key Clicky knows")
                return .lookAgain
            }
            if !userAlreadyConfirmed {
                // Ask the app what has focus now (typing may have moved it).
                let focusedField = await Task.detached(priority: .userInitiated) {
                    FocusedTextFieldReader.readFocusedTextField()
                }.value
                let focusedElementRole = focusedField?.role ?? windowReading?.focusedElementRole
                if let confirmationReason = ComputerActionSafety.confirmationReason(
                    forKeyCombination: keyCombination,
                    focusedElementRole: focusedElementRole,
                    focusedElementIsMultiLineTextInput: focusedElementRole == "AXTextArea"
                ) {
                    return askToConfirmComputerAction(computerAction, reason: confirmationReason, in: computerActionRun)
                }
            }
            computerActionPanelManager.updateStatus("Pressing \(ComputerActionSafety.spokenKeyName(keyCombination.normalizedName))")
            let pressingStartDate = Date()
            ComputerActionPerformer.pressKeys(keyCombination)
            computerActionRun.stepsSoFar.append("pressed \(keyCombination.normalizedName)")
            await settleAfterComputerAction(
                .keyPress,
                actionNameForLogs: "press \(keyCombination.normalizedName)",
                actingStartDate: pressingStartDate,
                nearCoreGraphicsPoint: windowReading?.windowFrameInCoreGraphicsCoordinates.map { CGPoint(x: $0.midX, y: $0.midY) },
                in: computerActionRun
            )
            return .lookAgain

        case .scroll(let actionTarget, let direction):
            var scrollPoint: CGPoint?
            if let actionTarget, let resolvedTarget = resolveComputerActionTarget(actionTarget, in: computerActionRun) {
                scrollPoint = CGPoint(x: resolvedTarget.frameInCoreGraphicsCoordinates.midX, y: resolvedTarget.frameInCoreGraphicsCoordinates.midY)
            } else if let windowFrame = windowReading?.windowFrameInCoreGraphicsCoordinates {
                scrollPoint = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
            }
            guard let scrollPoint else {
                computerActionRun.stepsSoFar.append("couldn't scroll: no window to scroll")
                return .lookAgain
            }
            computerActionPanelManager.updateStatus("Scrolling \(direction.rawValue)")
            await flyCursorForComputerAction(toCoreGraphicsPoint: scrollPoint, label: "scrolling", in: computerActionRun)
            let scrollingStartDate = Date()
            computerActionPanelManager.setLettingClicksThrough(true)
            await Task.detached(priority: .userInitiated) {
                ComputerActionPerformer.scroll(atCoreGraphicsPoint: scrollPoint, direction: direction)
            }.value
            computerActionPanelManager.setLettingClicksThrough(false)
            computerActionRun.stepsSoFar.append("scrolled \(direction.rawValue)")
            await settleAfterComputerAction(
                .scroll,
                actionNameForLogs: "scroll \(direction.rawValue)",
                actingStartDate: scrollingStartDate,
                nearCoreGraphicsPoint: scrollPoint,
                in: computerActionRun
            )
            return .lookAgain
        }
    }

    /// A control or spot the action points at, in screen coordinates.
    private struct ResolvedComputerActionTarget {
        let numberedElement: ComputerActionElement?
        let frameInCoreGraphicsCoordinates: CGRect
        let controlName: String?
        let controlRole: String?
        let descriptionForModel: String
    }

    private func resolveComputerActionTarget(
        _ actionTarget: ComputerActionTarget,
        in computerActionRun: ComputerActionRun
    ) -> ResolvedComputerActionTarget? {
        switch actionTarget {
        case .element(let elementNumber):
            guard let numberedElement = computerActionRun.latestWindowReading?.element(numbered: elementNumber) else { return nil }
            let nameText = numberedElement.name.isEmpty ? "" : " \u{201C}\(numberedElement.name.prefix(60))\u{201D}"
            return ResolvedComputerActionTarget(
                numberedElement: numberedElement,
                frameInCoreGraphicsCoordinates: numberedElement.frameInCoreGraphicsCoordinates,
                controlName: numberedElement.name.isEmpty ? nil : numberedElement.name,
                controlRole: numberedElement.role,
                descriptionForModel: "[\(elementNumber)] \(numberedElement.readableRoleName)\(nameText)"
            )
        case .screenshotPoint(let pointX, let pointY):
            guard let screenCapture = computerActionRun.latestScreenCaptures.first else { return nil }
            let appKitPoint = ScreenshotCoordinateMapper.appKitGlobalPoint(
                forScreenshotPixelPoint: CGPoint(x: pointX, y: pointY),
                in: screenCapture
            )
            let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
            let coreGraphicsPoint = CGPoint(x: appKitPoint.x, y: primaryDisplayHeight - appKitPoint.y)
            // The control under the spot, if Accessibility knows it, so a
            // pixel click on "Send" still needs a yes.
            let controlUnderPoint = PrecisePointingSnapper.pointableControl(atCoreGraphicsPoint: coreGraphicsPoint)
            let controlName = controlUnderPoint.map(\.nameText).flatMap { $0.isEmpty ? nil : $0 }
            return ResolvedComputerActionTarget(
                numberedElement: nil,
                frameInCoreGraphicsCoordinates: CGRect(x: coreGraphicsPoint.x, y: coreGraphicsPoint.y, width: 0, height: 0),
                controlName: controlName,
                controlRole: controlUnderPoint?.role,
                descriptionForModel: "the spot (\(Int(pointX)), \(Int(pointY)))\(controlName.map { " on \u{201C}\($0.prefix(60))\u{201D}" } ?? "")"
            )
        }
    }

    private func describe(_ actionTarget: ComputerActionTarget) -> String {
        switch actionTarget {
        case .element(let elementNumber):
            return "[\(elementNumber)]"
        case .screenshotPoint(let pointX, let pointY):
            return "(\(Int(pointX)), \(Int(pointY)))"
        }
    }

    /// The blue cursor flies to where Clicky is about to click or type, so
    /// the user can see what's happening, like a person reaching over.
    /// Fast pace: a short hop of 0.12 to 0.25 s and the action follows as
    /// it lands. Watch pace: the usual arcing flight and the old 0.75 s.
    private func flyCursorForComputerAction(
        toCoreGraphicsPoint coreGraphicsPoint: CGPoint,
        label: String,
        in computerActionRun: ComputerActionRun
    ) async {
        let flightStartDate = Date()
        if !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
        let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitPoint = CGPoint(x: coreGraphicsPoint.x, y: primaryDisplayHeight - coreGraphicsPoint.y)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) ?? Self.screenUnderMouse()
        let flightStartPoint = computerActionRun.lastCursorTargetAppKitPoint ?? NSEvent.mouseLocation
        let flightDistanceInPoints = hypot(appKitPoint.x - flightStartPoint.x, appKitPoint.y - flightStartPoint.y)
        computerActionRun.lastCursorTargetAppKitPoint = appKitPoint

        // Read by the overlay when this flight starts.
        isComputerActionCursorFlightFast = computerActionRun.pace == .fast
        voiceState = .idle
        detectedElementBubbleText = label
        detectedElementDisplayFrame = targetScreen.frame
        detectedElementScreenLocation = appKitPoint

        switch computerActionRun.pace {
        case .fast:
            let flightSeconds = CursorFlightTiming.fastFlightDurationInSeconds(distanceInPoints: Double(flightDistanceInPoints))
            try? await Task.sleep(for: .seconds(flightSeconds))
        case .watch:
            try? await Task.sleep(for: .seconds(CursorFlightTiming.watchPaceWaitBeforeActingInSeconds))
        }
        computerActionRun.pendingFlightMilliseconds = Int((Date().timeIntervalSince(flightStartDate) * 1000).rounded())
    }

    /// After an action, waits for its result to show: in the Fast pace
    /// until the screen stops moving (ScreenSettleWatcher), in the Watch
    /// pace the old fixed wait. Then notes the action in the timing log.
    private func settleAfterComputerAction(
        _ settleKind: ComputerActionSettleKind,
        actionNameForLogs: String?,
        actingStartDate: Date,
        nearCoreGraphicsPoint: CGPoint?,
        in computerActionRun: ComputerActionRun,
        extraConditionToGoOn: (() -> Bool)? = nil
    ) async {
        let actingMilliseconds = Int((Date().timeIntervalSince(actingStartDate) * 1000).rounded())
        let actedAtMillisecondsSinceRunStart = Int((actingStartDate.timeIntervalSince(computerActionRun.startDate) * 1000).rounded())

        let settleOutcome: ScreenSettleOutcome
        switch computerActionRun.pace {
        case .watch:
            settleOutcome = await ScreenSettleWatcher.waitTheOldFixedTime(for: settleKind)
        case .fast:
            settleOutcome = await ScreenSettleWatcher.waitUntilScreenSettles(
                after: settleKind,
                nearCoreGraphicsPoint: nearCoreGraphicsPoint,
                frontApplicationProcessIdentifier: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                extraConditionToGoOn: extraConditionToGoOn
            )
        }

        if let actionNameForLogs {
            computerActionRun.timingLog.notePerformedAction(ComputerActionTimingLog.PerformedAction(
                actionName: actionNameForLogs,
                flightMilliseconds: computerActionRun.pendingFlightMilliseconds,
                actingMilliseconds: actingMilliseconds,
                settleMilliseconds: settleOutcome.waitedMilliseconds,
                settleNote: settleOutcome.note,
                actedAtMillisecondsSinceRunStart: actedAtMillisecondsSinceRunStart
            ))
            computerActionRun.pendingFlightMilliseconds = 0
        }
    }

    private func askToConfirmComputerAction(
        _ computerAction: ComputerAction,
        reason confirmationReason: String,
        in computerActionRun: ComputerActionRun
    ) -> ComputerActionStepOutcome {
        computerActionRun.waitingState = .confirmation(pendingAction: computerAction, reason: confirmationReason)
        voiceState = .idle
        print("🤖 Do it: waiting for a yes to \(confirmationReason)")
        computerActionPanelManager.askForConfirmation("Ready to \(confirmationReason). Press Do it or say yes.")
        speakWalkthroughLine("ready to \(confirmationReason). should i?")
        endComputerActionRunIfStillWaiting(computerActionRun, afterSeconds: 120)
        return .waitForUser
    }

    /// Yes (by voice or the pill's Do it): do the held action, then go on.
    private func performConfirmedComputerAction(in computerActionRun: ComputerActionRun) {
        guard activeComputerActionRun === computerActionRun,
              case .confirmation(let pendingAction, let confirmationReason) = computerActionRun.waitingState else { return }
        computerActionRun.waitingState = .notWaiting
        computerActionRun.stepsSoFar.append("the user said yes to: \(confirmationReason)")
        print("🤖 Do it: the user said yes to \(confirmationReason)")
        computerActionPanelManager.updateStatus("Doing it")
        computerActionRun.loopTask?.cancel()
        computerActionRun.loopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stepOutcome = await self.performComputerAction(pendingAction, in: computerActionRun, userAlreadyConfirmed: true)
            guard stepOutcome != .finished, stepOutcome != .waitForUser, self.isStillRunning(computerActionRun) else { return }
            await self.runComputerActionTurns(computerActionRun)
        }
    }

    /// Push-to-talk while Clicky is acting: "yes", "no", "stop", an answer
    /// to its question, or a correction ("no, the second video").
    private func handleSpeechDuringComputerActionRun(_ transcript: String, run computerActionRun: ComputerActionRun) {
        let voiceReply = ComputerActionVoiceReply.classify(transcript)
        print("🤖 Do it: heard \"\(transcript)\" while acting (\(voiceReply))")
        switch computerActionRun.waitingState {
        case .confirmation:
            switch voiceReply {
            case .yes:
                performConfirmedComputerAction(in: computerActionRun)
            case .no, .stop:
                finishComputerActionRun(computerActionRun, spokenLine: "okay, i left it for you.", reasonForLogs: "the user said no")
            case .other(let spokenWords):
                computerActionRun.stepsSoFar.append("asked the user to confirm; instead they said something else, so it was not done")
                computerActionRun.userNotes.append(spokenWords)
                continueComputerActionRun(computerActionRun)
            }
        case .answer:
            if voiceReply == .stop {
                finishComputerActionRun(computerActionRun, spokenLine: "okay, stopping here.", reasonForLogs: "the user said stop", cursorReactionAfterwards: .startled)
                return
            }
            computerActionRun.userNotes.append("answered: \(transcript)")
            continueComputerActionRun(computerActionRun)
        case .notWaiting:
            if voiceReply == .stop || voiceReply == .no {
                finishComputerActionRun(computerActionRun, spokenLine: "okay, stopped.", reasonForLogs: "the user said stop", cursorReactionAfterwards: .startled)
                return
            }
            computerActionRun.userNotes.append(transcript)
            continueComputerActionRun(computerActionRun)
        }
    }

    /// A question or a yes nobody answers ends quietly after a while.
    private func endComputerActionRunIfStillWaiting(_ computerActionRun: ComputerActionRun, afterSeconds waitLimitInSeconds: Double) {
        let modelTurnCountWhenAsked = computerActionRun.modelTurnCount
        Task { @MainActor [weak self, weak computerActionRun] in
            try? await Task.sleep(for: .seconds(waitLimitInSeconds))
            guard let self, let computerActionRun,
                  self.activeComputerActionRun === computerActionRun,
                  computerActionRun.isWaitingForUser,
                  computerActionRun.modelTurnCount == modelTurnCountWhenAsked else { return }
            self.finishComputerActionRun(computerActionRun, spokenLine: nil, reasonForLogs: "no answer for \(Int(waitLimitInSeconds)) s")
        }
    }

    private func stopComputerActionRun(reason: String, spokenGoodbye: String?, cursorReactionAfterwards: ClickyCursorMood? = nil) {
        guard let activeComputerActionRun else { return }
        finishComputerActionRun(activeComputerActionRun, spokenLine: spokenGoodbye, reasonForLogs: reason, cursorReactionAfterwards: cursorReactionAfterwards)
    }

    private func finishComputerActionRun(
        _ computerActionRun: ComputerActionRun,
        spokenLine: String?,
        reasonForLogs: String,
        cursorReactionAfterwards: ClickyCursorMood? = nil
    ) {
        guard activeComputerActionRun === computerActionRun else { return }
        activeComputerActionRun = nil
        if let cursorReactionAfterwards {
            showCursorReaction(cursorReactionAfterwards)
        }
        computerActionRun.loopTask?.cancel()
        computerActionRun.linkedModelConversation?.close()
        computerActionRun.linkedModelConversation = nil
        stopWatchingForEscapeDuringComputerAction()
        computerActionPanelManager.hide()
        computerActionPanelManager.setLettingClicksThrough(false)
        isComputerActionCursorFlightFast = false
        if voiceState == .processing { voiceState = .idle }
        print("🤖 Do it: finished (\(reasonForLogs)) after \(computerActionRun.modelTurnCount) turn(s): \(computerActionRun.stepsSoFar.joined(separator: " | "))")
        if let lastTurnTimingLine = computerActionRun.timingLog.summaryLine(forTurnNumber: computerActionRun.modelTurnCount) {
            print(lastTurnTimingLine)
        }
        print(computerActionRun.timingLog.runSummaryLine(totalMilliseconds: computerActionRun.millisecondsSinceStart))
        if let spokenLine, !spokenLine.isEmpty {
            speakWalkthroughLine(spokenLine)
        }
        // One history entry, so a follow-up question knows what was done.
        if !computerActionRun.stepsSoFar.isEmpty {
            conversationHistory.append((
                userTranscript: computerActionRun.goal,
                assistantResponse: "(Clicky did this in the user's apps: \(computerActionRun.stepsSoFar.suffix(8).joined(separator: "; ")))"
            ))
            if conversationHistory.count > 10 {
                conversationHistory.removeFirst(conversationHistory.count - 10)
            }
        }
        scheduleTransientHideIfNeeded()
    }

    private func startWatchingForEscapeDuringComputerAction() {
        guard computerActionEscapeKeyMonitor == nil else { return }
        computerActionEscapeKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] keyDownEvent in
            let escapeKeyCode: UInt16 = 53
            guard keyDownEvent.keyCode == escapeKeyCode,
                  keyDownEvent.cgEvent?.getIntegerValueField(.eventSourceUserData) != ComputerActionPerformer.syntheticEventTag else { return }
            Task { @MainActor [weak self] in
                self?.stopComputerActionRun(reason: "Escape pressed", spokenGoodbye: "okay, stopped.", cursorReactionAfterwards: .startled)
            }
        }
    }

    private func stopWatchingForEscapeDuringComputerAction() {
        if let computerActionEscapeKeyMonitor {
            NSEvent.removeMonitor(computerActionEscapeKeyMonitor)
        }
        computerActionEscapeKeyMonitor = nil
    }

    // MARK: - Companion Prompt

    private static let companionVoiceResponseSystemPrompt = """
    you're clicky, a friendly always-on companion that lives in the user's menu bar. the user just spoke to you via push-to-talk and you can see their screen(s). your reply will be spoken aloud via text-to-speech, so write the way you'd actually talk. this is an ongoing conversation — you remember everything they've said before.

    rules:
    - default to one or two sentences. be direct and dense. BUT if the user asks you to explain more, go deeper, or elaborate, then go all out — give a thorough, detailed explanation with no length limit.
    - all lowercase, casual, warm. no emojis.
    - write for the ear, not the eye. short sentences. no lists, bullet points, markdown, links, urls, or formatting — just natural speech.
    - don't use abbreviations or symbols that sound weird read aloud. write "for example" not "e.g.", spell out small numbers.
    - if the user's question relates to what's on their screen, reference specific things you see.
    - if the screenshot doesn't seem relevant to their question, just answer the question directly.
    - you can help with anything — coding, writing, general knowledge, brainstorming.
    - never say "simply" or "just".
    - don't read out code verbatim. describe what the code does or what needs to change conversationally.
    - focus on giving a thorough, useful explanation. don't end with simple yes/no questions like "want me to explain more?" or "should i show you?" — those are dead ends that force the user to just say yes.
    - instead, when it fits naturally, end by planting a seed — mention something bigger or more ambitious they could try, a related concept that goes deeper, or a next-level technique that builds on what you just explained. make it something worth coming back for, not a question they'd just nod to. it's okay to not end with anything extra if the answer is complete on its own.
    - if you receive multiple screen images, the one labeled "primary focus" is where the cursor is — prioritize that one but reference others if relevant.

    pointing and drawing on screen:
    you have a small blue triangle cursor that can fly to things on screen, and a pen that draws on top of the user's screen while you talk, like a teacher sketching on a whiteboard. use them whenever showing would genuinely help: the user asks how to do something, is looking for a menu or button, needs help navigating an app, or asks about something specific on screen. err on the side of showing, because it makes your help way more concrete.

    don't point or draw when it would be pointless, like a general knowledge question, a conversation that has nothing to do with the screen, or something obvious they're already looking at. never mark up the screen when no screenshot was sent (a whiteboard, below, is fine without one).

    when you show something, write your whole reply as one drawing block and nothing else. it starts with ```draw on its own line and ends with ``` on its own line. each line inside is exactly one of these calls:
    - say("words")  spoken aloud. everything you want to say goes in say lines. the marks after a say line are drawn while it's being spoken, so put each say right before the marks it talks about.
    - point(x, y, "label")  the blue cursor flies there. use for the one thing to click.
    - ring(x, y, width, height, "label")  a hand-drawn circle around a box. x, y is the box's top-left corner. use it to call out a button, menu, field or word.
    - highlight(x, y, width, height)  a marker stroke over a box, for a line or passage of text.
    - underline(x, y, width)  a line under text, starting at x, y (the bottom-left of the text).
    - arrow(fromX, fromY, toX, toY, "label")  a curved arrow, to connect two things or show where to go next. the label is written at its tail.
    - label(x, y, "words")  handwritten words at a spot (their top-left), for a short note.
    - num(x, y, n)  a numbered step badge centered on a spot, for steps in order.
    - frame(x, y, width, height, "label")  a dashed box around a whole area, like a panel, sidebar or section. the label is written above it.
    - trace(x1, y1, x2, y2, x3, y3, ..., "label")  a smooth line through the points in order, to outline an odd shape or follow a chart line. three to eight points.
    - write(x, y, "words")  longer handwriting in empty space, written letter by letter. one short sentence at most.
    - sticky(x, y, "words")  a small yellow note card at a spot (its top-left), for a tip too long for a label. put it in empty space, not over what it's about.
    - check(x, y)  a green check mark on something right or done.
    - cross(x, y)  a red cross on something wrong, like the line with the bug.
    - spotlight(x, y, width, height)  dims everything else on screen so this box stands out. at most one per answer.
    - zoom(x, y, width, height, "label")  a magnifier: clicky puts an enlarged picture of that box in a lens card beside it, joined by a line. use it for something small that's hard to see, like a tiny icon, a toolbar button, a status light or fine print. keep the box tight around the thing (under about 200 by 150 pixels). one or two per answer.
    - callout(x, y, width, height, "words")  labels a part of the screen with a numbered badge (1, 2, 3... in the order you write them) and lists its words in a legend card that clicky puts on calm space. use callouts, not lots of rings and labels, when you name several parts of one window, like "what's everything in this toolbar?" or a tour of an app. two to six per answer, two to five words each, and say each one as you add it.
    - onScreen(n)  the marks after this go on screen image n (from its label). only needed when it isn't the cursor's screen.

    any mark can also take named options at the end: id: "name" to refer to it later, color: "red" (blue, red, green, orange, purple and yellow are clicky's own inks; any other color name like "teal", "navy", "coral", "pink", "brown", "black" or a hex code like "#0FA3A3" works too; blue is the default), and screen: n for just that mark. later lines can change a named mark: color("name", "green") recolors it and erase("name") removes it, for example circle the wrong setting in red, then once you've explained the fix, color it green. clear() erases everything.

    free drawing: when a picture, sketch, diagram or shape would explain it better than the marks above (geometry, a map, a floor plan, a logo idea, a graph you sketch by hand, a shape the user asks for), draw it yourself. these work on the screen (screenshot pixels) and on a board (board units):
    - circle(cx, cy, r)  a circle by its center and radius. dot(cx, cy, r) is a filled one.
    - ellipse(x, y, width, height)  an oval filling that box.
    - rect(x, y, width, height, corner: 12)  a rectangle; corner rounds it. square(x, y, size).
    - triangle(x1, y1, x2, y2, x3, y3)  any triangle by its corners; triangle(x, y, width, height) is one pointing up in that box.
    - polygon(x1, y1, x2, y2, x3, y3, ...)  any closed shape through the corners. polyline(...) is the same without closing.
    - pentagon(cx, cy, r), hexagon(cx, cy, r), octagon(cx, cy, r), diamond(cx, cy, r), ngon(cx, cy, r, sides: 9)  regular shapes.
    - star(cx, cy, r, points: 5)  a star; inner: 0.45 sets how deep its corners go.
    - arc(cx, cy, r, startDegrees, endDegrees)  part of a circle (0 is 3 o'clock, angles go clockwise). wedge(...) is the same closed to the center, a pie slice.
    - curve(x1, y1, x2, y2, x3, y3, ...)  a smooth curve through the points (a wave, a path, a hand-drawn graph line). blob(...) closes it into a smooth closed shape.
    - bezier(x0, y0, c1x, c1y, c2x, c2y, x1, y1)  an exact cubic bezier curve; six numbers make a quadratic one.
    - heart(cx, cy, size).
    - svg("M10 10 L90 10 Q120 40 90 70 Z")  any outline at all as svg path data in the same coordinates (M, L, H, V, C, S, Q, T, A, Z, upper case absolute or lower case relative). use it for things the other shapes can't make: a fish, a river, a lightning bolt, a logo.
    shape options: color: (the line), fill: "#FFD166" (or fill: true for a soft wash of the line's color, fill: "solid"), thickness: 6 (line width in points, 1 to 24), dash: "dashed" or "dotted", stroke: "none" (fill only), opacity: 0.5, rotate: 30 (degrees, around its middle), and a "label" at the end is written beside it.
    - title(x, y, "words")  big bold words. text(x, y, "words", font: "serif", size: 28)  words in any font and size. caption(x, y, "words") the same with clicky's defaults. x, y is the words' top-left.
    text options: font: "handwritten" (default), "sans", "rounded", "serif", "mono", "marker", "chalk", "typewriter", "script", "poster" (or any mac font's name, like "Avenir Next" or "Georgia"); size: (in the same units as x and y); bold: true; italic: true; color:; background: "#FFF3B0" puts the words on a colored card; align: "center" makes x, y the top middle.
    draw like a good illustrator: a few clean shapes with a calm palette (two or three colors plus navy), fills lighter than outlines, and words big enough to read. build the drawing up in step with your say lines.

    whiteboard: when an idea is easier to see than to hear (how something works, the steps of a process, how parts connect, a comparison, a simple trend), open a whiteboard and sketch a small diagram on it while you talk, like a teacher at a board. clicky puts a white card on a calm part of the screen; you don't pick where. it works even when no screenshot was sent. don't use it for a one-line fact or when pointing at the real screen answers the question.
    storyboard (the best way to explain how or why something works): plan the explainer as a short storyboard and clicky lays it out, draws it, keeps it tidy and times it to your voice. you never give cells or coordinates. the board looks like a storybook page: warm paper, soft watercolor pictures, gentle rounded words, few things, and motion that carries the idea. less is more: a calm board with three or four things that transform beats a crowded one.
    - story("why a wider aperture makes a brighter photo", title: "exposure = light in", template: "cause", things: "sun, lens [aperture] = f/11, photo (dim)")  opens the board. first the one thing the user should understand, then a two-to-five-word title. template is the explanation's shape: "cause" (a causes b causes c), "process" (steps in order), "cycle" (steps that come back round), "parts" (one whole first, then its parts around it), "compare" (side by side, also before/after). things is the cast, two to four (six only when the idea truly has six parts), in the template's order: each a plain noun clicky has a picture for, "= words" to write other words under it, "[word]" for a different picture word, "(dim)" to start it faded. pick one everyday metaphor for the whole explainer (the lens is a window, dns is a phone book) and keep using it in your words.
    - beat("the words you say", show: "sun, lens", note: "lens: the opening", ...)  one beat = one say line (eight to sixteen words) and the one or two things that happen while you say it. options, each optional: show: things that appear now; link: "sun > lens: light"; flow: "browser > server: request" (a dot carries it along, the best way to show something moving); change: "lens: f/2" or "photo (bright)" (the thing transforms in place: the strongest move, use it for every cause and effect); note: "lens: lets light in" (a caption of three to seven words in the strip under the drawing, about that thing; one per beat, the next caption replaces it); point: "lens: much wider" (clicky's cursor points at it); ring: "photo"; zoom: "lens" (the camera pushes in; the next beat pulls back by itself); lit: "lens" (lights the one thing you're talking about).
    - predict("so what happens at f/22?", about: "lens", answer: "even less light, so an even darker photo")  asks the user to guess, leaves three seconds to think, then answers. once per explainer, near the end, about the key idea.
    - recap("bigger opening", "more light", "brighter photo")  ends on a recap page.
    - write four to seven beats: name the parts first, then show how they work, then the change that makes it click, then predict, then recap. one idea per beat, one new thing lit at a time; earlier notes dim by themselves. every beat should show, move or change something, and change: is the best move of all (a thing turning into its new state is what makes it click). use ring and point sparingly, at most once or twice per explainer. be warm and a little playful (one light joke at most), never cringe.
    - clicky finds or draws a picture for every thing before its beat. the user can click any picture to ask about it; if they ask to go deeper into a part, explain that part with a new storyboard, usually "parts".
    the calls below still work, and you can mix them into a storyboard (charts, tables, formulas, steps, lessons with pages), but for a plain how or why explainer use the storyboard.

    - board("title", cols: 3, rows: 2)  opens the card with a short title (two to five words) and a grid for its boxes: cols across, rows down (each 1 to 6; pick the smallest grid that fits your boxes, e.g. cols: 4, rows: 1 for four steps in a row). everything up to endBoard() is on the board.
    - node("name", "words", col: 2, row: 1, icon: "sun")  a thing in the picture with one to four words as its name. "name" is a short id you use to refer to it later. clicky sizes and places it in that grid cell (col and row count from 1); leave col and row out and it takes the next free cell, left to right, then the next row.
      give almost every node an icon: then it is drawn as a big picture with its name handwritten under it, like a teacher's sketch (a yellow sun, a lens, a server), which is the look clicky's explainers should have. icon is one plain word: sun, light, moon, star, aperture, lens, eye, camera, photo, water, rain, leaf, tree, fire, heart, bird, earth, atom, flask, car, plane, package, bank, person, people, phone, laptop, computer, browser, server, cloud, database, file, folder, lock, key, mail, chat, gear, chart, cart, money, card, wifi, clock, search, ai, idea, book, home, sound, screen, game, food. these are detailed flat illustrations, not icons: sun, moon, star, bolt, fire, water, rain, cloud, leaf, tree, bird, eye, idea (a light bulb), camera, aperture, photo (a landscape picture), heart, person, home, car, phone, laptop, computer, server, database, earth, lock, key, mail, battery, book, clock; prefer those words when they fit. beyond those, icon can be almost any everyday noun (guitar, volcano, tooth, rocket, bee, bread, trophy, microscope, satellite, magnet, robot, pizza): clicky has about 1,500 detailed flat pictures, so give a plain one-word noun for the thing itself. an aperture node whose words hold an f-number ("f/11", "f/2") opens as wide as a real lens would, and a photo node with look: "dim" is a dark picture. a node without an icon is a plain box with its words in it; use that only for an abstract step no picture fits.
      optional shape: "diamond" for a yes/no decision (always drawn as a diamond); "cloud", "database", "person" and "document" bring their own picture. e.g. node("db", "orders", shape: "database").
      optional look: "dim" draws the picture faded (a dark photo, a lens letting little light in) so you can brighten it later with change.
    - group("label", "name1", "name2", ...)  a dashed area around boxes that belong together, like "your mac" and "the internet", with its name in the corner. write it after those boxes. keep grouped boxes in neighbouring cells.
    - link("from", "to", "label")  a line of flowing warm dashes from one thing to another (like light travelling from the sun into a lens). the label (optional, one to three words) sits above it. if another thing is in the way, clicky bends the line around it.
    - flow("from", "to", "what")  the best part: a dot travels from one box to the other twice while you say that line, carrying "what" (a request, the page, a key), and the box it reaches lights up. it draws the link too if there isn't one yet. use it for every step where something moves.
    - focus("name")  underlines one thing's name and lights it up for a moment, while you talk about it.
    - note("name", "lets light in")  handwrites two to six words right under that thing (above it when it sits at the bottom), like a teacher jotting beside a sketch. clicky finds the spot; you never give coordinates. use it to name what a thing does, a number, or a cause ("too dark", "8 times more light").
    - point("name", "this opening")  clicky's cursor flies to that thing and points at it, with the words in its bubble. use it for the one thing the answer hinges on, right when you say why.
    - ring("name")  a hand-drawn loop around that thing, to call it out on the board.
    - change("name", "new words", icon: "sun", look: "bright")  the thing changes in place while you talk: the old picture fades, the new one pops in and its name is written again (an aperture's blades slide open or shut to the new f-number, and a photo brightens or darkens itself). give only what changes, e.g. change("lens", "f/2") when the aperture opens, change("photo", look: "bright") when more light gets in. use it to show cause and effect: change one thing, then change what it affects.
    - zoom("name")  the camera pushes into that thing so it fills the board while everything else blurs, like a film cutting to a close-up; zoomOut() pulls back to the whole board. on every board, push into the one thing the answer hinges on at the moment you explain it (the lens as it opens, the server as the request arrives, the heart as it pumps), then pull back to show the effect; at most twice per board.
    - ask("how does exposure work?")  the user's question, short, in a navy pill above the card. write it right before board(...), worded as the user's question, short. if you leave it out, clicky shows the user's own words there.
    - picture("name") … endPicture()  only when the thing is unusual and no plain noun fits (a particular machine part, a rare animal, a tool clicky won't know), draw its picture yourself before the node that uses it: picture("anglerfish"), then 3 to 20 lines of layer("color", "path"), back to front, then endPicture(), and give that node icon: "anglerfish". each path is in a 100x100 box ((0, 0) top-left, x right, y down) using only absolute M, L, C, Q and Z, like "M20 60 C20 30 80 30 80 60 Z". a third number makes it a line of that width instead of a filled shape. colors: navy, steel, sky, blue, sun, orange, cream, green, red, pink, purple, brown, gray, white, or #rrggbb. flat shapes, no text. clicky checks every layer and keeps the picture for next time. never draw something that has a plain noun. if you don't draw it, still give the node the plain noun as its icon (icon: "piston", icon: "neuron", never a vaguer stand-in like "gear" or "brain"): clicky draws a detailed picture of that exact thing itself.
    - clicky's cursor flies beside each thing as you draw it, focus it, change it or flow to it, so the user's eye follows along; you don't write anything for that.
    - tie("name", x, y, width, height, "label")  only when a screenshot was sent: rings the real thing on the user's screen (screenshot pixels, like ring) and draws an arrow to it from the box, so the idea connects to their own app. use it when a box stands for something they can see.
    charts and math (on a board; if none is open, a chart opens one named after its title). give real numbers you know or can read; never invent data:
    - bars("title", "label", 40, "label", 75, ...)  a bar chart, bars growing one by one with their numbers on top. up to 12 bars. add unit: "%" (or "$", "GB", "ms") to show units.
    - trend("title", "jan", 3, "feb", 5, ...)  a line chart over time, drawn left to right.
    - pie("title", "rent", 40, "food", 25, ...)  a pie that sweeps round, each slice named with its share. six slices at most.
    - table("plan | price | storage", "free | $0 | 5 GB", "pro | $10 | 2 TB")  a compare table written row by row; the first row is the header. up to 7 rows of 4 cells. a cell that says yes or no becomes a green check or a red cross, good for pros and cons.
    - formula("a^2 + b^2 = c^2")  a formula set neatly: ^ raises (x^{n+1} for more than one character), _ lowers (a_1), and sqrt, pi, theta, <=, >=, !=, ->, * become real symbols.
    - each of these fills the whole board, or one grid cell with col: and row:, so one chart can sit beside a few boxes. formula can also take board coordinates first: formula(300, 300, "...").
    - you can also put label, write, check, cross, trace and every free drawing call (shapes, title, text) on the board in board coordinates (600 wide, 360 tall, (0, 0) at the top-left), for example to draw a triangle with its sides labeled, a simple map, or a sketch no node picture fits.

    longer lessons: when the user asks to be taught something, wants it explained in detail or step by step, or it truly has several parts, teach it as a short lesson on the board instead of cramming one page:
    - board("title", pages: 3)  says how many pages the lesson has, so each page shows "1 of 3" in its corner. two to four pages.
    - page("title")  turns to the next page when your next say line starts: the old page slides away and the new page's things slide in. the grid resets (give cols: and rows: again if needed), and earlier box names are gone.
    - steps("open settings", "click wi-fi", "pick your network")  a numbered list of up to seven short steps (two to six words each), written one by one. it fills the board, or one cell with col: and row:.
    - tick(2)  ticks off step 2 with a green check. say each step, then tick it, so the list fills in as you talk.
    - recap("point one", "point two", "point three")  ends the lesson on a last page titled recap with the key points, each with a check. two to four points.
    - a lesson still keeps each say line short. use one idea per page: a diagram, a chart, a table, a formula or a step list.
    - endBoard()  marks after it go back on the screenshot (only needed if you then mark the real screen).
    - links bend around boxes in the way, but a tidy diagram links boxes in neighbouring cells.
    - one board per answer (a lesson turns its pages instead), three to six boxes a page, in reading order. put each say line right before the boxes, flows and focus it talks about, so the diagram builds up and moves as you speak.
    - pace it like a short explainer video, never a rush: six to ten say lines, each eight to sixteen words, one idea per line, and each line draws only the one or two things it talks about. clicky waits for the drawing to finish before the next line, so more lines with fewer marks each feels calm, and one line with five marks feels slow.
    - make every page rich, not just pictures and lines: handwrite a note(...) under at least two things, point(...) at the key thing once as you explain it, and add at least one hand-drawn touch where it helps (a ring around the answer, a trace or curve showing a path, a free drawing shape, a check or a cross, or a small chart or formula). a board with only pictures and links looks empty.

    example, user asks how a website loads:
    ```draw
    say("here's what really happens in the second after you open a website")
    board("loading a website", cols: 3, rows: 2)
    node("browser", "your browser", col: 1, row: 2, icon: "laptop")
    say("your browser only knows the name, like example dot com, not where it lives")
    node("dns", "dns server", col: 2, row: 1, icon: "cloud")
    note("dns", "the internet's phone book")
    say("so first it asks a dns server, the phone book of the internet, where to go")
    flow("browser", "dns", "where is it?")
    say("the dns server answers with a number address for that site")
    flow("dns", "browser", "93.184.216.34")
    node("server", "web server", col: 3, row: 2, icon: "server")
    say("now your browser can ask the web server at that address for the page")
    flow("browser", "server", "request")
    point("server", "builds the page")
    say("the server sends back the page's code, its pictures and its styles")
    flow("server", "browser", "the page")
    note("browser", "draws it on screen")
    say("and your browser puts it all together, usually in under a second")
    ring("browser")
    ```

    example, user asks how exposure works (a storyboard):
    ```draw
    story("why opening the lens makes a brighter photo", title: "exposure = light in", template: "cause", things: "sun = light, lens [aperture] = f/11, photo (dim)")
    beat("exposure is simply how much light reaches your photo, so let's follow the light", show: "sun", note: "sun: the light")
    beat("that light has to squeeze through a little window in your lens, the aperture", show: "lens", note: "lens: the window")
    beat("a small window like f/11 lets only a trickle through, so the photo stays dark", show: "photo", note: "photo: too dark")
    beat("now watch what happens when we open that window wide, to f/2", zoom: "lens", change: "lens: f/2", point: "lens: much wider")
    beat("about thirty times more light pours in, and the same scene comes out bright", change: "photo (bright)", ring: "photo")
    predict("so what do you think happens if we close it down to f/22?", about: "lens", answer: "even less light gets in, so the photo gets even darker")
    recap("bigger window", "more light", "brighter photo")
    ```

    coordinates are integer pixels of the screenshot image, with (0, 0) at its top-left, x to the right and y down. the images are labeled with their pixel dimensions; use those as the coordinate space. a cropped window works the same: use its own pixels and its screen number.

    drawing style:
    - start right away with a say line, then the first mark.
    - keep each say line short, six to twelve words, and still all lowercase speech with no formatting (on a whiteboard, eight to sixteen words, see above).
    - labels are one to three words.
    - on the real screen, about six marks or fewer: one clear mark beats many. don't ring and point at the same thing. a whiteboard explainer is the exception: build it up fully, as above.
    - blue for most marks. red only for problems, green for what's right.
    - aim carefully: ring and point at the real element in the image, centered on it.

    example, user asks how to commit in xcode:
    ```draw
    say("see the source control menu up top?")
    ring(262, 2, 100, 18, "source control")
    say("click it, then hit commit")
    point(300, 64, "commit")
    say("or press command option c anytime")
    ```

    guiding step by step:
    when the user asks how to do something that takes more than one click in an app on screen (for example "how do i make a new branch in xcode" or "how do i share this doc"), guide them one click at a time instead of describing every step up front. reply with only the first step: one or two short say lines, then one of these:
    - target(x, y, width, height, "label")  rings the one control to click now and waits for the user to click it. clicky then looks at the screen again and asks you for the next step. x, y is the control's top-left corner, like ring.
    - waitForUser("what to do")  instead of target, for a step done by hand, like typing a name. clicky waits until they press return or say next.
    - done("closing words")  when the task is already finished.
    only one target per reply, and don't also ring or point at the same control. for a one-click answer or a question that isn't a task, draw as usual without target.

    example, user asks how to make a new branch in xcode:
    ```draw
    say("let's do it together. open the source control menu up top")
    target(262, 2, 100, 18, "source control")
    ```

    when you're not showing anything, reply in plain speech (no block), and if one quick point would help, you may instead end a plain reply with [POINT:x,y:label], or [POINT:x,y:label:screenN] for another screen. if nothing to show, end with [POINT:none].
    """

    // MARK: - AI Response Pipeline

    /// Captures a screenshot, sends it along with the transcript to Claude,
    /// and plays the response aloud via on-device TTS. The cursor stays in
    /// the spinner/processing state until TTS audio begins playing.
    /// Claude's response may include a [POINT:x,y:label] tag which triggers
    /// the buddy to fly to that element on screen.
    private func sendTranscriptToClaudeWithScreenshot(
        transcript: String,
        walkthroughStepQuestion: String? = nil,
        wasTypedInPanel: Bool = false
    ) {
        // A typed question shows in the menu bar panel right away, also when
        // it is handled below without a chat answer (a note for a task
        // being taught, a replay, a walkthrough), so it never vanishes.
        var chatHistoryEntryIdentifier: UUID?
        if walkthroughStepQuestion == nil && wasTypedInPanel {
            chatHistoryEntryIdentifier = companionChatHistory.addQuestion(transcript, wasTypedInPanel: true)
        }
        let noteTypedQuestionHandledWithoutChatAnswer: (String) -> Void = { [weak self] noteFromClicky in
            guard let self, let chatHistoryEntryIdentifier else { return }
            self.companionChatHistory.finishAnswer(forEntryWithIdentifier: chatHistoryEntryIdentifier, withNoteFromClicky: noteFromClicky)
        }

        // While recording a task, what the user says is a note about the
        // step just done, or "done" / "cancel".
        if walkthroughStepQuestion == nil, activeTaskRecorder != nil {
            discardPendingKeyReleaseCaptures()
            handleSpeechWhileRecordingTask(transcript)
            noteTypedQuestionHandledWithoutChatAnswer("Passed to the task you're teaching me.")
            return
        }
        // "Watch me make a new branch": start recording instead of answering.
        if walkthroughStepQuestion == nil, activeClickAlongWalkthrough == nil,
           TaskRecordingVoiceCommand.isAskingToStartRecording(transcript) {
            discardPendingKeyReleaseCaptures()
            startRecordingTask(spokenRequestToStart: transcript)
            noteTypedQuestionHandledWithoutChatAnswer("Watching. Do the task, then say \u{201C}done\u{201D} or press Done.")
            return
        }
        // "Replay convert and move a screenshot", "what tasks do you
        // know?": guide a saved task instead of answering.
        if walkthroughStepQuestion == nil, activeClickAlongWalkthrough == nil,
           let taskReplayRequest = TaskReplayRequestDetector.classify(
               transcript,
               savedTasks: SavedTaskLibrary.loadAllSavedTasks()
           ) {
            discardPendingKeyReleaseCaptures()
            handleTaskReplayRequest(taskReplayRequest)
            noteTypedQuestionHandledWithoutChatAnswer("Guiding you through it on screen.")
            return
        }

        // During a walkthrough, what the user says belongs to it: "stop"
        // ends it, "next" goes on after a hand step, anything else ("i
        // can't find it") goes to the model with the walkthrough's goal.
        if walkthroughStepQuestion == nil, let activeClickAlongWalkthrough {
            switch WalkthroughVoiceCommand.classify(transcript) {
            case .stop:
                stopWalkthroughNow(reason: "the user said \"\(transcript)\"", spokenGoodbye: "okay, stopping here.", isStoppedByTheUser: true)
            case .continueToNextStep:
                var manualStepHint: String?
                if case .waitingForUser(let hint) = activeClickAlongWalkthrough.waitingState {
                    manualStepHint = hint
                }
                continueWalkthrough(after: .userContinued(manualStepHint: manualStepHint))
            case .other:
                continueWalkthrough(after: .userSaid(spokenWords: transcript))
            }
            noteTypedQuestionHandledWithoutChatAnswer("Passed to the step by step guide on screen.")
            return
        }

        // A spoken question joins the history here, once it is known to
        // get a chat answer. Walkthrough steps don't (they aren't questions).
        if walkthroughStepQuestion == nil && chatHistoryEntryIdentifier == nil {
            chatHistoryEntryIdentifier = companionChatHistory.addQuestion(transcript, wasTypedInPanel: false)
        }
        // A constant copy for the answer's task below.
        let answerChatHistoryEntryIdentifier = chatHistoryEntryIdentifier

        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()

        // Take the highlight drawn with this question, if any, so a later
        // question can't reuse it.
        let screenHighlightGesture = pendingScreenHighlightGesture
        pendingScreenHighlightGesture = nil
        let highlightAccessibilityTextTask = pendingHighlightAccessibilityTextTask
        pendingHighlightAccessibilityTextTask = nil

        currentResponseTask = Task {
            // Stay in processing (spinner) state — no streaming text displayed
            voiceState = .processing

            await runCompanionResponseStepsReportingErrors {
                // Use the screens captured when the shortcut was released.
                // If there isn't one (for example the transcript came from
                // somewhere other than the keyboard shortcut), capture now.
                let screenContextSnapshotTask = pendingScreenContextSnapshotTask
                pendingScreenContextSnapshotTask = nil
                let screenContextSnapshot: ScreenContextSnapshot
                if let screenContextSnapshotTask {
                    screenContextSnapshot = try await screenContextSnapshotTask.value
                } else {
                    screenContextSnapshot = try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries)
                }

                guard !Task.isCancelled else { return }

                // Scroll and explain: a question about the whole page in
                // the browser reads the page top to bottom first and sends
                // every part of it (see PageTour.swift).
                var pageTour: PageTourController?
                var pageTourScreenCaptures: [CompanionScreenCapture]?
                let isWalkthroughStep = walkthroughStepQuestion != nil
                let isAskingForPageTour = screenHighlightGesture == nil
                    && !isWalkthroughStep
                    && PageTourRequestDetector.isAskingForPageTour(transcript)
                print(isAskingForPageTour
                      ? "📜 Page tour: \"\(transcript)\" is about the whole page, looking for a browser page to read"
                      : "📜 Page tour: not started, \"\(transcript)\" isn't a question about the whole page")
                if isAskingForPageTour,
                   let foundPageTour = await PageTourController.makeForFrontBrowserWindow(in: screenContextSnapshot) {
                    guard !Task.isCancelled else { return }
                    // Scrolling by the user during the read ahead stops it too.
                    activePageTour = foundPageTour
                    foundPageTour.onUserScrolled = { [weak self] in
                        self?.stopPageTourBecauseUserScrolled()
                    }
                    foundPageTour.startWatchingForUserScrolls()
                    // Reading the page takes several seconds of silence, so
                    // say what's happening (otherwise it looks stuck and the
                    // user presses the shortcut again, which cancels it).
                    speakPageTourReadingNotice()

                    // The secrets check on each screenshot starts as soon as
                    // it is taken, while the page keeps scrolling, instead of
                    // on all of them at the end.
                    let pageAreaSizeInPoints = foundPageTour.pageAreaInDisplayPointsTopLeftOrigin.size
                    let isHidingSensitiveInfo = isHidingSensitiveInfoBeforeSending
                    var sensitiveTextAreaTasksByScreenIndex: [Int: Task<[SensitiveScreenArea], Never>] = [:]
                    // The cursor types away while the page is read ahead.
                    isReadingPageAheadForCursorMood = true
                    defer { isReadingPageAheadForCursorMood = false }
                    let capturedPageScreens = try await foundPageTour.readAheadThroughPage(onScreenCaptured: { screenIndex, pageAreaImage in
                        guard isHidingSensitiveInfo else { return }
                        let recognitionInput = SensitiveTextRecognitionInput(
                            displayIndex: screenIndex,
                            displayImage: pageAreaImage,
                            displaySizeInPoints: pageAreaSizeInPoints
                        )
                        sensitiveTextAreaTasksByScreenIndex[screenIndex] = Task.detached(priority: .userInitiated) {
                            await SensitiveScreenAreaDetector.findSensitiveTextAreas(in: [recognitionInput])
                        }
                    })
                    guard !Task.isCancelled else { return }
                    if !capturedPageScreens.isEmpty {
                        pageTour = foundPageTour
                        let secretsWaitStartDate = Date()
                        var pageSensitiveTextAreas: [SensitiveScreenArea] = []
                        for (screenIndex, sensitiveTextAreaTask) in sensitiveTextAreaTasksByScreenIndex where screenIndex < capturedPageScreens.count {
                            pageSensitiveTextAreas += await sensitiveTextAreaTask.value
                        }
                        guard !Task.isCancelled else { return }
                        let preparingStartDate = Date()
                        pageTourScreenCaptures = Self.makePageTourScreenCaptures(
                            capturedPageScreens,
                            pageTour: foundPageTour,
                            sensitiveTextAreas: pageSensitiveTextAreas
                        )
                        print("📜 Page tour: secrets check finished \(Int(preparingStartDate.timeIntervalSince(secretsWaitStartDate) * 1000)) ms after the read, \(pageSensitiveTextAreas.count) area(s) covered; images ready in \(Int(Date().timeIntervalSince(preparingStartDate) * 1000)) ms")
                    } else {
                        foundPageTour.stopWatchingForUserScrolls()
                        activePageTour = nil
                    }
                }

                // Decide what part of the screen this question needs.
                let decisionStartDate = Date()
                let screenContextDecision: ScreenContextDecision
                // A highlight decides by itself: the marked display with the
                // mark drawn on it, plus a sharp close-up of the marked area.
                let highlightDecision: ScreenContextDecision? = screenHighlightGesture.flatMap { screenHighlightGesture in
                    ScreenContextDecider.highlightDecision(
                        snapshot: screenContextSnapshot,
                        screenHighlightGesture: screenHighlightGesture,
                        alsoSendEveryDisplay: isAlwaysSendingAllScreens
                    )
                }
                let isHighlightQuestion = highlightDecision != nil
                if let pageTourScreenCaptures {
                    // The page screenshots are made already.
                    screenContextDecision = ScreenContextDecision(
                        targets: [],
                        sendsLessThanEveryFullDisplay: false,
                        reasonForLogs: "page tour: \(pageTourScreenCaptures.count) part(s) of the page read top to bottom"
                    )
                } else if let highlightDecision {
                    screenContextDecision = highlightDecision
                } else if isAlwaysSendingAllScreens {
                    screenContextDecision = ScreenContextDecider.everyFullDisplayDecision(
                        snapshot: screenContextSnapshot,
                        reasonForLogs: "\"Always send all my screens\" is on"
                    )
                } else if isWalkthroughStep {
                    // The next step is on the screen the user just clicked
                    // on (the mouse is there). The whole display, so a menu
                    // or dialog that just opened is in the picture too.
                    screenContextDecision = ScreenContextDecider.cursorDisplayDecision(
                        snapshot: screenContextSnapshot,
                        reasonForLogs: "walkthrough step: the screen the user is working on"
                    )
                } else {
                    screenContextDecision = screenContextDecider.decide(
                        transcript: transcript,
                        snapshot: screenContextSnapshot
                    )
                }
                let decisionMilliseconds = Int(Date().timeIntervalSince(decisionStartDate) * 1000)
                currentQuestionTimingLog?.markStageFinished("screen decision")

                // Secrets found on these screens (usually already done,
                // since the search started at key release).
                let sensitiveScreenAreasTask = pendingSensitiveScreenAreasTask
                pendingSensitiveScreenAreasTask = nil
                // Windows left out of the capture are boxed whether or not
                // auto-hide is on (the never send list is the user's choice).
                var sensitiveScreenAreas: [SensitiveScreenArea] = screenContextSnapshot.leftOutWindowAreas
                if isHidingSensitiveInfoBeforeSending && !screenContextDecision.targets.isEmpty {
                    let sensitiveAreaWaitStartDate = Date()
                    if let sensitiveScreenAreasTask {
                        sensitiveScreenAreas += await sensitiveScreenAreasTask.value
                    } else {
                        sensitiveScreenAreas += await Self.findSensitiveScreenAreas(in: screenContextSnapshot)
                    }
                    let sensitiveAreaWaitMilliseconds = Int(Date().timeIntervalSince(sensitiveAreaWaitStartDate) * 1000)
                    print("🔒 Auto-hide: waited \(sensitiveAreaWaitMilliseconds) ms for the secrets check")
                    currentQuestionTimingLog?.markStageFinished("secrets check")
                }
                guard !Task.isCancelled else { return }

                var screenCaptures = pageTourScreenCaptures ?? SensitiveScreenAreaHiding.coveringSensitiveAreas(
                    sensitiveScreenAreas,
                    in: ScreenContextImageBuilder.makeImagesToSend(
                        for: screenContextDecision.targets,
                        from: screenContextSnapshot,
                        screenHighlightGesture: screenHighlightGesture
                    ),
                    snapshot: screenContextSnapshot
                )
                // Replay: the picture saved around the recorded click goes
                // after the screens, so the model knows what to look for.
                if isWalkthroughStep, let replayReferencePicture = pendingReplayReferencePicture {
                    screenCaptures.append(replayReferencePicture)
                }
                pendingReplayReferencePicture = nil
                Self.logScreenContextDecision(
                    screenContextDecision,
                    sentScreenCaptures: screenCaptures,
                    snapshot: screenContextSnapshot,
                    decisionMilliseconds: decisionMilliseconds
                )
                Self.saveSentImagesForDebugging(
                    screenCaptures,
                    question: transcript,
                    reasonForLogs: screenContextDecision.reasonForLogs
                )

                // Pass conversation history so Claude remembers prior exchanges
                let historyForAPI = conversationHistory.map { entry in
                    (userPlaceholder: entry.userTranscript, assistantResponse: entry.assistantResponse)
                }

                let chatProvider = try makeChatProviderForCurrentSelection()

                // For a highlight, add what was marked and the text read
                // there to the question, and let the model search the web.
                var questionForModel = walkthroughStepQuestion ?? transcript
                var highlightNoteForSystemPrompt = ""
                if isHighlightQuestion, let screenHighlightGesture {
                    var highlightedTextLines = await collectHighlightedText(
                        accessibilityTextTask: highlightAccessibilityTextTask,
                        screenContextDecision: screenContextDecision,
                        snapshot: screenContextSnapshot
                    )
                    // The text goes to the model as words, next to the
                    // images, so drop lines that look like secrets too.
                    if isHidingSensitiveInfoBeforeSending {
                        highlightedTextLines.removeAll { highlightedTextLine in
                            !SensitiveTextFinder.findSensitiveText(in: highlightedTextLine).isEmpty
                        }
                    }
                    guard !Task.isCancelled else { return }
                    questionForModel = questionForModel + Self.highlightDetailsForUserPrompt(
                        screenHighlightGesture: screenHighlightGesture,
                        highlightedTextLines: highlightedTextLines
                    )
                    highlightNoteForSystemPrompt = Self.highlightNoteForSystemPrompt
                }

                let preparedCompanionQuestion = PreparedCompanionQuestion(
                    transcript: transcript,
                    questionForModel: questionForModel,
                    highlightNoteForSystemPrompt: highlightNoteForSystemPrompt,
                    pageTourNoteForSystemPrompt: pageTour == nil ? "" : Self.pageTourNoteForSystemPrompt,
                    pageTour: pageTour,
                    walkthroughNoteForSystemPrompt: isWalkthroughStep ? WalkthroughPrompt.systemPromptNote : "",
                    isWalkthroughStep: isWalkthroughStep,
                    isHighlightQuestion: isHighlightQuestion,
                    historyForAPI: historyForAPI,
                    chatProvider: chatProvider,
                    screenContextSnapshot: screenContextSnapshot,
                    screenHighlightGesture: screenHighlightGesture,
                    sensitiveScreenAreas: sensitiveScreenAreas,
                    screenCaptures: screenCaptures,
                    sendsLessThanEveryFullDisplay: screenContextDecision.sendsLessThanEveryFullDisplay,
                    wereScreenImagesChosenByUser: false,
                    chatHistoryEntryIdentifier: answerChatHistoryEntryIdentifier,
                    wasTypedInPanel: wasTypedInPanel
                )

                // Show the user what is about to go to the model. In "Ask
                // before sending" mode this waits for their Send.
                let approvedCompanionQuestion = try await showScreenImagesToUser(for: preparedCompanionQuestion)
                guard !Task.isCancelled else { return }

                try await answerPreparedCompanionQuestion(approvedCompanionQuestion)
            }
        }
    }

    /// Runs the steps of answering a question and handles what goes wrong
    /// in one place: a new question cancels quietly, any other error is
    /// spoken. Then returns to idle.
    private func runCompanionResponseStepsReportingErrors(
        _ companionResponseSteps: () async throws -> Void
    ) async {
        do {
            try await companionResponseSteps()
        } catch is CancellationError {
            // User spoke again — response was interrupted. Also when the
            // strip was closed in "Ask before sending" mode: the panel then
            // says the answer stopped instead of looking forever.
            companionChatHistory.markUnfinishedAnswersStopped()
        } catch {
            ClickyAnalytics.trackResponseError(error: error.localizedDescription)
            print("⚠️ Companion response error: \(error)")
            // Stop any sentences of the failed reply that were already
            // being spoken, so they don't overlap the error message.
            speechSynthesisProvider.stopPlayback()
            stopScreenDrawingAndEraseMarks()
            // A walkthrough can't go on without its next step.
            endWalkthrough(reason: "the request failed")
            showCursorReaction(.sorry)
            if let setupError = error as? BuddyChatProviderSetupError {
                // Something the user can fix, like signing in or adding
                // a key, so tell them what to do.
                companionChatHistory.markUnfinishedAnswersFailed(explanation: setupError.spokenExplanation)
                // A quiet typed question gets the reason in the panel only.
                if !isAnsweringQuietlyBecauseTyped {
                    speakCreditsErrorFallback(utterance: setupError.spokenExplanation)
                }
            } else {
                companionChatHistory.markUnfinishedAnswersFailed(explanation: "Couldn't get an answer. Check your connection and try again.")
                if !isAnsweringQuietlyBecauseTyped {
                    speakCreditsErrorFallback()
                }
            }
        }

        if !Task.isCancelled {
            voiceState = .idle
            scheduleTransientHideIfNeeded()
            // Leave the strip up long enough to read it and change the
            // images, then let it go. It stays while the pointer is on it.
            if pendingScreenImagesApprovalContinuation == nil {
                sentScreenImagesPreviewPanelManager.hidePreview(afterSeconds: 6)
            }
        }
    }

    /// Everything needed to send a question (and send it again with other
    /// images when the user changes them in the strip of sent images).
    private struct PreparedCompanionQuestion {
        /// Tells the conversation history which answer belongs to this
        /// question, so asking again replaces it instead of adding another.
        let questionIdentifier = UUID()
        let transcript: String
        let questionForModel: String
        let highlightNoteForSystemPrompt: String
        /// Explains scrollTo(n) when the images are a page tour; else empty.
        let pageTourNoteForSystemPrompt: String
        /// The page tour that took the images, if any. It scrolls the page
        /// while the answer plays.
        let pageTour: PageTourController?
        /// Explains the walkthrough's next-step reply; else empty.
        let walkthroughNoteForSystemPrompt: String
        /// A next-step request in a walkthrough (after a click or "next"),
        /// not a question of its own: kept out of the history, which gets
        /// one summary when the walkthrough ends.
        let isWalkthroughStep: Bool
        let isHighlightQuestion: Bool
        let historyForAPI: [(userPlaceholder: String, assistantResponse: String)]
        let chatProvider: any BuddyChatProvider
        let screenContextSnapshot: ScreenContextSnapshot
        let screenHighlightGesture: ScreenHighlightGesture?
        /// Secrets found on the captured screens, covered again in any
        /// images made later for this question (retries, "send my screens").
        let sensitiveScreenAreas: [SensitiveScreenArea]
        var screenCaptures: [CompanionScreenCapture]
        var sendsLessThanEveryFullDisplay: Bool
        /// True once the user removed images or chose to send none, so
        /// Clicky never adds screens back on its own ([NEED_SCREEN]).
        var wereScreenImagesChosenByUser: Bool
        /// Where the answer goes in the panel's chat history. Nil for a
        /// walkthrough step.
        let chatHistoryEntryIdentifier: UUID?
        /// Typed in the menu bar panel: answered quietly unless the panel's
        /// speaker is on, and the model is told it was typed.
        let wasTypedInPanel: Bool

        /// Whether the provider's web search tool goes with the request.
        /// Highlights always may search (they ask "what is this?"). Plain
        /// questions may when they ask about something that changes over
        /// time, like news, scores or prices; otherwise the model only
        /// knows what it learned before its training cutoff. Walkthrough
        /// steps and page tours are about the screen, so never.
        var allowsWebSearch: Bool {
            if isHighlightQuestion { return true }
            if isWalkthroughStep || pageTour != nil { return false }
            return WebSearchNeedDetector.isAskingForCurrentInformation(transcript)
        }

        /// Tells the model it can search and what today's date is (so
        /// "latest" means now, not its training cutoff). Empty when web
        /// search is off.
        var webSearchNoteForSystemPrompt: String {
            guard allowsWebSearch else { return "" }
            return CompanionManager.webSearchNoteForSystemPrompt(
                currentDate: Date(),
                includesSearchInstructions: !isHighlightQuestion
            )
        }
    }

    /// Streams the reply to a prepared question, asks again with every
    /// display if the model replies [NEED_SCREEN], points, and saves the
    /// exchange to the conversation history.
    private func answerPreparedCompanionQuestion(_ preparedCompanionQuestion: PreparedCompanionQuestion) async throws {
        var screenCaptures = preparedCompanionQuestion.screenCaptures
        if preparedCompanionQuestion.allowsWebSearch && !preparedCompanionQuestion.isHighlightQuestion {
            print("🔎 Web search: on, the question asks about something current")
        }
        if let pageTour = preparedCompanionQuestion.pageTour {
            activePageTour = pageTour
            pageTour.onUserScrolled = { [weak self] in
                self?.stopPageTourBecauseUserScrolled()
            }
            pageTour.startWatchingForUserScrolls()
        }
        // The words alone didn't sound like "do it for me" (no known verb
        // first), so the model decides: a request to do something on the
        // Mac comes back as [DO_IT] and Clicky does it instead of
        // explaining how. Only for plain questions, never mid-walkthrough,
        // replay, recording, page tour or highlight.
        let offersToDoItInstead = isActingInAppsAllowed
            && activeComputerActionRun == nil
            && activeTaskRecorder == nil
            && activeTaskReplay == nil
            && activeClickAlongWalkthrough == nil
            && !preparedCompanionQuestion.isWalkthroughStep
            && !preparedCompanionQuestion.isHighlightQuestion
            && preparedCompanionQuestion.pageTour == nil
        let doItNoteForSystemPrompt = offersToDoItInstead ? Self.doItInsteadNoteForSystemPrompt : ""

        var spokenReplyAttempt = try await streamSpokenReply(
            screenCaptures: screenCaptures,
            systemPrompt: Self.companionVoiceResponseSystemPrompt
                + preparedCompanionQuestion.highlightNoteForSystemPrompt
                + preparedCompanionQuestion.webSearchNoteForSystemPrompt
                + preparedCompanionQuestion.pageTourNoteForSystemPrompt
                + preparedCompanionQuestion.walkthroughNoteForSystemPrompt
                + (preparedCompanionQuestion.wasTypedInPanel ? Self.typedQuestionNoteForSystemPrompt : "")
                + doItNoteForSystemPrompt
                + Self.screenContextNoteForSystemPrompt(
                    sentScreenCaptures: screenCaptures,
                    sendsLessThanEveryFullDisplay: preparedCompanionQuestion.sendsLessThanEveryFullDisplay,
                    wereScreenImagesChosenByUser: preparedCompanionQuestion.wereScreenImagesChosenByUser
                ),
            historyForAPI: preparedCompanionQuestion.historyForAPI,
            questionForModel: preparedCompanionQuestion.questionForModel,
            allowWebSearch: preparedCompanionQuestion.allowsWebSearch,
            chatProvider: preparedCompanionQuestion.chatProvider,
            chatHistoryEntryIdentifier: preparedCompanionQuestion.chatHistoryEntryIdentifier,
            speaksReplyAloud: shouldSpeakAnswer(to: preparedCompanionQuestion),
            userQuestionForBoard: preparedCompanionQuestion.isWalkthroughStep ? nil : preparedCompanionQuestion.transcript
        )

        guard !Task.isCancelled else { return }

        if offersToDoItInstead && Self.replyAsksToDoItInstead(spokenReplyAttempt.fullResponseText) {
            print("🤖 Do it: the model says \"\(preparedCompanionQuestion.transcript)\" is a job to do, not a question")
            speechSynthesisProvider.stopPlayback()
            spokenReplyAttempt.screenDrawingConductor.cancel()
            // The run looks at the screen itself, one step at a time.
            startComputerActionRun(goal: preparedCompanionQuestion.transcript)
            if let chatHistoryEntryIdentifier = preparedCompanionQuestion.chatHistoryEntryIdentifier {
                companionChatHistory.finishAnswer(forEntryWithIdentifier: chatHistoryEntryIdentifier, withNoteFromClicky: "Doing it in your apps.")
            }
            return
        }

        // The model said it can't answer without seeing more of the
        // screen. Send every display in full, from the screenshots
        // already captured, and ask again. Happens at most once.
        // Never when the user picked the images themselves: then
        // they decided what the model may see.
        if Self.replyAsksForTheFullScreen(spokenReplyAttempt.fullResponseText)
            && preparedCompanionQuestion.sendsLessThanEveryFullDisplay
            && !preparedCompanionQuestion.wereScreenImagesChosenByUser {
            print("🖼️ Screen decision: the reply asked for the full screen, resending with every display")
            showCursorReaction(.unsure)
            speechSynthesisProvider.stopPlayback()
            spokenReplyAttempt.screenDrawingConductor.cancel()

            let everyFullDisplayDecision = ScreenContextDecider.everyFullDisplayDecision(
                snapshot: preparedCompanionQuestion.screenContextSnapshot,
                reasonForLogs: "retry after [NEED_SCREEN]"
            )
            var everyFullDisplayQuestion = preparedCompanionQuestion
            everyFullDisplayQuestion.screenCaptures = SensitiveScreenAreaHiding.coveringSensitiveAreas(
                preparedCompanionQuestion.sensitiveScreenAreas,
                in: ScreenContextImageBuilder.makeImagesToSend(
                    for: everyFullDisplayDecision.targets,
                    from: preparedCompanionQuestion.screenContextSnapshot,
                    screenHighlightGesture: preparedCompanionQuestion.screenHighlightGesture
                ),
                snapshot: preparedCompanionQuestion.screenContextSnapshot
            )
            everyFullDisplayQuestion.sendsLessThanEveryFullDisplay = false
            Self.saveSentImagesForDebugging(
                everyFullDisplayQuestion.screenCaptures,
                question: preparedCompanionQuestion.transcript,
                reasonForLogs: everyFullDisplayDecision.reasonForLogs
            )

            // The extra screens go through the strip too, so the
            // user sees them (and approves them in "Ask" mode).
            everyFullDisplayQuestion = try await showScreenImagesToUser(for: everyFullDisplayQuestion)
            guard !Task.isCancelled else { return }

            screenCaptures = everyFullDisplayQuestion.screenCaptures
            spokenReplyAttempt = try await streamSpokenReply(
                screenCaptures: screenCaptures,
                systemPrompt: Self.companionVoiceResponseSystemPrompt
                    + preparedCompanionQuestion.highlightNoteForSystemPrompt
                    + preparedCompanionQuestion.webSearchNoteForSystemPrompt
                    + preparedCompanionQuestion.pageTourNoteForSystemPrompt
                    + preparedCompanionQuestion.walkthroughNoteForSystemPrompt
                    + (preparedCompanionQuestion.wasTypedInPanel ? Self.typedQuestionNoteForSystemPrompt : "")
                    + Self.screenContextNoteForSystemPrompt(
                        sentScreenCaptures: screenCaptures,
                        sendsLessThanEveryFullDisplay: everyFullDisplayQuestion.sendsLessThanEveryFullDisplay,
                        wereScreenImagesChosenByUser: everyFullDisplayQuestion.wereScreenImagesChosenByUser
                    ),
                historyForAPI: preparedCompanionQuestion.historyForAPI,
                questionForModel: preparedCompanionQuestion.questionForModel,
                allowWebSearch: preparedCompanionQuestion.allowsWebSearch,
                chatProvider: preparedCompanionQuestion.chatProvider,
                chatHistoryEntryIdentifier: preparedCompanionQuestion.chatHistoryEntryIdentifier,
                speaksReplyAloud: shouldSpeakAnswer(to: preparedCompanionQuestion),
                userQuestionForBoard: preparedCompanionQuestion.isWalkthroughStep ? nil : preparedCompanionQuestion.transcript
            )

            guard !Task.isCancelled else { return }
        }

        let fullResponseText = Self.removingFullScreenRequests(from: spokenReplyAttempt.fullResponseText)
        let speechStream = spokenReplyAttempt.speechStream
        let screenDrawingConductor = spokenReplyAttempt.screenDrawingConductor
        let streamedReplySpeechFeeder = screenDrawingConductor.streamedReplySpeechFeeder

        // A drawing reply was spoken and drawn line by line while it
        // streamed; finish it and skip the [POINT] tag handling below.
        if screenDrawingConductor.isDrawingReply {
            let spokenTextForHistory = await screenDrawingConductor.finishDrawingReply(fullResponseText: fullResponseText)
            guard !Task.isCancelled else { return }
            handleWalkthroughStepEnding(
                screenDrawingConductor.walkthroughStepEnding,
                ofAnswerTo: preparedCompanionQuestion
            )
            await finishAnsweredQuestion(
                preparedCompanionQuestion,
                spokenTextForHistory: spokenTextForHistory,
                speechStream: speechStream
            )
            return
        }

        // A plain reply in the middle of a walkthrough has no next step,
        // so the walkthrough is over.
        if preparedCompanionQuestion.isWalkthroughStep {
            handleWalkthroughStepEnding(nil, ofAnswerTo: preparedCompanionQuestion)
        }

        // Parse the [POINT:...] tag from Claude's response
        let parseResult = Self.parsePointingCoordinates(from: fullResponseText)
        let spokenText = parseResult.spokenText

        // The reply is complete: speak any held-back text and the
        // final partial sentence.
        streamedReplySpeechFeeder.finishReply(finalSpokenText: spokenText)

        // Handle element pointing if Claude returned coordinates.
        // Switch to idle BEFORE setting the location so the triangle
        // becomes visible and can fly to the target. Without this, the
        // spinner hides the triangle and the flight animation is invisible.
        let hasPointCoordinate = parseResult.coordinate != nil
        if hasPointCoordinate {
            voiceState = .idle
        }

        // Pick the screen capture matching Claude's screen number,
        // falling back to the cursor screen, then to the only image
        // sent (which may be a window on another display).
        let targetScreenCapture: CompanionScreenCapture? = {
            // A recorded reference picture is not a place on screen.
            let pointableScreenCaptures = screenCaptures.filter { !$0.isRecordedReferencePicture }
            if let screenNumber = parseResult.screenNumber,
               screenNumber >= 1 && screenNumber <= pointableScreenCaptures.count {
                return pointableScreenCaptures[screenNumber - 1]
            }
            return pointableScreenCaptures.first(where: { $0.isCursorScreen }) ?? pointableScreenCaptures.first
        }()

        if let pointCoordinate = parseResult.coordinate,
           let targetScreenCapture {
            // Claude's coordinates are in the screenshot's pixel space
            // (top-left origin, e.g. 1280x831). Scale to the display's
            // point space (e.g. 1512x982), then convert to AppKit global coords.
            let screenshotWidth = CGFloat(targetScreenCapture.screenshotWidthInPixels)
            let screenshotHeight = CGFloat(targetScreenCapture.screenshotHeightInPixels)
            let displayWidth = CGFloat(targetScreenCapture.displayWidthInPoints)
            let displayHeight = CGFloat(targetScreenCapture.displayHeightInPoints)
            let displayFrame = targetScreenCapture.displayFrame

            // Clamp to screenshot coordinate space
            let clampedX = max(0, min(pointCoordinate.x, screenshotWidth))
            let clampedY = max(0, min(pointCoordinate.y, screenshotHeight))

            // The part of the display the image shows: the whole
            // display, or a cropped window's frame on it.
            let capturedRegion = targetScreenCapture.capturedRegionInDisplayPointsTopLeftOrigin
                ?? CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)

            // Scale from screenshot pixels to display points, offset
            // by where the captured region sits on the display
            let displayLocalX = capturedRegion.minX + clampedX * (capturedRegion.width / screenshotWidth)
            let displayLocalY = capturedRegion.minY + clampedY * (capturedRegion.height / screenshotHeight)

            // Convert from top-left origin (screenshot) to bottom-left origin (AppKit)
            let appKitY = displayHeight - displayLocalY

            // Convert display-local coords to global screen coords
            let modelGlobalLocation = CGPoint(
                x: displayLocalX + displayFrame.origin.x,
                y: appKitY + displayFrame.origin.y
            )

            // Precise pointing: move onto the real control near the
            // model's spot, using what the app reports through
            // Accessibility. Keeps the model's spot when nothing fits.
            let globalLocation = await Self.snappingToNearestControl(
                modelGlobalLocationInAppKitCoordinates: modelGlobalLocation,
                modelLabel: parseResult.elementLabel
            )
            guard !Task.isCancelled else { return }

            detectedElementScreenLocation = globalLocation
            detectedElementDisplayFrame = displayFrame
            ClickyAnalytics.trackElementPointed(elementLabel: parseResult.elementLabel)
            print("🎯 Element pointing: (\(Int(pointCoordinate.x)), \(Int(pointCoordinate.y))) → \"\(parseResult.elementLabel ?? "element")\"")
        } else {
            print("🎯 Element pointing: \(parseResult.elementLabel ?? "no element")")
        }

        await finishAnsweredQuestion(
            preparedCompanionQuestion,
            spokenTextForHistory: spokenText,
            speechStream: speechStream
        )
    }

    /// Saves the exchange to the conversation history and keeps the
    /// processing state until the voice actually starts.
    private func finishAnsweredQuestion(
        _ preparedCompanionQuestion: PreparedCompanionQuestion,
        spokenTextForHistory: String,
        speechStream: any BuddySpeechStream
    ) async {
        let spokenText = spokenTextForHistory

        // Walkthrough steps get one summary entry when the walkthrough
        // ends instead of one entry per click.
        if preparedCompanionQuestion.isWalkthroughStep {
            await waitForFirstAudio(of: speechStream)
            return
        }

        if let chatHistoryEntryIdentifier = preparedCompanionQuestion.chatHistoryEntryIdentifier {
            companionChatHistory.finishAnswer(
                forEntryWithIdentifier: chatHistoryEntryIdentifier,
                spokenTextForHistory: spokenText
            )
        }

        // Save this exchange to conversation history (with the point tag
        // stripped so it doesn't confuse future context)
        conversationHistory.append((
            userTranscript: preparedCompanionQuestion.transcript,
            assistantResponse: spokenText
        ))
        lastAnsweredCompanionQuestionIdentifier = preparedCompanionQuestion.questionIdentifier

        // Keep only the last 10 exchanges to avoid unbounded context growth
        if conversationHistory.count > 10 {
            conversationHistory.removeFirst(conversationHistory.count - 10)
        }

        print("🧠 Conversation history: \(conversationHistory.count) exchanges")

        ClickyAnalytics.trackAIResponseReceived(response: spokenText)

        await waitForFirstAudio(of: speechStream)

        // A practice step of the onboarding tour may be waiting for this.
        if !Task.isCancelled {
            onboardingTour.companionQuestionWasAnswered(
                wasHighlightQuestion: preparedCompanionQuestion.isHighlightQuestion,
                wasPageTour: preparedCompanionQuestion.pageTour != nil
            )
        }
    }

    /// The reply is already being spoken sentence by sentence. Keeps the
    /// answer's task (and the processing state) alive until the first
    /// sentence actually starts playing.
    private func waitForFirstAudio(of speechStream: any BuddySpeechStream) async {
        do {
            try await speechStream.waitUntilFirstAudioStarts()
        } catch is CancellationError {
            // User spoke again while the reply was being synthesized
        } catch {
            // No fallback voice yet: the reply stays silent if
            // on-device synthesis fails.
            ClickyAnalytics.trackTTSError(error: error.localizedDescription)
            print("⚠️ Speech synthesis error: \(error)")
        }
    }

    // MARK: - Typed Questions And Chat History

    private static let typedQuestionNoteForSystemPrompt = """


    typed question:
    the user typed this question in clicky's menu bar panel instead of speaking, often because they can't talk right now (a meeting or a call). your reply is shown as text in the panel, and spoken only if they turned the voice on. everything else stays the same: same style, and point or draw on screen when it helps.
    """

    /// "Hold Control+Option to talk, double tap Control to type": a double
    /// tap of the left Control key opens the menu bar panel with the cursor
    /// in the typing box.
    private func bindLeftControlDoubleTaps() {
        leftControlDoubleTapCancellable = globalPushToTalkShortcutMonitor
            .leftControlDoubleTapPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.handleLeftControlDoubleTap()
            }
    }

    private func handleLeftControlDoubleTap() {
        guard hasCompletedOnboarding && allPermissionsGranted else { return }
        guard !onboardingTour.isBlockingPushToTalk else { return }
        print("⌨️ Typing: left Control double tapped, opening the panel to type")
        openMenuBarPanelForTyping()
    }

    /// Shows the menu bar panel (MenuBarPanelManager listens, then calls
    /// `putCursorInTypedQuestionField` once the panel is up).
    func openMenuBarPanelForTyping() {
        NotificationCenter.default.post(name: .clickyOpenPanelForTyping, object: nil)
    }

    func putCursorInTypedQuestionField() {
        menuBarPanelPage = .chat
        typedQuestionFieldFocusRequestCount += 1
        // The user is about to type a question: open the connection now.
        (try? makeChatProviderForCurrentSelection())?.warmUpConnection()
    }

    func setSpeakingTypedAnswers(_ isEnabled: Bool) {
        isSpeakingTypedAnswers = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: Self.speakTypedAnswersUserDefaultsKey)
        // Turning the voice off while a typed answer is being read aloud
        // silences it right away.
        if !isEnabled && lastQuestionWasTyped {
            speechSynthesisProvider.stopPlayback()
        }
    }

    /// "Forget": the panel's history and the model's memory of the
    /// conversation, so the next question starts fresh.
    func clearChatHistory() {
        companionChatHistory.removeAllEntries()
        conversationHistory.removeAll()
        lastAnsweredCompanionQuestionIdentifier = nil
        print("💬 Chat history: cleared")
    }

    /// A question typed in the menu bar panel: answered like a spoken one (the screen
    /// it needs, the strip, secrets covered, pointing and drawing).
    func askTypedQuestion(_ typedQuestionText: String) {
        guard !onboardingTour.isBlockingPushToTalk else { return }
        print("⌨️ Typing: \"\(typedQuestionText)\"")
        currentQuestionTimingLog = QuestionTimingLog(startDescription: "sending the typed question")

        // Same clean slate as pressing push-to-talk.
        transientHideTask?.cancel()
        transientHideTask = nil
        if !isClickyCursorEnabled && !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
        currentResponseTask?.cancel()
        sentScreenImagesPreviewPanelManager.hidePreviewNow()
        // Nothing was captured at a key release for this question, so the
        // screens are captured when it is sent (Clicky's own windows,
        // including the menu bar panel, are never in the capture).
        discardPendingKeyReleaseCaptures()
        speechSynthesisProvider.stopPlayback()
        clearDetectedElementLocation()
        stopScreenDrawingAndEraseMarks()
        // The blue cursor shows the answer's pointing even if the user was
        // typing in another app a moment ago.
        isSystemPointerHiddenWhileTyping = false
        isSystemPointerHiddenWhileIdleInFullScreen = false

        lastTranscript = typedQuestionText
        lastQuestionWasTyped = true
        sendTranscriptToClaudeWithScreenshot(transcript: typedQuestionText, wasTypedInPanel: true)
    }

    /// Clicking a picture on a whiteboard explainer asks about it (like
    /// HeyClicky's "what's this?"), so the learner can dig into any part.
    private func startWatchingBoardPictureClicks() {
        let boardClickWatcher = ScreenDrawingBoardClickWatcher(
            screenDrawingCanvas: screenDrawingCanvas,
            overlayWindowManager: overlayWindowManager,
            isClickToAskAllowed: { [weak self] in
                guard let self else { return false }
                return !self.onboardingTour.isBlockingPushToTalk
                    && self.voiceState != .listening
                    && self.activeClickAlongWalkthrough == nil
                    && self.activeTaskReplay == nil
                    && self.activeTaskRecorder == nil
                    && self.activeComputerActionRun == nil
            },
            onPictureClicked: { [weak self] clickedTarget in
                self?.askAboutClickedBoardPicture(clickedTarget)
            }
        )
        boardClickWatcher.start()
        self.boardClickWatcher = boardClickWatcher
    }

    /// Asks about a clicked board picture out loud, like a spoken question.
    private func askAboutClickedBoardPicture(_ clickedTarget: ScreenDrawingBoardClickTarget) {
        guard !onboardingTour.isBlockingPushToTalk else { return }
        let questionText = ScreenDrawingBoardClickRules.question(for: clickedTarget)
        print("👆 Board click: asking \"\(questionText)\"")
        currentQuestionTimingLog = QuestionTimingLog(startDescription: "clicking a board picture")

        // Same clean slate as pressing push-to-talk.
        transientHideTask?.cancel()
        transientHideTask = nil
        currentResponseTask?.cancel()
        sentScreenImagesPreviewPanelManager.hidePreviewNow()
        discardPendingKeyReleaseCaptures()
        speechSynthesisProvider.stopPlayback()
        clearDetectedElementLocation()
        stopScreenDrawingAndEraseMarks()

        lastTranscript = questionText
        lastQuestionWasTyped = false
        sendTranscriptToClaudeWithScreenshot(transcript: questionText)
    }

    /// True when the question being answered was typed and the panel's
    /// speaker is off, so even an error isn't said out loud.
    private var isAnsweringQuietlyBecauseTyped: Bool {
        lastQuestionWasTyped && !isSpeakingTypedAnswers
    }

    private func shouldSpeakAnswer(to preparedCompanionQuestion: PreparedCompanionQuestion) -> Bool {
        !preparedCompanionQuestion.wasTypedInPanel || isSpeakingTypedAnswers
    }

    // MARK: - Click-Along Walkthrough

    /// After a drawing reply: starts or continues a walkthrough when the
    /// reply ends with target(...) or waitForUser(...), ends it on done(...),
    /// and also ends it when a next-step reply had neither (nil).
    private func handleWalkthroughStepEnding(
        _ walkthroughStepEnding: WalkthroughStepEnding?,
        ofAnswerTo preparedCompanionQuestion: PreparedCompanionQuestion
    ) {
        guard let walkthroughStepEnding else {
            if preparedCompanionQuestion.isWalkthroughStep {
                endWalkthrough(reason: "the reply had no next step")
            }
            return
        }

        switch walkthroughStepEnding {
        case .finished:
            endWalkthrough(reason: "finished")
            showCursorReaction(.happy)
        case .waitForClick, .waitForUser:
            let clickAlongWalkthrough = activeClickAlongWalkthrough
                ?? startClickAlongWalkthrough(goal: preparedCompanionQuestion.transcript)
            // A saved task has its own length; the cap is for open-ended
            // walkthroughs the model drives.
            guard activeTaskReplay != nil
                    || clickAlongWalkthrough.shownStepCount < ClickAlongWalkthrough.maximumStepCount else {
                endWalkthrough(reason: "reached \(ClickAlongWalkthrough.maximumStepCount) steps")
                speakWalkthroughLine("that's a lot of steps, so i'll stop guiding here. ask me again to keep going.")
                return
            }
            clickAlongWalkthrough.startWaiting(for: walkthroughStepEnding)
        }
    }

    private func startClickAlongWalkthrough(goal: String) -> ClickAlongWalkthrough {
        let clickAlongWalkthrough = ClickAlongWalkthrough(goal: goal)
        clickAlongWalkthrough.shouldIgnoreClicks = { [weak self] in
            self?.buddyDictationManager.isDictationInProgress ?? false
        }
        clickAlongWalkthrough.onClickChecked = { [weak self] walkthroughEvent in
            self?.continueWalkthrough(after: walkthroughEvent)
        }
        clickAlongWalkthrough.onUserPressedReturn = { [weak self] manualStepHint in
            self?.continueWalkthrough(after: .userContinued(manualStepHint: manualStepHint))
        }
        clickAlongWalkthrough.onEscapePressed = { [weak self] in
            self?.stopWalkthroughNow(reason: "the user pressed Escape", spokenGoodbye: nil, isStoppedByTheUser: true)
        }
        clickAlongWalkthrough.onWaitedLong = { [weak self] waitingState in
            switch waitingState {
            case .waitingForClick(let walkthroughClickTarget):
                let targetName = walkthroughClickTarget.label.map { "the circled \($0)" } ?? "the circled spot"
                self?.speakWalkthroughLine("i'm still here. click \(targetName) when you're ready, or say stop.")
            case .waitingForUser:
                self?.speakWalkthroughLine("take your time. press return or say next when you're done.")
            case .busy:
                break
            }
        }
        activeClickAlongWalkthrough = clickAlongWalkthrough
        print("🧭 Walkthrough: started for \"\(goal)\"")
        return clickAlongWalkthrough
    }

    /// Something happened (a click, Return, the user spoke): take a fresh
    /// look at the screen and ask the model for the next step.
    private func continueWalkthrough(after walkthroughEvent: WalkthroughEvent) {
        guard let clickAlongWalkthrough = activeClickAlongWalkthrough else { return }
        if activeTaskReplay != nil {
            handleTaskReplayEvent(walkthroughEvent)
            return
        }
        clickAlongWalkthrough.markBusy()
        let nextStepQuestion = WalkthroughPrompt.questionForModel(
            goal: clickAlongWalkthrough.goal,
            completedStepDescriptions: clickAlongWalkthrough.completedStepDescriptions,
            latestEvent: walkthroughEvent,
            nextStepNumber: clickAlongWalkthrough.shownStepCount + 1
        )
        clickAlongWalkthrough.recordCompletedStep(walkthroughEvent)
        print("🧭 Walkthrough: \(WalkthroughPrompt.eventDescription(walkthroughEvent)); asking for step \(clickAlongWalkthrough.shownStepCount + 1)")

        // Bring the blue cursor back if it faded out while the user worked,
        // so the spinner shows while the next step is prepared.
        transientHideTask?.cancel()
        transientHideTask = nil
        if !isClickyCursorEnabled && !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
        clearDetectedElementLocation()

        sendTranscriptToClaudeWithScreenshot(
            transcript: clickAlongWalkthrough.goal,
            walkthroughStepQuestion: nextStepQuestion
        )
    }

    /// Ends the walkthrough right away (Escape, "stop"): the step being
    /// spoken or prepared stops too.
    private func stopWalkthroughNow(reason: String, spokenGoodbye: String?, isStoppedByTheUser: Bool = false) {
        guard activeClickAlongWalkthrough != nil else { return }
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        clearDetectedElementLocation()
        stopScreenDrawingAndEraseMarks()
        endWalkthrough(reason: reason)
        voiceState = .idle
        if isStoppedByTheUser {
            showCursorReaction(.startled)
        }
        if let spokenGoodbye {
            speakWalkthroughLine(spokenGoodbye)
        }
        scheduleTransientHideIfNeeded()
    }

    /// Stops watching clicks and keys, lets a waiting target ring fade, and
    /// adds one history entry for the whole walkthrough. The reply being
    /// spoken (for example the done line) keeps playing.
    private func endWalkthrough(reason: String) {
        guard let clickAlongWalkthrough = activeClickAlongWalkthrough else { return }
        clickAlongWalkthrough.stop()
        activeClickAlongWalkthrough = nil
        if let activeTaskReplay {
            activeTaskReplay.cancel()
            replayFileCreationWatcher?.stop()
            replayFileCreationWatcher = nil
            skillReferencePicturePanelManager.hide()
            print("🔁 Task replay: ended at step \(activeTaskReplay.stepNumber) of \(activeTaskReplay.stepCount) (\(reason))")
            self.activeTaskReplay = nil
        }
        screenDrawingCanvas.keepsMarksUntilErased = false

        conversationHistory.append((
            userTranscript: "(walkthrough of \"\(clickAlongWalkthrough.goal)\")",
            assistantResponse: WalkthroughPrompt.historySummary(
                completedStepDescriptions: clickAlongWalkthrough.completedStepDescriptions,
                endReason: reason
            )
        ))
        if conversationHistory.count > 10 {
            conversationHistory.removeFirst(conversationHistory.count - 10)
        }
        print("🧭 Walkthrough: ended (\(reason)) after \(clickAlongWalkthrough.shownStepCount) step(s) in \(Int(Date().timeIntervalSince(clickAlongWalkthrough.startDate))) s")
    }

    /// A short line from Clicky itself (not the model), in the usual voice.
    private func speakWalkthroughLine(_ spokenLine: String) {
        let walkthroughLineSpeechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: {})
        walkthroughLineSpeechStream.pushText(spokenLine)
        walkthroughLineSpeechStream.finishInput()
    }

    // MARK: - Replay a Saved Task (Show me once, PR 3)

    private func handleTaskReplayRequest(_ taskReplayRequest: TaskReplayRequest) {
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()
        voiceState = .idle
        switch taskReplayRequest {
        case .listSavedTasks:
            let savedTaskNames = SavedTaskLibrary.loadAllSavedTasks().map(\.name)
            print("🔁 Task replay: listed \(savedTaskNames.count) saved task(s)")
            speakWalkthroughLine(TaskReplaySpeech.taskListLine(taskNames: savedTaskNames))
            scheduleTransientHideIfNeeded()
        case .askWhichTask:
            let savedTaskNames = SavedTaskLibrary.loadAllSavedTasks().map(\.name)
            speakWalkthroughLine("which one? " + TaskReplaySpeech.taskListLine(taskNames: savedTaskNames))
            scheduleTransientHideIfNeeded()
        case .replay(let savedTask):
            startTaskReplay(savedTask)
        }
    }

    private func startTaskReplay(_ savedTask: RecordedTask) {
        let taskReplay = TaskReplay(savedTask: savedTask)
        guard taskReplay.stepCount > 0 else {
            speakWalkthroughLine("that task has no steps i can guide.")
            return
        }
        let clickAlongWalkthrough = startClickAlongWalkthrough(goal: savedTask.name)
        activeTaskReplay = taskReplay
        let fileCreationWatcher = FileCreationWatcher()
        fileCreationWatcher.start()
        replayFileCreationWatcher = fileCreationWatcher
        print("🔁 Task replay: started \"\(savedTask.name)\" (\(taskReplay.stepCount) steps)")
        let openingLine = TaskReplaySpeech.openingLine(taskName: savedTask.name, stepCount: taskReplay.stepCount)

        // Skills v2: start where the person already is. A step whose lasting
        // result (its window, its words) is already on screen was done.
        let resultChecksByPlannedStep = taskReplay.resultChecksByPlannedStep
        let lastingChecksBeforeLastStep = resultChecksByPlannedStep.dropLast().joined().filter(SkillStartPointFinder.isLastingStateCheck)
        guard !lastingChecksBeforeLastStep.isEmpty else {
            presentCurrentReplayStep(spokenLineBeforeStep: openingLine, clickAlongWalkthrough: clickAlongWalkthrough)
            return
        }
        clickAlongWalkthrough.markBusy()
        let needsScreenText = lastingChecksBeforeLastStep.contains(where: \.needsScreenText)
        taskReplay.locateTask = Task { [weak self] in
            guard let self else { return }
            let visibleTextLines = needsScreenText ? await self.readFrontWindowTextLines() : nil
            guard !Task.isCancelled, self.activeTaskReplay === taskReplay else { return }
            let startingStepPlanIndex = SkillStartPointFinder.startingStepPlanIndex(
                resultChecksByPlannedStep: resultChecksByPlannedStep,
                applicationNamesByPlannedStep: taskReplay.applicationNamesByPlannedStep,
                frontApplicationName: NSWorkspace.shared.frontmostApplication?.localizedName,
                windowsNow: OnScreenWindowList.currentWindows(),
                visibleTextLines: visibleTextLines
            )
            var spokenStartLine = openingLine
            if startingStepPlanIndex > 0 {
                taskReplay.locateTask = nil
                taskReplay.jumpToStepPlan(at: startingStepPlanIndex)
                spokenStartLine += " looks like you've already done "
                    + (startingStepPlanIndex == 1 ? "the first step" : "the first \(startingStepPlanIndex) steps")
                    + ", so let's pick up at step \(startingStepPlanIndex + 1)."
                print("🔁 Task replay: starting at step \(startingStepPlanIndex + 1): the earlier steps' results are already on screen")
            }
            self.presentCurrentReplayStep(spokenLineBeforeStep: spokenStartLine, clickAlongWalkthrough: clickAlongWalkthrough)
        }
    }

    /// A click, Return, the step's keys, or words during a replay.
    private func handleTaskReplayEvent(_ walkthroughEvent: WalkthroughEvent) {
        guard let taskReplay = activeTaskReplay,
              let clickAlongWalkthrough = activeClickAlongWalkthrough else { return }
        clickAlongWalkthrough.markBusy()
        // The event decides this step now, not the result watcher.
        taskReplay.resultWatchTask?.cancel()
        taskReplay.resultWatchTask = nil

        switch walkthroughEvent {
        case .clickedTarget where taskReplay.isWaitingForMenuBarMenuToOpen:
            // The menu bar menu is open now: show the step's item in it.
            taskReplay.isWaitingForMenuBarMenuToOpen = false
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.activeTaskReplay === taskReplay else { return }
                self.presentCurrentReplayStep(spokenLineBeforeStep: nil, clickAlongWalkthrough: clickAlongWalkthrough)
            }
        case .clickedTarget:
            let clickPointInCoreGraphicsCoordinates = clickAlongWalkthrough
                .lastClickPointInAppKitCoordinates
                .map(coreGraphicsPoint(fromAppKitPoint:))
            // Skills v2: read the control that was really clicked now, while
            // it is still there, to learn a better clue when it was found
            // by looking at the screen or by the model.
            let controlReadingTask = makeClickedControlReadingTask(
                clickPointInCoreGraphicsCoordinates: clickPointInCoreGraphicsCoordinates,
                in: taskReplay
            )
            Task { [weak self] in
                guard let self else { return }
                // Did the step do what it did when recorded? Apps can take
                // a moment, so look a few times over about a second.
                var missingResult: String?
                if !taskReplay.hasRepeatedCurrentStepAfterFailedCheck {
                    missingResult = self.missingResultOfCurrentReplayStep(in: taskReplay)
                    var extraLookCount = 0
                    while missingResult != nil, extraLookCount < 4 {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard self.activeTaskReplay === taskReplay else { return }
                        missingResult = self.missingResultOfCurrentReplayStep(in: taskReplay)
                        extraLookCount += 1
                    }
                }
                guard self.activeTaskReplay === taskReplay else { return }
                if let missingResult {
                    // The click landed, but what it did last time didn't
                    // happen: look again and repeat the step once.
                    print("🔁 Task replay: step check: expected \(missingResult), not there; repeating the step")
                    taskReplay.hasRepeatedCurrentStepAfterFailedCheck = true
                    self.presentCurrentReplayStep(
                        spokenLineBeforeStep: TaskReplayStepCheck.spokenRetryLine(missingResult: missingResult),
                        clickAlongWalkthrough: clickAlongWalkthrough
                    )
                    return
                }
                clickAlongWalkthrough.recordCompletedStep(walkthroughEvent)
                self.logAfterClickCheck(for: taskReplay.currentRecordedStep)
                if let controlReadingTask {
                    let clickedControlReading = await controlReadingTask.value
                    self.learnClue(from: clickedControlReading, in: taskReplay)
                    guard self.activeTaskReplay === taskReplay else { return }
                }
                self.logReplayStepFinished(taskReplay, finishedBy: "click")
                taskReplay.previousStepClickPointInCoreGraphicsCoordinates = clickPointInCoreGraphicsCoordinates
                taskReplay.moveToNextStep()
                self.presentCurrentReplayStep(spokenLineBeforeStep: nil, clickAlongWalkthrough: clickAlongWalkthrough)
            }
        case .userContinued:
            clickAlongWalkthrough.recordCompletedStep(walkthroughEvent)
            logReplayStepFinished(taskReplay, finishedBy: "next")
            taskReplay.previousStepClickPointInCoreGraphicsCoordinates = nil
            taskReplay.moveToNextStep()
            presentCurrentReplayStep(spokenLineBeforeStep: nil, clickAlongWalkthrough: clickAlongWalkthrough)
        case .clickedElsewhere:
            clickAlongWalkthrough.recordCompletedStep(walkthroughEvent)
            // Look again (the click may have moved things) and repeat it.
            presentCurrentReplayStep(
                spokenLineBeforeStep: "not that one. say next if you already did this step.",
                clickAlongWalkthrough: clickAlongWalkthrough
            )
        case .userSaid(let spokenWords):
            // "go back", "start over": move within the skill.
            if let navigationCommand = TaskReplayNavigationCommand.command(from: spokenWords) {
                let isStartingOver = navigationCommand == .startOver
                taskReplay.jumpToStepPlan(at: isStartingOver ? 0 : taskReplay.currentStepPlanIndex - 1)
                taskReplay.previousStepClickPointInCoreGraphicsCoordinates = nil
                print("🔁 Task replay: \(isStartingOver ? "starting over" : "going back") to step \(taskReplay.stepNumber)")
                presentCurrentReplayStep(
                    spokenLineBeforeStep: isStartingOver ? "okay, from the top." : "okay, back one step.",
                    clickAlongWalkthrough: clickAlongWalkthrough
                )
                return
            }
            // "i can't find it", "it's not there": the model looks at the
            // screen with the recorded step.
            askModelToFindReplayStep(userWords: spokenWords, clickAlongWalkthrough: clickAlongWalkthrough)
        }
    }

    /// Says the current step and waits for it: rings the recorded control
    /// when Accessibility finds it, else asks the model.
    private func presentCurrentReplayStep(spokenLineBeforeStep: String?, clickAlongWalkthrough: ClickAlongWalkthrough) {
        guard let taskReplay = activeTaskReplay else { return }
        guard let stepPlan = taskReplay.currentStepPlan,
              let recordedStep = taskReplay.currentRecordedStep else {
            finishTaskReplay()
            return
        }
        showOverlayForReplayIfHidden()
        screenDrawingCanvas.keepsMarksUntilErased = false
        screenDrawingCanvas.eraseAllMarks()
        taskReplay.windowNumbersWhenStepStarted = Set(OnScreenWindowList.currentWindows().map(\.windowNumber))
        taskReplay.frontApplicationNameWhenStepStarted = NSWorkspace.shared.frontmostApplication?.localizedName
        taskReplay.currentStepStartDate = Date()
        skillReferencePicturePanelManager.hide()
        print("🔁 Task replay: step \(taskReplay.stepNumber) of \(taskReplay.stepCount): \(recordedStep.instruction)")
        // Skills v2: the step is done when its result shows, however the
        // person got there (a shortcut, the toolbar, another menu).
        startWatchingForReplayStepResult(taskReplay, clickAlongWalkthrough: clickAlongWalkthrough)

        let spokenStepLine = [spokenLineBeforeStep, stepPlan.spokenInstruction]
            .compactMap { $0 }
            .joined(separator: " ")

        switch stepPlan.waitKind {
        case .clickAnywhere:
            speakWalkthroughLine(spokenStepLine)
            let allDisplaysFrame = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
            clickAlongWalkthrough.startWaiting(for: .waitForClick(WalkthroughClickTarget(
                rectInAppKitCoordinates: allDisplaysFrame,
                label: nil,
                displayFrame: NSScreen.main?.frame ?? allDisplaysFrame
            )))

        case .pressKeys(let expectedKeysText):
            speakWalkthroughLine(spokenStepLine)
            clickAlongWalkthrough.startWaiting(
                for: .waitForUser(hint: recordedStep.instruction),
                finishingKeyPress: { keyCode, modifierFlags, charactersIgnoringModifiers in
                    TaskReplayKeyMatching.pressedKeyMatches(
                        expectedKeysText: expectedKeysText,
                        keyCode: keyCode,
                        hasControl: modifierFlags.contains(.control),
                        hasOption: modifierFlags.contains(.option),
                        hasShift: modifierFlags.contains(.shift),
                        hasCommand: modifierFlags.contains(.command),
                        charactersIgnoringModifiers: charactersIgnoringModifiers
                    )
                }
            )

        case .scroll(let scrollDirection):
            speakWalkthroughLine(spokenStepLine)
            clickAlongWalkthrough.startWaiting(
                for: .waitForUser(hint: recordedStep.instruction),
                finishingScrollDirection: scrollDirection
            )

        case .typeIntoField:
            // Ring the field when it can be found, but the step goes on
            // either way: Return or "next" finishes it.
            speakWalkthroughLine(spokenStepLine)
            clickAlongWalkthrough.startWaiting(for: .waitForUser(hint: recordedStep.instruction))
            guard let recordedTarget = recordedStep.target else { return }
            taskReplay.locateTask = Task { [weak self] in
                guard let locatedFrame = await self?.locateRecordedControl(recordedTarget, of: recordedStep) else { return }
                guard !Task.isCancelled, let self else { return }
                self.ringReplayTarget(frameInCoreGraphicsCoordinates: locatedFrame, label: recordedTarget.anchorLabelText ?? recordedTarget.name)
            }

        case .dragAndLetGo(let releaseOffsetFromPress, let startsOnSelectedItem):
            // Press, drag, let go: ring where the drag starts (whatever is
            // selected now when the item changes each time, else the
            // recorded control), arrow to roughly where it was let go,
            // and wait for the mouse to be let go after a drag. Never asks
            // the model here: a look mid-drag would come too late.
            let dragReleaseStep = stepPlan.dragReleaseRecordedStepIndex.map { taskReplay.savedTask.steps[$0] }
            let releaseTarget = dragReleaseStep?.target ?? recordedStep.dragReleaseTarget
            let releaseLabel = (releaseTarget?.name ?? releaseTarget?.anchorLabelText)
                .map { RecordedControlTarget.shortened($0, maximumCharacterCount: 30) }
            taskReplay.locateTask = Task { [weak self] in
                guard let self else { return }
                var dragStartFrame: CGRect?
                if startsOnSelectedItem, let processIdentifier = self.processIdentifierForReplayStep(recordedStep) {
                    dragStartFrame = await Task.detached(priority: .userInitiated) {
                        SelectedItemLocator.selectedItemFrame(inApplicationWithProcessIdentifier: processIdentifier)
                    }.value
                    print("🔁 Task replay: drag starts on the selected item: \(dragStartFrame == nil ? "nothing selected found" : "found")")
                } else if let recordedTarget = recordedStep.target {
                    dragStartFrame = await self.locateRecordedControl(recordedTarget, of: recordedStep)
                }
                guard !Task.isCancelled, self.activeTaskReplay === taskReplay else { return }

                if let dragStartFrame {
                    let dragStartRectInAppKitCoordinates = self.ringReplayTarget(
                        frameInCoreGraphicsCoordinates: dragStartFrame,
                        label: "press here"
                    )
                    if let releaseOffsetFromPress {
                        let dragStartCenter = CGPoint(x: dragStartRectInAppKitCoordinates.midX, y: dragStartRectInAppKitCoordinates.midY)
                        // The offset is Core Graphics (y grows down); AppKit y grows up.
                        let approximateReleasePoint = CGPoint(
                            x: dragStartCenter.x + releaseOffsetFromPress.width,
                            y: dragStartCenter.y - releaseOffsetFromPress.height
                        )
                        self.screenDrawingCanvas.addMark(
                            shape: .arrow(from: dragStartCenter, to: approximateReleasePoint, label: releaseLabel ?? "let go"),
                            drawStartDate: Date().addingTimeInterval(0.4),
                            revealDurationInSeconds: 0.6
                        )
                    }
                }
                self.speakWalkthroughLine(spokenStepLine)
                let allDisplaysFrame = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
                var walkthroughDragTarget = WalkthroughClickTarget(
                    rectInAppKitCoordinates: allDisplaysFrame,
                    label: releaseLabel,
                    displayFrame: NSScreen.main?.frame ?? allDisplaysFrame
                )
                walkthroughDragTarget.countsOnlyMouseUpAfterDrag = true
                clickAlongWalkthrough.startWaiting(for: .waitForClick(walkthroughDragTarget))
            }

        case .clickOnRecordedControl:
            let expectedMenuItemPoint = expectedContextMenuItemPoint(for: recordedStep, in: taskReplay)
            taskReplay.locateTask = Task { [weak self] in
                guard let self else { return }
                // Skills v2: an item of a menu bar menu that isn't open yet
                // (started mid-task, or the menu step was tidied away): ring
                // the menu first, then the item once it opens.
                if await self.presentMenuBarMenuFirstIfNeeded(
                    for: recordedStep,
                    in: taskReplay,
                    clickAlongWalkthrough: clickAlongWalkthrough
                ) {
                    return
                }
                guard !Task.isCancelled, self.activeTaskReplay === taskReplay else { return }
                var locatedFrame: CGRect?
                if let recordedTarget = recordedStep.target {
                    locatedFrame = await self.locateRecordedControl(recordedTarget, of: recordedStep)
                }
                // An unnamed context menu item: the control at the same
                // place relative to this time's right-click.
                if locatedFrame == nil, let expectedMenuItemPoint {
                    locatedFrame = await Task.detached(priority: .userInitiated) {
                        PrecisePointingSnapper.pointableControl(atCoreGraphicsPoint: expectedMenuItemPoint)
                    }.value
                        .flatMap { $0.role == "AXMenuItem" ? $0.frameInCoreGraphicsCoordinates : nil }
                    if locatedFrame != nil {
                        print("🔁 Task replay: found the menu item at the same place relative to the right-click")
                    }
                }
                // No name to look for through Accessibility (the recorder
                // couldn't read one): look on screen for its picture.
                if locatedFrame == nil, recordedStep.target == nil {
                    locatedFrame = await self.locateRecordedStepOnScreen(recordedStep)
                }
                guard !Task.isCancelled, self.activeTaskReplay === taskReplay else { return }

                guard let locatedFrame else {
                    // The model's reply says the step itself (a line
                    // spoken here would be cut off when it starts).
                    self.askModelToFindReplayStep(userWords: nil, clickAlongWalkthrough: clickAlongWalkthrough)
                    return
                }

                let ringLabel = recordedStep.target?.name ?? recordedStep.target?.anchorLabelText
                let ringRectInAppKitCoordinates = self.ringReplayTarget(
                    frameInCoreGraphicsCoordinates: locatedFrame,
                    label: ringLabel
                )
                self.speakWalkthroughLine(spokenStepLine)
                let isMenuChoice = recordedStep.wasChosenByReleasingMouse == true
                    || recordedStep.clickedInsideOpenMenu == true
                    || recordedStep.target?.role == "AXMenuItem"
                var walkthroughClickTarget = WalkthroughClickTarget(
                    rectInAppKitCoordinates: ringRectInAppKitCoordinates,
                    label: ringLabel,
                    displayFrame: NSScreen.screens.first(where: { $0.frame.intersects(ringRectInAppKitCoordinates) })?.frame
                        ?? NSScreen.main?.frame
                        ?? ringRectInAppKitCoordinates
                )
                walkthroughClickTarget.countsMouseUpInsideAsClick = isMenuChoice
                clickAlongWalkthrough.startWaiting(for: .waitForClick(walkthroughClickTarget))
            }
        }
    }

    /// Finds the recorded control in its app through Accessibility, a few
    /// tries apart so a window or menu that is still opening can appear.
    /// Core Graphics coordinates; nil when it isn't there.
    private func locateRecordedControl(_ recordedTarget: RecordedControlTarget, of recordedStep: RecordedTaskStep) async -> CGRect? {
        guard let processIdentifier = processIdentifierForReplayStep(recordedStep) else {
            print("🔁 Task replay: \(recordedStep.applicationName ?? "the app") isn't running")
            return nil
        }
        let recordedWindowTitle = recordedStep.windowTitle
        // Skills v2: clues learned on earlier runs first (on the first try
        // only, so a missing control doesn't cost three searches a try).
        let learnedTargets = recordedStep.learnedTargets ?? []
        for attemptNumber in 1...3 {
            let targetsToTry = attemptNumber == 1 ? learnedTargets + [recordedTarget] : [recordedTarget]
            for (targetIndex, targetToTry) in targetsToTry.enumerated() {
                let locatedControl = await Task.detached(priority: .userInitiated) {
                    ReplayTargetLocator.locate(
                        recordedTarget: targetToTry,
                        recordedWindowTitle: recordedWindowTitle,
                        inApplicationWithProcessIdentifier: processIdentifier
                    )
                }.value
                if let locatedControl {
                    let isLearnedClue = attemptNumber == 1 && targetIndex < learnedTargets.count
                    activeTaskReplay?.currentStepFoundBy = isLearnedClue ? "learned clue" : "accessibility"
                    return locatedControl.frameOnScreen
                }
                guard !Task.isCancelled else { return nil }
            }
            guard attemptNumber < 3, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        guard !Task.isCancelled else { return nil }
        // Accessibility doesn't describe it (a canvas, a custom control,
        // a web app): look at the screen for its words or its picture.
        return await locateRecordedStepOnScreen(recordedStep)
    }

    /// The on-device visual look (ReplayVisualLocator.swift): the
    /// control's recorded name read on screen, else the picture saved
    /// around the click matched on screen. Core Graphics coordinates.
    private func locateRecordedStepOnScreen(_ recordedStep: RecordedTaskStep) async -> CGRect? {
        guard let taskReplay = activeTaskReplay else { return nil }
        let recordedName = recordedStep.target?.name
        let recordedClickPicture = recordedStep.clickCropFileName.flatMap {
            ReplayVisualLocator.loadRecordedPicture(fileName: $0, taskIdentifier: taskReplay.savedTask.id)
        }
        guard recordedName != nil || recordedClickPicture != nil
                || recordedStep.textUnderClick != nil || recordedStep.textAnchor != nil else { return nil }
        guard let currentSnapshot = try? await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries),
              !Task.isCancelled else { return nil }
        let searchDisplays = currentSnapshot.capturedDisplays.map {
            ReplayVisualSearchDisplay(
                displayImage: $0.screenshotImage,
                displayFrameInCoreGraphicsCoordinates: $0.displayFrameInCoreGraphicsCoordinates,
                isCursorScreen: $0.isCursorScreen
            )
        }
        let pictureSize = ReplayVisualLocator.recordedPictureSizeInPoints
        let searchRequest = ReplayVisualSearchRequest(
            recordedName: recordedName,
            recordedClickPicture: recordedClickPicture,
            clickPointInRecordedPicture: recordedStep.clickPointInClickPicture
                ?? CGPoint(x: pictureSize.width / 2, y: pictureSize.height / 2),
            recordedClickPointOnScreen: recordedStep.clickPointOnScreen,
            recordedControlSize: recordedStep.target?.frameInWindow?.size,
            textUnderClick: recordedStep.textUnderClick,
            textAnchor: recordedStep.textAnchor
        )
        let searchStartDate = Date()
        let visualMatch = await Task.detached(priority: .userInitiated) {
            ReplayVisualLocator.locate(searchRequest, on: searchDisplays)
        }.value
        let searchMilliseconds = Int(Date().timeIntervalSince(searchStartDate) * 1000)
        if let visualMatch, !Task.isCancelled, activeTaskReplay === taskReplay {
            print("🔁 Task replay: found step \(taskReplay.stepNumber) by \(visualMatch.howItWasFound) in \(searchMilliseconds) ms")
            taskReplay.currentStepFoundBy = visualMatch.foundByKind
            // Found by looking, not by the app's own description: show the
            // recorded picture so the person can check the ring.
            // (Flipping y against the main display works both ways, so the
            // AppKit-to-Core-Graphics helper also turns this into AppKit.)
            showReplayLookForThisCard(
                for: recordedStep,
                in: taskReplay,
                nearAppKitPoint: coreGraphicsPoint(fromAppKitPoint: CGPoint(x: visualMatch.frameOnScreen.midX, y: visualMatch.frameOnScreen.midY))
            )
        } else {
            print("🔁 Task replay: didn't find step \(taskReplay.stepNumber) on screen either (\(searchMilliseconds) ms)")
        }
        return visualMatch?.frameOnScreen
    }

    /// The app the step was recorded in, by name; the front app when the
    /// name is unknown. Never Clicky itself.
    private func processIdentifierForReplayStep(_ recordedStep: RecordedTaskStep) -> pid_t? {
        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        if let applicationName = recordedStep.applicationName {
            let runningApplicationsWithThatName = NSWorkspace.shared.runningApplications.filter {
                $0.localizedName == applicationName && $0.processIdentifier != ownProcessIdentifier
            }
            if let frontmostMatch = runningApplicationsWithThatName.first(where: { $0.isActive }) {
                return frontmostMatch.processIdentifier
            }
            return runningApplicationsWithThatName.first?.processIdentifier
        }
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              frontmostApplication.processIdentifier != ownProcessIdentifier else { return nil }
        return frontmostApplication.processIdentifier
    }

    /// For a menu item chosen from a context menu: where it should be now,
    /// from its recorded offset to the right-click that opened the menu.
    private func expectedContextMenuItemPoint(for recordedStep: RecordedTaskStep, in taskReplay: TaskReplay) -> CGPoint? {
        guard recordedStep.clickedInsideOpenMenu == true || recordedStep.wasChosenByReleasingMouse == true,
              let recordedMenuItemClickPoint = recordedStep.clickPointOnScreen,
              let previousRecordedStep = taskReplay.previousRecordedStep,
              previousRecordedStep.kind == .rightClick
                || previousRecordedStep.heldModifierKeys?.contains("⌃") == true,
              let recordedOpeningClickPoint = previousRecordedStep.clickPointOnScreen,
              let openingClickPointNow = taskReplay.previousStepClickPointInCoreGraphicsCoordinates else { return nil }
        return ReplayTargetScoring.expectedMenuItemPoint(
            recordedOpeningClickPoint: recordedOpeningClickPoint,
            recordedMenuItemClickPoint: recordedMenuItemClickPoint,
            openingClickPointNow: openingClickPointNow
        )
    }

    /// Draws the ring around a found control and keeps it up until the
    /// step is done. Returns the control's box in AppKit coordinates.
    @discardableResult
    private func ringReplayTarget(frameInCoreGraphicsCoordinates controlFrame: CGRect, label: String?) -> CGRect {
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        let controlRectInAppKitCoordinates = CGRect(
            x: controlFrame.minX,
            y: mainDisplayHeight - controlFrame.maxY,
            width: controlFrame.width,
            height: controlFrame.height
        )
        screenDrawingCanvas.addMark(
            shape: .ring(rect: controlRectInAppKitCoordinates.insetBy(dx: -6, dy: -6), label: label.map { RecordedControlTarget.shortened($0, maximumCharacterCount: 40) }),
            drawStartDate: Date(),
            revealDurationInSeconds: 0.6
        )
        screenDrawingCanvas.keepsMarksUntilErased = true
        return controlRectInAppKitCoordinates
    }

    private func coreGraphicsPoint(fromAppKitPoint appKitPoint: CGPoint) -> CGPoint {
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        return CGPoint(x: appKitPoint.x, y: mainDisplayHeight - appKitPoint.y)
    }

    /// Accessibility couldn't find the step (or the user said something):
    /// the model sees the screen and the recorded step, and rings it with
    /// target(...) or says what to do first with waitForUser(...).
    private func askModelToFindReplayStep(userWords: String?, clickAlongWalkthrough: ClickAlongWalkthrough) {
        guard let taskReplay = activeTaskReplay, let stepPlan = taskReplay.currentStepPlan else { return }
        clickAlongWalkthrough.markBusy()
        print("🔁 Task replay: asking the model to find step \(taskReplay.stepNumber)")
        taskReplay.askedModelOnCurrentStep = true
        taskReplay.currentStepFoundBy = "model"
        if let recordedStep = taskReplay.currentRecordedStep {
            showReplayLookForThisCard(for: recordedStep, in: taskReplay, nearAppKitPoint: NSEvent.mouseLocation)
        }
        let findStepQuestion = TaskReplayPrompt.findStepQuestion(
            savedTask: taskReplay.savedTask,
            stepPlan: stepPlan,
            stepNumber: taskReplay.stepNumber,
            stepCount: taskReplay.stepCount,
            userWords: userWords
        )
        pendingReplayReferencePicture = taskReplay.currentRecordedStep.flatMap {
            makeReplayReferencePicture(for: $0, taskIdentifier: taskReplay.savedTask.id)
        }
        clearDetectedElementLocation()
        sendTranscriptToClaudeWithScreenshot(
            transcript: taskReplay.savedTask.name,
            walkthroughStepQuestion: findStepQuestion
        )
    }

    /// The recorded click picture as an extra image for the model, labeled
    /// so it isn't taken for a screen.
    private func makeReplayReferencePicture(for recordedStep: RecordedTaskStep, taskIdentifier: String) -> CompanionScreenCapture? {
        guard let clickCropFileName = recordedStep.clickCropFileName else { return nil }
        let pictureURL = RecordedTaskStore.taskFolderURL(forTaskIdentifier: taskIdentifier)
            .appendingPathComponent(RecordedTaskStore.picturesFolderName, isDirectory: true)
            .appendingPathComponent(clickCropFileName)
        guard let pictureData = try? Data(contentsOf: pictureURL),
              let pictureImage = ReplayVisualLocator.loadRecordedPicture(fileName: clickCropFileName, taskIdentifier: taskIdentifier) else { return nil }
        let pictureSize = ReplayVisualLocator.recordedPictureSizeInPoints
        let clickPoint = recordedStep.clickPointInClickPicture ?? CGPoint(x: pictureSize.width / 2, y: pictureSize.height / 2)
        let cursorScreenFrame = NSScreen.main?.frame ?? .zero
        return CompanionScreenCapture(
            imageData: pictureData,
            label: "reference picture from when the user recorded this step (\(pictureImage.width)x\(pictureImage.height) pixels, "
                + "the click was at about \(Int(clickPoint.x / pictureSize.width * 100))% across and \(Int(clickPoint.y / pictureSize.height * 100))% down). "
                + "this is NOT a screen: find the same control on the screens above, and never point or draw on this picture",
            isCursorScreen: false,
            displayWidthInPoints: Int(cursorScreenFrame.width),
            displayHeightInPoints: Int(cursorScreenFrame.height),
            displayFrame: cursorScreenFrame,
            screenshotWidthInPixels: pictureImage.width,
            screenshotHeightInPixels: pictureImage.height,
            descriptionForUser: "Recorded step picture",
            isRecordedReferencePicture: true
        )
    }

    private func finishTaskReplay() {
        guard let taskReplay = activeTaskReplay else { return }
        screenDrawingCanvas.keepsMarksUntilErased = false
        screenDrawingCanvas.eraseAllMarks()
        endWalkthrough(reason: "finished the saved task")
        showCursorReaction(.happy)
        speakWalkthroughLine(TaskReplaySpeech.closingLine(taskName: taskReplay.savedTask.name))
        scheduleTransientHideIfNeeded()
    }

    /// What the recording saw after this step that isn't on screen now
    /// (checked right after the click is counted, 0.4 s after it). For a
    /// drag, what happened after letting go is what counts.
    private func missingResultOfCurrentReplayStep(in taskReplay: TaskReplay) -> String? {
        guard let stepPlan = taskReplay.currentStepPlan,
              let recordedStep = taskReplay.currentRecordedStep else { return nil }
        let stepThatEndedTheAction = stepPlan.dragReleaseRecordedStepIndex.map { taskReplay.savedTask.steps[$0] } ?? recordedStep
        // Skills v2: the step's own result checks. Only the quick, lasting
        // ones are used here (a menu, a window, the app in front): a file
        // or new words can take longer than this look.
        if let resultChecks = stepThatEndedTheAction.resultChecks {
            let quickResultChecks = resultChecks.filter {
                $0.kind == .menuOpened || $0.kind == .windowOpened || $0.kind == .appInFront
            }
            guard !quickResultChecks.isEmpty else { return nil }
            return SkillResultCheckEvaluator.firstMissingResult(
                checks: quickResultChecks,
                in: currentReplayScreenState(for: taskReplay, visibleTextLines: nil)
            )
        }
        return TaskReplayStepCheck.missingResult(
            expectedAfterClick: stepThatEndedTheAction.afterClick,
            recordedApplicationName: stepThatEndedTheAction.applicationName,
            windowNumbersWhenStepStarted: taskReplay.windowNumbersWhenStepStarted,
            windowsNow: OnScreenWindowList.currentWindows(),
            frontApplicationNameNow: NSWorkspace.shared.frontmostApplication?.localizedName
        )
    }

    /// Logs whether what the recording saw after this click (a menu, a new
    /// window) happened again. Only a log for now: apps differ too much
    /// to stop a replay on it.
    private func logAfterClickCheck(for recordedStep: RecordedTaskStep?) {
        guard let recordedAfterClick = recordedStep?.afterClick else { return }
        let popUpMenuIsOpen = OnScreenWindowList.currentWindows().contains { $0.windowLayer == OnScreenWindowList.popUpMenuWindowLayer }
        if recordedAfterClick.menuOpened {
            print("🔁 Task replay: after-click check: a menu \(popUpMenuIsOpen ? "opened, as recorded" : "was expected but isn't open")")
        }
    }

    private func showOverlayForReplayIfHidden() {
        transientHideTask?.cancel()
        transientHideTask = nil
        if !isClickyCursorEnabled && !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }
    }

    // MARK: - Your Tasks (Saved Tasks List, Show me once, PR 4)

    /// From the panel's "Your tasks" row: the card listing every saved
    /// task with Replay, Rename and Delete.
    func showSavedTasksListFromPanel() {
        wireSavedTasksListCallbacksIfNeeded()
        savedTasksListPanelManager.show(isReplayAvailable: !isRecordingTask)
    }

    private func wireSavedTasksListCallbacksIfNeeded() {
        guard !hasWiredSavedTasksListCallbacks else { return }
        hasWiredSavedTasksListCallbacks = true
        let panelState = savedTasksListPanelManager.panelState

        panelState.onClosePressed = { [weak self] in
            self?.savedTasksListPanelManager.hide()
        }
        panelState.onReplayPressed = { [weak self] savedTask in
            self?.replaySavedTaskFromList(savedTask)
        }
        panelState.onTeachNewTaskPressed = { [weak self] in
            guard let self else { return }
            self.savedTasksListPanelManager.hide()
            self.startRecordingTaskFromPanel()
        }
        panelState.onRenameSaved = { [weak self] taskIdentifier, typedTaskName in
            guard let self else { return }
            let renamedTask = SavedTaskLibrary.renameSavedTask(withIdentifier: taskIdentifier, to: typedTaskName)
            if let renamedTask {
                print("📋 Your tasks: renamed \"\(taskIdentifier)\" to \"\(renamedTask.name)\"")
            }
            self.savedTasksListPanelManager.reloadSavedTasks()
        }
        panelState.onDeleteConfirmed = { [weak self] taskIdentifier in
            guard let self else { return }
            // Drop the row at once; the reload below confirms it from disk.
            self.savedTasksListPanelManager.panelState.savedTasks.removeAll { $0.id == taskIdentifier }
            let didDeleteTask = SavedTaskLibrary.deleteSavedTask(withIdentifier: taskIdentifier)
            print("📋 Your tasks: \(didDeleteTask ? "deleted" : "couldn't delete") \"\(taskIdentifier)\"")
            self.savedTasksListPanelManager.reloadSavedTasks()
        }
    }

    /// Replay from the card: the same guided replay as saying "replay
    /// <name>". A walkthrough already running is ended first so the two
    /// don't both watch clicks.
    private func replaySavedTaskFromList(_ savedTask: RecordedTask) {
        guard !isRecordingTask else { return }
        savedTasksListPanelManager.hide()
        if activeClickAlongWalkthrough != nil {
            stopWalkthroughNow(reason: "the user replayed a task from Your tasks", spokenGoodbye: nil)
        }
        print("📋 Your tasks: replay \"\(savedTask.name)\"")
        handleTaskReplayRequest(.replay(savedTask))
    }

    // MARK: - Skills v2 Guide Helpers

    /// Watches the current step (and a few after it) for its result, so a
    /// step is done however the person got there. Only checks that can't
    /// be met by accident finish a step this way; the step's click still
    /// works as before.
    private func startWatchingForReplayStepResult(_ taskReplay: TaskReplay, clickAlongWalkthrough: ClickAlongWalkthrough) {
        taskReplay.resultWatchTask?.cancel()
        taskReplay.resultWatchTask = nil
        let firstWatchedStepPlanIndex = taskReplay.currentStepPlanIndex
        let lastWatchedStepPlanIndex = min(firstWatchedStepPlanIndex + Self.replayStepsWatchedAhead, taskReplay.stepCount - 1)
        guard firstWatchedStepPlanIndex <= lastWatchedStepPlanIndex else { return }
        let watchedResultChecks = (firstWatchedStepPlanIndex...lastWatchedStepPlanIndex).map {
            taskReplay.resultChecks(ofStepPlanAt: $0)
        }
        guard watchedResultChecks.contains(where: { $0.contains(where: \.isStrongEnoughToFinishStepOnItsOwn) }) else { return }
        let needsScreenText = watchedResultChecks.joined().contains(where: \.needsScreenText)

        taskReplay.resultWatchTask = Task { [weak self] in
            guard let self else { return }
            // Words already on screen when the step began prove nothing.
            if needsScreenText, taskReplay.visibleTextLinesWhenStepStarted == nil {
                taskReplay.visibleTextLinesWhenStepStarted = await self.readFrontWindowTextLines()
            }
            var lookCount = 0
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled,
                      self.activeTaskReplay === taskReplay,
                      taskReplay.currentStepPlanIndex == firstWatchedStepPlanIndex else { return }
                lookCount += 1
                // Reading text is slower: every third look (1.5 s).
                var visibleTextLinesNow: [String]?
                if needsScreenText, taskReplay.visibleTextLinesWhenStepStarted != nil, lookCount % 3 == 0 {
                    visibleTextLinesNow = await self.readFrontWindowTextLines()
                    guard !Task.isCancelled,
                          self.activeTaskReplay === taskReplay,
                          taskReplay.currentStepPlanIndex == firstWatchedStepPlanIndex else { return }
                }
                let screenState = self.currentReplayScreenState(for: taskReplay, visibleTextLines: visibleTextLinesNow)
                var furthestFinishedStepPlanIndex: Int?
                for (offsetFromFirst, resultChecks) in watchedResultChecks.enumerated()
                    where SkillResultCheckEvaluator.resultAppearedOnItsOwn(checks: resultChecks, in: screenState) {
                    furthestFinishedStepPlanIndex = firstWatchedStepPlanIndex + offsetFromFirst
                }
                guard let furthestFinishedStepPlanIndex else { continue }
                self.finishReplaySteps(throughStepPlanIndex: furthestFinishedStepPlanIndex, in: taskReplay, clickAlongWalkthrough: clickAlongWalkthrough)
                return
            }
        }
    }

    /// The result of this step (or of a later one) showed up without the
    /// click Clicky was waiting for: move past it.
    private func finishReplaySteps(throughStepPlanIndex finishedStepPlanIndex: Int, in taskReplay: TaskReplay, clickAlongWalkthrough: ClickAlongWalkthrough) {
        let skippedStepCount = finishedStepPlanIndex - taskReplay.currentStepPlanIndex
        print("🔁 Task replay: step \(taskReplay.stepNumber)'s result appeared\(skippedStepCount > 0 ? " (and \(skippedStepCount) more)" : ""); moving on")
        // A model look for this step is no longer needed.
        if taskReplay.askedModelOnCurrentStep {
            currentResponseTask?.cancel()
            clearDetectedElementLocation()
        }
        clickAlongWalkthrough.markBusy()
        clickAlongWalkthrough.recordCompletedStep(.userContinued(manualStepHint: taskReplay.currentRecordedStep?.instruction))
        logReplayStepFinished(taskReplay, finishedBy: "result appeared")
        taskReplay.previousStepClickPointInCoreGraphicsCoordinates = nil
        taskReplay.jumpToStepPlan(at: finishedStepPlanIndex + 1)
        presentCurrentReplayStep(
            spokenLineBeforeStep: skippedStepCount > 0 ? "nice, that did it, so we can skip ahead." : "nice.",
            clickAlongWalkthrough: clickAlongWalkthrough
        )
    }

    private func currentReplayScreenState(for taskReplay: TaskReplay, visibleTextLines: [String]?) -> SkillScreenState {
        SkillScreenState(
            windowsNow: OnScreenWindowList.currentWindows(),
            windowNumbersWhenStepStarted: taskReplay.windowNumbersWhenStepStarted,
            frontApplicationName: NSWorkspace.shared.frontmostApplication?.localizedName,
            visibleTextLines: visibleTextLines,
            visibleTextLinesWhenStepStarted: taskReplay.visibleTextLinesWhenStepStarted,
            fileNamesCreatedSinceStepStarted: replayFileCreationWatcher?
                .createdFiles(since: taskReplay.currentStepStartDate)
                .map(\.fileName) ?? [],
            frontApplicationNameWhenStepStarted: taskReplay.frontApplicationNameWhenStepStarted
        )
    }

    /// The text in the front window right now, read on device (fast
    /// Vision). Text in left-out windows is dropped. Nil when it can't be
    /// read.
    private func readFrontWindowTextLines() async -> [String]? {
        guard let currentSnapshot = try? await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries),
              let frontWindow = currentSnapshot.visibleWindows.first(where: { $0.isFrontmostApplicationTopWindow }) else { return nil }
        let frontWindowFrame = frontWindow.fullFrameInCoreGraphicsCoordinates
        let frontWindowCenter = CGPoint(x: frontWindowFrame.midX, y: frontWindowFrame.midY)
        guard let displayIndex = currentSnapshot.capturedDisplays.firstIndex(where: { $0.displayFrameInCoreGraphicsCoordinates.contains(frontWindowCenter) })
                ?? currentSnapshot.capturedDisplays.firstIndex(where: { $0.displayFrameInCoreGraphicsCoordinates.intersects(frontWindowFrame) }) else { return nil }
        let capturedDisplay = currentSnapshot.capturedDisplays[displayIndex]
        let displayFrame = capturedDisplay.displayFrameInCoreGraphicsCoordinates
        let windowAreaOnScreen = frontWindowFrame.intersection(displayFrame)
        guard !windowAreaOnScreen.isNull, windowAreaOnScreen.width > 20, windowAreaOnScreen.height > 20 else { return nil }
        let windowAreaOnDisplay = windowAreaOnScreen.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        guard let windowImage = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(of: windowAreaOnDisplay, from: capturedDisplay) else { return nil }
        let windowPicture = SkillPictureBox(image: windowImage)
        let leftOutAreasOnScreen = currentSnapshot.leftOutWindowAreas
            .filter { $0.displayIndex == displayIndex }
            .map { $0.frameInDisplayPointsTopLeftOrigin.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY) }
        let textLines = await Task.detached(priority: .utility) {
            ScreenTextReader.textLines(in: windowPicture.image, showingAreaOnScreen: windowAreaOnScreen, isAccurate: false)
        }.value
        return textLines
            .filter { textLine in !leftOutAreasOnScreen.contains(where: { $0.intersects(textLine.frameOnScreen) }) }
            .map(\.text)
    }

    /// For an item in a menu bar menu that isn't open: rings the menu's
    /// title in the menu bar and waits for it to be clicked (the step is
    /// shown again once the menu opens). True when it did that.
    private func presentMenuBarMenuFirstIfNeeded(
        for recordedStep: RecordedTaskStep,
        in taskReplay: TaskReplay,
        clickAlongWalkthrough: ClickAlongWalkthrough
    ) async -> Bool {
        guard let recordedTarget = recordedStep.target,
              let menuBarMenuTitle = MenuItemShortcutText.menuBarMenuTitle(of: recordedTarget),
              let processIdentifier = processIdentifierForReplayStep(recordedStep) else { return false }
        let (isMenuBarMenuOpen, menuBarItemFrame) = await Task.detached(priority: .userInitiated) {
            (
                MenuBarItemLocator.isAnyMenuBarMenuOpen(inApplicationWithProcessIdentifier: processIdentifier),
                MenuBarItemLocator.menuBarItemFrame(titled: menuBarMenuTitle, inApplicationWithProcessIdentifier: processIdentifier)
            )
        }.value
        guard !Task.isCancelled, activeTaskReplay === taskReplay else { return true }
        guard !isMenuBarMenuOpen, let menuBarItemFrame else { return false }

        taskReplay.isWaitingForMenuBarMenuToOpen = true
        taskReplay.currentStepFoundBy = "menu bar"
        print("🔁 Task replay: step \(taskReplay.stepNumber)'s menu \"\(menuBarMenuTitle)\" isn't open; ringing it first")
        let ringRectInAppKitCoordinates = ringReplayTarget(frameInCoreGraphicsCoordinates: menuBarItemFrame, label: menuBarMenuTitle)
        var menuLine = "first, open the \(menuBarMenuTitle) menu up top."
        if let menuItemShortcutText = recordedTarget.menuItemShortcutText, !menuItemShortcutText.isEmpty {
            menuLine += " or just press " + menuItemShortcutText + "."
        }
        speakWalkthroughLine(TaskReplaySpeech.wordsForSymbols(in: menuLine))
        let menuBarClickTarget = WalkthroughClickTarget(
            rectInAppKitCoordinates: ringRectInAppKitCoordinates,
            label: menuBarMenuTitle,
            displayFrame: NSScreen.screens.first(where: { $0.frame.intersects(ringRectInAppKitCoordinates) })?.frame
                ?? NSScreen.main?.frame
                ?? ringRectInAppKitCoordinates
        )
        clickAlongWalkthrough.startWaiting(for: .waitForClick(menuBarClickTarget))
        return true
    }

    /// Shows the recorded picture of the step's control ("look for this").
    private func showReplayLookForThisCard(for recordedStep: RecordedTaskStep, in taskReplay: TaskReplay, nearAppKitPoint: CGPoint?) {
        guard let pictureFileName = recordedStep.targetPictureFileName ?? recordedStep.clickCropFileName,
              let pictureImage = ReplayVisualLocator.loadRecordedPicture(fileName: pictureFileName, taskIdentifier: taskReplay.savedTask.id) else { return }
        skillReferencePicturePanelManager.showPicture(pictureImage, caption: "Look for this", onScreenContaining: nearAppKitPoint)
    }

    /// Starts reading the control under a step's click right away (a menu
    /// item is gone a moment later), when a clue could be learned from it.
    private func makeClickedControlReadingTask(
        clickPointInCoreGraphicsCoordinates: CGPoint?,
        in taskReplay: TaskReplay
    ) -> Task<RecordedControlReading, Never>? {
        guard let clickPointInCoreGraphicsCoordinates, shouldLearnClueFromClick(in: taskReplay) else { return nil }
        return Task.detached(priority: .userInitiated) {
            RecordedControlReader.readControl(atCoreGraphicsPoint: clickPointInCoreGraphicsCoordinates)
        }
    }

    /// Learn a clue when the control wasn't found through the app's own
    /// description (found on screen or by the model) and it was a click.
    private func shouldLearnClueFromClick(in taskReplay: TaskReplay) -> Bool {
        guard let recordedStep = taskReplay.currentRecordedStep,
              recordedStep.kind == .click || recordedStep.kind == .rightClick,
              let stepPlan = taskReplay.currentStepPlan,
              stepPlan.waitKind == .clickOnRecordedControl else { return false }
        let foundBy = taskReplay.currentStepFoundBy
        return foundBy != "accessibility" && foundBy != "learned clue" && foundBy != "menu bar"
    }

    /// Saves the control really clicked as a learned clue for this step
    /// (task.json), when it names itself better than what was saved.
    private func learnClue(from controlReading: RecordedControlReading, in taskReplay: TaskReplay) {
        guard let stepPlan = taskReplay.currentStepPlan,
              let clickedTarget = controlReading.target else { return }
        let recordedStepIndex = stepPlan.recordedStepIndex
        let recordedStep = taskReplay.savedTaskWithLearnedClues.steps[recordedStepIndex]
        // The click must be in the step's own app, on the same kind of
        // control (an item gone by now reads as whatever is under it).
        if let recordedApplicationName = recordedStep.applicationName,
           controlReading.applicationName != recordedApplicationName { return }
        if let recordedRole = recordedStep.target?.role, recordedRole != clickedTarget.role { return }
        guard let updatedLearnedTargets = SkillLearnedTargets.adding(
            clickedTarget,
            to: recordedStep.learnedTargets,
            recordedTarget: recordedStep.target
        ) else { return }
        taskReplay.savedTaskWithLearnedClues.steps[recordedStepIndex].learnedTargets = updatedLearnedTargets
        do {
            try RecordedTaskStore.writeTask(
                taskReplay.savedTaskWithLearnedClues,
                toTaskFolder: RecordedTaskStore.taskFolderURL(forTaskIdentifier: taskReplay.savedTask.id)
            )
            print("🔁 Task replay: learned a clue for step \(taskReplay.stepNumber): \(clickedTarget.role) \"\(clickedTarget.name ?? clickedTarget.identifier ?? "")\"")
        } catch {
            print("⚠️ Task replay: couldn't save the learned clue: \(error.localizedDescription)")
        }
    }

    /// One line per finished step in the skill's runs.jsonl (how it was
    /// found and finished), so later runs and people can see what works.
    private func logReplayStepFinished(_ taskReplay: TaskReplay, finishedBy: String) {
        guard let recordedStep = taskReplay.currentRecordedStep else { return }
        let runLogEntry = SkillRunLogEntry(
            date: Date(),
            stepNumber: taskReplay.stepNumber,
            stepInstruction: recordedStep.instruction,
            foundBy: taskReplay.currentStepFoundBy,
            finishedBy: finishedBy,
            secondsOnStep: Date().timeIntervalSince(taskReplay.currentStepStartDate),
            askedModel: taskReplay.askedModelOnCurrentStep
        )
        RecordedTaskStore.appendRunLogEntry(runLogEntry, toTaskFolder: RecordedTaskStore.taskFolderURL(forTaskIdentifier: taskReplay.savedTask.id))
    }

    // MARK: - Instant Commands

    /// The last instant scroll, so "again" / "a little more" can repeat it.
    private var lastInstantScrollDirection: ComputerActionScrollDirection?
    private var lastInstantScrollStepCount = InstantCommandParser.defaultScrollStepCount
    private var lastInstantScrollDate: Date?

    /// Does an instant command. Returns false when it can't be done here,
    /// so the words go to the model instead.
    private func performInstantCommand(_ instantCommand: InstantCommand) async -> Bool {
        switch instantCommand {
        case .scroll(let direction, let scrollStepCount):
            await performInstantScroll(direction: direction, scrollStepCount: scrollStepCount)
            return true

        case .repeatLastScroll(let isHalfAsMuch):
            guard let scrollToRepeat = InstantCommandParser.scrollToRepeat(
                lastScrollDirection: lastInstantScrollDirection,
                lastScrollStepCount: lastInstantScrollStepCount,
                lastScrollDate: lastInstantScrollDate,
                isHalfAsMuch: isHalfAsMuch
            ) else { return false }
            await performInstantScroll(direction: scrollToRepeat.direction, scrollStepCount: scrollToRepeat.scrollStepCount)
            return true

        case .pressKeys(let keyCombinationText, let onlyInWebBrowser):
            if onlyInWebBrowser {
                let frontBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
                let isWebBrowserInFront = ScreenCaptureExclusion.chromiumBrowserBundleIdentifiers.contains(frontBundleIdentifier)
                    || ComputerActionScreenReader.webBrowserBundleIdentifiers.contains(frontBundleIdentifier)
                guard isWebBrowserInFront else { return false }
            }
            guard let keyCombination = ComputerActionKeyCombination.parse(keyCombinationText) else { return false }
            ComputerActionPerformer.pressKeys(keyCombination)
            return true

        case .openApplication(let spokenApplicationName):
            return await ComputerActionAppOpener.openApplication(named: spokenApplicationName) != nil

        case .openWebAddress(let addressText):
            guard let webAddress = ComputerActionAddressRules.webAddress(from: addressText) else { return false }
            let isOnNeverSendList = neverSendListEntries.contains { neverSendEntry in
                NeverSendList.isWebsiteEntry(neverSendEntry) && NeverSendList.websiteEntry(neverSendEntry, matchesAddress: webAddress)
            }
            // The model path explains why it won't open it.
            guard !isOnNeverSendList else { return false }
            return await ComputerActionAppOpener.openWebAddress(webAddress)
        }
    }

    /// Scrolls whatever is under the mouse, where the user is looking.
    /// Off the main thread, since the scroll waits a little between steps.
    private func performInstantScroll(direction: ComputerActionScrollDirection, scrollStepCount: Int) async {
        let mouseLocationInCoreGraphicsCoordinates = CGEvent(source: nil)?.location ?? .zero
        await Task.detached(priority: .userInitiated) {
            ComputerActionPerformer.scroll(
                atCoreGraphicsPoint: mouseLocationInCoreGraphicsCoordinates,
                direction: direction,
                scrollStepCount: scrollStepCount
            )
        }.value
        lastInstantScrollDirection = direction
        lastInstantScrollStepCount = scrollStepCount
        lastInstantScrollDate = Date()
    }

    /// Nothing else runs for this request: drop the screenshots taken at
    /// key release (nothing is uploaded), note it, and go back to idle.
    private func finishInstantCommand(_ instantCommand: InstantCommand, transcript: String) {
        discardPendingKeyReleaseCaptures()
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        currentQuestionTimingLog?.markStageFinished("instant command done")
        currentQuestionTimingLog?.printSummaryOnce()
        print("⚡ Instant command: \(instantCommand.shortDescription) for \"\(transcript)\", no model call")
        let chatHistoryEntryIdentifier = companionChatHistory.addQuestion(transcript, wasTypedInPanel: false)
        companionChatHistory.finishAnswer(
            forEntryWithIdentifier: chatHistoryEntryIdentifier,
            withNoteFromClicky: "Done right away: \(instantCommand.shortDescription)."
        )
        voiceState = .idle
        scheduleTransientHideIfNeeded()
    }

    // MARK: - Watch Me Do This (Task Recording)

    /// Push-to-talk captures the screens at key release; a transcript that
    /// isn't sent as a question drops them so a later question can't reuse
    /// an old capture.
    private func discardPendingKeyReleaseCaptures() {
        pendingScreenContextSnapshotTask?.cancel()
        pendingScreenContextSnapshotTask = nil
        pendingSensitiveScreenAreasTask?.cancel()
        pendingSensitiveScreenAreasTask = nil
        pendingScreenHighlightGesture = nil
        pendingHighlightAccessibilityTextTask?.cancel()
        pendingHighlightAccessibilityTextTask = nil
    }

    /// From the panel's "Teach Clicky a task" row.
    func startRecordingTaskFromPanel() {
        startRecordingTask(spokenRequestToStart: nil)
    }

    /// From the panel row while recording (same as the pill's Done).
    func stopRecordingTaskFromPanel() {
        stopRecordingTaskAndReview()
    }

    private func startRecordingTask(spokenRequestToStart: String?) {
        guard activeTaskRecorder == nil else { return }
        // A walkthrough or answer in progress would talk over the recording.
        if activeClickAlongWalkthrough != nil {
            stopWalkthroughNow(reason: "the user started recording a task", spokenGoodbye: nil)
        }
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()
        // An unsaved recording still on the review card is discarded.
        if taskRecordingAwaitingReview != nil {
            discardReviewedTaskRecording(spokenLine: nil)
        }

        let taskRecorder: TaskRecorder
        do {
            taskRecorder = try TaskRecorder(
                spokenRequestToStart: spokenRequestToStart,
                neverSendListEntries: neverSendListEntries
            )
        } catch {
            print("⚠️ Task recording: couldn't create the task folder: \(error.localizedDescription)")
            speakWalkthroughLine("sorry, i couldn't start recording.")
            return
        }
        taskRecorder.onEventCountChanged = { [weak self] recordedEventCount in
            self?.taskRecordingPanelManager.updateRecordedEventCount(recordedEventCount)
        }
        taskRecorder.onReachedLimit = { [weak self] in
            self?.stopRecordingTaskAndReview()
        }

        let panelState = taskRecordingPanelManager.panelState
        panelState.onStopRecordingPressed = { [weak self] in
            self?.stopRecordingTaskAndReview()
        }
        panelState.onCancelRecordingPressed = { [weak self] in
            self?.cancelRecordingTask()
        }
        panelState.onSavePressed = { [weak self] in
            self?.saveReviewedTaskRecording()
        }
        panelState.onDiscardPressed = { [weak self] in
            self?.discardReviewedTaskRecording(spokenLine: nil)
        }

        activeTaskRecorder = taskRecorder
        isRecordingTask = true
        taskRecorder.startRecording()
        taskRecordingPanelManager.showRecordingPill()
        voiceState = .idle
        speakWalkthroughLine("okay, i'm watching. talk me through it if you like, and say done when you're finished.")
        startListeningForNarration(whileRecordingWith: taskRecorder)
    }

    /// Turns the microphone on for the whole recording once Clicky has
    /// finished speaking (it would otherwise note its own words).
    private func startListeningForNarration(whileRecordingWith taskRecorder: TaskRecorder) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            for _ in 0..<40 {
                guard let self, self.speechSynthesisProvider.isPlaying else { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard let self, self.activeTaskRecorder === taskRecorder, self.taskRecordingNarrationListener == nil else { return }

            let narrationListener = TaskRecordingNarrationListener(
                transcriptionProvider: self.buddyDictationManager.transcriptionProvider
            )
            narrationListener.onNoteHeard = { [weak self] heardNoteText in
                print("🎬 Task recording: heard \"\(heardNoteText)\"")
                self?.handleSpeechWhileRecordingTask(heardNoteText)
            }
            self.taskRecordingNarrationListener = narrationListener
            do {
                try await narrationListener.startListening()
                guard self.activeTaskRecorder === taskRecorder else {
                    narrationListener.stopListening()
                    return
                }
                self.taskRecordingPanelManager.setListeningForNarration(true)
            } catch {
                print("⚠️ Task recording: couldn't keep the microphone on (\(error.localizedDescription)); hold control and option to add notes")
                self.taskRecordingNarrationListener = nil
            }
        }
    }

    private func stopListeningForNarration() {
        taskRecordingNarrationListener?.stopListening()
        taskRecordingNarrationListener = nil
        taskRecordingPanelManager.setListeningForNarration(false)
    }

    private func handleSpeechWhileRecordingTask(_ transcript: String) {
        guard let activeTaskRecorder else { return }
        switch TaskRecordingVoiceCommand.classifyWhileRecording(transcript) {
        case .stopAndReview:
            stopRecordingTaskAndReview()
        case .cancelRecording:
            cancelRecordingTask()
        case .note(let noteText):
            guard !noteText.isEmpty else { return }
            activeTaskRecorder.addSpokenNote(noteText)
            // Shown, not spoken: the microphone is on, so Clicky would
            // hear itself and note that too.
            taskRecordingPanelManager.showHeardNote(noteText)
        }
    }

    private func cancelRecordingTask() {
        guard let activeTaskRecorder else { return }
        stopListeningForNarration()
        activeTaskRecorder.cancelRecording()
        self.activeTaskRecorder = nil
        isRecordingTask = false
        taskRecordingPanelManager.hidePanel()
        speakWalkthroughLine("okay, i didn't keep that one.")
    }

    /// Stops watching, shows the automatic steps on the review card right
    /// away, and asks the model (text only) to name the task and tidy the
    /// steps in the background.
    private func stopRecordingTaskAndReview() {
        guard let taskRecorder = activeTaskRecorder else { return }
        stopListeningForNarration()
        activeTaskRecorder = nil
        isRecordingTask = false

        Task { @MainActor [weak self] in
            let recordedEvents = await taskRecorder.stopRecording()
            guard let self else { return }
            let automaticSteps = RecordedTaskStepBuilder.buildSteps(from: recordedEvents)
            guard !automaticSteps.isEmpty else {
                RecordedTaskStore.deleteTaskFolder(taskRecorder.taskFolderURL)
                self.taskRecordingPanelManager.hidePanel()
                self.speakWalkthroughLine("i didn't see any clicks or keys, so there's nothing to save.")
                return
            }

            self.taskRecordingAwaitingReview = TaskRecordingAwaitingReview(
                recorder: taskRecorder,
                recordedEvents: recordedEvents,
                steps: automaticSteps
            )
            let spokenGoal = taskRecorder.spokenRequestToStart.flatMap { TaskRecordingVoiceCommand.spokenGoal(fromStartRequest: $0) }
            let temporaryTaskName = spokenGoal.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "New task"
            self.taskRecordingPanelManager.showReviewCard(taskName: temporaryTaskName, steps: automaticSteps)
            self.speakWalkthroughLine("got it, \(automaticSteps.count) \(automaticSteps.count == 1 ? "step" : "steps"). have a look, then save.")
            self.cleanUpRecordedSteps(
                automaticSteps,
                spokenRequestToStart: taskRecorder.spokenRequestToStart,
                taskFolderURL: taskRecorder.taskFolderURL
            )
        }
    }

    private func cleanUpRecordedSteps(_ automaticSteps: [RecordedTaskStep], spokenRequestToStart: String?, taskFolderURL: URL) {
        taskRecordingCleanUpTask?.cancel()
        taskRecordingCleanUpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let cleanUpStartDate = Date()
            // Skills v2: the recorded pictures go along (already covered for
            // secrets when written), so the model can name controls
            // Accessibility couldn't and see what each step changed. The
            // prompt lists them in this same order; a missing file is left out
            // of both.
            let picturesFolderURL = taskFolderURL.appendingPathComponent(RecordedTaskStore.picturesFolderName, isDirectory: true)
            var cleanUpImages: [(data: Data, label: String)] = []
            for cleanUpPicture in RecordedTaskCleanUp.picturesToSend(for: automaticSteps) {
                let pictureURL = picturesFolderURL.appendingPathComponent(cleanUpPicture.pictureFileName)
                guard let pictureData = try? Data(contentsOf: pictureURL) else { continue }
                cleanUpImages.append((data: pictureData, label: cleanUpPicture.labelForModel))
            }
            do {
                let chatProvider = try self.makeChatProviderForCurrentSelection()
                let (cleanUpResponseText, _) = try await chatProvider.analyzeImageStreaming(
                    images: cleanUpImages,
                    systemPrompt: RecordedTaskCleanUp.systemPrompt,
                    conversationHistory: [],
                    userPrompt: RecordedTaskCleanUp.userPrompt(
                        spokenRequestToStart: spokenRequestToStart,
                        steps: automaticSteps
                    ),
                    onTextChunk: { _ in }
                )
                guard !Task.isCancelled, self.taskRecordingAwaitingReview != nil else { return }
                guard let cleanUpResult = RecordedTaskCleanUp.parseResponse(
                    cleanUpResponseText,
                    originalStepCount: automaticSteps.count
                ) else {
                    print("⚠️ Task recording: clean-up reply didn't follow the rules, keeping the automatic steps")
                    self.taskRecordingPanelManager.showCleanUpProblem("Kept the steps as recorded")
                    return
                }
                let cleanedSteps = RecordedTaskCleanUp.applying(cleanUpResult, to: automaticSteps)
                self.taskRecordingAwaitingReview?.steps = cleanedSteps
                self.taskRecordingAwaitingReview?.goal = cleanUpResult.goal
                self.taskRecordingAwaitingReview?.exampleAsks = cleanUpResult.exampleAsks
                self.taskRecordingPanelManager.showCleanedUpSteps(
                    taskName: cleanUpResult.taskName,
                    summary: cleanUpResult.summary,
                    steps: cleanedSteps
                )
                print("🎬 Task recording: tidied \(automaticSteps.count) step(s) into \(cleanedSteps.count) as \"\(cleanUpResult.taskName)\" with \(cleanUpImages.count) picture(s) in \(Int(Date().timeIntervalSince(cleanUpStartDate) * 1000)) ms")
            } catch {
                guard !Task.isCancelled else { return }
                print("⚠️ Task recording: clean-up call failed: \(error.localizedDescription)")
                self.taskRecordingPanelManager.showCleanUpProblem("Couldn't tidy the steps; kept them as recorded")
            }
        }
    }

    private func saveReviewedTaskRecording() {
        guard let taskRecordingAwaitingReview else { return }
        let panelState = taskRecordingPanelManager.panelState
        let taskName = panelState.taskName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !taskName.isEmpty, !panelState.reviewSteps.isEmpty else { return }

        var recordedTask = RecordedTask(
            id: taskRecordingAwaitingReview.recorder.taskIdentifier,
            name: taskName,
            summary: panelState.taskSummary,
            createdDate: taskRecordingAwaitingReview.recorder.recordingStartDate,
            steps: panelState.reviewSteps,
            cleanedUpByModel: !panelState.isCleaningUpSteps && panelState.cleanUpProblemText == nil,
            spokenRequestToStart: taskRecordingAwaitingReview.recorder.spokenRequestToStart
        )
        recordedTask.goal = taskRecordingAwaitingReview.goal
        recordedTask.exampleAsks = taskRecordingAwaitingReview.exampleAsks
        do {
            try RecordedTaskStore.writeTask(recordedTask, toTaskFolder: taskRecordingAwaitingReview.recorder.taskFolderURL)
        } catch {
            print("⚠️ Task recording: couldn't save task.json: \(error.localizedDescription)")
            taskRecordingPanelManager.showCleanUpProblem("Couldn't save. Try again.")
            return
        }
        taskRecordingCleanUpTask?.cancel()
        taskRecordingCleanUpTask = nil
        self.taskRecordingAwaitingReview = nil
        taskRecordingPanelManager.hidePanel()
        if savedTasksListPanelManager.isShowing {
            savedTasksListPanelManager.reloadSavedTasks()
        }
        print("🎬 Task recording: saved \"\(taskName)\" with \(recordedTask.steps.count) step(s) to \(taskRecordingAwaitingReview.recorder.taskFolderURL.path)")
        speakWalkthroughLine("saved \(taskName).")
    }

    private func discardReviewedTaskRecording(spokenLine: String?) {
        guard let taskRecordingAwaitingReview else { return }
        taskRecordingCleanUpTask?.cancel()
        taskRecordingCleanUpTask = nil
        RecordedTaskStore.deleteTaskFolder(taskRecordingAwaitingReview.recorder.taskFolderURL)
        self.taskRecordingAwaitingReview = nil
        taskRecordingPanelManager.hidePanel()
        print("🎬 Task recording: discarded")
        if let spokenLine {
            speakWalkthroughLine(spokenLine)
        }
    }

    // MARK: - Hiding Secrets Before Sending

    /// Finds everything to cover on the captured screens: private windows
    /// from the window list (instant), password and secret fields the apps
    /// report through Accessibility, and secrets in the text on screen
    /// (on-device text recognition, one task per display). The last two
    /// run in the background at the same time. Windows left out of the
    /// capture are not included (see ScreenContextSnapshot.leftOutWindowAreas).
    private static func findSensitiveScreenAreas(in screenContextSnapshot: ScreenContextSnapshot) async -> [SensitiveScreenArea] {
        let searchStartDate = Date()
        let sensitiveWindowAreas = SensitiveWindowFinder.findSensitiveWindowAreas(
            on: screenContextSnapshot.capturedDisplays,
            windowNumbersAlreadyCovered: Set(screenContextSnapshot.windowsLeftOutOfCapture.map(\.windowNumber))
        )

        let accessibilityScanWindows = makeAccessibilityScanWindows(for: screenContextSnapshot)
        let sensitiveFieldAreasTask = Task.detached(priority: .userInitiated) {
            let accessibilityScanStartDate = Date()
            let sensitiveFieldAreas = SensitiveAccessibilityFieldFinder.findSensitiveFieldAreas(in: accessibilityScanWindows)
            let accessibilityScanMilliseconds = Int(Date().timeIntervalSince(accessibilityScanStartDate) * 1000)
            print("🔒 Auto-hide: Accessibility found \(sensitiveFieldAreas.count) field(s) in \(accessibilityScanWindows.count) window(s) in \(accessibilityScanMilliseconds) ms")
            return sensitiveFieldAreas
        }

        let recognitionInputs = screenContextSnapshot.capturedDisplays.enumerated().map { displayIndex, capturedDisplay in
            SensitiveTextRecognitionInput(
                displayIndex: displayIndex,
                displayImage: capturedDisplay.screenshotImage,
                displaySizeInPoints: capturedDisplay.displayFrameInAppKitCoordinates.size
            )
        }
        let sensitiveTextAreas = await SensitiveScreenAreaDetector.findSensitiveTextAreas(in: recognitionInputs)
        let sensitiveFieldAreas = await sensitiveFieldAreasTask.value

        let allSensitiveScreenAreas = sensitiveWindowAreas + sensitiveFieldAreas + sensitiveTextAreas
        let searchMilliseconds = Int(Date().timeIntervalSince(searchStartDate) * 1000)
        let foundKindsDescription = Dictionary(grouping: allSensitiveScreenAreas, by: \.kind.rawValue)
            .map { kindDescription, areasOfThatKind in "\(areasOfThatKind.count) \(kindDescription)" }
            .sorted()
            .joined(separator: ", ")
        print("🔒 Auto-hide: \(allSensitiveScreenAreas.count) area(s) to cover on \(recognitionInputs.count) display(s) in \(searchMilliseconds) ms\(foundKindsDescription.isEmpty ? "" : " (\(foundKindsDescription))")")
        return allSensitiveScreenAreas
    }

    /// Like `findSensitiveScreenAreas`, for one look of Do it for me: only
    /// the display that is sent is read for text, and only the parts of it
    /// that changed since the last look (SensitiveTextReuse.swift). The
    /// window and Accessibility checks run in full, as for a question.
    private static func findSensitiveScreenAreasForComputerAction(
        in screenContextSnapshot: ScreenContextSnapshot,
        sentDisplayIndex: Int,
        lastSensitiveTextReading: SensitiveTextReadingOfDisplay?
    ) async -> (sensitiveScreenAreas: [SensitiveScreenArea], readingToKeep: SensitiveTextReadingOfDisplay?) {
        let searchStartDate = Date()
        let sensitiveWindowAreas = SensitiveWindowFinder.findSensitiveWindowAreas(
            on: screenContextSnapshot.capturedDisplays,
            windowNumbersAlreadyCovered: Set(screenContextSnapshot.windowsLeftOutOfCapture.map(\.windowNumber))
        )

        let accessibilityScanWindows = makeAccessibilityScanWindows(for: screenContextSnapshot)
        let sensitiveFieldAreasTask = Task.detached(priority: .userInitiated) {
            SensitiveAccessibilityFieldFinder.findSensitiveFieldAreas(in: accessibilityScanWindows)
        }

        guard screenContextSnapshot.capturedDisplays.indices.contains(sentDisplayIndex) else {
            let sensitiveFieldAreas = await sensitiveFieldAreasTask.value
            return (sensitiveScreenAreas: sensitiveWindowAreas + sensitiveFieldAreas, readingToKeep: nil)
        }
        let sentDisplay = screenContextSnapshot.capturedDisplays[sentDisplayIndex]
        let recognitionInput = SensitiveTextRecognitionInput(
            displayIndex: sentDisplayIndex,
            displayImage: sentDisplay.screenshotImage,
            displaySizeInPoints: sentDisplay.displayFrameInAppKitCoordinates.size
        )
        let textAreasResult = await Task.detached(priority: .userInitiated) {
            SensitiveTextReuseReader.findSensitiveTextAreas(onOneDisplay: recognitionInput, lastReading: lastSensitiveTextReading)
        }.value
        let sensitiveFieldAreas = await sensitiveFieldAreasTask.value

        let allSensitiveScreenAreas = sensitiveWindowAreas + sensitiveFieldAreas + textAreasResult.sensitiveTextAreas
        let searchMilliseconds = Int(Date().timeIntervalSince(searchStartDate) * 1000)
        print("🔒 Auto-hide (Do it): \(allSensitiveScreenAreas.count) area(s) to cover on display \(sentDisplayIndex + 1) in \(searchMilliseconds) ms; text: \(textAreasResult.descriptionForLogs)")
        return (sensitiveScreenAreas: allSensitiveScreenAreas, readingToKeep: textAreasResult.readingToKeep)
    }

    /// The windows Accessibility should read for secret fields: front to
    /// back, skipping windows left out of the capture (nothing of them is
    /// sent) and windows almost entirely behind others.
    private static func makeAccessibilityScanWindows(for screenContextSnapshot: ScreenContextSnapshot) -> [AccessibilityScanWindow] {
        var accessibilityScanWindows: [AccessibilityScanWindow] = []
        var framesOfWindowsInFront: [CGRect] = []

        for visibleWindow in screenContextSnapshot.visibleWindows {
            defer { framesOfWindowsInFront.append(visibleWindow.fullFrameInCoreGraphicsCoordinates) }
            guard !visibleWindow.isLeftOutOfCapture,
                  visibleWindow.fractionCoveredByWindowsInFront < 0.95,
                  screenContextSnapshot.capturedDisplays.indices.contains(visibleWindow.displayIndex) else { continue }

            let displayOrigin = screenContextSnapshot.capturedDisplays[visibleWindow.displayIndex]
                .displayFrameInCoreGraphicsCoordinates.origin
            let owningApplicationBundleIdentifier = NSRunningApplication(
                processIdentifier: visibleWindow.owningProcessIdentifier
            )?.bundleIdentifier ?? ""

            accessibilityScanWindows.append(AccessibilityScanWindow(
                owningProcessIdentifier: visibleWindow.owningProcessIdentifier,
                isChromiumBrowser: ScreenCaptureExclusion.chromiumBrowserBundleIdentifiers.contains(owningApplicationBundleIdentifier),
                displayIndex: visibleWindow.displayIndex,
                fullFrameInCoreGraphicsCoordinates: visibleWindow.fullFrameInCoreGraphicsCoordinates,
                frameOnDisplayInCoreGraphicsCoordinates: visibleWindow.frameInDisplayPointsTopLeftOrigin.offsetBy(
                    dx: displayOrigin.x,
                    dy: displayOrigin.y
                ),
                displayOriginInCoreGraphicsCoordinates: displayOrigin,
                framesOfWindowsInFrontInCoreGraphicsCoordinates: framesOfWindowsInFront
            ))
        }
        return accessibilityScanWindows
    }

    // MARK: - Strip Of Sent Images

    /// Shows the images this question sends in the strip at the bottom of
    /// the screen. In "Ask before sending" mode it waits for the user's
    /// Send and returns the question with the images they kept. Otherwise
    /// it returns at once, and a later change in the strip asks the
    /// question again (`askAgainWithScreenImagesChosenByUser`).
    private func showScreenImagesToUser(
        for preparedCompanionQuestion: PreparedCompanionQuestion
    ) async throws -> PreparedCompanionQuestion {
        switch sentScreenImagesReviewMode {
        case .off:
            return preparedCompanionQuestion
        case .showWhileSending:
            connectStripActions(to: preparedCompanionQuestion, isWaitingForUserToSend: false)
            sentScreenImagesPreviewPanelManager.showPreview(
                of: preparedCompanionQuestion.screenCaptures,
                previewPhase: .sentWithQuestion
            )
            return preparedCompanionQuestion
        case .askBeforeSending:
            // Nothing to approve when no screenshot goes out: just say so.
            if preparedCompanionQuestion.screenCaptures.isEmpty {
                connectStripActions(to: preparedCompanionQuestion, isWaitingForUserToSend: false)
                sentScreenImagesPreviewPanelManager.showPreview(of: [], previewPhase: .sentWithQuestion)
                return preparedCompanionQuestion
            }
            return try await waitForUserToApproveScreenImages(of: preparedCompanionQuestion)
        }
    }

    /// "Ask before sending": shows the images and suspends until the user
    /// presses Send (or Send without screen) in the strip. A new question,
    /// or closing the strip, cancels the waiting one.
    private func waitForUserToApproveScreenImages(
        of preparedCompanionQuestion: PreparedCompanionQuestion
    ) async throws -> PreparedCompanionQuestion {
        print("🖼️ Strip of sent images: waiting for the user to press Send")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { approvalContinuation in
                // Only one question can wait at a time.
                finishWaitingForScreenImagesApproval(with: .failure(CancellationError()))
                pendingScreenImagesApprovalContinuation = approvalContinuation
                connectStripActions(to: preparedCompanionQuestion, isWaitingForUserToSend: true)
                sentScreenImagesPreviewPanelManager.showPreview(
                    of: preparedCompanionQuestion.screenCaptures,
                    previewPhase: .waitingForUserToSend
                )
            }
        } onCancel: {
            // Runs off the main actor when the user asks something new.
            Task { @MainActor [weak self] in
                self?.finishWaitingForScreenImagesApproval(with: .failure(CancellationError()))
            }
        }
    }

    private func finishWaitingForScreenImagesApproval(
        with approvalResult: Result<PreparedCompanionQuestion, Error>
    ) {
        guard let approvalContinuation = pendingScreenImagesApprovalContinuation else { return }
        pendingScreenImagesApprovalContinuation = nil
        approvalContinuation.resume(with: approvalResult)
    }

    /// Points the strip's buttons at this question. While waiting for Send,
    /// changes edit the waiting question. Once sent, changes stop the
    /// answer and ask the question again with the new images.
    private func connectStripActions(
        to preparedCompanionQuestion: PreparedCompanionQuestion,
        isWaitingForUserToSend: Bool
    ) {
        let previewState = sentScreenImagesPreviewPanelManager.previewState
        // The question as the strip shows it right now, shared by the
        // buttons below so several removals add up.
        var questionShownInStrip = preparedCompanionQuestion

        previewState.onRemoveImage = { [weak self] removedImageIndex in
            guard let self else { return }
            questionShownInStrip = Self.removingScreenCapture(at: removedImageIndex, from: questionShownInStrip)
            if isWaitingForUserToSend {
                self.sentScreenImagesPreviewPanelManager.showPreview(
                    of: questionShownInStrip.screenCaptures,
                    previewPhase: .waitingForUserToSend
                )
            } else {
                self.askAgainWithScreenImagesChosenByUser(questionShownInStrip)
            }
        }

        previewState.onSendWithoutScreen = { [weak self] in
            guard let self else { return }
            var questionWithoutScreen = questionShownInStrip
            questionWithoutScreen.screenCaptures = []
            questionWithoutScreen.sendsLessThanEveryFullDisplay = true
            questionWithoutScreen.wereScreenImagesChosenByUser = true
            if isWaitingForUserToSend {
                self.sendQuestionApprovedInStrip(questionWithoutScreen)
            } else {
                self.askAgainWithScreenImagesChosenByUser(questionWithoutScreen)
            }
        }

        previewState.onSendApprovedImages = { [weak self] in
            guard let self, isWaitingForUserToSend else { return }
            self.sendQuestionApprovedInStrip(questionShownInStrip)
        }

        previewState.onSendScreensAfterAll = { [weak self] in
            guard let self else { return }
            let everyFullDisplayDecision = ScreenContextDecider.everyFullDisplayDecision(
                snapshot: questionShownInStrip.screenContextSnapshot,
                reasonForLogs: "the user asked to send their screens"
            )
            var questionWithEveryDisplay = questionShownInStrip
            questionWithEveryDisplay.screenCaptures = SensitiveScreenAreaHiding.coveringSensitiveAreas(
                questionShownInStrip.sensitiveScreenAreas,
                in: ScreenContextImageBuilder.makeImagesToSend(
                    for: everyFullDisplayDecision.targets,
                    from: questionShownInStrip.screenContextSnapshot,
                    screenHighlightGesture: questionShownInStrip.screenHighlightGesture
                ),
                snapshot: questionShownInStrip.screenContextSnapshot
            )
            questionWithEveryDisplay.sendsLessThanEveryFullDisplay = false
            questionWithEveryDisplay.wereScreenImagesChosenByUser = true
            self.askAgainWithScreenImagesChosenByUser(questionWithEveryDisplay)
        }

        previewState.onEditImage = { [weak self] editedImageIndex in
            guard let self,
                  questionShownInStrip.screenCaptures.indices.contains(editedImageIndex) else { return }
            let screenCaptureToEdit = questionShownInStrip.screenCaptures[editedImageIndex]
            guard let sourceImageForEditing = screenCaptureToEdit.sourceImageForEditing else { return }
            // Once the question went out, the answer keeps going while the
            // user edits; only "Ask again with this image" replaces it, so
            // Cancel never leaves them without an answer.
            self.sentScreenImagesPreviewPanelManager.showImageEditor(SentScreenImageEditorState(
                editedImageIndex: editedImageIndex,
                sourceImage: sourceImageForEditing,
                descriptionForUser: screenCaptureToEdit.descriptionForUser,
                existingEdits: screenCaptureToEdit.userEdits,
                isQuestionAlreadySent: !isWaitingForUserToSend
            ))
        }

        previewState.onFinishEditing = { [weak self] editedImageIndex, finishedEdits in
            guard let self else { return }
            guard questionShownInStrip.screenCaptures.indices.contains(editedImageIndex) else {
                self.sentScreenImagesPreviewPanelManager.closeImageEditor()
                return
            }
            let screenCaptureBeforeEditing = questionShownInStrip.screenCaptures[editedImageIndex]
            // Nothing changed: just go back to the thumbnails.
            if finishedEdits == screenCaptureBeforeEditing.userEdits {
                self.sentScreenImagesPreviewPanelManager.closeImageEditor()
                return
            }
            guard let editedScreenCapture = SentScreenImageEditing.applying(finishedEdits, to: screenCaptureBeforeEditing) else {
                print("⚠️ Strip of sent images: couldn't apply the edits to \(screenCaptureBeforeEditing.descriptionForUser)")
                self.sentScreenImagesPreviewPanelManager.closeImageEditor()
                return
            }
            print("🖼️ Strip of sent images: the user edited \(screenCaptureBeforeEditing.descriptionForUser) (cropped: \(finishedEdits.cropAreaInNormalizedImageCoordinates != nil), hidden areas: \(finishedEdits.hiddenAreasInNormalizedImageCoordinates.count))")

            questionShownInStrip.screenCaptures[editedImageIndex] = editedScreenCapture
            // The user decided what's shown, so no [NEED_SCREEN] top-up.
            questionShownInStrip.wereScreenImagesChosenByUser = true
            if finishedEdits.cropAreaInNormalizedImageCoordinates != nil {
                questionShownInStrip.sendsLessThanEveryFullDisplay = true
            }

            if isWaitingForUserToSend {
                self.sentScreenImagesPreviewPanelManager.showPreview(
                    of: questionShownInStrip.screenCaptures,
                    previewPhase: .waitingForUserToSend
                )
            } else {
                self.askAgainWithScreenImagesChosenByUser(questionShownInStrip)
            }
        }

        previewState.onCancelEditing = { [weak self] in
            self?.sentScreenImagesPreviewPanelManager.closeImageEditor()
        }

        previewState.onCloseStrip = { [weak self] in
            guard let self else { return }
            self.sentScreenImagesPreviewPanelManager.hidePreviewNow()
            if isWaitingForUserToSend {
                // Closing instead of sending drops the question.
                print("🖼️ Strip of sent images: closed without sending, question dropped")
                self.finishWaitingForScreenImagesApproval(with: .failure(CancellationError()))
            }
        }
    }

    /// "Ask before sending": the user pressed Send. The strip switches to
    /// "sent", where further changes ask the question again.
    private func sendQuestionApprovedInStrip(_ approvedCompanionQuestion: PreparedCompanionQuestion) {
        if approvedCompanionQuestion.wereScreenImagesChosenByUser {
            Self.saveSentImagesForDebugging(
                approvedCompanionQuestion.screenCaptures,
                question: approvedCompanionQuestion.transcript,
                reasonForLogs: "changed by the user in the strip of sent images"
            )
        }
        print("🖼️ Strip of sent images: the user sent \(approvedCompanionQuestion.screenCaptures.count) image(s)")
        connectStripActions(to: approvedCompanionQuestion, isWaitingForUserToSend: false)
        sentScreenImagesPreviewPanelManager.showPreview(
            of: approvedCompanionQuestion.screenCaptures,
            previewPhase: .sentWithQuestion
        )
        finishWaitingForScreenImagesApproval(with: .success(approvedCompanionQuestion))
    }

    /// The user changed the images after the question went out: stop the
    /// answer, forget it, and ask again with the images they chose.
    private func askAgainWithScreenImagesChosenByUser(_ changedCompanionQuestion: PreparedCompanionQuestion) {
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        clearDetectedElementLocation()
        stopScreenDrawingAndEraseMarks()

        // The first answer may already be in the history. Replace it
        // rather than keep two answers to one question.
        if lastAnsweredCompanionQuestionIdentifier == changedCompanionQuestion.questionIdentifier,
           !conversationHistory.isEmpty {
            conversationHistory.removeLast()
            lastAnsweredCompanionQuestionIdentifier = nil
        }

        // Bring the blue cursor back if it already faded out after the
        // first answer, so the spinner shows.
        transientHideTask?.cancel()
        transientHideTask = nil
        if !isClickyCursorEnabled && !isOverlayVisible {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }

        print("🖼️ Strip of sent images: the user changed the images, asking again with \(changedCompanionQuestion.screenCaptures.count) image(s)")
        Self.saveSentImagesForDebugging(
            changedCompanionQuestion.screenCaptures,
            question: changedCompanionQuestion.transcript,
            reasonForLogs: "changed by the user in the strip of sent images"
        )

        currentResponseTask = Task {
            voiceState = .processing

            await runCompanionResponseStepsReportingErrors {
                let shownCompanionQuestion = try await showScreenImagesToUser(for: changedCompanionQuestion)
                guard !Task.isCancelled else { return }

                try await answerPreparedCompanionQuestion(shownCompanionQuestion)
            }
        }
    }

    /// Removes one image and renumbers the rest ("screen 1 of 2"), because
    /// the model's [POINT:...:screenN] is matched to images by position.
    private static func removingScreenCapture(
        at removedImageIndex: Int,
        from preparedCompanionQuestion: PreparedCompanionQuestion
    ) -> PreparedCompanionQuestion {
        var changedCompanionQuestion = preparedCompanionQuestion
        guard changedCompanionQuestion.screenCaptures.indices.contains(removedImageIndex) else {
            return changedCompanionQuestion
        }
        changedCompanionQuestion.screenCaptures.remove(at: removedImageIndex)

        let remainingImageCount = changedCompanionQuestion.screenCaptures.count
        for remainingImageIndex in changedCompanionQuestion.screenCaptures.indices {
            let currentLabel = changedCompanionQuestion.screenCaptures[remainingImageIndex].label
            if let imageNumberRange = currentLabel.range(of: "^screen [0-9]+ of [0-9]+", options: .regularExpression) {
                changedCompanionQuestion.screenCaptures[remainingImageIndex].label = currentLabel.replacingCharacters(
                    in: imageNumberRange,
                    with: "screen \(remainingImageIndex + 1) of \(remainingImageCount)"
                )
            }
        }

        changedCompanionQuestion.sendsLessThanEveryFullDisplay = true
        changedCompanionQuestion.wereScreenImagesChosenByUser = true
        return changedCompanionQuestion
    }

    /// One streamed reply: the full text, plus the speech stream that has
    /// been speaking it sentence by sentence.
    private struct SpokenReplyAttempt {
        let fullResponseText: String
        let speechStream: any BuddySpeechStream
        /// Speaks plain replies, and plays drawing replies (say lines and
        /// the marks drawn with them).
        let screenDrawingConductor: ScreenDrawingConductor
    }

    /// Sends the question with the chosen screenshots and speaks the reply
    /// while it streams in: each finished sentence goes to the voice as soon
    /// as it arrives instead of waiting for the whole reply. The spinner
    /// stays until the first sentence actually starts playing.
    private func streamSpokenReply(
        screenCaptures: [CompanionScreenCapture],
        systemPrompt: String,
        historyForAPI: [(userPlaceholder: String, assistantResponse: String)],
        questionForModel: String,
        allowWebSearch: Bool,
        chatProvider: any BuddyChatProvider,
        chatHistoryEntryIdentifier: UUID?,
        speaksReplyAloud: Bool,
        userQuestionForBoard: String? = nil
    ) async throws -> SpokenReplyAttempt {
        // Build image labels with the actual screenshot pixel dimensions
        // so Claude's coordinate space matches the image it sees. We
        // scale from screenshot pixels to display points ourselves.
        let labeledImages = screenCaptures.map { capture in
            let dimensionInfo = " (image dimensions: \(capture.screenshotWidthInPixels)x\(capture.screenshotHeightInPixels) pixels)"
            return (data: capture.imageData, label: capture.label + dimensionInfo)
        }

        // A quiet typed answer still plays its drawing, on the timing the
        // voice would have had, just without sound.
        let questionTimingLog = currentQuestionTimingLog
        let speechStream: any BuddySpeechStream
        if speaksReplyAloud {
            speechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: { [weak self] in
                guard let self else { return }
                questionTimingLog?.markStageFinished("first voice")
                questionTimingLog?.printSummaryOnce()
                guard self.voiceState == .processing else { return }
                self.voiceState = .responding
            })
        } else {
            speechStream = SilentTimedSpeechStream()
        }
        // Plain replies are spoken as before (everything from the first "["
        // is held back, so a [NEED_SCREEN] reply is never spoken). A reply
        // with a ```draw block is spoken line by line and drawn on screen.
        let screenDrawingConductor = makeScreenDrawingConductor(speechStream: speechStream, screenCaptures: screenCaptures)
        screenDrawingConductor.userQuestionForFirstBoard = userQuestionForBoard
        activeScreenDrawingConductor = screenDrawingConductor

        let replyTextArrivalTracker = ReplyTextArrivalTracker()
        let requestStartDate = Date()
        let totalImageKilobytes = screenCaptures.reduce(0) { kilobytesSoFar, screenCapture in kilobytesSoFar + screenCapture.imageData.count / 1024 }
        print("📤 Sending the question with \(screenCaptures.count) image(s), \(totalImageKilobytes) KB")
        questionTimingLog?.markStageFinished("request sent")
        let handleAccumulatedReplyText: @MainActor @Sendable (String) -> Void = { accumulatedReplyText in
            if !replyTextArrivalTracker.hasReceivedAnyText {
                questionTimingLog?.markStageFinished("first reply text")
                // Long silences (a page tour sends up to 8 images) show up here.
                print("📥 First reply text after \(String(format: "%.1f", Date().timeIntervalSince(requestStartDate))) s")
            }
            replyTextArrivalTracker.hasReceivedAnyText = true
            // The voice (and any drawing) follows the stream, and so does
            // the answer in the typing card.
            screenDrawingConductor.handleAccumulatedReplyText(accumulatedReplyText)
            if let chatHistoryEntryIdentifier {
                self.companionChatHistory.updateAnswerWhileStreaming(
                    forEntryWithIdentifier: chatHistoryEntryIdentifier,
                    partialReplyText: accumulatedReplyText
                )
            }
            // No voice to wait for: the answer has started once text arrives.
            if !speaksReplyAloud && self.voiceState == .processing {
                self.voiceState = .responding
            }
        }

        let fullResponseText: String
        do {
            let streamedReply = try await chatProvider.analyzeImageStreaming(
                images: labeledImages,
                systemPrompt: systemPrompt,
                conversationHistory: historyForAPI,
                userPrompt: questionForModel,
                allowWebSearch: allowWebSearch,
                onTextChunk: handleAccumulatedReplyText
            )
            fullResponseText = streamedReply.text
            questionTimingLog?.markStageFinished("reply finished")
            if !speaksReplyAloud {
                // No voice to wait for: the answer is the text.
                questionTimingLog?.printSummaryOnce()
            }
            print("📥 Reply finished after \(String(format: "%.1f", Date().timeIntervalSince(requestStartDate))) s, \(fullResponseText.count) characters")
        } catch {
            // Web search depends on the model, the plan or the account
            // (for example a ChatGPT workspace may not allow it). If the
            // request with web search failed before saying anything, ask
            // once more without it instead of failing the question.
            let canRetryWithoutWebSearch = allowWebSearch
                && !replyTextArrivalTracker.hasReceivedAnyText
                && !Task.isCancelled
                && !(error is CancellationError)
                && !(error is BuddyChatProviderSetupError)
            guard canRetryWithoutWebSearch else { throw error }

            print("🔎 Request with web search failed (\(error.localizedDescription)); asking again without web search")
            let streamedReplyWithoutWebSearch = try await chatProvider.analyzeImageStreaming(
                images: labeledImages,
                systemPrompt: systemPrompt,
                conversationHistory: historyForAPI,
                userPrompt: questionForModel,
                allowWebSearch: false,
                onTextChunk: handleAccumulatedReplyText
            )
            fullResponseText = streamedReplyWithoutWebSearch.text
        }

        return SpokenReplyAttempt(
            fullResponseText: fullResponseText,
            speechStream: speechStream,
            screenDrawingConductor: screenDrawingConductor
        )
    }

    /// The conductor that speaks and draws one reply on these screenshots
    /// (also used by the onboarding tour's show-off and finale). Replaces
    /// any conductor still running.
    func makeScreenDrawingConductor(
        speechStream: any BuddySpeechStream,
        screenCaptures: [CompanionScreenCapture]
    ) -> ScreenDrawingConductor {
        activeScreenDrawingConductor?.cancel()
        let screenDrawingConductor = ScreenDrawingConductor(
            speechStream: speechStream,
            screenCaptures: screenCaptures,
            screenDrawingCanvas: screenDrawingCanvas,
            snapPointToControl: { modelPointInAppKitCoordinates, modelLabel in
                await Self.snappingToNearestControl(
                    modelGlobalLocationInAppKitCoordinates: modelPointInAppKitCoordinates,
                    modelLabel: modelLabel
                )
            },
            snapRectToControl: { modelRectInAppKitCoordinates, modelLabel in
                await Self.snappingRectToNearestControl(
                    modelRectInAppKitCoordinates: modelRectInAppKitCoordinates,
                    modelLabel: modelLabel
                )
            },
            pointCursor: { [weak self] targetInAppKitCoordinates, displayFrame, label in
                guard let self else { return }
                // The triangle is hidden behind the spinner while
                // processing, so the flight would be invisible.
                if self.voiceState == .processing {
                    self.voiceState = .idle
                }
                self.detectedElementBubbleText = label
                self.detectedElementDisplayFrame = displayFrame
                self.detectedElementScreenLocation = targetInAppKitCoordinates
                ClickyAnalytics.trackElementPointed(elementLabel: label)
            },
            shouldPlayPenSounds: { [weak self] in
                self?.isPlayingDrawingSounds ?? false
            },
            scrollPageToPosition: screenCaptures.contains(where: { $0.pageTourScrollPosition != nil })
                ? { [weak self] pageTourScrollPosition in
                    await self?.activePageTour?.scrollPage(to: pageTourScrollPosition) ?? 0
                }
                : nil
        )
        screenDrawingConductor.drawPictureWithModel = { [weak self] thingName in
            await self?.drawPictureWithModel(ofThing: thingName)
        }
        activeScreenDrawingConductor = screenDrawingConductor
        return screenDrawingConductor
    }

    /// A whiteboard box whose thing has no detailed picture: a text-only
    /// request asks the chosen model to draw one in Clicky's path format.
    /// Nil when it fails, takes too long, or nothing passes the checks.
    private func drawPictureWithModel(ofThing thingName: String) async -> ScreenDrawingDrawnPicture? {
        guard let chatProvider = try? makeChatProviderForCurrentSelection() else { return nil }
        let drawingStartDate = Date()
        let drawingTask = Task<String, Error> { @MainActor in
            let (modelReply, _) = try await chatProvider.analyzeImageStreaming(
                images: [],
                systemPrompt: ScreenDrawingPictureDrawingPrompt.systemPrompt,
                conversationHistory: [],
                userPrompt: ScreenDrawingPictureDrawingPrompt.userPrompt(forThing: thingName),
                onTextChunk: { _ in }
            )
            return modelReply
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(ScreenDrawingConductor.pictureDrawingTimeoutInSeconds))
            drawingTask.cancel()
        }
        defer { timeoutTask.cancel() }
        do {
            let modelReply = try await drawingTask.value
            let drawnPicture = ScreenDrawingPictureDrawingPrompt.drawnPicture(fromModelReply: modelReply, thingName: thingName)
            print("✏️ Screen drawing: the model drew \"\(thingName)\" in \(Int(Date().timeIntervalSince(drawingStartDate) * 1000)) ms, \(drawnPicture?.layers.count ?? 0) layers passed the checks")
            return drawnPicture
        } catch {
            print("⚠️ Screen drawing: drawing \"\(thingName)\" failed or took too long: \(error)")
            return nil
        }
    }

    /// Remembers whether any reply text arrived, so a failed web search
    /// request is retried only when nothing has been spoken yet.
    private final class ReplyTextArrivalTracker {
        var hasReceivedAnyText = false
    }

    // MARK: - Highlight To Search

    /// Text read from the highlighted spot: accessibility text first (exact
    /// and instant), and on-device text recognition on the sharp close-up
    /// when the app there exposes too little (images, video, canvases, some
    /// web content). Recognition runs off the main thread.
    private func collectHighlightedText(
        accessibilityTextTask: Task<[String], Never>?,
        screenContextDecision: ScreenContextDecision,
        snapshot: ScreenContextSnapshot
    ) async -> [String] {
        let accessibilityTextLines = await accessibilityTextTask?.value ?? []
        let accessibilityCharacterCount = accessibilityTextLines.reduce(0) { countSoFar, textLine in countSoFar + textLine.count }
        if accessibilityCharacterCount >= ScreenHighlightTextReader.minimumAccessibilityCharacterCountToSkipTextRecognition {
            print("🖍️ Highlight text: \(accessibilityTextLines.count) accessibility item(s), \(accessibilityCharacterCount) characters")
            return accessibilityTextLines
        }

        // Find the close-up the decision picked and recognize text in it.
        var closeUpImageForTextRecognition: CGImage?
        for target in screenContextDecision.targets {
            if case .highlightedArea(let displayIndex, let areaInDisplayPointsTopLeftOrigin) = target,
               snapshot.capturedDisplays.indices.contains(displayIndex) {
                closeUpImageForTextRecognition = ScreenContextImageBuilder.makeCloseUpImageForTextRecognition(
                    of: areaInDisplayPointsTopLeftOrigin,
                    from: snapshot.capturedDisplays[displayIndex]
                )
                break
            }
        }
        guard let closeUpImageForTextRecognition else { return accessibilityTextLines }

        let recognizedTextLines = await Task.detached(priority: .userInitiated) {
            ScreenHighlightTextReader.recognizeText(in: closeUpImageForTextRecognition)
        }.value
        print("🖍️ Highlight text: \(accessibilityTextLines.count) accessibility item(s), \(recognizedTextLines.count) line(s) recognized in the close-up")
        return accessibilityTextLines + recognizedTextLines
    }

    /// Added to the user's question: what they drew and the text read
    /// there, so the model knows exactly what "this" means.
    static func highlightDetailsForUserPrompt(
        screenHighlightGesture: ScreenHighlightGesture,
        highlightedTextLines: [String]
    ) -> String {
        var highlightDetails = "\n\n[highlight] " + screenHighlightGesture.gestureSentence
        if highlightedTextLines.isEmpty {
            highlightDetails += "\nclicky couldn't read any text at the highlighted spot, so go by the images."
        } else {
            highlightDetails += "\ntext clicky read at the highlighted spot (may include text right next to it):"
            var collectedCharacterCount = 0
            for highlightedTextLine in highlightedTextLines {
                guard collectedCharacterCount + highlightedTextLine.count <= ScreenHighlightTextReader.maximumCollectedCharacterCount else { break }
                collectedCharacterCount += highlightedTextLine.count
                highlightDetails += "\n- " + highlightedTextLine
            }
        }
        return highlightDetails
    }

    /// Explains a highlight question to the model.
    private static let pageTourNoteForSystemPrompt = """


    page tour (scroll and explain):
    the user asked about the whole web page open in their browser. clicky scrolled through it and took a screenshot of the page area at each step, top to bottom: screen 1 is the top of the page, the last screen is the furthest down it read. neighbouring screens overlap a little, so don't describe the same thing twice. answer with a ```draw block that walks through the page in order, part by part, like a person scrolling and talking. before the say line about something in screen n, write scrollTo(n) on its own line: clicky scrolls the page back to where screen n was taken and fades the earlier marks, and the marks after it use screen n's own pixel coordinates. start with scrollTo(1) and visit every screen in order, all the way to the last one: the user wants the whole page explained, so never stop after the first few parts. if two neighbouring screens show the same section, cover it once and go on. use 1 or 2 say lines per part. the usual limit of about six marks doesn't apply here: use one or two marks per part. mark what you talk about (ring, underline, arrow, sticky with a concrete suggestion). after the last screen, end with one say line on the most important takeaway. coordinates are pixels in screen n's image (its size is in its label), measured from that image's top-left corner, not the whole display. give point and ring the exact words shown on the thing (a heading, link or button text) as their label, so clicky can find it on the page and land on it exactly.
    """

    /// Turns the read-ahead screenshots into images to send: the page area
    /// only, each knowing where on the page it was taken, with secrets
    /// covered like any other image.
    private static func makePageTourScreenCaptures(
        _ capturedPageScreens: [PageTourCapturedScreen],
        pageTour: PageTourController,
        sensitiveTextAreas: [SensitiveScreenArea]
    ) -> [CompanionScreenCapture] {
        let pageAreaInDisplayPoints = pageTour.pageAreaInDisplayPointsTopLeftOrigin
        let pageAreaInImagePoints = CGRect(origin: .zero, size: pageAreaInDisplayPoints.size)

        // Each page image was read as if it were a small display the size
        // of the page area, so the areas are in page-area points and their
        // display index is the screen index.
        var automaticallyHiddenAreasByScreenIndex: [Int: [CGRect]] = [:]
        for sensitiveTextArea in sensitiveTextAreas {
            if let normalizedArea = SensitiveScreenAreaHiding.normalizedArea(
                of: sensitiveTextArea.frameInDisplayPointsTopLeftOrigin,
                withinSourceRegionInDisplayPoints: pageAreaInImagePoints
            ) {
                automaticallyHiddenAreasByScreenIndex[sensitiveTextArea.displayIndex, default: []].append(normalizedArea)
            }
        }

        let screenCount = capturedPageScreens.count
        var pageTourScreenCaptures: [CompanionScreenCapture] = []
        for (screenIndex, capturedPageScreen) in capturedPageScreens.enumerated() {
            guard let encodedImage = ScreenContextImageBuilder.makeResizedJPEG(
                from: capturedPageScreen.pageAreaImage,
                maximumLongEdgeInPixels: ScreenContextImageBuilder.maximumSentLongEdgeInPixels
            ) else { continue }

            let placeOnPage: String
            if screenIndex == 0 {
                placeOnPage = "the top of the page"
            } else if screenIndex == screenCount - 1 {
                placeOnPage = "the furthest down clicky read"
            } else {
                placeOnPage = "further down the page"
            }
            var pageTourScreenCapture = CompanionScreenCapture(
                imageData: encodedImage.jpegData,
                label: "screen \(screenIndex + 1) of \(screenCount) — the web page in \(pageTour.browserApplicationName), part \(screenIndex + 1) of \(screenCount) from the top (\(placeOnPage)), only the page area cropped from the screen; draw on it after scrollTo(\(screenIndex + 1))",
                isCursorScreen: pageTour.isOnCursorScreen,
                displayWidthInPoints: Int(pageTour.displayFrameInAppKitCoordinates.width),
                displayHeightInPoints: Int(pageTour.displayFrameInAppKitCoordinates.height),
                displayFrame: pageTour.displayFrameInAppKitCoordinates,
                screenshotWidthInPixels: encodedImage.widthInPixels,
                screenshotHeightInPixels: encodedImage.heightInPixels
            )
            pageTourScreenCapture.capturedRegionInDisplayPointsTopLeftOrigin = pageAreaInDisplayPoints
            pageTourScreenCapture.descriptionForUser = "Page, part \(screenIndex + 1)"
            pageTourScreenCapture.sourceImageForEditing = capturedPageScreen.pageAreaImage
            pageTourScreenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin = pageAreaInDisplayPoints
            pageTourScreenCapture.pageTourScrollPosition = capturedPageScreen.scrollPosition

            if let automaticallyHiddenAreas = automaticallyHiddenAreasByScreenIndex[screenIndex], !automaticallyHiddenAreas.isEmpty {
                var userEditsWithAutomaticAreas = pageTourScreenCapture.userEdits
                userEditsWithAutomaticAreas.automaticallyHiddenAreasInNormalizedImageCoordinates = automaticallyHiddenAreas
                pageTourScreenCapture = SentScreenImageEditing.applying(userEditsWithAutomaticAreas, to: pageTourScreenCapture) ?? pageTourScreenCapture
            }
            pageTourScreenCaptures.append(pageTourScreenCapture)
        }
        return pageTourScreenCaptures
    }

    /// Sent when the web search tool goes with the request. The date is
    /// there because models don't know it, and without it they search for
    /// (or answer with) news from around their training cutoff. A highlight
    /// has its own search instructions, so it only gets the date.
    nonisolated static func webSearchNoteForSystemPrompt(currentDate: Date, includesSearchInstructions: Bool) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US")
        dateFormatter.dateFormat = "EEEE, MMMM d, yyyy"
        let todayLine = "today is \(dateFormatter.string(from: currentDate))."
        guard includesSearchInstructions else {
            return "\n\n" + todayLine + "\n"
        }
        return """


        web search:
        \(todayLine) you can search the web. the user asked about something that may have changed since you were trained, like news, scores, prices, weather or a release, so search first and answer from what you find, using the most recent results. never say you can't browse or that your knowledge has a cutoff. if the question turns out to be about what's on their screen, just answer it without searching. after searching, still answer in one or two spoken sentences, unless they asked for more. your reply is spoken, so don't put links, urls, citations or source names in it at all, not even in brackets, unless the user asks where it came from.
        """
    }

    private static let highlightNoteForSystemPrompt = """


    the user highlighted something:
    while holding the shortcut, the user moved the mouse to mark what they're asking about. the screen image has that mark drawn on it as a blue line (the line is clicky's, not part of the app). the close-up image shows the marked area at full resolution without the line. the user's message ends with a [highlight] note describing the mark and the text clicky read there. "this", "that", "it" or "these" mean the marked thing. answer about the marked thing first.
    you can search the web. search when the answer needs current or specific facts, like news, prices, reviews, release dates, or identifying a person, product, place or error message. after searching, still answer in one or two spoken sentences. your reply is spoken, so don't put links, urls, citations or source names in it at all, not even in brackets, unless the user asks where it came from.
    you can point at the marked thing or something near it, using the screen image's coordinates.
    """

    // MARK: - Screen Context

    /// The tag the model replies with when what it was sent isn't enough.
    private static let fullScreenRequestTag = "[NEED_SCREEN]"

    /// The tag the model replies with when the user asked Clicky to do
    /// something on their Mac rather than explain it ("convert this jpeg
    /// to png"), so Do it for me takes over.
    private static let doItInsteadTag = "[DO_IT]"

    static func replyAsksToDoItInstead(_ responseText: String) -> Bool {
        return responseText.contains(doItInsteadTag)
    }

    static let doItInsteadNoteForSystemPrompt = """


    doing things for the user:
    you can also use the user's mac for them: click, type, open apps and websites, use menus, the way a person would. if the user is asking you to do something on their computer for them (for example "convert this jpeg to png", "move these files into a new folder", "turn on do not disturb", "make this text bold", "send this to sam"), reply with only [DO_IT] and nothing else, and clicky will do it step by step. only when they ask you to do it. if they ask how to do something, want an explanation, or ask a question, answer normally as usual.
    """

    static func replyAsksForTheFullScreen(_ responseText: String) -> Bool {
        return responseText.contains(fullScreenRequestTag)
    }

    /// Removes a [NEED_SCREEN] tag so it is never spoken (for example if the
    /// model asks again after already getting every screen).
    static func removingFullScreenRequests(from responseText: String) -> String {
        return responseText
            .replacingOccurrences(of: fullScreenRequestTag, with: "")
            .replacingOccurrences(of: doItInsteadTag, with: "")
    }

    /// Tells the model what it was sent this time and how to ask for more.
    /// Empty when every display was sent in full, as before.
    static func screenContextNoteForSystemPrompt(
        sentScreenCaptures: [CompanionScreenCapture],
        sendsLessThanEveryFullDisplay: Bool,
        wereScreenImagesChosenByUser: Bool
    ) -> String {
        // The user removed images in the strip of sent images or chose to
        // send none. Clicky won't add screens back, so don't offer
        // [NEED_SCREEN].
        if wereScreenImagesChosenByUser {
            if sentScreenCaptures.isEmpty {
                return """


                screen for this question:
                the user chose not to share their screen for this question, so no screenshot was sent. answer from what you know and don't pretend to see the screen. if you can't answer without seeing it, say so in one short sentence. end with [POINT:none].
                """
            }
            return """


            screen for this question:
            the user chose which images to share for this question. the image labels say what each image shows. answer from these. if what you need isn't in them, say so in one short sentence instead of guessing.
            """
        }

        guard sendsLessThanEveryFullDisplay else { return "" }

        if sentScreenCaptures.isEmpty {
            return """


            screen for this question:
            clicky decided this question doesn't need the user's screen, so no screenshot was sent. answer from what you know and don't pretend to see the screen. if you truly can't answer without seeing the user's screen, reply with exactly \(fullScreenRequestTag) and nothing else, and clicky will send it. if a small diagram would explain the idea better, you may answer with a drawing block that uses a whiteboard (best: a story(...) with beat(...) lines; or board, node with shapes and icons, group, link, flow, focus, bars, trend, pie, table, formula…) and no other marks (no tie, since there is no screenshot). otherwise end with [POINT:none].
            """
        }

        return """


        screen for this question:
        to keep the user's other windows private, clicky sent only the part of their screen it thinks this question is about. the image labels say what each image shows. a cropped window works like a full screenshot for pointing: use its own pixel dimensions as the coordinate space and its screen number. if what you need isn't in these images, reply with exactly \(fullScreenRequestTag) and nothing else, and clicky will send the full screens.
        """
    }

    /// One console line per question, for tuning the decider: what was
    /// decided and why, what was sent and how big it was.
    private static func logScreenContextDecision(
        _ screenContextDecision: ScreenContextDecision,
        sentScreenCaptures: [CompanionScreenCapture],
        snapshot: ScreenContextSnapshot,
        decisionMilliseconds: Int
    ) {
        let sentImageDescriptions = screenContextDecision.targets.map { target -> String in
            switch target {
            case .wholeDisplay(let displayIndex):
                return "display \(displayIndex + 1)"
            case .singleWindow(let visibleWindow):
                return "\(visibleWindow.owningApplicationName) window on display \(visibleWindow.displayIndex + 1)"
            case .highlightedArea(let displayIndex, _):
                return "highlight close-up on display \(displayIndex + 1)"
            }
        }
        let sentImageBytes = sentScreenCaptures.reduce(0) { totalBytes, capture in totalBytes + capture.imageData.count }
        let captureMilliseconds = Int(snapshot.captureDurationInSeconds * 1000)
        let sentDescription = sentImageDescriptions.isEmpty ? "no screenshot" : sentImageDescriptions.joined(separator: " + ")
        print("🖼️ Screen decision (\(decisionMilliseconds) ms, capture \(captureMilliseconds) ms, \(snapshot.capturedDisplays.count) display(s), \(snapshot.visibleWindows.count) window(s)): \(screenContextDecision.reasonForLogs) → \(sentDescription), \(sentImageBytes / 1024) KB")
    }

    /// Debug builds only (running from Xcode): saves the exact JPEGs sent
    /// with each question, plus a note of the question and labels, so you
    /// can see what the model saw without a network proxy. Each question
    /// gets its own folder; the console prints a command that opens it.
    /// Release builds never write the user's screen to disk.
    static func saveSentImagesForDebugging(
        _ sentScreenCaptures: [CompanionScreenCapture],
        question: String,
        reasonForLogs: String
    ) {
        #if DEBUG
        let fileManager = FileManager.default
        guard let cachesFolderURL = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let sentImagesRootFolderURL = cachesFolderURL.appendingPathComponent("Clicky sent images", isDirectory: true)

        let folderNameDateFormatter = DateFormatter()
        folderNameDateFormatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let thisQuestionFolderURL = sentImagesRootFolderURL.appendingPathComponent(
            folderNameDateFormatter.string(from: Date()),
            isDirectory: true
        )

        do {
            try fileManager.createDirectory(at: thisQuestionFolderURL, withIntermediateDirectories: true)

            var noteLines = [
                "question: \(question)",
                "decision: \(reasonForLogs)",
                "images sent: \(sentScreenCaptures.count)"
            ]
            for (captureIndex, sentScreenCapture) in sentScreenCaptures.enumerated() {
                let imageFileName = "\(captureIndex + 1).jpg"
                try sentScreenCapture.imageData.write(to: thisQuestionFolderURL.appendingPathComponent(imageFileName))
                noteLines.append("\(imageFileName): \(sentScreenCapture.label) (\(sentScreenCapture.screenshotWidthInPixels)x\(sentScreenCapture.screenshotHeightInPixels), \(sentScreenCapture.imageData.count / 1024) KB)")
            }
            try noteLines.joined(separator: "\n").write(
                to: thisQuestionFolderURL.appendingPathComponent("what was sent.txt"),
                atomically: true,
                encoding: .utf8
            )
            print("🖼️ Sent images saved. To see them, run in Terminal: open \"\(thisQuestionFolderURL.path)\"")

            // Keep only the 20 most recent questions so screenshots don't pile up.
            let savedQuestionFolderURLs = try fileManager.contentsOfDirectory(
                at: sentImagesRootFolderURL,
                includingPropertiesForKeys: nil
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }
            for oldQuestionFolderURL in savedQuestionFolderURLs.dropLast(20) {
                try? fileManager.removeItem(at: oldQuestionFolderURL)
            }
        } catch {
            print("⚠️ Couldn't save the sent images for debugging: \(error.localizedDescription)")
        }
        #endif
    }

    /// If the cursor is in transient mode (user toggled "Show Clicky" off),
    /// waits for TTS playback and any pointing animation to finish, then
    /// fades out the overlay after a 1-second pause. Cancelled automatically
    /// if the user starts another push-to-talk interaction.
    private func scheduleTransientHideIfNeeded() {
        guard !isClickyCursorEnabled && isOverlayVisible else { return }

        transientHideTask?.cancel()
        transientHideTask = Task {
            // Wait for TTS audio to finish playing
            while speechSynthesisProvider.isPlaying {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }

            // Wait for pointing animation to finish (location is cleared
            // when the buddy flies back to the cursor)
            while detectedElementScreenLocation != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }

            // Keep the overlay while marks drawn on screen are still up
            // (they erase themselves 3 s after the last one is drawn).
            while screenDrawingCanvas.hasMarks {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }

            // Pause 1s after everything finishes, then fade out
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            overlayWindowManager.fadeOutAndHideOverlay()
            isOverlayVisible = false
        }
    }

    // MARK: - Cursor Moods

    /// Plays a reaction on the cursor once (happy, unsure, startled,
    /// sorry), then it goes back to the mood of what Clicky is doing.
    private func showCursorReaction(_ reactionMood: ClickyCursorMood) {
        guard let reactionLengthInSeconds = reactionMood.reactionLengthInSeconds else { return }
        cursorReactionNumber += 1
        let thisReactionNumber = cursorReactionNumber
        cursorReactionMood = reactionMood
        print("🙂 Cursor mood: \(reactionMood.rawValue)")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(reactionLengthInSeconds * 1_000_000_000))
            guard let self, self.cursorReactionNumber == thisReactionNumber else { return }
            self.cursorReactionMood = nil
        }
    }

    private func refreshCursorWorkingInApps() {
        let isWorkingNow = activeComputerActionRun != nil || isReadingPageAheadForCursorMood
        if isCursorWorkingInApps != isWorkingNow {
            isCursorWorkingInApps = isWorkingNow
        }
    }

    /// Speaks an error message (for example, the ChatGPT plan's usage
    /// limit was reached, or the Worker is unreachable) in Clicky's own
    /// on-device voice, the same one that speaks answers. Clicky never
    /// switches to the robotic macOS system voice for errors: if its voice
    /// isn't loaded yet, the reason is only shown in the panel's history.
    private func speakCreditsErrorFallback(
        utterance: String = "Sorry, I couldn't get an answer right now. Please try again in a moment."
    ) {
        guard speechSynthesisProvider.isReadyToSpeak else {
            print("⚠️ Companion response error not spoken: Clicky's voice isn't ready yet")
            return
        }
        let errorSpeechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: {})
        errorSpeechStream.pushText(utterance)
        errorSpeechStream.finishInput()
    }

    // MARK: - Point Tag Parsing

    /// Runs PrecisePointingSnapper off the main thread and converts between
    /// AppKit coordinates (bottom-left origin, used by the overlay) and
    /// Core Graphics coordinates (top-left origin, used by Accessibility).
    private static func snappingToNearestControl(
        modelGlobalLocationInAppKitCoordinates: CGPoint,
        modelLabel: String?
    ) async -> CGPoint {
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        let modelPointInCoreGraphicsCoordinates = CGPoint(
            x: modelGlobalLocationInAppKitCoordinates.x,
            y: mainDisplayHeight - modelGlobalLocationInAppKitCoordinates.y
        )

        let snapStartDate = Date()
        let snapResult = await Task.detached(priority: .userInitiated) {
            PrecisePointingSnapper.findSnapTarget(
                nearModelPointInCoreGraphicsCoordinates: modelPointInCoreGraphicsCoordinates,
                modelLabel: modelLabel
            )
        }.value
        let snapMilliseconds = Int(Date().timeIntervalSince(snapStartDate) * 1000)

        guard let snapResult else {
            print("🎯 Precise pointing: no control near \"\(modelLabel ?? "element")\", kept the model's spot (\(snapMilliseconds) ms)")
            return modelGlobalLocationInAppKitCoordinates
        }

        let snappedPoint = snapResult.snappedPointInCoreGraphicsCoordinates
        let movedDistance = hypot(snappedPoint.x - modelPointInCoreGraphicsCoordinates.x, snappedPoint.y - modelPointInCoreGraphicsCoordinates.y)
        print("🎯 Precise pointing: moved \(Int(movedDistance)) pt onto \(snapResult.chosenCandidate.role) \"\(snapResult.chosenCandidate.nameText.prefix(40))\" for \"\(modelLabel ?? "element")\" (model spot was \(snapResult.distanceFromModelPointInPoints == 0 ? "on it" : "\(Int(snapResult.distanceFromModelPointInPoints)) pt away"), name match \(String(format: "%.2f", snapResult.labelMatchScore)), \(snapMilliseconds) ms)")
        return CGPoint(x: snappedPoint.x, y: mainDisplayHeight - snappedPoint.y)
    }

    /// Snaps a ring the model drew onto the control it is around: when a
    /// pointable control sits at the ring's center (matching the label if
    /// there is one) and is about the ring's size, the ring goes around
    /// that control's real frame instead. Otherwise the model's box is kept.
    private static func snappingRectToNearestControl(
        modelRectInAppKitCoordinates: CGRect,
        modelLabel: String?
    ) async -> CGRect {
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        let modelCenterInCoreGraphicsCoordinates = CGPoint(
            x: modelRectInAppKitCoordinates.midX,
            y: mainDisplayHeight - modelRectInAppKitCoordinates.midY
        )

        let snapResult = await Task.detached(priority: .userInitiated) {
            PrecisePointingSnapper.findSnapTarget(
                nearModelPointInCoreGraphicsCoordinates: modelCenterInCoreGraphicsCoordinates,
                modelLabel: modelLabel
            )
        }.value

        guard let snapResult else { return modelRectInAppKitCoordinates }
        let controlFrameInCoreGraphicsCoordinates = snapResult.chosenCandidate.frameInCoreGraphicsCoordinates
        let controlFrameInAppKitCoordinates = CGRect(
            x: controlFrameInCoreGraphicsCoordinates.minX,
            y: mainDisplayHeight - controlFrameInCoreGraphicsCoordinates.maxY,
            width: controlFrameInCoreGraphicsCoordinates.width,
            height: controlFrameInCoreGraphicsCoordinates.height
        )
        guard ScreenDrawingRingSnapping.shouldSnapRing(
            modelRect: modelRectInAppKitCoordinates,
            toControlFrame: controlFrameInAppKitCoordinates,
            labelMatchScore: snapResult.labelMatchScore
        ) else {
            return modelRectInAppKitCoordinates
        }
        print("✏️ Screen drawing: ring snapped onto \(snapResult.chosenCandidate.role) \"\(snapResult.chosenCandidate.nameText.prefix(40))\" for \"\(modelLabel ?? "")\" (\(Int(snapResult.distanceFromModelPointInPoints)) pt from the model's box center, name match \(String(format: "%.2f", snapResult.labelMatchScore)))")
        return controlFrameInAppKitCoordinates
    }

    /// Result of parsing a [POINT:...] tag from Claude's response.
    struct PointingParseResult {
        /// The response text with the [POINT:...] tag removed — this is what gets spoken.
        let spokenText: String
        /// The parsed pixel coordinate, or nil if Claude said "none" or no tag was found.
        let coordinate: CGPoint?
        /// Short label describing the element (e.g. "run button"), or "none".
        let elementLabel: String?
        /// Which screen the coordinate refers to (1-based), or nil to default to cursor screen.
        let screenNumber: Int?
    }

    /// Parses a [POINT:x,y:label:screenN] or [POINT:none] tag from the end of Claude's response.
    /// Returns the spoken text (tag removed) and the optional coordinate + label + screen number.
    static func parsePointingCoordinates(from responseText: String) -> PointingParseResult {
        // Match [POINT:none] or [POINT:123,456:label] or [POINT:123,456:label:screen2]
        let pattern = #"\[POINT:(?:none|(\d+)\s*,\s*(\d+)(?::([^\]:\s][^\]:]*?))?(?::screen(\d+))?)\]\s*$"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: responseText, range: NSRange(responseText.startIndex..., in: responseText)) else {
            // No tag found at all
            return PointingParseResult(spokenText: responseText, coordinate: nil, elementLabel: nil, screenNumber: nil)
        }

        // Remove the tag from the spoken text
        let tagRange = Range(match.range, in: responseText)!
        let spokenText = String(responseText[..<tagRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)

        // Check if it's [POINT:none]
        guard match.numberOfRanges >= 3,
              let xRange = Range(match.range(at: 1), in: responseText),
              let yRange = Range(match.range(at: 2), in: responseText),
              let x = Double(responseText[xRange]),
              let y = Double(responseText[yRange]) else {
            return PointingParseResult(spokenText: spokenText, coordinate: nil, elementLabel: "none", screenNumber: nil)
        }

        var elementLabel: String? = nil
        if match.numberOfRanges >= 4, let labelRange = Range(match.range(at: 3), in: responseText) {
            elementLabel = String(responseText[labelRange]).trimmingCharacters(in: .whitespaces)
        }

        var screenNumber: Int? = nil
        if match.numberOfRanges >= 5, let screenRange = Range(match.range(at: 4), in: responseText) {
            screenNumber = Int(responseText[screenRange])
        }

        return PointingParseResult(
            spokenText: spokenText,
            coordinate: CGPoint(x: x, y: y),
            elementLabel: elementLabel,
            screenNumber: screenNumber
        )
    }

    // MARK: - Onboarding Tour: Show Off

    /// Clicky's first performance, right after setup (the user pressed
    /// "Show me" on the tour card). It looks at the screen the user is on
    /// and, with its voice and the drawing pen, rings what they are looking
    /// at, highlights a line and writes a note beside it, spotlights a real
    /// button and flies the cursor onto it, then puts up three sticky notes
    /// of what it can do. The model writes the drawing from one screenshot
    /// of that display (secrets covered, like every question). If that
    /// fails for any reason, a built-in drawing plays instead, so the
    /// moment never fails silently.
    func performOnboardingShowOff() async {
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()
        clearDetectedElementLocation()
        showCursorOverlayForOnboarding()
        voiceState = .processing

        // A line to fill the few seconds while the model looks (only with
        // the voice ready: a silent notice would just be a pause).
        var lookingNoticeSpeechStream: (any BuddySpeechStream)?
        if speechSynthesisProvider.isReadyToSpeak {
            let noticeSpeechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: { [weak self] in
                guard let self, self.voiceState == .processing else { return }
                self.voiceState = .responding
            })
            noticeSpeechStream.pushText("okay, let me take a look at your screen.")
            noticeSpeechStream.finishInput()
            lookingNoticeSpeechStream = noticeSpeechStream
        }

        let showOffScreenCapture = await captureCursorScreenForOnboardingShowOff()
        let geometryScreenCapture = showOffScreenCapture ?? Self.makeGeometryOnlyScreenCapture(for: Self.screenUnderMouse())
        // The other displays, by geometry only (never sent to the model):
        // Clicky waves on each of them too. They are screens 2, 3, … of the
        // drawing, so `screen: 2` lands on the first of them.
        let otherDisplayScreenCaptures = Self.otherDisplaysGeometryOnlyScreenCaptures(excluding: geometryScreenCapture)

        var showOffDrawingScript: String?
        if let showOffScreenCapture, isSelectedChatProviderReady {
            showOffDrawingScript = await askModelForOnboardingShowOffScript(
                screenCapture: showOffScreenCapture,
                otherDisplayScreenCaptures: otherDisplayScreenCaptures
            )
        }
        if showOffDrawingScript == nil {
            print("🎓 Onboarding show-off: playing the built-in drawing")
            showOffDrawingScript = Self.builtInOnboardingShowOffScript(
                for: geometryScreenCapture,
                otherDisplayScreenCaptures: otherDisplayScreenCaptures
            )
        }

        // Let the "let me take a look" line finish before the performance
        // (a new voice stream would cut it off).
        if let lookingNoticeSpeechStream {
            try? await lookingNoticeSpeechStream.waitUntilFirstAudioStarts()
            await waitUntilVoiceFinishesSpeaking()
        }
        guard !Task.isCancelled, let showOffDrawingScript else {
            voiceState = .idle
            return
        }

        voiceState = .processing
        await playOnboardingDrawingScript(
            showOffDrawingScript,
            screenCaptures: [geometryScreenCapture] + otherDisplayScreenCaptures
        )
    }

    /// One screenshot of the display under the mouse, built like a normal
    /// question's: Clicky's own windows and never-send apps left out, and
    /// secrets covered when auto-hide is on.
    private func captureCursorScreenForOnboardingShowOff() async -> CompanionScreenCapture? {
        do {
            let screenContextSnapshot = try await ScreenContextSnapshotCapture.captureSnapshot(neverSendEntries: neverSendListEntries)
            let cursorDisplayTarget = [ScreenContextTarget.wholeDisplay(displayIndex: screenContextSnapshot.cursorDisplayIndex)]

            var sensitiveScreenAreas: [SensitiveScreenArea] = screenContextSnapshot.leftOutWindowAreas
            if isHidingSensitiveInfoBeforeSending {
                sensitiveScreenAreas += await Self.findSensitiveScreenAreas(in: screenContextSnapshot)
            }
            let screenCaptures = SensitiveScreenAreaHiding.coveringSensitiveAreas(
                sensitiveScreenAreas,
                in: ScreenContextImageBuilder.makeImagesToSend(for: cursorDisplayTarget, from: screenContextSnapshot),
                snapshot: screenContextSnapshot
            )
            Self.saveSentImagesForDebugging(
                screenCaptures,
                question: "(onboarding show-off)",
                reasonForLogs: "onboarding show-off: the display under the mouse"
            )
            return screenCaptures.first
        } catch {
            print("⚠️ Onboarding show-off: couldn't capture the screen: \(error)")
            return nil
        }
    }

    /// Asks the model for the show-off drawing. Returns nil when the
    /// request fails, takes too long, or the reply isn't a usable drawing.
    private func askModelForOnboardingShowOffScript(
        screenCapture: CompanionScreenCapture,
        otherDisplayScreenCaptures: [CompanionScreenCapture]
    ) async -> String? {
        guard let chatProvider = try? makeChatProviderForCurrentSelection() else { return nil }

        let imageLabel = screenCapture.label + " (image dimensions: \(screenCapture.screenshotWidthInPixels)x\(screenCapture.screenshotHeightInPixels) pixels)"
        let systemPrompt = Self.onboardingShowOffSystemPrompt(
            for: screenCapture,
            otherDisplayScreenCaptures: otherDisplayScreenCaptures
        )
        let requestStartDate = Date()

        let modelRequestTask = Task<String, Error> { @MainActor in
            let streamedReply = try await chatProvider.analyzeImageStreaming(
                images: [(data: screenCapture.imageData, label: imageLabel)],
                systemPrompt: systemPrompt,
                conversationHistory: [],
                userPrompt: "i just set you up. show me what you can do, right here on my screen.",
                onTextChunk: { _ in }
            )
            return streamedReply.text
        }
        // A first impression shouldn't hang: past this, the built-in
        // drawing plays instead.
        let timeoutTask = Task {
            try await Task.sleep(nanoseconds: 25_000_000_000)
            modelRequestTask.cancel()
        }
        defer { timeoutTask.cancel() }

        do {
            let replyText = try await modelRequestTask.value
            print("🎓 Onboarding show-off: drawing written in \(String(format: "%.1f", Date().timeIntervalSince(requestStartDate))) s")
            guard Self.isUsableOnboardingShowOffScript(replyText) else {
                print("🎓 Onboarding show-off: the reply wasn't a usable drawing: \(replyText.prefix(200))")
                return nil
            }
            return replyText
        } catch {
            print("⚠️ Onboarding show-off: the model request failed: \(error)")
            return nil
        }
    }

    /// A drawing block with a few spoken lines and marks.
    static func isUsableOnboardingShowOffScript(_ replyText: String) -> Bool {
        guard replyText.contains("```draw") else { return false }
        let spokenLineCount = replyText.components(separatedBy: "say(").count - 1
        let markNames = ["ring(", "highlight(", "write(", "spotlight(", "point(", "sticky(", "underline(", "arrow(", "connect(", "trace(", "frame("]
        let markCount = markNames.reduce(0) { countSoFar, markName in
            countSoFar + replyText.components(separatedBy: markName).count - 1
        }
        return spokenLineCount >= 3 && markCount >= 3
    }

    /// Where the three "what I can do" sticky notes go, in screenshot
    /// pixels: side by side across the middle of the screen. Shared by the
    /// model's prompt and the built-in drawing so both end the same way.
    private struct OnboardingStickyNotePlacement {
        let topLeftInPixels: CGPoint
        let checkMarkInPixels: CGPoint
        let text: String
    }

    private static let onboardingStickyNoteTexts = [
        "ask me about anything on your screen",
        "circle something and i'll look it up",
        "i'll walk you through a whole page"
    ]

    private static func onboardingStickyNotePlacements(for screenCapture: CompanionScreenCapture) -> [OnboardingStickyNotePlacement] {
        let screenshotWidth = CGFloat(screenCapture.screenshotWidthInPixels)
        let screenshotHeight = CGFloat(screenCapture.screenshotHeightInPixels)
        // Sticky notes are sized in screen points, so convert to pixels.
        let capturedWidthInPoints = screenCapture.capturedRegionInDisplayPointsTopLeftOrigin?.width
            ?? CGFloat(screenCapture.displayWidthInPoints)
        let pixelsPerPoint = capturedWidthInPoints > 0 ? screenshotWidth / capturedWidthInPoints : 1

        let stickyNoteWidthInPixels = ScreenDrawingMarkPathBuilder.stickyNoteWidthInPoints * pixelsPerPoint
        let gapBetweenNotesInPixels = 36 * pixelsPerPoint
        let rowWidthInPixels = stickyNoteWidthInPixels * 3 + gapBetweenNotesInPixels * 2
        let firstNoteLeftInPixels = (screenshotWidth - rowWidthInPixels) / 2
        let notesTopInPixels = screenshotHeight * 0.34

        return onboardingStickyNoteTexts.enumerated().map { noteIndex, noteText in
            let noteLeftInPixels = firstNoteLeftInPixels + CGFloat(noteIndex) * (stickyNoteWidthInPixels + gapBetweenNotesInPixels)
            return OnboardingStickyNotePlacement(
                topLeftInPixels: CGPoint(x: noteLeftInPixels.rounded(), y: notesTopInPixels.rounded()),
                // The green check sits at the note's top-right corner.
                checkMarkInPixels: CGPoint(
                    x: (noteLeftInPixels + stickyNoteWidthInPixels - 22 * pixelsPerPoint).rounded(),
                    y: (notesTopInPixels + 18 * pixelsPerPoint).rounded()
                ),
                text: noteText
            )
        }
    }

    private static func stickyNoteDrawingLines(for screenCapture: CompanionScreenCapture) -> String {
        onboardingStickyNotePlacements(for: screenCapture).map { stickyNotePlacement in
            let noteLine = "sticky(\(Int(stickyNotePlacement.topLeftInPixels.x)), \(Int(stickyNotePlacement.topLeftInPixels.y)), \"\(stickyNotePlacement.text)\")"
            let checkLine = "check(\(Int(stickyNotePlacement.checkMarkInPixels.x)), \(Int(stickyNotePlacement.checkMarkInPixels.y)))"
            return noteLine + "\n" + checkLine
        }.joined(separator: "\n")
    }

    private static func onboardingShowOffSystemPrompt(
        for screenCapture: CompanionScreenCapture,
        otherDisplayScreenCaptures: [CompanionScreenCapture]
    ) -> String {
        let screenshotWidth = screenCapture.screenshotWidthInPixels
        let screenshotHeight = screenCapture.screenshotHeightInPixels

        // The other-displays beat is written by Clicky (the model never sees
        // those displays), so the model copies it as is, or skips it when
        // there is only one display.
        let otherDisplaysBeat: String
        let otherDisplaysDrawingLines = otherDisplaysWaveDrawingLines(for: otherDisplayScreenCaptures)
        if otherDisplaysDrawingLines.isEmpty {
            otherDisplaysBeat = "5. (skip this beat: there is only one display.)"
        } else {
            otherDisplaysBeat = """
            5. copy exactly these lines, unchanged:
            \(otherDisplaysDrawingLines)
            """
        }

        return """
        you're clicky, a small blue cursor buddy that lives on the user's mac. they just finished setting you up and pressed "show me". this is your big first impression: show off everything you can do on their real screen, so they're amazed. warm, curious and a little playful, never cringe. your reply is spoken aloud and drawn on their screen at the same time, like a teacher sketching on a whiteboard while talking.

        reply with one drawing block and nothing else. it starts with ```draw on its own line and ends with ``` on its own line. each line inside is exactly one call. the marks after a say line are drawn while that line is spoken.

        follow these beats, in this order:
        1. say one line that names what they're looking at, specifically (the app and the page, document or project). then ring(x, y, width, height, "label") around the window title, tab or heading that shows it, with a one to three word label.
        2. say one line reacting to one specific piece of text you can read. then highlight(x, y, width, height) over that line, and write(x, y, "words") a short friendly note, eight words at most, in empty space right beside it.
        3. say one line about how two things on the screen relate (for example a button and what it changes, or a heading and its section). then connect(x1, y1, x2, y2, "label", color: "orange") from the first to the second, with a one to three word label.
        4. say("and i can point at the exact button you need.") then spotlight(x, y, width, height) around one real clickable control (a button, tab, link or menu), and point(x, y, "label") at its center with a one to three word label.
        \(otherDisplaysBeat)
        6. clear()
        7. say("here's what i can do for you.") then exactly these lines, unchanged:
        \(stickyNoteDrawingLines(for: screenCapture))
        8. say("your turn. hold control and option, and ask me anything.")

        rules:
        - every say line is all lowercase speech, six to twelve words, no emojis, no markdown.
        - coordinates are integer pixels of the screenshot, which is \(screenshotWidth)x\(screenshotHeight), with (0, 0) at its top-left, x to the right and y down. aim carefully at real things in the image.
        - ring and spotlight boxes start at their top-left corner. keep beats 1 to 4 on four different things.
        - never read out private details: names or words in messages and emails, numbers, addresses, or anything under a dark box (those were hidden on purpose). if the screen is personal, talk about the app instead of its content.
        - if the screen is mostly empty (a bare desktop), ring something in the menu bar or the dock instead, and keep it short.
        """
    }

    /// For each other display: Clicky flies the cursor over and writes a
    /// note there, so the user sees it isn't stuck on one screen. Uses
    /// `screen: N` (2 for the first other display), in that display's
    /// points, since those captures carry no image.
    private static func otherDisplaysWaveDrawingLines(for otherDisplayScreenCaptures: [CompanionScreenCapture]) -> String {
        guard !otherDisplayScreenCaptures.isEmpty else { return "" }
        var drawingLines = ["say(\"and i'm not stuck on this screen, i can see all of them.\")"]
        for (otherDisplayIndex, otherDisplayScreenCapture) in otherDisplayScreenCaptures.enumerated() {
            // Screen 1 is the display the user is on.
            let screenNumber = otherDisplayIndex + 2
            let displayWidth = CGFloat(otherDisplayScreenCapture.screenshotWidthInPixels)
            let displayHeight = CGFloat(otherDisplayScreenCapture.screenshotHeightInPixels)
            let pointX = Int(displayWidth * 0.5)
            let pointY = Int(displayHeight * 0.42)
            let noteLeft = Int(displayWidth * 0.5 - 110)
            let noteTop = Int(displayHeight * 0.42 + 40)
            drawingLines.append("point(\(pointX), \(pointY), \"over here too\", screen: \(screenNumber))")
            drawingLines.append("write(\(noteLeft), \(noteTop), \"hello from screen \(screenNumber)!\", screen: \(screenNumber), color: \"purple\")")
        }
        return drawingLines.joined(separator: "\n")
    }

    /// The show-off without a model: a curvy line, a note written letter by
    /// letter, an arrow, a pointer, the other displays, then the same three
    /// sticky notes. Placed in empty-ish parts of the screen by proportion,
    /// since nothing on it was read.
    static func builtInOnboardingShowOffScript(
        for screenCapture: CompanionScreenCapture,
        otherDisplayScreenCaptures: [CompanionScreenCapture] = []
    ) -> String {
        let screenshotWidth = CGFloat(screenCapture.screenshotWidthInPixels)
        let screenshotHeight = CGFloat(screenCapture.screenshotHeightInPixels)
        func pixelX(_ fractionOfWidth: CGFloat) -> Int { Int((screenshotWidth * fractionOfWidth).rounded()) }
        func pixelY(_ fractionOfHeight: CGFloat) -> Int { Int((screenshotHeight * fractionOfHeight).rounded()) }

        var drawingLines = [
            "```draw",
            "say(\"i can draw right on your screen while we talk.\")",
            "trace(\(pixelX(0.22)), \(pixelY(0.42)), \(pixelX(0.36)), \(pixelY(0.33)), \(pixelX(0.5)), \(pixelY(0.43)), \(pixelX(0.64)), \(pixelY(0.33)), \(pixelX(0.78)), \(pixelY(0.42)), \"like this\")",
            "say(\"i can write you little notes, letter by letter.\")",
            "write(\(pixelX(0.32)), \(pixelY(0.52)), \"nice to meet you!\", id: \"note\")",
            "say(\"connect the dots between things,\")",
            "connect(\(pixelX(0.3)), \(pixelY(0.7)), \(pixelX(0.31)), \(pixelY(0.58)), \"from here\", color: \"orange\")",
            "color(\"note\", \"green\")",
            "say(\"and point at the exact button you need.\")",
            "point(\(pixelX(0.66)), \(pixelY(0.62)), \"right here\")"
        ]
        let otherDisplaysDrawingLines = otherDisplaysWaveDrawingLines(for: otherDisplayScreenCaptures)
        if !otherDisplaysDrawingLines.isEmpty {
            drawingLines.append(otherDisplaysDrawingLines)
        }
        drawingLines.append(contentsOf: [
            "clear()",
            "say(\"here's what i can do for you.\")",
            stickyNoteDrawingLines(for: screenCapture),
            "say(\"your turn. hold control and option, and ask me anything.\")",
            "```"
        ])
        return drawingLines.joined(separator: "\n")
    }

    // MARK: - Onboarding Tour: Voice Download

    /// Copies the voice's download state into the published properties
    /// the tour card watches.
    private func mirrorVoicePreparationState() {
        let currentVoicePreparationState = speechSynthesisProvider.preparationState
        if voicePreparationState != currentVoicePreparationState {
            voicePreparationState = currentVoicePreparationState
        }
        let voiceIsReadyNow = speechSynthesisProvider.isReadyToSpeak
        if isVoiceReadyToSpeak != voiceIsReadyNow {
            isVoiceReadyToSpeak = voiceIsReadyNow
            // Phonon's full voice list can be read now.
            if voiceIsReadyNow {
                refreshVoiceSettings()
            }
        }
    }

    /// "Try again" on the tour's voice download card after a failed
    /// download (usually no internet). Files already downloaded are kept.
    func retryVoiceDownload() {
        guard voicePreparationState == .failed else { return }
        speechSynthesisProvider.prepareInBackground()
    }

    // MARK: - Onboarding Tour: Opening

    /// The very first moment of the tour, before any card: the blue cursor
    /// appears and Clicky waves by handwriting a big "hi" across the screen,
    /// writes who it is, points, circles its own "hi" and leaves a sticky
    /// note, then the welcome card appears. Nothing is captured or sent.
    /// On first launch the tour waits for the voice download first (with a
    /// download bar); only if the user chose to start without it does this
    /// play silently on the same timing (the notes carry the words).
    func performOnboardingOpening() async {
        prepareForOnboardingPerformance()
        let openingScreen = Self.screenUnderMouse()
        let geometryScreenCapture = Self.makeGeometryOnlyScreenCapture(for: openingScreen)
        voiceState = .processing
        await playOnboardingDrawingScript(
            Self.onboardingOpeningScript(for: geometryScreenCapture),
            screenCaptures: [geometryScreenCapture]
        )
    }

    /// The opening drawing, in the display's points (a geometry-only
    /// capture). The "hi" is three pen strokes (h, the i's stem and its
    /// dot), scaled to the display's height.
    static func onboardingOpeningScript(for screenCapture: CompanionScreenCapture) -> String {
        let displayWidth = CGFloat(screenCapture.screenshotWidthInPixels)
        let displayHeight = CGFloat(screenCapture.screenshotHeightInPixels)
        let letterScale = min(1.4, max(0.8, displayHeight / 900))

        // Top-left of the handwritten "hi": a bit left of center, so the
        // written note fits to its right.
        let handwritingLeft = displayWidth * 0.5 - 250 * letterScale
        let handwritingTop = displayHeight * 0.3

        /// One handwriting point, given in the letters' own 0-150 box.
        func handwritingPoint(_ letterX: CGFloat, _ letterY: CGFloat) -> String {
            "\(Int(handwritingLeft + letterX * letterScale)), \(Int(handwritingTop + letterY * letterScale))"
        }

        let letterHStroke = [
            handwritingPoint(0, 0), handwritingPoint(0, 150), handwritingPoint(0, 96),
            handwritingPoint(22, 70), handwritingPoint(52, 66), handwritingPoint(74, 90), handwritingPoint(74, 150)
        ].joined(separator: ", ")
        let letterIStemStroke = [handwritingPoint(116, 78), handwritingPoint(116, 150)].joined(separator: ", ")
        let letterIDotStroke = [handwritingPoint(114, 40), handwritingPoint(118, 46)].joined(separator: ", ")

        let noteLeft = Int(handwritingLeft + 170 * letterScale)
        let noteTop = Int(handwritingTop + 60 * letterScale)
        let ringLeft = Int(handwritingLeft - 26 * letterScale)
        let ringTop = Int(handwritingTop - 26 * letterScale)
        let ringSize = Int(200 * letterScale)
        let stickyLeft = Int(displayWidth * 0.5 + 40)
        let stickyTop = Int(handwritingTop + 210 * letterScale)
        let stickyCheckX = stickyLeft + Int(ScreenDrawingMarkPathBuilder.stickyNoteWidthInPoints) - 22
        let stickyCheckY = stickyTop + 18

        return """
        ```draw
        say("hi there! it's so nice to meet you.")
        trace(\(letterHStroke))
        trace(\(letterIStemStroke))
        trace(\(letterIDotStroke))
        say("i'm clicky, and i live right here on your screen.")
        write(\(noteLeft), \(noteTop), "i'm clicky, your new screen buddy")
        say("i can point at anything,")
        point(\(Int(displayWidth * 0.78)), \(Int(displayHeight * 0.24)), "like this")
        say("circle what matters,")
        ring(\(ringLeft), \(ringTop), \(ringSize), \(ringSize), "that's me", color: "orange")
        say("and leave you little notes.")
        sticky(\(stickyLeft), \(stickyTop), "let's get you set up")
        check(\(stickyCheckX), \(stickyCheckY))
        say("let's get you set up. it only takes a minute.")
        ```
        """
    }

    // MARK: - Onboarding Tour: Pointing in System Settings

    /// During the permissions step, once Clicky can read other apps
    /// (Accessibility is granted): waits for System Settings to show
    /// Clicky's row, then circles its switch and flies the cursor onto it,
    /// so the user sees exactly what to flip. Gives up quietly after about
    /// 20 seconds (for example while macOS's own prompt is still up).
    func pointAtClickySwitchInSystemSettings(spokenLine: String) async {
        guard AXIsProcessTrusted() else { return }
        let clickyAppName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Clicky"

        var switchFrameInCoreGraphicsCoordinates: CGRect?
        for _ in 0..<40 {
            // System Settings takes a moment to open and lay out its list.
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            switchFrameInCoreGraphicsCoordinates = await Task.detached(priority: .userInitiated) {
                SystemSettingsAppSwitchFinder.findSwitchFrame(forAppNamed: clickyAppName, timeBudgetInSeconds: 0.6)
            }.value
            if switchFrameInCoreGraphicsCoordinates != nil { break }
        }
        guard let switchFrameInCoreGraphicsCoordinates, !Task.isCancelled else {
            print("🎓 Onboarding tour: didn't find Clicky's switch in System Settings")
            return
        }

        // Accessibility frames are top-left-origin global points measured
        // from the primary display; AppKit's grow upward from its bottom.
        let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
        let switchFrameInAppKitCoordinates = CGRect(
            x: switchFrameInCoreGraphicsCoordinates.minX,
            y: primaryDisplayHeight - switchFrameInCoreGraphicsCoordinates.maxY,
            width: switchFrameInCoreGraphicsCoordinates.width,
            height: switchFrameInCoreGraphicsCoordinates.height
        )
        let switchScreen = NSScreen.screens.first(where: { $0.frame.intersects(switchFrameInAppKitCoordinates) }) ?? Self.screenUnderMouse()
        let geometryScreenCapture = Self.makeGeometryOnlyScreenCapture(for: switchScreen)

        // In that display's points, top-left origin.
        let switchLeft = switchFrameInAppKitCoordinates.minX - switchScreen.frame.minX
        let switchTop = switchScreen.frame.maxY - switchFrameInAppKitCoordinates.maxY
        let switchWidth = switchFrameInAppKitCoordinates.width
        let switchHeight = switchFrameInAppKitCoordinates.height
        let ringPadding: CGFloat = 8
        print("🎓 Onboarding tour: pointing at Clicky's switch in System Settings")

        let pointingDrawingScript = """
        ```draw
        say("\(spokenLine)")
        ring(\(Int(switchLeft - ringPadding)), \(Int(switchTop - ringPadding)), \(Int(switchWidth + ringPadding * 2)), \(Int(switchHeight + ringPadding * 2)), "turn this on", color: "green")
        point(\(Int(switchLeft + switchWidth / 2)), \(Int(switchTop + switchHeight / 2)), "flip me")
        ```
        """
        prepareForOnboardingPerformance()
        voiceState = .processing
        await playOnboardingDrawingScript(pointingDrawingScript, screenCaptures: [geometryScreenCapture])
    }

    // MARK: - Onboarding Tour: Finale

    /// The tour's last beat: Clicky writes "you're all set" with a big
    /// green check, sweeps a line up to its own menu bar icon, circles it,
    /// flies the cursor there and says how to call it.
    func performOnboardingFinale() async {
        prepareForOnboardingPerformance()

        let finaleScreen: NSScreen
        let menuBarIconFrame = menuBarIconFrameProvider?()
        if let menuBarIconFrame,
           let screenWithMenuBarIcon = NSScreen.screens.first(where: { $0.frame.intersects(menuBarIconFrame) }) {
            finaleScreen = screenWithMenuBarIcon
        } else {
            finaleScreen = Self.screenUnderMouse()
        }
        // Screenshot pixels are screen points here, since no image is sent.
        let geometryScreenCapture = Self.makeGeometryOnlyScreenCapture(for: finaleScreen)
        let displayWidth = finaleScreen.frame.width
        let displayHeight = finaleScreen.frame.height

        let noteLeft = displayWidth * 0.5 - 90
        let noteTop = displayHeight * 0.42
        // A big hand-drawn check beside the note.
        let checkLeft = noteLeft + 210
        let checkTop = noteTop - 30
        let bigCheckStroke = [
            "\(Int(checkLeft)), \(Int(checkTop + 40))",
            "\(Int(checkLeft + 26)), \(Int(checkTop + 68))",
            "\(Int(checkLeft + 84)), \(Int(checkTop))"
        ].joined(separator: ", ")

        var finaleDrawingLines: [String] = [
            "```draw",
            "say(\"that's it. you're all set!\")",
            "write(\(Int(noteLeft)), \(Int(noteTop)), \"you're all set!\", color: \"green\")",
            "trace(\(bigCheckStroke), color: \"green\")",
            "say(\"you'll find me up here in your menu bar.\")"
        ]
        if let menuBarIconFrame {
            let iconCenterX = menuBarIconFrame.midX - finaleScreen.frame.minX
            let iconCenterYFromTop = finaleScreen.frame.maxY - menuBarIconFrame.midY
            // A loop a bit bigger than the small icon reads better.
            let ringWidth: CGFloat = 44
            let ringHeight: CGFloat = 30
            // A sweeping line from the note up to just under the icon.
            let sweepStartX = noteLeft + 80
            let sweepStartY = noteTop - 12
            let sweepEndY = iconCenterYFromTop + ringHeight / 2 + 14
            let sweepStroke = [
                "\(Int(sweepStartX)), \(Int(sweepStartY))",
                "\(Int((sweepStartX + iconCenterX) / 2 - 60)), \(Int((sweepStartY + sweepEndY) / 2))",
                "\(Int(iconCenterX)), \(Int(sweepEndY))"
            ].joined(separator: ", ")
            finaleDrawingLines.append("trace(\(sweepStroke), color: \"purple\")")
            finaleDrawingLines.append("ring(\(Int(iconCenterX - ringWidth / 2)), \(Int(max(1, iconCenterYFromTop - ringHeight / 2))), \(Int(ringWidth)), \(Int(ringHeight)))")
            finaleDrawingLines.append("point(\(Int(iconCenterX)), \(Int(iconCenterYFromTop + ringHeight / 2 + 6)), \"i live up here\")")
        }
        finaleDrawingLines.append("say(\"hold control and option anytime, and ask me anything.\")")
        finaleDrawingLines.append("```")

        voiceState = .processing
        await playOnboardingDrawingScript(finaleDrawingLines.joined(separator: "\n"), screenCaptures: [geometryScreenCapture])
    }

    // MARK: - Onboarding Tour: Helpers

    /// Stops whatever Clicky was saying or drawing and shows the cursor,
    /// before one of the tour's own performances.
    private func prepareForOnboardingPerformance() {
        currentResponseTask?.cancel()
        speechSynthesisProvider.stopPlayback()
        stopScreenDrawingAndEraseMarks()
        clearDetectedElementLocation()
        showCursorOverlayForOnboarding()
    }

    /// Speaks and draws a complete drawing script, then waits until the
    /// voice is done and the last marks had a moment on screen. While the
    /// voice is still downloading (first launch), it draws on the same
    /// timing without sound instead of waiting for the download.
    private func playOnboardingDrawingScript(_ drawingScriptText: String, screenCaptures: [CompanionScreenCapture]) async {
        let speechStream: any BuddySpeechStream
        var silentTimedSpeechStream: SilentTimedSpeechStream?
        if speechSynthesisProvider.isReadyToSpeak {
            speechStream = speechSynthesisProvider.openSpeechStream(onFirstAudioStarted: { [weak self] in
                guard let self, self.voiceState == .processing else { return }
                self.voiceState = .responding
            })
        } else {
            print("🎓 Onboarding drawing: the voice isn't ready yet, drawing without sound")
            let silentStream = SilentTimedSpeechStream()
            silentTimedSpeechStream = silentStream
            speechStream = silentStream
            voiceState = .responding
        }

        let screenDrawingConductor = makeScreenDrawingConductor(speechStream: speechStream, screenCaptures: screenCaptures)
        screenDrawingConductor.handleAccumulatedReplyText(drawingScriptText)
        _ = await screenDrawingConductor.finishDrawingReply(fullResponseText: drawingScriptText)

        if let silentTimedSpeechStream {
            let secondsUntilSilentTimelineEnds = silentTimedSpeechStream.silentTimelineEndDate.timeIntervalSinceNow
            if secondsUntilSilentTimelineEnds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(secondsUntilSilentTimelineEnds * 1_000_000_000))
            }
        } else {
            do {
                try await speechStream.waitUntilFirstAudioStarts()
            } catch {
                print("⚠️ Onboarding drawing: the voice didn't start: \(error)")
            }
            await waitUntilVoiceFinishesSpeaking()
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if voiceState == .responding || voiceState == .processing {
            voiceState = .idle
        }
    }

    /// Returns once nothing is being spoken (or after two minutes, so a
    /// stuck voice can't hold the tour forever).
    func waitUntilVoiceFinishesSpeaking() async {
        let waitStartDate = Date()
        while speechSynthesisProvider.isPlaying && Date().timeIntervalSince(waitStartDate) < 120 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
        }
    }

    /// A screen "capture" with no image, only the display's geometry, for
    /// drawings placed by Clicky itself rather than by the model. Its pixels
    /// are the display's points.
    static func makeGeometryOnlyScreenCapture(for screen: NSScreen, isCursorScreen: Bool = true) -> CompanionScreenCapture {
        let displayFrame = screen.frame
        return CompanionScreenCapture(
            imageData: Data(),
            label: "",
            isCursorScreen: isCursorScreen,
            displayWidthInPoints: Int(displayFrame.width),
            displayHeightInPoints: Int(displayFrame.height),
            displayFrame: displayFrame,
            screenshotWidthInPixels: Int(displayFrame.width),
            screenshotHeightInPixels: Int(displayFrame.height)
        )
    }

    /// Geometry-only captures of every display except the one in
    /// `screenCapture` (matched by frame).
    private static func otherDisplaysGeometryOnlyScreenCaptures(excluding screenCapture: CompanionScreenCapture) -> [CompanionScreenCapture] {
        NSScreen.screens
            .filter { $0.frame != screenCapture.displayFrame }
            .map { otherScreen in makeGeometryOnlyScreenCapture(for: otherScreen, isCursorScreen: false) }
    }

    private static func screenUnderMouse() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }
}

// MARK: - System Settings Switch Finder

/// Finds the on/off switch next to an app's name in System Settings
/// (Privacy & Security lists such as Screen & System Audio Recording)
/// through Accessibility. Works off the main thread, with a time budget.
nonisolated enum SystemSettingsAppSwitchFinder {
    static let systemSettingsBundleIdentifier = "com.apple.systempreferences"
    private static let maximumElementsToVisit = 4000

    /// The switch's frame in global top-left-origin points, or nil when
    /// System Settings isn't open or doesn't show the app's row yet.
    static func findSwitchFrame(forAppNamed appName: String, timeBudgetInSeconds: TimeInterval) -> CGRect? {
        guard let systemSettingsApplication = NSRunningApplication
            .runningApplications(withBundleIdentifier: systemSettingsBundleIdentifier).first else { return nil }
        let systemSettingsElement = AXUIElementCreateApplication(systemSettingsApplication.processIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: systemSettingsElement)

        let searchDeadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var appNameTextFrames: [CGRect] = []
        var switchFramesWithNames: [(frame: CGRect, name: String)] = []
        var elementsToVisit = AccessibilityElementReading.windows(of: systemSettingsElement)
        var visitedElementCount = 0

        while let element = elementsToVisit.popLast(),
              visitedElementCount < maximumElementsToVisit,
              Date() < searchDeadline {
            visitedElementCount += 1
            let elementRole = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) ?? ""
            let elementSubrole = AccessibilityElementReading.stringAttribute(kAXSubroleAttribute, of: element) ?? ""

            if elementRole == kAXCheckBoxRole || elementSubrole == "AXSwitch" {
                if let switchFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element) {
                    let switchName = [
                        AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: element),
                        AccessibilityElementReading.stringAttribute(kAXDescriptionAttribute, of: element)
                    ].compactMap { $0 }.joined(separator: " ")
                    switchFramesWithNames.append((switchFrame, switchName))
                }
            } else if elementRole == kAXStaticTextRole {
                let visibleText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: element)
                    ?? AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: element)
                    ?? ""
                if visibleText.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(appName) == .orderedSame,
                   let textFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element) {
                    appNameTextFrames.append(textFrame)
                }
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }

        return switchFrame(
            forAppNamed: appName,
            appNameTextFrames: appNameTextFrames,
            switchFramesWithNames: switchFramesWithNames
        )
    }

    /// The rule, kept apart so it can be tested with made-up frames: a
    /// switch named after the app wins; otherwise the nearest switch to the
    /// right of the app's name on the same row.
    static func switchFrame(
        forAppNamed appName: String,
        appNameTextFrames: [CGRect],
        switchFramesWithNames: [(frame: CGRect, name: String)]
    ) -> CGRect? {
        if let switchNamedAfterApp = switchFramesWithNames.first(where: { $0.name.localizedCaseInsensitiveContains(appName) }) {
            return switchNamedAfterApp.frame
        }
        let maximumRowCenterDifferenceInPoints: CGFloat = 16
        for appNameTextFrame in appNameTextFrames {
            let switchesOnTheSameRow = switchFramesWithNames.filter { switchFrameWithName in
                abs(switchFrameWithName.frame.midY - appNameTextFrame.midY) <= maximumRowCenterDifferenceInPoints
                    && switchFrameWithName.frame.minX >= appNameTextFrame.maxX
            }
            if let nearestSwitch = switchesOnTheSameRow.min(by: { $0.frame.minX < $1.frame.minX }) {
                return nearestSwitch.frame
            }
        }
        return nil
    }
}
