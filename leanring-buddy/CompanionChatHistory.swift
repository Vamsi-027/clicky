//
//  CompanionChatHistory.swift
//  leanring-buddy
//
//  The questions asked and the answers Clicky gave, spoken or typed, for
//  the chat at the top of the menu bar panel (TypedQuestionCard.swift) to show and scroll back
//  through. Kept as text only (never screenshots) in
//  ~/Library/Application Support/Clicky/Chat history.json, so past answers
//  are still there after a restart. The model's own memory of the
//  conversation is separate (CompanionManager.conversationHistory, the last
//  ten exchanges, in memory only).
//

import Combine
import Foundation

/// One question and Clicky's answer to it.
struct CompanionChatHistoryEntry: Codable, Identifiable, Equatable {
    enum AnswerState: String, Codable, Equatable {
        /// The answer is still streaming in.
        case answering
        case answered
        /// A newer question, a push-to-talk press or Escape cut it short.
        /// What arrived so far is kept.
        case stopped
        /// The request failed; `answerText` says why.
        case failed
    }

    let id: UUID
    let questionText: String
    let wasTypedInPanel: Bool
    let askedDate: Date
    var answerText: String
    /// For a drawing answer, what was drawn on screen, in the words given
    /// to the model ("circled \"source control\"").
    var drawnOnScreenDescription: String?
    var answerState: AnswerState
}

@MainActor
final class CompanionChatHistoryStore: ObservableObject {
    /// Oldest first, so the panel lists them top to bottom like a chat.
    @Published private(set) var entries: [CompanionChatHistoryEntry] = []

    /// Old answers past this many are dropped from the file.
    static let maximumKeptEntryCount = 100

    private let historyFileURL: URL

    init(historyFileURL: URL = CompanionChatHistoryStore.defaultHistoryFileURL) {
        self.historyFileURL = historyFileURL
        entries = Self.loadEntries(from: historyFileURL)
    }

    /// ~/Library/Application Support/Clicky/Chat history.json
    nonisolated static var defaultHistoryFileURL: URL {
        let applicationSupportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectory
            .appendingPathComponent("Clicky", isDirectory: true)
            .appendingPathComponent("Chat history.json")
    }

    /// Adds a new question with an empty answer and returns its id, which
    /// the answer is filed under as it arrives. An answer still streaming
    /// for an earlier question is marked stopped, since a new question
    /// always cancels the one before.
    @discardableResult
    func addQuestion(_ questionText: String, wasTypedInPanel: Bool) -> UUID {
        markUnfinishedAnswersStopped()
        let newEntry = CompanionChatHistoryEntry(
            id: UUID(),
            questionText: questionText,
            wasTypedInPanel: wasTypedInPanel,
            askedDate: Date(),
            answerText: "",
            drawnOnScreenDescription: nil,
            answerState: .answering
        )
        entries.append(newEntry)
        trimToMaximumEntryCount()
        return newEntry.id
    }

    /// Shows the reply as it streams in. Called with the whole reply so far
    /// each time, so a resend (the user changed the images, or the model
    /// asked for every screen) simply replaces the first try's words.
    func updateAnswerWhileStreaming(forEntryWithIdentifier entryIdentifier: UUID, partialReplyText: String) {
        guard let entryIndex = entries.firstIndex(where: { $0.id == entryIdentifier }) else { return }
        let readableAnswerSoFar = CompanionChatHistoryAnswerText.readableTextSoFar(fromPartialReplyText: partialReplyText)
        guard entries[entryIndex].answerText != readableAnswerSoFar || entries[entryIndex].answerState != .answering else { return }
        entries[entryIndex].answerText = readableAnswerSoFar
        entries[entryIndex].drawnOnScreenDescription = nil
        entries[entryIndex].answerState = .answering
    }

    /// Files the finished answer: the same text that goes into the model's
    /// conversation history (spoken words, plus "(drawn on screen: …)" for
    /// a drawing reply, which is split off and shown on its own line).
    func finishAnswer(forEntryWithIdentifier entryIdentifier: UUID, spokenTextForHistory: String) {
        guard let entryIndex = entries.firstIndex(where: { $0.id == entryIdentifier }) else { return }
        let splitAnswer = CompanionChatHistoryAnswerText.splittingDrawnOnScreenDescription(from: spokenTextForHistory)
        entries[entryIndex].answerText = splitAnswer.answerText
        entries[entryIndex].drawnOnScreenDescription = splitAnswer.drawnOnScreenDescription
        entries[entryIndex].answerState = .answered
        saveEntries()
    }

    /// For questions Clicky handled without a chat answer, like a typed
    /// "watch me…" that starts recording a task.
    func finishAnswer(forEntryWithIdentifier entryIdentifier: UUID, withNoteFromClicky noteFromClicky: String) {
        guard let entryIndex = entries.firstIndex(where: { $0.id == entryIdentifier }) else { return }
        entries[entryIndex].answerText = noteFromClicky
        entries[entryIndex].drawnOnScreenDescription = nil
        entries[entryIndex].answerState = .answered
        saveEntries()
    }

    func markUnfinishedAnswersStopped() {
        var didChangeAnything = false
        for entryIndex in entries.indices where entries[entryIndex].answerState == .answering {
            entries[entryIndex].answerState = .stopped
            didChangeAnything = true
        }
        if didChangeAnything {
            saveEntries()
        }
    }

    /// The request failed: whatever was still answering says why instead.
    func markUnfinishedAnswersFailed(explanation: String) {
        var didChangeAnything = false
        for entryIndex in entries.indices where entries[entryIndex].answerState == .answering {
            entries[entryIndex].answerState = .failed
            entries[entryIndex].answerText = explanation
            entries[entryIndex].drawnOnScreenDescription = nil
            didChangeAnything = true
        }
        if didChangeAnything {
            saveEntries()
        }
    }

    func removeAllEntries() {
        entries.removeAll()
        try? FileManager.default.removeItem(at: historyFileURL)
    }

    // MARK: - Private

    private func trimToMaximumEntryCount() {
        if entries.count > Self.maximumKeptEntryCount {
            entries.removeFirst(entries.count - Self.maximumKeptEntryCount)
        }
    }

    private func saveEntries() {
        do {
            try FileManager.default.createDirectory(
                at: historyFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let jsonEncoder = JSONEncoder()
            jsonEncoder.dateEncodingStrategy = .iso8601
            let historyData = try jsonEncoder.encode(entries)
            try historyData.write(to: historyFileURL, options: .atomic)
        } catch {
            print("💬 Chat history: couldn't save (\(error.localizedDescription))")
        }
    }

    private static func loadEntries(from historyFileURL: URL) -> [CompanionChatHistoryEntry] {
        guard let historyData = try? Data(contentsOf: historyFileURL) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        guard var loadedEntries = try? jsonDecoder.decode([CompanionChatHistoryEntry].self, from: historyData) else {
            print("💬 Chat history: the saved file couldn't be read, starting empty")
            return []
        }
        // An answer that was streaming when Clicky quit never finished.
        for entryIndex in loadedEntries.indices where loadedEntries[entryIndex].answerState == .answering {
            loadedEntries[entryIndex].answerState = .stopped
        }
        return Array(loadedEntries.suffix(maximumKeptEntryCount))
    }
}

/// Turns a model reply into words to show in the panel: the spoken words of
/// a plain reply or of a ```draw reply's say(...) lines, without tags,
/// links or drawing calls.
enum CompanionChatHistoryAnswerText {
    /// The readable part of a reply that is still streaming. Only complete
    /// lines of a drawing block are used, so a half-written call never
    /// shows up as text.
    static func readableTextSoFar(fromPartialReplyText partialReplyText: String) -> String {
        guard let drawingBlockFenceRange = partialReplyText.range(of: "```") else {
            return SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: partialReplyText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let textBeforeDrawingBlock = String(partialReplyText[..<drawingBlockFenceRange.lowerBound])
        var readableParts: [String] = [
            SpeakableReplyText.speakableText(fromReplyText: textBeforeDrawingBlock)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        ]

        // Everything after the opening fence, minus the fence's own line
        // ("```draw"), and minus the last line if it hasn't ended yet.
        let textAfterFence = partialReplyText[drawingBlockFenceRange.upperBound...]
        var drawingBlockLines = textAfterFence.components(separatedBy: "\n")
        if !drawingBlockLines.isEmpty {
            drawingBlockLines.removeFirst()
        }
        if !textAfterFence.hasSuffix("\n"), !drawingBlockLines.isEmpty {
            drawingBlockLines.removeLast()
        }

        for drawingBlockLine in drawingBlockLines {
            let trimmedDrawingBlockLine = drawingBlockLine.trimmingCharacters(in: .whitespaces)
            // The closing fence ends the block; anything after it is not
            // part of the answer's words.
            if trimmedDrawingBlockLine.hasPrefix("```") { break }
            // A storyboard beat's words are what is said for it.
            if let beatSpokenText = ScreenDrawingStoryBeat.spokenText(ofScriptLine: trimmedDrawingBlockLine) {
                readableParts.append(beatSpokenText)
                continue
            }
            switch ScreenDrawingLineParser.parse(trimmedDrawingBlockLine) {
            case .command(.say(let spokenText), _):
                readableParts.append(spokenText)
            case .prose(let proseText):
                readableParts.append(proseText)
            default:
                continue
            }
        }

        return readableParts
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Splits "words (drawn on screen: circled \"x\", pointed at \"y\")"
    /// into the words and the description of the marks.
    static func splittingDrawnOnScreenDescription(from spokenTextForHistory: String) -> (answerText: String, drawnOnScreenDescription: String?) {
        let drawnOnScreenOpening = " (drawn on screen: "
        guard spokenTextForHistory.hasSuffix(")"),
              let openingRange = spokenTextForHistory.range(of: drawnOnScreenOpening, options: .backwards) else {
            return (spokenTextForHistory.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let answerText = String(spokenTextForHistory[..<openingRange.lowerBound])
        let drawnOnScreenDescription = String(spokenTextForHistory[openingRange.upperBound...].dropLast())
        return (
            answerText.trimmingCharacters(in: .whitespacesAndNewlines),
            drawnOnScreenDescription.isEmpty ? nil : drawnOnScreenDescription
        )
    }
}
