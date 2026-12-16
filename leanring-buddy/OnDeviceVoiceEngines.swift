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
//    8M parameters with Kokoro's af_heart voice. About 15 MB, runs on the
//    CPU on macOS 14+ at over 100x real time. The backup voice.
//
//  Each engine takes one sentence and returns its audio as 24 kHz mono
//  Float32 samples. `OnDeviceVoiceEngineSlot` loads an engine once and tracks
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
}

// MARK: - Phonon (main voice)

@available(macOS 15.0, *)
@MainActor
final class PhononVoiceEngine: OnDeviceVoiceEngine {
    let displayName = "Phonon"

    /// One of Phonon's 25 English catalog voices (American, female), the
    /// closest to the af_heart voice Clicky used before. Others to try:
    /// "en_us_Easton" (American, male) and "en_gb_Maeve" (British, female).
    /// These three ship as ready-made voice snapshots, so the first reply
    /// doesn't have to prepare the voice first.
    static let phononVoiceName = "en_us_Zoey"

    private let phononManager = PocketTtsSmallManager(
        model: .phonon31m,
        defaultVoice: PhononVoiceEngine.phononVoiceName
    )

    func loadModel(downloadProgressHandler: @escaping ProgressHandler) async throws {
        try await phononManager.initialize(progressHandler: downloadProgressHandler)
    }

    func synthesizeSamples(forText text: String) async throws -> [Float] {
        try await phononManager.synthesizeSamples(text: text, voice: Self.phononVoiceName)
    }
}

// MARK: - Paradee (backup voice)

@MainActor
final class ParadeeVoiceEngine: OnDeviceVoiceEngine {
    let displayName = "Paradee"

    /// Kokoro's warm American English female voice, the voice Clicky had
    /// before Phonon.
    private static let paradeeVoice: ParadeeVoice = .afHeart

    /// Paradee 1.3 in int8 on the CPU (FluidAudio's defaults; its LSTMs
    /// don't run on the GPU).
    private let paradeeManager = ParadeeManager()

    func loadModel(downloadProgressHandler: @escaping ProgressHandler) async throws {
        // ParadeeManager.initialize takes no progress callback. The download
        // is small, so the tour shows "Setting it up" instead of a bar.
        try await paradeeManager.initialize(voices: [Self.paradeeVoice])
    }

    func synthesizeSamples(forText text: String) async throws -> [Float] {
        try await paradeeManager.synthesize(text: text, voice: Self.paradeeVoice)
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
