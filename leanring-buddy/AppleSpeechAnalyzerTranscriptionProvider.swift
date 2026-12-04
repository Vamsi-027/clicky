//
//  AppleSpeechAnalyzerTranscriptionProvider.swift
//  leanring-buddy
//
//  On-device transcription provider backed by Apple's SpeechAnalyzer +
//  SpeechTranscriber (macOS 26+). SpeechTranscriber uses Apple's newer
//  speech model, which is more accurate than the older SFSpeechRecognizer
//  model used by AppleSpeechTranscriptionProvider. Audio never leaves the Mac.
//

import AVFoundation
import Foundation
import Speech

struct AppleSpeechAnalyzerTranscriptionProviderError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

@available(macOS 26.0, *)
final class AppleSpeechAnalyzerTranscriptionProvider: BuddyTranscriptionProvider {
    let displayName = "Apple SpeechAnalyzer (on-device)"
    // The legacy fallback below uses SFSpeechRecognizer, which needs the Speech
    // Recognition permission, so keep asking for it on every path.
    let requiresSpeechRecognitionPermission = true
    let isConfigured = true
    let unavailableExplanation: String? = nil

    // Used whenever the newer engine can't run yet: the speech model is still
    // downloading on first launch, this Mac's hardware doesn't support
    // SpeechTranscriber, or the language isn't supported.
    private let legacyAppleSpeechFallbackProvider = AppleSpeechTranscriptionProvider()

    // Set once the speech model for `speechAnalyzerLocale` is installed on disk.
    private var isSpeechAnalyzerModelReadyForUse = false
    private var speechAnalyzerLocale: Locale?

    init() {
        startPreparingSpeechAnalyzerModelInBackground()
    }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard isSpeechAnalyzerModelReadyForUse, let speechAnalyzerLocale else {
            print("🎙️ SpeechAnalyzer: model not ready, using legacy Apple Speech for this recording")
            return try await legacyAppleSpeechFallbackProvider.startStreamingSession(
                keyterms: keyterms,
                onTranscriptUpdate: onTranscriptUpdate,
                onFinalTranscriptReady: onFinalTranscriptReady,
                onError: onError
            )
        }

        do {
            // SpeechTranscriber does not accept contextual strings (keyterms);
            // Apple only supports those on DictationTranscriber, which uses the
            // older model. We trade keyterm biasing for the newer model's accuracy.
            return try await AppleSpeechAnalyzerTranscriptionSession.startSession(
                speechAnalyzerLocale: speechAnalyzerLocale,
                onTranscriptUpdate: onTranscriptUpdate,
                onFinalTranscriptReady: onFinalTranscriptReady,
                onError: onError
            )
        } catch {
            print("⚠️ SpeechAnalyzer: failed to start (\(error.localizedDescription)), using legacy Apple Speech")
            return try await legacyAppleSpeechFallbackProvider.startStreamingSession(
                keyterms: keyterms,
                onTranscriptUpdate: onTranscriptUpdate,
                onFinalTranscriptReady: onFinalTranscriptReady,
                onError: onError
            )
        }
    }

    /// Apple downloads the speech model once per language and shares it across
    /// apps. We start that download at launch so the user doesn't wait on it
    /// while holding the push-to-talk shortcut.
    private func startPreparingSpeechAnalyzerModelInBackground() {
        Task {
            guard await SpeechTranscriber.isAvailable else {
                print("⚠️ SpeechAnalyzer: SpeechTranscriber is not available on this Mac, using legacy Apple Speech")
                return
            }

            guard let supportedLocale = await Self.resolveSupportedSpeechTranscriberLocale() else {
                print("⚠️ SpeechAnalyzer: no supported language for this Mac's locale, using legacy Apple Speech")
                return
            }

            let transcriberUsedOnlyToRequestModelDownload = SpeechTranscriber(
                locale: supportedLocale,
                preset: .transcription
            )

            do {
                if let modelInstallationRequest = try await AssetInventory.assetInstallationRequest(
                    supporting: [transcriberUsedOnlyToRequestModelDownload]
                ) {
                    print("🎙️ SpeechAnalyzer: downloading speech model for \(supportedLocale.identifier)")
                    try await modelInstallationRequest.downloadAndInstall()
                }

                speechAnalyzerLocale = supportedLocale
                isSpeechAnalyzerModelReadyForUse = true
                print("🎙️ SpeechAnalyzer: speech model ready for \(supportedLocale.identifier)")
            } catch {
                print("⚠️ SpeechAnalyzer: speech model download failed (\(error.localizedDescription)), using legacy Apple Speech")
            }
        }
    }

    private static func resolveSupportedSpeechTranscriberLocale() async -> Locale? {
        let preferredLocales = [
            Locale.autoupdatingCurrent,
            Locale(identifier: "en-US")
        ]

        for preferredLocale in preferredLocales {
            if let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: preferredLocale) {
                return supportedLocale
            }
        }

        return nil
    }
}

@available(macOS 26.0, *)
private final class AppleSpeechAnalyzerTranscriptionSession: BuddyStreamingTranscriptionSession {
    // How long BuddyDictationManager waits for the final transcript after
    // key-up before it gives up and uses the latest partial text.
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 2.0

    private let speechAnalyzer: SpeechAnalyzer
    private let speechTranscriber: SpeechTranscriber
    private let analyzerAudioFormat: AVAudioFormat
    private let analyzerInputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    // Created lazily from the first mic buffer, because the mic's format is
    // only known once audio arrives. Only touched from the audio tap thread.
    private var microphoneToAnalyzerAudioConverter: AVAudioConverter?

    // SpeechTranscriber sends two kinds of results: "volatile" guesses that
    // get replaced as more audio arrives, and "final" results that never
    // change. Final text is appended; volatile text is overwritten.
    private var finalizedTranscriptText = ""
    private var volatileTranscriptText = ""

    private var resultsListeningTask: Task<Void, Never>?
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false
    private var hasBeenCancelled = false

    private init(
        speechAnalyzer: SpeechAnalyzer,
        speechTranscriber: SpeechTranscriber,
        analyzerAudioFormat: AVAudioFormat,
        analyzerInputContinuation: AsyncStream<AnalyzerInput>.Continuation,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.speechAnalyzer = speechAnalyzer
        self.speechTranscriber = speechTranscriber
        self.analyzerAudioFormat = analyzerAudioFormat
        self.analyzerInputContinuation = analyzerInputContinuation
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    static func startSession(
        speechAnalyzerLocale: Locale,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> AppleSpeechAnalyzerTranscriptionSession {
        // volatileResults turns on live partial results so the transcript
        // updates while the user is still talking. We skip fastResults (part
        // of the .progressiveTranscription preset) because it lowers accuracy,
        // and the final text is what gets sent to Claude.
        let speechTranscriber = SpeechTranscriber(
            locale: speechAnalyzerLocale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )

        guard let analyzerAudioFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [speechTranscriber]
        ) else {
            throw AppleSpeechAnalyzerTranscriptionProviderError(
                message: "speech analyzer has no compatible audio format."
            )
        }

        // Keep the model loaded for the life of the app so the next
        // push-to-talk press starts transcribing without a reload delay.
        let speechAnalyzerOptions = SpeechAnalyzer.Options(
            priority: .userInitiated,
            modelRetention: .processLifetime
        )
        let speechAnalyzer = SpeechAnalyzer(
            modules: [speechTranscriber],
            options: speechAnalyzerOptions
        )

        let (analyzerInputSequence, analyzerInputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)

        let transcriptionSession = AppleSpeechAnalyzerTranscriptionSession(
            speechAnalyzer: speechAnalyzer,
            speechTranscriber: speechTranscriber,
            analyzerAudioFormat: analyzerAudioFormat,
            analyzerInputContinuation: analyzerInputContinuation,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )

        transcriptionSession.startListeningForTranscriberResults()
        try await speechAnalyzer.start(inputSequence: analyzerInputSequence)

        return transcriptionSession
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard !hasRequestedFinalTranscript, !hasBeenCancelled else { return }
        guard let convertedAudioBuffer = convertMicrophoneBufferToAnalyzerFormat(audioBuffer) else { return }
        analyzerInputContinuation.yield(AnalyzerInput(buffer: convertedAudioBuffer))
    }

    func requestFinalTranscript() {
        guard !hasRequestedFinalTranscript, !hasBeenCancelled else { return }
        hasRequestedFinalTranscript = true

        // Ending the input stream alone does not end the session; the analyzer
        // must be told to finalize so the last spoken words become final
        // results and the results stream terminates.
        analyzerInputContinuation.finish()
        Task {
            do {
                try await speechAnalyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                handleTranscriberError(error)
            }
        }
    }

    func cancel() {
        guard !hasBeenCancelled else { return }
        hasBeenCancelled = true

        analyzerInputContinuation.finish()
        resultsListeningTask?.cancel()
        resultsListeningTask = nil

        let speechAnalyzerToCancel = speechAnalyzer
        Task {
            await speechAnalyzerToCancel.cancelAndFinishNow()
        }
    }

    private func startListeningForTranscriberResults() {
        resultsListeningTask = Task { [weak self, speechTranscriber] in
            do {
                for try await transcriberResult in speechTranscriber.results {
                    guard let self else { return }
                    let resultText = String(transcriberResult.text.characters)

                    if transcriberResult.isFinal {
                        self.finalizedTranscriptText += resultText
                        self.volatileTranscriptText = ""
                    } else {
                        self.volatileTranscriptText = resultText
                    }

                    self.onTranscriptUpdate(self.currentFullTranscriptText())
                }

                // The results stream ends after finalizeAndFinishThroughEndOfInput()
                // has flushed every remaining word.
                self?.deliverFinalTranscriptIfNeeded()
            } catch {
                self?.handleTranscriberError(error)
            }
        }
    }

    private func currentFullTranscriptText() -> String {
        (finalizedTranscriptText + volatileTranscriptText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func handleTranscriberError(_ error: Error) {
        guard !hasBeenCancelled else { return }

        // If the user already released the shortcut and we have words, use
        // them rather than surfacing an error for an otherwise good recording.
        if hasRequestedFinalTranscript && !currentFullTranscriptText().isEmpty {
            deliverFinalTranscriptIfNeeded()
        } else {
            onError(error)
        }
    }

    private func deliverFinalTranscriptIfNeeded() {
        guard !hasDeliveredFinalTranscript, !hasBeenCancelled else { return }
        hasDeliveredFinalTranscript = true
        onFinalTranscriptReady(currentFullTranscriptText())
    }

    /// The mic delivers audio in its hardware format (often 48 kHz float),
    /// but the analyzer only accepts the format it asked for. Feeding the
    /// wrong format fails silently, so every buffer is converted first.
    private func convertMicrophoneBufferToAnalyzerFormat(_ microphoneAudioBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if microphoneAudioBuffer.format == analyzerAudioFormat {
            return microphoneAudioBuffer
        }

        if microphoneToAnalyzerAudioConverter == nil
            || microphoneToAnalyzerAudioConverter?.inputFormat != microphoneAudioBuffer.format {
            microphoneToAnalyzerAudioConverter = AVAudioConverter(
                from: microphoneAudioBuffer.format,
                to: analyzerAudioFormat
            )
        }

        guard let microphoneToAnalyzerAudioConverter else { return nil }

        let sampleRateRatio = analyzerAudioFormat.sampleRate / microphoneAudioBuffer.format.sampleRate
        // Extra room so resampling never truncates the converted audio.
        let convertedFrameCapacity = AVAudioFrameCount(Double(microphoneAudioBuffer.frameLength) * sampleRateRatio) + 1024

        guard let convertedAudioBuffer = AVAudioPCMBuffer(
            pcmFormat: analyzerAudioFormat,
            frameCapacity: convertedFrameCapacity
        ) else {
            return nil
        }

        // AVAudioConverter pulls its input: hand it this buffer once, then
        // report "no data now" so it doesn't keep asking for more.
        var hasSuppliedMicrophoneBuffer = false
        var conversionError: NSError?
        microphoneToAnalyzerAudioConverter.convert(to: convertedAudioBuffer, error: &conversionError) { _, inputStatus in
            if hasSuppliedMicrophoneBuffer {
                inputStatus.pointee = .noDataNow
                return nil
            }

            hasSuppliedMicrophoneBuffer = true
            inputStatus.pointee = .haveData
            return microphoneAudioBuffer
        }

        if let conversionError {
            print("⚠️ SpeechAnalyzer: audio conversion failed: \(conversionError.localizedDescription)")
            return nil
        }

        return convertedAudioBuffer
    }

    deinit {
        analyzerInputContinuation.finish()
        resultsListeningTask?.cancel()
    }
}
