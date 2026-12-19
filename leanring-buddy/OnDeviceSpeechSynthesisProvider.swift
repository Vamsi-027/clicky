//
//  OnDeviceSpeechSynthesisProvider.swift
//  leanring-buddy
//
//  On-device text-to-speech through the FluidAudio Swift package, which runs
//  the voice models with Core ML. No API key, server, or per-character cost.
//
//  Two voices, both Apache 2.0 (see OnDeviceVoiceEngines.swift):
//  - Phonon 31M (Gradium) is the main voice on macOS 15 and newer. It is
//    about 171 MB, downloaded on first launch into ~/.cache/fluidaudio.
//  - Paradee 8M (Kokoro distilled to 8M parameters, the af_heart voice) is
//    the backup: on macOS 14 (Phonon needs macOS 15), while Phonon is still
//    downloading, and when Phonon fails to load or to speak. It is about
//    15 MB and runs on the CPU.
//
//  The voice is chosen once per reply, so one answer is never spoken in two
//  voices. The only exception is a sentence Phonon fails to synthesize: that
//  sentence and the rest of the reply switch to Paradee rather than going
//  silent.
//
//  Replies are spoken as a stream: each finished sentence is synthesized on
//  its own while the next one is still being written, and the clips are
//  queued back to back on an AVAudioPlayerNode so they play without gaps.
//

import AVFoundation
import FluidAudio
import Foundation

@MainActor
final class OnDeviceSpeechSynthesisProvider: BuddySpeechSynthesisProvider {
    var displayName: String {
        if let mainVoiceEngineSlot {
            return "\(mainVoiceEngineSlot.voiceEngine.displayName), backup \(backupVoiceEngineSlot.voiceEngine.displayName)"
        }
        return backupVoiceEngineSlot.voiceEngine.displayName
    }

    /// Phonon, or nil on macOS 14 where it can't run.
    private let mainVoiceEngineSlot: OnDeviceVoiceEngineSlot?

    /// Paradee: always available, small and quick to load.
    private let backupVoiceEngineSlot: OnDeviceVoiceEngineSlot

    /// After this many failed sentences in a row, Phonon is not used again
    /// until Clicky restarts, so a broken model doesn't make every reply
    /// fail once before switching.
    private static let mainVoiceFailuresInARowBeforeSwitchingOff = 3
    private var mainVoiceFailureCountInARow = 0
    private var isMainVoiceSwitchedOffForThisSession = false

    init() {
        if #available(macOS 15.0, *) {
            mainVoiceEngineSlot = OnDeviceVoiceEngineSlot(voiceEngine: PhononVoiceEngine())
        } else {
            mainVoiceEngineSlot = nil
        }
        backupVoiceEngineSlot = OnDeviceVoiceEngineSlot(voiceEngine: ParadeeVoiceEngine())

        mainVoiceEngineSlot?.onLoadStateChanged = { [weak self] in
            self?.reportPreparationStateIfChanged()
        }
        backupVoiceEngineSlot.onLoadStateChanged = { [weak self] in
            self?.reportPreparationStateIfChanged()
        }
    }

    /// Ready once the voice Clicky will actually speak with is loaded: Phonon
    /// where it can run, Paradee where it can't or if Phonon failed. The
    /// onboarding tour waits for this, so its first words are already in
    /// the main voice.
    var isReadyToSpeak: Bool {
        preparationState == .ready
    }

    /// The download bar follows the main voice (Phonon), which is the one
    /// worth waiting for. Paradee's state takes over when there is no main
    /// voice, or when the main voice failed.
    var preparationState: BuddySpeechPreparationState {
        guard let mainVoiceEngineSlot, !isMainVoiceSwitchedOffForThisSession else {
            return backupVoiceEngineSlot.loadState
        }
        switch mainVoiceEngineSlot.loadState {
        case .failed:
            return backupVoiceEngineSlot.loadState
        case .notStarted, .downloading, .settingUp, .ready:
            return mainVoiceEngineSlot.loadState
        }
    }

    var onPreparationStateChanged: (() -> Void)?

    /// The state last passed to `onPreparationStateChanged`, so it is only
    /// called when the combined state really changes.
    private var lastReportedPreparationState: BuddySpeechPreparationState = .notStarted

    private func reportPreparationStateIfChanged() {
        let currentPreparationState = preparationState
        guard currentPreparationState != lastReportedPreparationState else { return }
        lastReportedPreparationState = currentPreparationState
        onPreparationStateChanged?()
    }

    // MARK: - Playback

    /// Both voices output 24 kHz mono Float32 samples. The engine's mixer
    /// converts that to whatever the output device uses.
    private let voiceOutputAudioFormat = AVAudioFormat(
        standardFormatWithSampleRate: Double(OnDeviceVoiceEngineOutput.sampleRate),
        channels: 1
    )!
    private let playbackAudioEngine = AVAudioEngine()
    private let playbackPlayerNode = AVAudioPlayerNode()
    private var hasConnectedPlaybackPlayerNode = false
    /// Far above the 512 to 1,024 frames output devices normally ask for.
    private static let maximumFramesPerRenderSlice: AUAudioFrameCount = 4096

    /// Clips scheduled on the player node that haven't finished playing yet.
    private var scheduledClipCountStillPlaying = 0

    /// Bumped by `stopPlayback()`. Completion callbacks from clips scheduled
    /// before a stop carry the old value and are ignored, so they can't
    /// miscount the clips of the next reply.
    private var playbackGeneration = 0

    /// When the last clip queued on the player node will finish playing.
    /// A new clip starts then (or right away if the queue already ran dry),
    /// which is how screen drawing knows when each spoken line begins.
    private var queuedAudioEndDate = Date.distantPast

    /// The reply currently being spoken, if any.
    private var activeSpeechStream: SentenceBySentenceSpeechStream?

    var isPlaying: Bool {
        let activeStreamIsStillSynthesizing = activeSpeechStream?.isStillProducingAudio ?? false
        return scheduledClipCountStillPlaying > 0 || activeStreamIsStillSynthesizing
    }

    /// Loads both voices at once. Paradee is small, so it is usually ready
    /// within seconds and can answer while Phonon is still downloading.
    /// Calling this again retries whichever voice failed (files already
    /// downloaded are kept).
    func prepareInBackground() {
        loadVoiceInBackground(backupVoiceEngineSlot)
        if let mainVoiceEngineSlot, !isMainVoiceSwitchedOffForThisSession {
            loadVoiceInBackground(mainVoiceEngineSlot)
        }
    }

    private func loadVoiceInBackground(_ voiceEngineSlot: OnDeviceVoiceEngineSlot) {
        Task {
            do {
                try await voiceEngineSlot.ensureModelIsLoaded()
            } catch {
                print("⚠️ TTS: \(voiceEngineSlot.voiceEngine.displayName) failed to load in the background: \(error)")
            }
        }
    }

    func openSpeechStream(onFirstAudioStarted: @escaping () -> Void) -> any BuddySpeechStream {
        openSpeechStream(
            replyVoiceChoice: ReplyVoiceChoice(voiceEngineSlot: voiceEngineSlotForNewReply()),
            onFirstAudioStarted: onFirstAudioStarted
        )
    }

    private func openSpeechStream(
        replyVoiceChoice: ReplyVoiceChoice,
        onFirstAudioStarted: @escaping () -> Void
    ) -> SentenceBySentenceSpeechStream {
        stopPlayback()

        let newSpeechStream = SentenceBySentenceSpeechStream(
            synthesizeSamplesForTextChunk: { [weak self] textChunk in
                guard let self else { throw CancellationError() }
                return try await self.synthesizeSamples(forTextChunk: textChunk, replyVoiceChoice: replyVoiceChoice)
            },
            playSynthesizedSamples: { [weak self] synthesizedSamples in
                try self?.schedulePlayback(ofSamples: synthesizedSamples)
            },
            onFirstAudioStarted: onFirstAudioStarted
        )
        activeSpeechStream = newSpeechStream
        return newSpeechStream
    }

    /// Phonon if it is loaded and working; otherwise Paradee, so the reply
    /// is spoken now instead of waiting for Phonon's download. A failed
    /// Phonon load is retried in the background for later replies.
    private func voiceEngineSlotForNewReply() -> OnDeviceVoiceEngineSlot {
        guard let mainVoiceEngineSlot, !isMainVoiceSwitchedOffForThisSession else {
            return backupVoiceEngineSlot
        }
        switch mainVoiceEngineSlot.loadState {
        case .ready:
            return mainVoiceEngineSlot
        case .failed, .notStarted:
            loadVoiceInBackground(mainVoiceEngineSlot)
            return backupVoiceEngineSlot
        case .downloading, .settingUp:
            return backupVoiceEngineSlot
        }
    }

    // MARK: - Choosing the Voice

    /// Phonon on macOS 15+, else Paradee.
    private var replyVoiceEngineSlot: OnDeviceVoiceEngineSlot {
        mainVoiceEngineSlot ?? backupVoiceEngineSlot
    }

    private func voiceEngineSlot(for spokenVoiceRole: SpokenVoiceRole) -> OnDeviceVoiceEngineSlot {
        switch spokenVoiceRole {
        case .replyVoice:
            return replyVoiceEngineSlot
        case .backupVoice:
            return backupVoiceEngineSlot
        }
    }

    var hasSeparateBackupVoice: Bool {
        mainVoiceEngineSlot != nil
    }

    func selectedVoiceIdentifier(for spokenVoiceRole: SpokenVoiceRole) -> String {
        voiceEngineSlot(for: spokenVoiceRole).voiceEngine.selectedVoiceIdentifier
    }

    func setSelectedVoiceIdentifier(_ voiceIdentifier: String, for spokenVoiceRole: SpokenVoiceRole) {
        let voiceEngine = voiceEngineSlot(for: spokenVoiceRole).voiceEngine
        voiceEngine.selectedVoiceIdentifier = voiceIdentifier
        print("🔊 TTS: \(voiceEngine.displayName) voice set to \(voiceIdentifier)")
    }

    func availableVoiceOptions(for spokenVoiceRole: SpokenVoiceRole) async -> [SpokenVoiceOption] {
        await voiceEngineSlot(for: spokenVoiceRole).voiceEngine.availableVoiceOptions()
    }

    /// Short enough to hear the voice without sitting through a speech.
    private static let voiceSampleLine = "Hi, I'm Clicky. This is how I'll sound when I answer you."

    /// Speaks the sample in exactly that voice: no per-reply choice, so the
    /// backup voice can be heard even while Phonon is ready. Skipped while
    /// that voice is still downloading or loading, so a sample never plays
    /// minutes after the click; the new choice is still used once it loads.
    func playVoiceSample(for spokenVoiceRole: SpokenVoiceRole) {
        let sampleVoiceEngineSlot = voiceEngineSlot(for: spokenVoiceRole)
        guard sampleVoiceEngineSlot.loadState == .ready else {
            print("🔊 TTS: no sample, \(sampleVoiceEngineSlot.voiceEngine.displayName) isn't loaded yet")
            return
        }
        let sampleSpeechStream = openSpeechStream(
            replyVoiceChoice: ReplyVoiceChoice(voiceEngineSlot: sampleVoiceEngineSlot),
            onFirstAudioStarted: {}
        )
        sampleSpeechStream.pushText(Self.voiceSampleLine)
        sampleSpeechStream.finishInput()
    }

    func stopPlayback() {
        activeSpeechStream?.cancel()
        activeSpeechStream = nil

        // Read before the reset below: is any clip still queued or playing?
        let hasClipsQueuedOnPlayerNode = scheduledClipCountStillPlaying > 0
        playbackGeneration += 1
        scheduledClipCountStillPlaying = 0
        queuedAudioEndDate = .distantPast
        // Stopping the player node also drops every clip queued on it, but
        // AVAudioPlayerNode.stop() waits for the audio engine's own thread
        // (default priority) while we're on the main thread, which Xcode
        // flags as a priority inversion. Every new reply calls this, usually
        // while Clicky is already silent, so only stop when something is
        // actually queued: then the short wait is the price of cutting the
        // voice off right away.
        if hasConnectedPlaybackPlayerNode && (hasClipsQueuedOnPlayerNode || playbackPlayerNode.isPlaying) {
            playbackPlayerNode.stop()
        }
    }

    // MARK: - Synthesis

    /// Synthesizes one sentence with the reply's voice. If Phonon fails on
    /// it, the sentence is tried again with Paradee and the rest of the
    /// reply stays on Paradee, so the user hears an answer instead of
    /// silence.
    private func synthesizeSamples(
        forTextChunk textChunk: String,
        replyVoiceChoice: ReplyVoiceChoice
    ) async throws -> [Float] {
        let voiceEngineSlotForThisChunk = replyVoiceChoice.voiceEngineSlot
        do {
            let synthesizedSamples = try await synthesizeSamples(forTextChunk: textChunk, using: voiceEngineSlotForThisChunk)
            if voiceEngineSlotForThisChunk === mainVoiceEngineSlot {
                mainVoiceFailureCountInARow = 0
            }
            return synthesizedSamples
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard voiceEngineSlotForThisChunk !== backupVoiceEngineSlot else {
                throw error
            }
            recordMainVoiceFailure()
            print("⚠️ TTS: \(voiceEngineSlotForThisChunk.voiceEngine.displayName) could not speak \"\(textChunk.prefix(40))\" (\(error)); switching this reply to \(backupVoiceEngineSlot.voiceEngine.displayName)")
            replyVoiceChoice.voiceEngineSlot = backupVoiceEngineSlot
            return try await synthesizeSamples(forTextChunk: textChunk, using: backupVoiceEngineSlot)
        }
    }

    private func synthesizeSamples(
        forTextChunk textChunk: String,
        using voiceEngineSlot: OnDeviceVoiceEngineSlot
    ) async throws -> [Float] {
        try await voiceEngineSlot.ensureModelIsLoaded()
        try Task.checkCancellation()

        let synthesisStartDate = Date()
        let synthesizedSamples = try await voiceEngineSlot.voiceEngine.synthesizeSamples(forText: textChunk)
        let synthesisDurationMilliseconds = Int(Date().timeIntervalSince(synthesisStartDate) * 1000)
        let audioDurationSeconds = Double(synthesizedSamples.count) / Double(OnDeviceVoiceEngineOutput.sampleRate)
        print("🔊 \(voiceEngineSlot.voiceEngine.displayName): \(String(format: "%.1f", audioDurationSeconds))s of audio in \(synthesisDurationMilliseconds)ms for \"\(textChunk.prefix(40))\"")
        return synthesizedSamples
    }

    private func recordMainVoiceFailure() {
        mainVoiceFailureCountInARow += 1
        guard mainVoiceFailureCountInARow >= Self.mainVoiceFailuresInARowBeforeSwitchingOff,
              !isMainVoiceSwitchedOffForThisSession else { return }
        isMainVoiceSwitchedOffForThisSession = true
        print("⚠️ TTS: the main voice failed \(mainVoiceFailureCountInARow) sentences in a row; using the backup voice until Clicky restarts")
        reportPreparationStateIfChanged()
    }

    // MARK: - Gapless Clip Playback

    /// Queues one synthesized sentence on the player node. Queued clips play
    /// back to back, so the next sentence starts as soon as this one ends.
    /// Returns when the clip will start playing and how long it lasts.
    @discardableResult
    private func schedulePlayback(ofSamples synthesizedSamples: [Float]) throws -> ScheduledSpeechClipTiming? {
        guard !synthesizedSamples.isEmpty else { return nil }

        try startPlaybackAudioEngineIfNeeded()

        let sampleCount = synthesizedSamples.count
        guard let clipAudioBuffer = AVAudioPCMBuffer(
            pcmFormat: voiceOutputAudioFormat,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ), let clipChannelSamples = clipAudioBuffer.floatChannelData?[0] else {
            return nil
        }
        clipAudioBuffer.frameLength = AVAudioFrameCount(sampleCount)
        synthesizedSamples.withUnsafeBufferPointer { synthesizedSamplesPointer in
            guard let synthesizedSamplesBaseAddress = synthesizedSamplesPointer.baseAddress else { return }
            clipChannelSamples.update(from: synthesizedSamplesBaseAddress, count: sampleCount)
        }

        scheduledClipCountStillPlaying += 1
        let generationWhenScheduled = playbackGeneration

        // AVFoundation calls this on its own audio thread, so it is marked
        // @Sendable and hops back to the main actor before touching state.
        playbackPlayerNode.scheduleBuffer(clipAudioBuffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in
                self?.handleScheduledClipFinishedPlaying(generationWhenScheduled: generationWhenScheduled)
            }
        }

        if !playbackPlayerNode.isPlaying {
            playbackPlayerNode.play()
        }

        let clipDurationInSeconds = Double(sampleCount) / voiceOutputAudioFormat.sampleRate
        let clipPlaybackStartDate = max(Date(), queuedAudioEndDate)
        queuedAudioEndDate = clipPlaybackStartDate.addingTimeInterval(clipDurationInSeconds)
        return ScheduledSpeechClipTiming(
            playbackStartDate: clipPlaybackStartDate,
            playbackDurationInSeconds: clipDurationInSeconds
        )
    }

    private func handleScheduledClipFinishedPlaying(generationWhenScheduled: Int) {
        guard generationWhenScheduled == playbackGeneration else { return }
        scheduledClipCountStillPlaying = max(0, scheduledClipCountStillPlaying - 1)

        // Stop the engine between replies so the audio hardware isn't kept
        // busy (and the Mac awake) while Clicky is silent. Stop, not pause:
        // stopping releases the render setup, so the next reply sets it up
        // again for the output device as it is then. A paused engine kept
        // the old setup, and once the device changed its buffer size (for
        // example when the microphone started, or Bluetooth headphones
        // switched modes) the mixer refused every slice
        // (kAudioUnitErr_TooManyFramesToProcess) and the reply was silent.
        if !isPlaying && playbackAudioEngine.isRunning {
            playbackAudioEngine.stop()
        }
    }

    private func startPlaybackAudioEngineIfNeeded() throws {
        if !hasConnectedPlaybackPlayerNode {
            playbackAudioEngine.attach(playbackPlayerNode)
            playbackAudioEngine.connect(
                playbackPlayerNode,
                to: playbackAudioEngine.mainMixerNode,
                format: voiceOutputAudioFormat
            )
            hasConnectedPlaybackPlayerNode = true
        }

        // The engine also stops by itself when the output device changes
        // (e.g. headphones plugged in), so this restarts it in that case too.
        if !playbackAudioEngine.isRunning {
            // Room for any slice size the output device might ask for, so a
            // device change mid-reply can't make the mixer refuse slices.
            // Only settable while the engine's render setup is released.
            let mainMixerAudioUnit = playbackAudioEngine.mainMixerNode.auAudioUnit
            if !mainMixerAudioUnit.renderResourcesAllocated {
                mainMixerAudioUnit.maximumFramesToRender = Self.maximumFramesPerRenderSlice
            }
            playbackAudioEngine.prepare()
            try playbackAudioEngine.start()
        }
    }
}

/// When a queued clip will start playing, and for how long.
struct ScheduledSpeechClipTiming {
    let playbackStartDate: Date
    let playbackDurationInSeconds: TimeInterval
}

/// One piece of text for the synthesis worker: a sentence of a normal reply,
/// or a whole `say(...)` line of a drawing reply that wants to know when it
/// plays.
private struct SpokenTextChunk {
    let text: String
    let onPlaybackScheduled: ((Date, TimeInterval) -> Void)?
    /// Silence played before the words (a drawing line's pause).
    var pauseBeforeInSeconds: TimeInterval = 0
}

/// One spoken reply. Text is pushed in as the chat reply streams, split into
/// sentences, and each sentence is synthesized and queued for playback in
/// order by a single worker task, so sentence two is synthesized while
/// sentence one is playing.
@MainActor
final class SentenceBySentenceSpeechStream: BuddySpeechStream {
    private var sentenceChunker = SpokenSentenceChunker()
    private let textChunkContinuation: AsyncStream<SpokenTextChunk>.Continuation
    private var synthesisWorkerTask: Task<Void, Never>?

    /// True until the worker has synthesized and queued every sentence (or
    /// the stream was cancelled).
    private(set) var isStillProducingAudio = true

    private var hasFirstAudioStarted = false
    private var mostRecentSynthesisError: Error?
    private var firstAudioWaiters: [CheckedContinuation<Void, Error>] = []
    private let onFirstAudioStarted: () -> Void

    init(
        synthesizeSamplesForTextChunk: @escaping (String) async throws -> [Float],
        playSynthesizedSamples: @escaping ([Float]) throws -> ScheduledSpeechClipTiming?,
        onFirstAudioStarted: @escaping () -> Void
    ) {
        self.onFirstAudioStarted = onFirstAudioStarted

        let (textChunkStream, textChunkContinuation) = AsyncStream<SpokenTextChunk>.makeStream()
        self.textChunkContinuation = textChunkContinuation

        synthesisWorkerTask = Task { [weak self] in
            for await textChunk in textChunkStream {
                if Task.isCancelled { break }
                do {
                    var synthesizedSamples = try await synthesizeSamplesForTextChunk(textChunk.text)
                    // The user may have pressed push-to-talk again while this
                    // sentence was being synthesized; don't play it then.
                    try Task.checkCancellation()
                    // A pause before the line is silence at the start of
                    // its clip, so it stays in order with the other clips.
                    let pauseSampleCount = Int(max(0, textChunk.pauseBeforeInSeconds) * SentenceBySentenceSpeechStream.voiceSampleRate)
                    if pauseSampleCount > 0 {
                        synthesizedSamples.insert(contentsOf: [Float](repeating: 0, count: pauseSampleCount), at: 0)
                    }
                    let scheduledClipTiming = try playSynthesizedSamples(synthesizedSamples)
                    self?.markFirstAudioStartedIfNeeded()
                    if let onPlaybackScheduled = textChunk.onPlaybackScheduled {
                        if let scheduledClipTiming {
                            let pauseInSeconds = Double(pauseSampleCount) / SentenceBySentenceSpeechStream.voiceSampleRate
                            onPlaybackScheduled(
                                scheduledClipTiming.playbackStartDate.addingTimeInterval(pauseInSeconds),
                                max(0, scheduledClipTiming.playbackDurationInSeconds - pauseInSeconds)
                            )
                        } else {
                            onPlaybackScheduled(Date(), SentenceBySentenceSpeechStream.estimatedSpeakingDuration(of: textChunk.text))
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    // Skip this sentence and keep speaking the rest. A drawing
                    // line still gets its marks, paced to a guessed length.
                    print("⚠️ TTS: could not speak \"\(textChunk.text.prefix(40))\": \(error)")
                    self?.mostRecentSynthesisError = error
                    textChunk.onPlaybackScheduled?(Date(), SentenceBySentenceSpeechStream.estimatedSpeakingDuration(of: textChunk.text))
                }
            }
            self?.markFinishedProducingAudio()
        }
    }

    func pushText(_ newlyArrivedText: String) {
        for completedTextChunk in sentenceChunker.appendTextAndTakeCompletedChunks(newlyArrivedText) {
            textChunkContinuation.yield(SpokenTextChunk(text: completedTextChunk, onPlaybackScheduled: nil))
        }
    }

    func pushSpokenLine(
        _ spokenLineText: String,
        pauseBeforeInSeconds: TimeInterval,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    ) {
        // Anything pushed before this line is spoken first, in order.
        if let waitingPartialSentence = sentenceChunker.takeRemainingTextAsFinalChunk() {
            textChunkContinuation.yield(SpokenTextChunk(text: waitingPartialSentence, onPlaybackScheduled: nil))
        }
        let trimmedSpokenLineText = spokenLineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpokenLineText.isEmpty else {
            onLinePlaybackScheduled(Date(), 0)
            return
        }
        // Drawing lines are short (the prompt asks for 6 to 12 words), so
        // each one is synthesized whole. Its marks are paced to its length.
        textChunkContinuation.yield(SpokenTextChunk(
            text: trimmedSpokenLineText,
            onPlaybackScheduled: onLinePlaybackScheduled,
            pauseBeforeInSeconds: pauseBeforeInSeconds
        ))
    }

    func finishInput() {
        if let finalTextChunk = sentenceChunker.takeRemainingTextAsFinalChunk() {
            textChunkContinuation.yield(SpokenTextChunk(text: finalTextChunk, onPlaybackScheduled: nil))
        }
        textChunkContinuation.finish()
    }

    /// Both voices (Phonon and Paradee) make 24 kHz mono samples.
    nonisolated static let voiceSampleRate: Double = 24_000

    /// A rough speaking length (about 2.7 words a second) for a line whose
    /// audio failed, so its marks are still paced like speech.
    nonisolated static func estimatedSpeakingDuration(of spokenText: String) -> TimeInterval {
        let wordCount = spokenText.split(whereSeparator: { $0.isWhitespace }).count
        return max(0.8, Double(wordCount) / 2.7)
    }

    func waitUntilFirstAudioStarts() async throws {
        if hasFirstAudioStarted {
            return
        }
        if !isStillProducingAudio {
            if let mostRecentSynthesisError {
                throw mostRecentSynthesisError
            }
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            firstAudioWaiters.append(continuation)
        }
    }

    /// Stops synthesizing. Already-queued audio is stopped by the provider.
    func cancel() {
        textChunkContinuation.finish()
        synthesisWorkerTask?.cancel()
    }

    private func markFirstAudioStartedIfNeeded() {
        guard !hasFirstAudioStarted else { return }
        hasFirstAudioStarted = true
        onFirstAudioStarted()
        resumeFirstAudioWaiters(throwing: nil)
    }

    private func markFinishedProducingAudio() {
        isStillProducingAudio = false
        // Nothing was ever played: wake waiters with the error (if every
        // sentence failed) or normally (if there was nothing to speak or the
        // stream was cancelled).
        if !hasFirstAudioStarted {
            resumeFirstAudioWaiters(throwing: mostRecentSynthesisError)
        }
    }

    private func resumeFirstAudioWaiters(throwing synthesisError: Error?) {
        let waitersToResume = firstAudioWaiters
        firstAudioWaiters.removeAll()
        for waiter in waitersToResume {
            if let synthesisError {
                waiter.resume(throwing: synthesisError)
            } else {
                waiter.resume()
            }
        }
    }
}
