//
//  BuddySpeechSynthesisProvider.swift
//  leanring-buddy
//
//  Shared protocol surface for text-to-speech backends, mirroring the
//  transcription provider layer in BuddyTranscriptionProvider.swift.
//

import Foundation

@MainActor
protocol BuddySpeechSynthesisProvider: AnyObject {
    var displayName: String { get }

    /// Whether synthesized audio is currently playing back. Used to keep the
    /// transient cursor visible until the spoken reply has finished.
    var isPlaying: Bool { get }

    /// Starts loading (and, on first launch, downloading) whatever the
    /// provider needs, so the first spoken reply doesn't wait on it.
    func prepareInBackground()

    /// Synthesizes `text` and starts playing it. Returns once playback has
    /// begun. Throws on synthesis errors and on task cancellation.
    func speakText(_ text: String) async throws

    /// Stops any in-progress playback immediately.
    func stopPlayback()
}

enum BuddySpeechSynthesisProviderFactory {
    /// Speech is synthesized on-device with Kokoro. There is intentionally no
    /// fallback provider yet; that will be chosen separately.
    @MainActor
    static func makeDefaultProvider() -> any BuddySpeechSynthesisProvider {
        let provider = KokoroSpeechSynthesisProvider()
        print("🔊 Speech synthesis: using \(provider.displayName)")
        return provider
    }
}
