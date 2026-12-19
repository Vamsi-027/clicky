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
    /// `pauseBeforeInSeconds` is silence played before the line (after
    /// whatever was queued before it), so a whiteboard explainer can let
    /// the previous line's drawing finish before it talks on. The playback
    /// start date passed back is when the words start, after the pause.
    func pushSpokenLine(
        _ spokenLineText: String,
        pauseBeforeInSeconds: TimeInterval,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    )

    /// No more text is coming: speak whatever partial sentence is left.
    func finishInput()

    /// Returns once the first audio has started playing, or right away if the
    /// reply had nothing to speak. Throws the synthesis error if every
    /// sentence failed to synthesize, so the caller can report it.
    func waitUntilFirstAudioStarts() async throws
}

extension BuddySpeechStream {
    /// A spoken line with no pause before it.
    func pushSpokenLine(
        _ spokenLineText: String,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    ) {
        pushSpokenLine(spokenLineText, pauseBeforeInSeconds: 0, onLinePlaybackScheduled: onLinePlaybackScheduled)
    }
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

    /// True once the provider can speak without waiting for a download or
    /// a model load (the onboarding tour shows this while it downloads).
    var isReadyToSpeak: Bool { get }

    /// Where the download and load of the voice stand, for the onboarding
    /// tour's download bar.
    var preparationState: BuddySpeechPreparationState { get }

    /// Called on the main actor whenever `preparationState` changes, so the
    /// download bar moves as the bytes arrive.
    var onPreparationStateChanged: (() -> Void)? { get set }

    /// Starts a new spoken reply, stopping any reply that is still playing.
    /// `onFirstAudioStarted` is called on the main actor when the first
    /// sentence starts playing.
    func openSpeechStream(onFirstAudioStarted: @escaping () -> Void) -> any BuddySpeechStream

    /// Stops any in-progress reply immediately: playback, queued sentences
    /// and sentences still being synthesized.
    func stopPlayback()

    // MARK: Choosing the voice (settings panel's Voice section)

    /// True where there are two voices to pick: the reply voice (Phonon,
    /// macOS 15+) and the backup voice (Paradee). On macOS 14 Paradee is
    /// the reply voice and there is no separate backup to pick.
    var hasSeparateBackupVoice: Bool { get }

    /// The chosen voice's identifier, e.g. "en_us_Zoey" or "af_heart".
    func selectedVoiceIdentifier(for spokenVoiceRole: SpokenVoiceRole) -> String

    /// Uses this voice from the next sentence on and remembers it.
    func setSelectedVoiceIdentifier(_ voiceIdentifier: String, for spokenVoiceRole: SpokenVoiceRole)

    /// The English voices to pick from. Phonon's full list is only known once
    /// its model has loaded; until then a few well-known voices are listed.
    func availableVoiceOptions(for spokenVoiceRole: SpokenVoiceRole) async -> [SpokenVoiceOption]

    /// Stops whatever is playing and says a short line in that voice.
    func playVoiceSample(for spokenVoiceRole: SpokenVoiceRole)
}

/// Which of the two voices a setting is about.
enum SpokenVoiceRole {
    /// The voice replies are spoken in: Phonon on macOS 15+, else Paradee.
    case replyVoice
    /// Paradee, used while Phonon downloads or if it fails (macOS 15+ only).
    case backupVoice
}

/// One voice in the settings menu.
struct SpokenVoiceOption: Identifiable, Hashable {
    /// What the voice engine is given, e.g. "en_us_Zoey" or "bf_isabella".
    let voiceIdentifier: String
    /// The name shown in the menu, e.g. "Zoey".
    let displayName: String
    /// "Female" or "Male" (as the voice's maker lists it), the menu's second
    /// grouping. "Other" for a voice whose gender isn't known.
    let genderName: String
    /// "American" or "British", the menu's first grouping.
    let accentName: String

    var id: String { voiceIdentifier }

    /// The menu groups voices under titles like "American, Female".
    var menuSectionTitle: String { "\(accentName), \(genderName)" }

    /// American before British; within each, female, then male, then
    /// anything else; then by name.
    static func sortedForMenu(_ voiceOptions: [SpokenVoiceOption]) -> [SpokenVoiceOption] {
        let genderNamesInMenuOrder = ["Female", "Male"]
        let accentNamesInMenuOrder = ["American", "British"]
        func position(of name: String, in namesInOrder: [String]) -> Int {
            namesInOrder.firstIndex(of: name) ?? namesInOrder.count
        }
        return voiceOptions.sorted { firstVoiceOption, secondVoiceOption in
            let firstAccentPosition = position(of: firstVoiceOption.accentName, in: accentNamesInMenuOrder)
            let secondAccentPosition = position(of: secondVoiceOption.accentName, in: accentNamesInMenuOrder)
            if firstAccentPosition != secondAccentPosition {
                return firstAccentPosition < secondAccentPosition
            }
            let firstGenderPosition = position(of: firstVoiceOption.genderName, in: genderNamesInMenuOrder)
            let secondGenderPosition = position(of: secondVoiceOption.genderName, in: genderNamesInMenuOrder)
            if firstGenderPosition != secondGenderPosition {
                return firstGenderPosition < secondGenderPosition
            }
            return firstVoiceOption.displayName < secondVoiceOption.displayName
        }
    }
}

/// How far along getting the voice ready is. On first launch the voice
/// model (Phonon, about 171 MB) downloads, then loads; later launches skip
/// straight to loading, which takes about a second.
enum BuddySpeechPreparationState: Equatable {
    case notStarted
    /// `fractionCompleted` runs from 0 to 1 over the whole download.
    case downloading(fractionCompleted: Double)
    /// Downloaded; Core ML is compiling and loading the model for this Mac.
    case settingUp
    case ready
    /// The download or load failed (usually no internet). Calling
    /// `prepareInBackground()` again retries.
    case failed
}

enum BuddySpeechSynthesisProviderFactory {
    /// Speech is synthesized on-device: Phonon as the main voice (macOS 15+)
    /// with Paradee as the backup (see OnDeviceSpeechSynthesisProvider).
    @MainActor
    static func makeDefaultProvider() -> any BuddySpeechSynthesisProvider {
        let provider = OnDeviceSpeechSynthesisProvider()
        print("🔊 Speech synthesis: using \(provider.displayName)")
        return provider
    }
}

/// Bridges a chat provider's streamed reply into a speech stream.
///
/// Chat providers report the whole reply so far on every update. The reply
/// may contain things that must never be spoken: a `[POINT:...]` or
/// `[NEED_SCREEN]` tag, markdown links and inline citations from web search,
/// bare URLs and markdown symbols. `SpeakableReplyText` removes those and
/// holds back anything that hasn't finished arriving (an open "[" or "(",
/// a word that may become an address), and this keeps track of how much
/// speakable text was already pushed.
@MainActor
final class StreamedReplySpeechFeeder {
    private let speechStream: any BuddySpeechStream
    private var speakableTextAlreadyPushed = ""

    init(speechStream: any BuddySpeechStream) {
        self.speechStream = speechStream
    }

    /// Call with the full reply text received so far.
    func handleAccumulatedReplyText(_ accumulatedReplyText: String) {
        let speakableReplyTextSoFar = SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: accumulatedReplyText)
        pushTextBeyondWhatWasAlreadyPushed(speakableReplyTextSoFar)
    }

    /// Call once the reply is complete, with the reply text that should be
    /// spoken (the `[POINT:...]` tag already removed). Speaks anything that
    /// was held back, such as a "[" that turned out not to start a tag or
    /// link, then lets the stream speak its final partial sentence.
    func finishReply(finalSpokenText: String) {
        let speakableFinalText = SpeakableReplyText.speakableText(fromReplyText: finalSpokenText)
        pushTextBeyondWhatWasAlreadyPushed(speakableFinalText)
        speechStream.finishInput()
    }

    private func pushTextBeyondWhatWasAlreadyPushed(_ speakableText: String) {
        guard speakableText.count > speakableTextAlreadyPushed.count else { return }

        // Speakable text normally only grows, so new text is whatever
        // extends past what we already pushed. Rarely, cleaning a longer
        // reply changes text that was already spoken (an unusual mix of
        // brackets). Spoken audio can't be taken back, so carry on from the
        // same length instead of going silent for the rest of the reply.
        if !speakableText.hasPrefix(speakableTextAlreadyPushed) {
            print("🔊 Speakable reply text changed behind what was already spoken; continuing from the same length")
        }
        let newlyArrivedSpeakableText = String(speakableText.dropFirst(speakableTextAlreadyPushed.count))
        speakableTextAlreadyPushed = speakableText
        speechStream.pushText(newlyArrivedSpeakableText)
    }
}

/// A speech stream that says nothing but keeps the same timeline as the
/// voice would: each spoken line "plays" for as long as it would take to
/// say it. Used by the onboarding tour while the voice is still
/// downloading on first launch, so Clicky can already draw on the screen
/// (with its words written out) instead of waiting for the download.
@MainActor
final class SilentTimedSpeechStream: BuddySpeechStream {
    /// When the last line pushed so far would finish being "spoken".
    private(set) var silentTimelineEndDate = Date()

    func pushText(_ newlyArrivedText: String) {}

    func pushSpokenLine(
        _ spokenLineText: String,
        pauseBeforeInSeconds: TimeInterval,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    ) {
        let lineStartDate = max(Date(), silentTimelineEndDate).addingTimeInterval(max(0, pauseBeforeInSeconds))
        let lineDurationInSeconds = SentenceBySentenceSpeechStream.estimatedSpeakingDuration(of: spokenLineText)
        silentTimelineEndDate = lineStartDate.addingTimeInterval(lineDurationInSeconds)
        onLinePlaybackScheduled(lineStartDate, lineDurationInSeconds)
    }

    func finishInput() {}

    func waitUntilFirstAudioStarts() async throws {}
}
