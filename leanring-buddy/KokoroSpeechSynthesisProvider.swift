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

    /// Set once the model has downloaded and loaded.
    var isReadyToSpeak: Bool {
        preparationState == .ready
    }

    private(set) var preparationState: BuddySpeechPreparationState = .notStarted {
        didSet {
            guard preparationState != oldValue else { return }
            onPreparationStateChanged?()
        }
    }

    var onPreparationStateChanged: (() -> Void)?

    /// Set once the downloads are done and the model is loading. Progress
    /// reports still on their way to the main actor are ignored after
    /// that, so the bar doesn't reappear over "Setting it up".
    private var haveVoiceFilesFinishedDownloading = false

    /// The big Core ML models are most of the ~330 MB; the small G2P
    /// (spelling to sounds) files that follow get the last sliver of the bar.
    private static let shareOfDownloadBarForMainModels = 0.95

    // MARK: - Playback

    /// Kokoro outputs 24 kHz mono Float32 samples. The engine's mixer
    /// converts that to whatever the output device uses.
    private let kokoroOutputAudioFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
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
        // Until a download reports progress this is "setting up": on later
        // launches nothing downloads and the load takes well under a second.
        preparationState = .settingUp
        haveVoiceFilesFinishedDownloading = false
        // FluidAudio calls these from its download threads; each report
        // hops to the main actor to move the bar.
        let mainModelsDownloadProgressHandler: ProgressHandler = { downloadProgress in
            Task { @MainActor [weak self] in
                self?.recordDownloadProgress(
                    downloadProgress,
                    barStartFraction: 0,
                    barEndFraction: Self.shareOfDownloadBarForMainModels
                )
            }
        }
        let spellingModelsDownloadProgressHandler: ProgressHandler = { downloadProgress in
            Task { @MainActor [weak self] in
                self?.recordDownloadProgress(
                    downloadProgress,
                    barStartFraction: Self.shareOfDownloadBarForMainModels,
                    barEndFraction: 1
                )
            }
        }

        let newModelLoadingTask = Task<Void, Error> { [weak self] in
            let loadStartDate = Date()

            // `KokoroAneManager.initialize()` downloads whatever is missing
            // but takes no progress callback, so the same downloads run here
            // first, with one, into the same cache folder. `initialize()`
            // then finds every file already there and only loads them.
            try await KokoroAneResourceDownloader.ensureModels(
                variant: .english,
                progressHandler: mainModelsDownloadProgressHandler
            )
            try await KokoroAneResourceDownloader.ensureG2PAssets(
                progressHandler: spellingModelsDownloadProgressHandler
            )

            // This task runs on the main actor (it was started from it);
            // only the downloads above and the load below run elsewhere.
            self?.haveVoiceFilesFinishedDownloading = true
            self?.preparationState = .settingUp
            try await kokoroManager.initialize()
            let loadDurationSeconds = Date().timeIntervalSince(loadStartDate)
            print("🔊 Kokoro TTS: model ready in \(String(format: "%.1f", loadDurationSeconds))s")
        }
        modelLoadingTask = newModelLoadingTask

        do {
            try await newModelLoadingTask.value
            preparationState = .ready
        } catch {
            modelLoadingTask = nil
            preparationState = .failed
            throw error
        }
    }

    /// Turns one FluidAudio progress report into the download bar's state.
    /// Reports hop to the main actor in separate tasks, so they can arrive
    /// out of order: the bar only ever moves forward.
    private func recordDownloadProgress(
        _ downloadProgress: DownloadProgress,
        barStartFraction: Double,
        barEndFraction: Double
    ) {
        guard !haveVoiceFilesFinishedDownloading else { return }
        switch preparationState {
        case .ready, .failed:
            return
        case .notStarted, .settingUp, .downloading:
            break
        }

        if case .compiling = downloadProgress.phase {
            preparationState = .settingUp
            return
        }

        let clampedOperationFraction = min(1, max(0, downloadProgress.fractionCompleted))
        let barFraction = barStartFraction + (barEndFraction - barStartFraction) * clampedOperationFraction
        if case .downloading(let barFractionShownSoFar) = preparationState, barFraction <= barFractionShownSoFar {
            return
        }
        preparationState = .downloading(fractionCompleted: barFraction)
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
            pcmFormat: kokoroOutputAudioFormat,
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

        let clipDurationInSeconds = Double(sampleCount) / kokoroOutputAudioFormat.sampleRate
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
                format: kokoroOutputAudioFormat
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
private struct KokoroSpeechTextChunk {
    let text: String
    let onPlaybackScheduled: ((Date, TimeInterval) -> Void)?
}

/// One spoken reply. Text is pushed in as the chat reply streams, split into
/// sentences, and each sentence is synthesized and queued for playback in
/// order by a single worker task, so sentence two is synthesized while
/// sentence one is playing.
@MainActor
final class KokoroSpeechStream: BuddySpeechStream {
    private var sentenceChunker = SpokenSentenceChunker()
    private let textChunkContinuation: AsyncStream<KokoroSpeechTextChunk>.Continuation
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

        let (textChunkStream, textChunkContinuation) = AsyncStream<KokoroSpeechTextChunk>.makeStream()
        self.textChunkContinuation = textChunkContinuation

        synthesisWorkerTask = Task { [weak self] in
            for await textChunk in textChunkStream {
                if Task.isCancelled { break }
                do {
                    let synthesizedSamples = try await synthesizeSamplesForTextChunk(textChunk.text)
                    // The user may have pressed push-to-talk again while this
                    // sentence was being synthesized; don't play it then.
                    try Task.checkCancellation()
                    let scheduledClipTiming = try playSynthesizedSamples(synthesizedSamples)
                    self?.markFirstAudioStartedIfNeeded()
                    if let onPlaybackScheduled = textChunk.onPlaybackScheduled {
                        if let scheduledClipTiming {
                            onPlaybackScheduled(scheduledClipTiming.playbackStartDate, scheduledClipTiming.playbackDurationInSeconds)
                        } else {
                            onPlaybackScheduled(Date(), KokoroSpeechStream.estimatedSpeakingDuration(of: textChunk.text))
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    // Skip this sentence and keep speaking the rest. A drawing
                    // line still gets its marks, paced to a guessed length.
                    print("⚠️ Kokoro TTS: could not speak \"\(textChunk.text.prefix(40))\": \(error)")
                    self?.mostRecentSynthesisError = error
                    textChunk.onPlaybackScheduled?(Date(), KokoroSpeechStream.estimatedSpeakingDuration(of: textChunk.text))
                }
            }
            self?.markFinishedProducingAudio()
        }
    }

    func pushText(_ newlyArrivedText: String) {
        for completedTextChunk in sentenceChunker.appendTextAndTakeCompletedChunks(newlyArrivedText) {
            textChunkContinuation.yield(KokoroSpeechTextChunk(text: completedTextChunk, onPlaybackScheduled: nil))
        }
    }

    func pushSpokenLine(
        _ spokenLineText: String,
        onLinePlaybackScheduled: @escaping (_ playbackStartDate: Date, _ playbackDurationInSeconds: TimeInterval) -> Void
    ) {
        // Anything pushed before this line is spoken first, in order.
        if let waitingPartialSentence = sentenceChunker.takeRemainingTextAsFinalChunk() {
            textChunkContinuation.yield(KokoroSpeechTextChunk(text: waitingPartialSentence, onPlaybackScheduled: nil))
        }
        let trimmedSpokenLineText = spokenLineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpokenLineText.isEmpty else {
            onLinePlaybackScheduled(Date(), 0)
            return
        }
        // Drawing lines are short (the prompt asks for 6 to 12 words), so
        // each one is synthesized whole. Its marks are paced to its length.
        textChunkContinuation.yield(KokoroSpeechTextChunk(text: trimmedSpokenLineText, onPlaybackScheduled: onLinePlaybackScheduled))
    }

    func finishInput() {
        if let finalTextChunk = sentenceChunker.takeRemainingTextAsFinalChunk() {
            textChunkContinuation.yield(KokoroSpeechTextChunk(text: finalTextChunk, onPlaybackScheduled: nil))
        }
        textChunkContinuation.finish()
    }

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
