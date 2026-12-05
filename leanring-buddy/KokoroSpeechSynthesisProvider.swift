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
//  Replies are spoken as a stream: Kokoro can't take text word by word, so
//  each finished sentence is synthesized on its own while the next one is
//  still being written, and the clips are queued back to back on an
//  AVAudioPlayerNode so they play without gaps.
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

    // MARK: - Playback

    /// Kokoro outputs 24 kHz mono Float32 samples. The engine's mixer
    /// converts that to whatever the output device uses.
    private let kokoroOutputAudioFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let playbackAudioEngine = AVAudioEngine()
    private let playbackPlayerNode = AVAudioPlayerNode()
    private var hasConnectedPlaybackPlayerNode = false

    /// Clips scheduled on the player node that haven't finished playing yet.
    private var scheduledClipCountStillPlaying = 0

    /// Bumped by `stopPlayback()`. Completion callbacks from clips scheduled
    /// before a stop carry the old value and are ignored, so they can't
    /// miscount the clips of the next reply.
    private var playbackGeneration = 0

    /// The reply currently being spoken, if any.
    private var activeSpeechStream: KokoroSpeechStream?

    var isPlaying: Bool {
        let activeStreamIsStillSynthesizing = activeSpeechStream?.isStillProducingAudio ?? false
        return scheduledClipCountStillPlaying > 0 || activeStreamIsStillSynthesizing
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

    func openSpeechStream(onFirstAudioStarted: @escaping () -> Void) -> any BuddySpeechStream {
        stopPlayback()

        let newSpeechStream = KokoroSpeechStream(
            synthesizeSamplesForTextChunk: { [weak self] textChunk in
                guard let self else { throw CancellationError() }
                return try await self.synthesizeSamples(forTextChunk: textChunk)
            },
            playSynthesizedSamples: { [weak self] synthesizedSamples in
                try self?.schedulePlayback(ofSamples: synthesizedSamples)
            },
            onFirstAudioStarted: onFirstAudioStarted
        )
        activeSpeechStream = newSpeechStream
        return newSpeechStream
    }

    func stopPlayback() {
        activeSpeechStream?.cancel()
        activeSpeechStream = nil

        playbackGeneration += 1
        scheduledClipCountStillPlaying = 0
        if hasConnectedPlaybackPlayerNode {
            // Stopping the player node also drops every clip queued on it.
            playbackPlayerNode.stop()
        }
    }

    // MARK: - Synthesis

    private func synthesizeSamples(forTextChunk textChunk: String) async throws -> [Float] {
        try await ensureModelIsLoaded()
        try Task.checkCancellation()

        let synthesisStartDate = Date()
        let synthesisResult = try await kokoroManager.synthesizeDetailed(text: textChunk)
        let synthesisDurationMilliseconds = Int(Date().timeIntervalSince(synthesisStartDate) * 1000)
        let audioDurationSeconds = Double(synthesisResult.samples.count) / Double(synthesisResult.sampleRate)
        print("🔊 Kokoro TTS: \(String(format: "%.1f", audioDurationSeconds))s of audio in \(synthesisDurationMilliseconds)ms for \"\(textChunk.prefix(40))\"")
        return synthesisResult.samples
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

    // MARK: - Gapless Clip Playback

    /// Queues one synthesized sentence on the player node. Queued clips play
    /// back to back, so the next sentence starts as soon as this one ends.
    private func schedulePlayback(ofSamples synthesizedSamples: [Float]) throws {
        guard !synthesizedSamples.isEmpty else { return }

        try startPlaybackAudioEngineIfNeeded()

        let sampleCount = synthesizedSamples.count
        guard let clipAudioBuffer = AVAudioPCMBuffer(
            pcmFormat: kokoroOutputAudioFormat,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ), let clipChannelSamples = clipAudioBuffer.floatChannelData?[0] else {
            return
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
    }

    private func handleScheduledClipFinishedPlaying(generationWhenScheduled: Int) {
        guard generationWhenScheduled == playbackGeneration else { return }
        scheduledClipCountStillPlaying = max(0, scheduledClipCountStillPlaying - 1)

        // Pause the engine between replies so the audio hardware isn't kept
        // busy (and the Mac awake) while Clicky is silent.
        if !isPlaying && playbackAudioEngine.isRunning {
            playbackAudioEngine.pause()
        }
    }

    private func startPlaybackAudioEngineIfNeeded() throws {
        if !hasConnectedPlaybackPlayerNode {
            playbackAudioEngine.attach(playbackPlayerNode)
            playbackAudioEngine.connect(
                playbackPlayerNode,
                to: playbackAudioEngine.mainMixerNode,
                format: kokoroOutputAudioFormat
            )
            hasConnectedPlaybackPlayerNode = true
        }

        // The engine also stops by itself when the output device changes
        // (e.g. headphones plugged in), so this restarts it in that case too.
        if !playbackAudioEngine.isRunning {
            playbackAudioEngine.prepare()
            try playbackAudioEngine.start()
        }
    }
}

/// One spoken reply. Text is pushed in as the chat reply streams, split into
/// sentences, and each sentence is synthesized and queued for playback in
/// order by a single worker task, so sentence two is synthesized while
/// sentence one is playing.
@MainActor
final class KokoroSpeechStream: BuddySpeechStream {
    private var sentenceChunker = SpokenSentenceChunker()
    private let textChunkContinuation: AsyncStream<String>.Continuation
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
        playSynthesizedSamples: @escaping ([Float]) throws -> Void,
        onFirstAudioStarted: @escaping () -> Void
    ) {
        self.onFirstAudioStarted = onFirstAudioStarted

        let (textChunkStream, textChunkContinuation) = AsyncStream<String>.makeStream()
        self.textChunkContinuation = textChunkContinuation

        synthesisWorkerTask = Task { [weak self] in
            for await textChunk in textChunkStream {
                if Task.isCancelled { break }
                do {
                    let synthesizedSamples = try await synthesizeSamplesForTextChunk(textChunk)
                    // The user may have pressed push-to-talk again while this
                    // sentence was being synthesized; don't play it then.
                    try Task.checkCancellation()
                    try playSynthesizedSamples(synthesizedSamples)
                    self?.markFirstAudioStartedIfNeeded()
                } catch is CancellationError {
                    break
                } catch {
                    // Skip this sentence and keep speaking the rest.
                    print("⚠️ Kokoro TTS: could not speak \"\(textChunk.prefix(40))\": \(error)")
                    self?.mostRecentSynthesisError = error
                }
            }
            self?.markFinishedProducingAudio()
        }
    }

    func pushText(_ newlyArrivedText: String) {
        for completedTextChunk in sentenceChunker.appendTextAndTakeCompletedChunks(newlyArrivedText) {
            textChunkContinuation.yield(completedTextChunk)
        }
    }

    func finishInput() {
        if let finalTextChunk = sentenceChunker.takeRemainingTextAsFinalChunk() {
            textChunkContinuation.yield(finalTextChunk)
        }
        textChunkContinuation.finish()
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
