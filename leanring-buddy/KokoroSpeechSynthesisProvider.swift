//
//  KokoroSpeechSynthesisProvider.swift
//  leanring-buddy
//
//  On-device text-to-speech using the Kokoro-82M model (Apache 2.0) through
//  the FluidAudio Swift package, which runs it with Core ML on the Apple
//  Neural Engine. No API key, server, or per-character cost.
//
//  On first launch FluidAudio downloads the English Kokoro Core ML models
//  (about 330 MB) from Hugging Face into ~/.cache/fluidaudio and compiles
//  them for this Mac; later launches load them from disk in well under a
//  second.
//

import AVFoundation
import FluidAudio
import Foundation

@MainActor
final class KokoroSpeechSynthesisProvider: BuddySpeechSynthesisProvider {
    let displayName = "Kokoro (on-device)"

    /// FluidAudio's Kokoro runtime. The default `.legacy` version runs on
    /// macOS 14+, which matches Clicky's deployment target (the faster `.v3`
    /// runtime needs macOS 15).
    /// `af_heart` is Kokoro's warm American English female voice. Other voices
    /// download on demand from the same Hugging Face repository.
    private let kokoroManager = KokoroAneManager(
        variant: .english,
        defaultVoice: "af_heart"
    )

    /// Shared model-loading task so a reply that arrives while the model is
    /// still downloading waits for that same download instead of starting a
    /// second one. Cleared on failure so the next reply retries.
    private var modelLoadingTask: Task<Void, Error>?

    /// The audio player for the current reply. Kept alive so the audio
    /// finishes playing even if the caller doesn't hold a reference.
    private var audioPlayer: AVAudioPlayer?

    var isPlaying: Bool {
        audioPlayer?.isPlaying ?? false
    }

    func prepareInBackground() {
        Task {
            do {
                try await ensureModelIsLoaded()
            } catch {
                print("⚠️ Kokoro TTS: model failed to load in the background: \(error)")
            }
        }
    }

    func speakText(_ text: String) async throws {
        try await ensureModelIsLoaded()
        try Task.checkCancellation()

        let synthesisStartDate = Date()
        let synthesizedWAVAudioData = try await kokoroManager.synthesize(text: text)
        let synthesisDurationMilliseconds = Int(Date().timeIntervalSince(synthesisStartDate) * 1000)

        // The user may have pressed push-to-talk again while we were
        // synthesizing; don't start talking over their new question.
        try Task.checkCancellation()

        let player = try AVAudioPlayer(data: synthesizedWAVAudioData)
        audioPlayer = player
        player.play()
        print("🔊 Kokoro TTS: synthesized \(String(format: "%.1f", player.duration))s of audio in \(synthesisDurationMilliseconds)ms")
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    private func ensureModelIsLoaded() async throws {
        if let existingModelLoadingTask = modelLoadingTask {
            try await existingModelLoadingTask.value
            return
        }

        let kokoroManager = self.kokoroManager
        let newModelLoadingTask = Task<Void, Error> {
            let loadStartDate = Date()
            try await kokoroManager.initialize()
            let loadDurationSeconds = Date().timeIntervalSince(loadStartDate)
            print("🔊 Kokoro TTS: model ready in \(String(format: "%.1f", loadDurationSeconds))s")
        }
        modelLoadingTask = newModelLoadingTask

        do {
            try await newModelLoadingTask.value
        } catch {
            modelLoadingTask = nil
            throw error
        }
    }
}
