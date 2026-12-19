//
//  TaskRecordingNarration.swift
//  leanring-buddy
//
//  Talking while teaching a task (Show me once, PR 2): while "watch me"
//  records, the microphone stays on and every sentence the user says
//  becomes a note on the step they just did, with no hotkey. Speech is
//  transcribed on this Mac with the same provider as push-to-talk.
//
//  The provider gives one growing transcript per session, so the listener
//  runs one session per sentence: when the words stop changing for a
//  moment (a pause), that session is asked for its final text and a new
//  one takes the audio. Audio is dropped while push-to-talk is held (that
//  speech arrives through push-to-talk already, so it isn't noted twice).
//
//  Clicky doesn't talk while it listens: it would hear itself. The pill
//  shows "Noted: …" instead.
//

import AVFoundation
import Foundation

// MARK: - Rules

nonisolated enum TaskRecordingNarrationRules {

    /// The words stop changing for this long: the sentence is over.
    static let pauseThatEndsANoteInSeconds: TimeInterval = 1.4
    /// A note this long is cut even without a pause.
    static let longestNoteInSeconds: TimeInterval = 20

    /// Sounds that aren't a note on their own.
    static let fillerWords: Set<String> = [
        "um", "uh", "hmm", "mm", "ah", "oh", "er", "erm", "okay", "ok", "so", "and", "yeah", "the"
    ]

    /// The text to save as a note, or nil for silence and filler.
    static func noteText(fromHeardText heardText: String) -> String? {
        let trimmedText = heardText.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmedText
            .lowercased()
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        if words.allSatisfy({ fillerWords.contains($0) }) {
            return nil
        }
        return trimmedText
    }
}

// MARK: - Audio Routing

/// Hands microphone buffers to the current sentence's session. Written
/// from the main actor, read on the audio thread, so it is locked.
nonisolated final class TaskRecordingNarrationAudioRouting: @unchecked Sendable {
    private let lock = NSLock()
    private var currentTranscriptionSession: (any BuddyStreamingTranscriptionSession)?
    private var isIgnoringAudio = false

    func setCurrentTranscriptionSession(_ transcriptionSession: (any BuddyStreamingTranscriptionSession)?) {
        lock.lock()
        currentTranscriptionSession = transcriptionSession
        lock.unlock()
    }

    func setIgnoringAudio(_ shouldIgnoreAudio: Bool) {
        lock.lock()
        isIgnoringAudio = shouldIgnoreAudio
        lock.unlock()
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        lock.lock()
        let transcriptionSession = isIgnoringAudio ? nil : currentTranscriptionSession
        lock.unlock()
        transcriptionSession?.appendAudioBuffer(audioBuffer)
    }
}

// MARK: - Listener

@MainActor
final class TaskRecordingNarrationListener {

    /// One sentence, transcribed by its own session.
    private final class HeardSentence {
        var transcriptionSession: (any BuddyStreamingTranscriptionSession)?
        var latestHeardText = ""
        var hasBeenHandedOn = false
        let startDate = Date()
    }

    /// A sentence was heard (already trimmed, never filler).
    var onNoteHeard: ((String) -> Void)?

    private let transcriptionProvider: any BuddyTranscriptionProvider
    /// Made fresh each time listening starts, for the same reason as
    /// `BuddyDictationManager.audioEngine`: an old engine's microphone
    /// format goes stale when the input changes, and the tap then crashes.
    private var audioEngine = AVAudioEngine()
    private let audioRouting = TaskRecordingNarrationAudioRouting()
    private var currentSentence: HeardSentence?
    private var pauseCheckTask: Task<Void, Never>?
    private var isStartingNextSentence = false
    private(set) var isListening = false

    init(transcriptionProvider: any BuddyTranscriptionProvider) {
        self.transcriptionProvider = transcriptionProvider
    }

    func startListening() async throws {
        guard !isListening else { return }
        isListening = true
        try await startNextSentence()

        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        guard MicrophoneInputFormatCheck.isUsable(sampleRate: inputFormat.sampleRate, channelCount: inputFormat.channelCount) else {
            stopListening()
            throw MicrophoneInputFormatCheck.NoUsableMicrophoneError()
        }
        let audioRouting = self.audioRouting
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { audioBuffer, _ in
            audioRouting.appendAudioBuffer(audioBuffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stopListening()
            throw error
        }
        print("🎬 Task recording: listening the whole time (\(transcriptionProvider.displayName))")
    }

    /// Stops the microphone. A sentence still being said is dropped (the
    /// recording is over).
    func stopListening() {
        guard isListening else { return }
        isListening = false
        pauseCheckTask?.cancel()
        pauseCheckTask = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioRouting.setCurrentTranscriptionSession(nil)
        currentSentence?.transcriptionSession?.cancel()
        currentSentence = nil
        print("🎬 Task recording: stopped listening")
    }

    /// Push-to-talk is held: what's said now comes through push-to-talk,
    /// so the sentence said before it is handed on and audio is dropped
    /// until the shortcut is let go.
    func setPushToTalkHeld(_ isPushToTalkHeld: Bool) {
        guard isListening else { return }
        audioRouting.setIgnoringAudio(isPushToTalkHeld)
        if isPushToTalkHeld {
            Task { await finishCurrentSentenceAndStartNext() }
        }
    }

    // MARK: Sentences

    private func startNextSentence() async throws {
        let heardSentence = HeardSentence()
        let transcriptionSession = try await transcriptionProvider.startStreamingSession(
            keyterms: [],
            onTranscriptUpdate: { [weak self, heardSentence] heardText in
                Task { @MainActor in
                    self?.handleHeardTextUpdate(heardText, in: heardSentence)
                }
            },
            onFinalTranscriptReady: { [weak self, heardSentence] finalText in
                Task { @MainActor in
                    self?.handleFinalText(finalText, in: heardSentence)
                }
            },
            onError: { [weak self, heardSentence] error in
                Task { @MainActor in
                    self?.handleTranscriptionError(error, in: heardSentence)
                }
            }
        )
        heardSentence.transcriptionSession = transcriptionSession
        guard isListening else {
            transcriptionSession.cancel()
            return
        }
        currentSentence = heardSentence
        audioRouting.setCurrentTranscriptionSession(transcriptionSession)
    }

    private func handleHeardTextUpdate(_ heardText: String, in heardSentence: HeardSentence) {
        guard !heardSentence.hasBeenHandedOn else { return }
        heardSentence.latestHeardText = heardText
        guard heardSentence === currentSentence else { return }

        if Date().timeIntervalSince(heardSentence.startDate) > TaskRecordingNarrationRules.longestNoteInSeconds {
            Task { await finishCurrentSentenceAndStartNext() }
            return
        }

        // Each change restarts the pause clock.
        pauseCheckTask?.cancel()
        pauseCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(TaskRecordingNarrationRules.pauseThatEndsANoteInSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finishCurrentSentenceAndStartNext()
        }
    }

    private func handleFinalText(_ finalText: String, in heardSentence: HeardSentence) {
        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            heardSentence.latestHeardText = finalText
        }
        // The provider can end a session on its own (time limits); then a
        // new one takes over the audio.
        let wasCurrentSentence = heardSentence === currentSentence
        handOn(heardSentence)
        if wasCurrentSentence {
            Task { await restartAfterSessionEndedByItself() }
        }
    }

    private func handleTranscriptionError(_ error: Error, in heardSentence: HeardSentence) {
        print("⚠️ Task recording: listening error: \(error.localizedDescription)")
        let wasCurrentSentence = heardSentence === currentSentence
        handOn(heardSentence)
        if wasCurrentSentence {
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await restartAfterSessionEndedByItself()
            }
        }
    }

    private func restartAfterSessionEndedByItself() async {
        guard isListening, !isStartingNextSentence else { return }
        isStartingNextSentence = true
        defer { isStartingNextSentence = false }
        currentSentence = nil
        audioRouting.setCurrentTranscriptionSession(nil)
        do {
            try await startNextSentence()
        } catch {
            print("⚠️ Task recording: couldn't keep listening: \(error.localizedDescription)")
        }
    }

    /// The pause came: a new session takes the audio, and the finished one
    /// is asked for its final text (or its last words are used if that
    /// takes too long).
    private func finishCurrentSentenceAndStartNext() async {
        guard isListening, !isStartingNextSentence,
              let finishedSentence = currentSentence,
              TaskRecordingNarrationRules.noteText(fromHeardText: finishedSentence.latestHeardText) != nil else { return }
        isStartingNextSentence = true
        defer { isStartingNextSentence = false }
        pauseCheckTask?.cancel()
        pauseCheckTask = nil

        do {
            try await startNextSentence()
        } catch {
            print("⚠️ Task recording: couldn't start listening for the next sentence: \(error.localizedDescription)")
            currentSentence = nil
            audioRouting.setCurrentTranscriptionSession(nil)
        }

        guard let finishedSession = finishedSentence.transcriptionSession else {
            handOn(finishedSentence)
            return
        }
        finishedSession.requestFinalTranscript()
        let finalTextWaitInSeconds = max(0.3, finishedSession.finalTranscriptFallbackDelaySeconds)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(finalTextWaitInSeconds * 1_000_000_000))
            self?.handOn(finishedSentence)
        }
    }

    private func handOn(_ heardSentence: HeardSentence) {
        guard !heardSentence.hasBeenHandedOn else { return }
        heardSentence.hasBeenHandedOn = true
        if heardSentence !== currentSentence {
            heardSentence.transcriptionSession?.cancel()
        }
        guard isListening,
              let noteText = TaskRecordingNarrationRules.noteText(fromHeardText: heardSentence.latestHeardText) else { return }
        onNoteHeard?(noteText)
    }
}
