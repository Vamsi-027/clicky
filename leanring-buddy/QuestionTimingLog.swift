//
//  QuestionTimingLog.swift
//  leanring-buddy
//
//  Where the time goes between letting go of the push-to-talk keys and
//  hearing Clicky's first word, one line per question in the console.
//  The idea comes from Freefall's per-stage clocks
//  (https://github.com/walidboulanouar/freefall, MIT): measure every stage
//  from the end of speech, so a speed change can be checked with numbers
//  instead of a feeling.
//
//  Example:
//  ⏱️ Timing (ms after letting go): transcript 410, screens captured 190,
//     screen decision 430, secrets check 620, request sent 650,
//     first reply text 1840, first voice 2210
//

import Foundation

@MainActor
final class QuestionTimingLog {

    /// When the clock started: letting go of the push-to-talk keys, or
    /// pressing Return on a typed question.
    let startDate: Date
    /// What started the clock, for the summary line.
    let startDescription: String

    private var stageNamesAndMillisecondsAfterStart: [(stageName: String, millisecondsAfterStart: Int)] = []
    private(set) var hasPrintedSummary = false

    init(startDescription: String, startDate: Date = Date()) {
        self.startDescription = startDescription
        self.startDate = startDate
    }

    /// Notes that a stage finished now. A stage is noted once: the
    /// [NEED_SCREEN] retry or a web search retry keeps the first time.
    func markStageFinished(_ stageName: String) {
        guard !hasPrintedSummary else { return }
        guard !stageNamesAndMillisecondsAfterStart.contains(where: { $0.stageName == stageName }) else { return }
        let millisecondsAfterStart = Int(Date().timeIntervalSince(startDate) * 1000)
        stageNamesAndMillisecondsAfterStart.append((stageName: stageName, millisecondsAfterStart: millisecondsAfterStart))
    }

    func millisecondsAfterStart(ofStage stageName: String) -> Int? {
        stageNamesAndMillisecondsAfterStart.first(where: { $0.stageName == stageName })?.millisecondsAfterStart
    }

    /// Prints every stage in the order it finished, once.
    func printSummaryOnce() {
        guard !hasPrintedSummary, !stageNamesAndMillisecondsAfterStart.isEmpty else { return }
        hasPrintedSummary = true
        print(Self.summaryLine(
            startDescription: startDescription,
            stageNamesAndMillisecondsAfterStart: stageNamesAndMillisecondsAfterStart
        ))
    }

    nonisolated static func summaryLine(
        startDescription: String,
        stageNamesAndMillisecondsAfterStart: [(stageName: String, millisecondsAfterStart: Int)]
    ) -> String {
        let stagesInFinishOrder = stageNamesAndMillisecondsAfterStart.sorted { $0.millisecondsAfterStart < $1.millisecondsAfterStart }
        let stageTexts = stagesInFinishOrder.map { "\($0.stageName) \($0.millisecondsAfterStart)" }
        return "⏱️ Timing (ms after \(startDescription)): " + stageTexts.joined(separator: ", ")
    }
}
