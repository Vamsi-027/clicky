//
//  OnDeviceVoiceEngines.swift
//  leanring-buddy
//
//  The two on-device voices behind OnDeviceSpeechSynthesisProvider, both run
//  by the FluidAudio Swift package with Core ML:
//  - PhononVoiceEngine: Gradium's Phonon 31M (Apache 2.0), the main voice.
//    About 171 MB, macOS 15+, roughly 20x faster than real time on the
//    Neural Engine. Gradium's English normalizer reads numbers, prices,
//    emails and URLs properly.
//  - ParadeeVoiceEngine: Paradee 8M (Apache 2.0), Kokoro-82M distilled to
//    8M parameters, Kokoro's af_heart voice by default. About 15 MB, runs on the
//    CPU on macOS 14+ at over 100x real time. The backup voice.
//
//  Each engine takes one sentence and returns its audio as 24 kHz mono
//  Float32 samples. Each remembers its chosen voice (settings panel, Voice
//  section) in UserDefaults. `OnDeviceVoiceEngineSlot` loads an engine once and tracks
//  how far its download has got, for the onboarding tour's download bar.
//

import FluidAudio
import Foundation

/// The sample format every on-device voice engine returns.
enum OnDeviceVoiceEngineOutput {
    static let sampleRate = 24_000
}

@MainActor
protocol OnDeviceVoiceEngine: AnyObject {
    /// Shown in logs, e.g. "Phonon".
    var displayName: String { get }

    /// Downloads the model on first launch (reporting progress when the
    /// engine can), then loads it. Called once; a failed load is retried by
    /// calling it again, and files already downloaded are kept.
    func loadModel(downloadProgressHandler: @escaping ProgressHandler) async throws

    /// Synthesizes one sentence into 24 kHz mono Float32 samples.
    func synthesizeSamples(forText text: String) async throws -> [Float]

    /// The voice the next sentence is spoken in, e.g. "en_us_Zoey". Saved
    /// in UserDefaults when changed.
    var selectedVoiceIdentifier: String { get set }

    /// The English voices this engine can speak in, for the settings menu.
    func availableVoiceOptions() async -> [SpokenVoiceOption]
}

// MARK: - Phonon (main voice)

@available(macOS 15.0, *)
@MainActor
final class PhononVoiceEngine: OnDeviceVoiceEngine {
    let displayName = "Phonon"

    private static let selectedVoiceUserDefaultsKey = "phononVoiceIdentifier"

    /// Chosen in settings; Zoey (PhononVoiceCatalog.defaultVoiceIdentifier)
    /// until then.
    var selectedVoiceIdentifier: String =
        UserDefaults.standard.string(forKey: PhononVoiceEngine.selectedVoiceUserDefaultsKey)
        ?? PhononVoiceCatalog.defaultVoiceIdentifier {
        didSet {
            UserDefaults.standard.set(selectedVoiceIdentifier, forKey: Self.selectedVoiceUserDefaultsKey)
        }
    }

    private let phononManager = PocketTtsSmallManager(
        model: .phonon31m,
        defaultVoice: PhononVoiceCatalog.defaultVoiceIdentifier
    )

    /// Every voice in the loaded model pack (English, characters and other
    /// languages). Empty until the model has loaded.
    private var voiceIdentifiersInLoadedModel: [String] = []

    func loadModel(downloadProgressHandler: @escaping ProgressHandler) async throws {
        try await phononManager.initialize(progressHandler: downloadProgressHandler)
        voiceIdentifiersInLoadedModel = (try? await phononManager.availableVoices()) ?? []

        // A saved voice a newer model no longer has would fail every
        // sentence and switch Phonon off, so go back to the default.
        if !voiceIdentifiersInLoadedModel.isEmpty,
           !voiceIdentifiersInLoadedModel.contains(selectedVoiceIdentifier) {
            print("⚠️ TTS: Phonon has no voice \(selectedVoiceIdentifier); using \(PhononVoiceCatalog.defaultVoiceIdentifier)")
            selectedVoiceIdentifier = PhononVoiceCatalog.defaultVoiceIdentifier
        }
    }

    func synthesizeSamples(forText text: String) async throws -> [Float] {
        try await phononManager.synthesizeSamples(text: text, voice: selectedVoiceIdentifier)
    }

    func availableVoiceOptions() async -> [SpokenVoiceOption] {
        let voiceIdentifiersToList = voiceIdentifiersInLoadedModel.isEmpty
            ? PhononVoiceCatalog.voiceIdentifiersListedBeforeTheModelLoads
            : voiceIdentifiersInLoadedModel
        return PhononVoiceCatalog.englishVoiceOptions(fromVoiceIdentifiers: voiceIdentifiersToList + [selectedVoiceIdentifier])
    }
}

/// Phonon's English voices are named "en_us_<Name>" (American) and
/// "en_gb_<Name>" (British). Its pack also has character voices and French,
/// German, Spanish and Portuguese voices, which aren't offered: the model
/// only speaks English, and character voices don't suit a tutor.
enum PhononVoiceCatalog {
    /// American, female, the closest to the af_heart voice Clicky had before.
    /// Ships as a ready-made voice snapshot, so the first reply doesn't have
    /// to prepare the voice.
    static let defaultVoiceIdentifier = "en_us_Zoey"

    /// Listed while Phonon is still downloading, before its own list can be
    /// read. All are in FluidAudio's Phonon demo, so they exist.
    static let voiceIdentifiersListedBeforeTheModelLoads = [
        "en_us_Zoey", "en_us_Easton", "en_us_Juniper", "en_us_Miles", "en_gb_Maeve", "en_gb_Hugh",
    ]

    private static let accentNameForVoiceIdentifierPrefix: [(voiceIdentifierPrefix: String, accentName: String)] = [
        ("en_us_", "American"),
        ("en_gb_", "British"),
    ]

    /// The pack's voice files carry no gender, so it comes from Gradium's
    /// own voice list (huggingface.co/gradium/phonon-voices, December 2026):
    /// 13 female and 12 male English voices. A voice missing here is listed
    /// under "Other".
    private static let femaleVoiceNames: Set<String> = [
        "Zoey", "Juniper", "Everly", "Harper", "Hadley", "Delia",
        "Maeve", "Freya", "Pippa", "Elodie-Rose", "Imogen", "Lottie", "Bryony",
    ]
    private static let maleVoiceNames: Set<String> = [
        "Easton", "Micah", "Trevor", "Russell", "Preston", "Miles",
        "Alfie", "Hugh", "Edwin", "Spencer", "Toby", "Teddy",
    ]

    private static func genderName(forVoiceName voiceName: String) -> String {
        if femaleVoiceNames.contains(voiceName) { return "Female" }
        if maleVoiceNames.contains(voiceName) { return "Male" }
        return "Other"
    }

    /// nil for anything that isn't an English catalog voice.
    static func englishVoiceOption(forVoiceIdentifier voiceIdentifier: String) -> SpokenVoiceOption? {
        for (voiceIdentifierPrefix, accentName) in accentNameForVoiceIdentifierPrefix
        where voiceIdentifier.hasPrefix(voiceIdentifierPrefix) {
            let voiceName = voiceIdentifier
                .dropFirst(voiceIdentifierPrefix.count)
                .replacingOccurrences(of: "_", with: " ")
            guard !voiceName.isEmpty else { return nil }
            return SpokenVoiceOption(
                voiceIdentifier: voiceIdentifier,
                displayName: voiceName,
                genderName: genderName(forVoiceName: voiceName),
                accentName: accentName
            )
        }
        return nil
    }

    /// English voices only, without duplicates, in menu order (American,
    /// then British; female, then male; then by name).
    static func englishVoiceOptions(fromVoiceIdentifiers voiceIdentifiers: [String]) -> [SpokenVoiceOption] {
        let englishVoiceOptions = Set(voiceIdentifiers).compactMap { englishVoiceOption(forVoiceIdentifier: $0) }
        return SpokenVoiceOption.sortedForMenu(englishVoiceOptions)
    }
}

// MARK: - Paradee (backup voice)

@MainActor
final class ParadeeVoiceEngine: OnDeviceVoiceEngine {
    let displayName = "Paradee"

    private static let selectedVoiceUserDefaultsKey = "paradeeVoiceIdentifier"

    /// Paradee's four English voices. Heart, Kokoro's warm American female
    /// voice, is the one Clicky had before Phonon. The British voices fetch
    /// a small British word list the first time they speak.
    static let englishVoiceOptions: [SpokenVoiceOption] = SpokenVoiceOption.sortedForMenu([
        SpokenVoiceOption(voiceIdentifier: ParadeeVoice.afHeart.rawValue, displayName: "Heart", genderName: "Female", accentName: "American"),
        SpokenVoiceOption(voiceIdentifier: ParadeeVoice.amPuck.rawValue, displayName: "Puck", genderName: "Male", accentName: "American"),
        SpokenVoiceOption(voiceIdentifier: ParadeeVoice.bfIsabella.rawValue, displayName: "Isabella", genderName: "Female", accentName: "British"),
        SpokenVoiceOption(voiceIdentifier: ParadeeVoice.bmFable.rawValue, displayName: "Fable", genderName: "Male", accentName: "British"),
    ])

    private static let defaultVoice: ParadeeVoice = .afHeart

    /// Chosen in settings; Heart until then. Anything that isn't one of the
    /// English voices above (Paradee also has Hindi, French and Spanish
    /// voices, which would read English wrongly) falls back to Heart.
    var selectedVoiceIdentifier: String = ParadeeVoiceEngine.savedEnglishVoice().rawValue {
        didSet {
            UserDefaults.standard.set(selectedVoiceIdentifier, forKey: Self.selectedVoiceUserDefaultsKey)
        }
    }

    private var selectedVoice: ParadeeVoice {
        Self.englishVoice(forVoiceIdentifier: selectedVoiceIdentifier) ?? Self.defaultVoice
    }

    private static func savedEnglishVoice() -> ParadeeVoice {
        let savedVoiceIdentifier = UserDefaults.standard.string(forKey: selectedVoiceUserDefaultsKey) ?? ""
        return englishVoice(forVoiceIdentifier: savedVoiceIdentifier) ?? defaultVoice
    }

    private static func englishVoice(forVoiceIdentifier voiceIdentifier: String) -> ParadeeVoice? {
        guard englishVoiceOptions.contains(where: { $0.voiceIdentifier == voiceIdentifier }) else { return nil }
        return ParadeeVoice(rawValue: voiceIdentifier)
    }

    /// Paradee 1.3 in int8 on the CPU (FluidAudio's defaults; its LSTMs
    /// don't run on the GPU).
    private let paradeeManager = ParadeeManager()

    func loadModel(downloadProgressHandler: @escaping ProgressHandler) async throws {
        // ParadeeManager.initialize takes no progress callback. The download
        // is small, so the tour shows "Setting it up" instead of a bar. Every
        // English voice shares the same model, so switching voices later
        // needs no new load.
        try await paradeeManager.initialize(voices: [selectedVoice])
    }

    func synthesizeSamples(forText text: String) async throws -> [Float] {
        try await paradeeManager.synthesize(text: text, voice: selectedVoice)
    }

    func availableVoiceOptions() async -> [SpokenVoiceOption] {
        Self.englishVoiceOptions
    }
}

// MARK: - Loading

/// Which voice a reply is spoken in. Shared by every sentence of the reply,
/// so a switch to the backup voice after a failed sentence sticks for the
/// rest of that reply.
@MainActor
final class ReplyVoiceChoice {
    var voiceEngineSlot: OnDeviceVoiceEngineSlot

    init(voiceEngineSlot: OnDeviceVoiceEngineSlot) {
        self.voiceEngineSlot = voiceEngineSlot
    }
}

/// Loads one voice engine once and tracks its download, so a reply that
/// arrives while the model is still downloading waits for that same
/// download instead of starting a second one.
@MainActor
final class OnDeviceVoiceEngineSlot {
    let voiceEngine: any OnDeviceVoiceEngine

    /// Shared loading task. Cleared on failure so the next call retries.
    private var modelLoadingTask: Task<Void, Error>?

    private(set) var loadState: BuddySpeechPreparationState = .notStarted {
        didSet {
            guard loadState != oldValue else { return }
            onLoadStateChanged?()
        }
    }

    /// Called on the main actor whenever `loadState` changes.
    var onLoadStateChanged: (() -> Void)?

    init(voiceEngine: any OnDeviceVoiceEngine) {
        self.voiceEngine = voiceEngine
    }

    func ensureModelIsLoaded() async throws {
        if let existingModelLoadingTask = modelLoadingTask {
            try await existingModelLoadingTask.value
            return
        }

        // Until a download reports progress this is "setting up": on later
        // launches nothing downloads and the load takes about a second.
        loadState = .settingUp
        // FluidAudio calls this from its download threads; each report hops
        // to the main actor to move the bar.
        let downloadProgressHandler: ProgressHandler = { downloadProgress in
            Task { @MainActor [weak self] in
                self?.recordDownloadProgress(downloadProgress)
            }
        }

        let voiceEngine = self.voiceEngine
        let newModelLoadingTask = Task<Void, Error> {
            let loadStartDate = Date()
            try await voiceEngine.loadModel(downloadProgressHandler: downloadProgressHandler)
            let loadDurationSeconds = Date().timeIntervalSince(loadStartDate)
            print("🔊 TTS: \(voiceEngine.displayName) ready in \(String(format: "%.1f", loadDurationSeconds))s")
        }
        modelLoadingTask = newModelLoadingTask

        do {
            try await newModelLoadingTask.value
            loadState = .ready
        } catch {
            modelLoadingTask = nil
            loadState = .failed
            throw error
        }
    }

    /// Turns one FluidAudio progress report into the download bar's state.
    /// Reports hop to the main actor in separate tasks, so they can arrive
    /// out of order (or after the load finished): the bar only ever moves
    /// forward, and only while still loading.
    private func recordDownloadProgress(_ downloadProgress: DownloadProgress) {
        switch loadState {
        case .ready, .failed, .notStarted:
            return
        case .settingUp, .downloading:
            break
        }

        if case .compiling = downloadProgress.phase {
            loadState = .settingUp
            return
        }

        let clampedFractionCompleted = min(1, max(0, downloadProgress.fractionCompleted))
        if case .downloading(let fractionShownSoFar) = loadState, clampedFractionCompleted <= fractionShownSoFar {
            return
        }
        loadState = .downloading(fractionCompleted: clampedFractionCompleted)
    }
}
