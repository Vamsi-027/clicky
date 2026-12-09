//
//  BuddySpeechSynthesisProvider.swift
//  leanring-buddy
//
//  Shared protocol surface for text-to-speech backends, mirroring the
//  transcription provider layer in BuddyTranscriptionProvider.swift.
//

import Foundation

/// One spoken reply, fed with text while the reply is still streaming in.
/// Modeled on Google MediaPipe's TtsStream (pushText / finishInput): each
/// finished sentence starts being spoken while later ones are still being
/// written, instead of waiting for the whole reply.
@MainActor
protocol BuddySpeechStream: AnyObject {
    /// Adds newly arrived reply text. Complete sentences are spoken right away.
    func pushText(_ newlyArrivedText: String)

    /// Speaks one whole line as its own clip, after anything pushed before
    /// it (a partial sentence still waiting is spoken first). Used by screen
    /// drawing, where each `say(...)` line paces the marks drawn with it.
    /// `onLinePlaybackScheduled` is called on the main actor once the line's
    /// audio is queued, with when it will start playing and how long it
    /// lasts, so marks can be drawn in step with it. If the line can't be
    /// synthesized it is still called, right away, with an estimated length,
    /// so the marks are drawn anyway.
    func pushSpokenLine(
        _ spokenLineText: String,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    )

    /// No more text is coming: speak whatever partial sentence is left.
    func finishInput()

    /// Returns once the first audio has started playing, or right away if the
    /// reply had nothing to speak. Throws the synthesis error if every
    /// sentence failed to synthesize, so the caller can report it.
    func waitUntilFirstAudioStarts() async throws
}

@MainActor
protocol BuddySpeechSynthesisProvider: AnyObject {
    var displayName: String { get }

    /// Whether a reply is still being spoken: audio is playing, or a speech
    /// stream still has sentences to synthesize. Used to keep the transient
    /// cursor visible until the spoken reply has finished.
    var isPlaying: Bool { get }

    /// Starts loading (and, on first launch, downloading) whatever the
    /// provider needs, so the first spoken reply doesn't wait on it.
    func prepareInBackground()

    /// Starts a new spoken reply, stopping any reply that is still playing.
    /// `onFirstAudioStarted` is called on the main actor when the first
    /// sentence starts playing.
    func openSpeechStream(onFirstAudioStarted: @escaping () -> Void) -> any BuddySpeechStream

    /// Stops any in-progress reply immediately: playback, queued sentences
    /// and sentences still being synthesized.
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

/// Bridges a chat provider's streamed reply into a speech stream.
///
/// Chat providers report the whole reply so far on every update, and the
/// reply may end with a `[POINT:...]` tag that must never be spoken. This
/// keeps track of how much speakable text was already pushed and holds back
/// everything from the first "[" onward until the reply is complete.
@MainActor
final class StreamedReplySpeechFeeder {
    private let speechStream: any BuddySpeechStream
    private var speakableTextAlreadyPushed = ""

    init(speechStream: any BuddySpeechStream) {
        self.speechStream = speechStream
    }

    /// Call with the full reply text received so far.
    func handleAccumulatedReplyText(_ accumulatedReplyText: String) {
        let speakableReplyTextSoFar: String
        if let pointTagStartIndex = accumulatedReplyText.firstIndex(of: "[") {
            speakableReplyTextSoFar = String(accumulatedReplyText[..<pointTagStartIndex])
        } else {
            speakableReplyTextSoFar = accumulatedReplyText
        }
        pushTextBeyondWhatWasAlreadyPushed(speakableReplyTextSoFar)
    }

    /// Call once the reply is complete, with the reply text that should be
    /// spoken (the `[POINT:...]` tag already removed). Speaks anything that
    /// was held back, such as a "[" that turned out not to start the tag,
    /// then lets the stream speak its final partial sentence.
    func finishReply(finalSpokenText: String) {
        pushTextBeyondWhatWasAlreadyPushed(finalSpokenText)
        speechStream.finishInput()
    }

    private func pushTextBeyondWhatWasAlreadyPushed(_ speakableText: String) {
        // Chat replies only ever grow, so new text is whatever extends past
        // what we already pushed. Anything else (shorter, or a rewrite) has
        // nothing new to speak.
        guard speakableText.count > speakableTextAlreadyPushed.count,
              speakableText.hasPrefix(speakableTextAlreadyPushed) else {
            return
        }
        let newlyArrivedSpeakableText = String(speakableText.dropFirst(speakableTextAlreadyPushed.count))
        speakableTextAlreadyPushed = speakableText
        speechStream.pushText(newlyArrivedSpeakableText)
    }
}
