//
//  ScreenContextDecider.swift
//  leanring-buddy
//
//  Decides, on the Mac, what part of the user's screen a spoken question
//  needs: nothing, the screen under the cursor, one window, or every
//  display. HeyClicky (and Clicky before this) uploaded every display on
//  every question, even "who is Virat Kohli". Sending only what's needed
//  keeps unrelated windows private, uploads less and gets to the first
//  spoken word sooner.
//
//  Three steps, all on device and needing no trained model:
//  1. Rules for the obvious cases ("both screens", "my screen", an app
//     named out loud).
//  2. ScreenContextIntentClassifier: compares the question with short
//     example questions using Apple's built-in sentence embedding (part of
//     macOS) and picks the closest group.
//  3. Window scoring: picks the window the user is working in.
//  When unsure, it sends the screen under the cursor. The reply can still
//  ask for more with [NEED_SCREEN].
//

import CoreGraphics
import Foundation
import NaturalLanguage

/// What kind of screen context a question needs.
enum ScreenContextIntent: String, CaseIterable {
    /// General knowledge, chit-chat: no screenshot.
    case noScreen
    /// About what's on screen in general: the whole screen under the cursor.
    case cursorScreen
    /// About the thing the user is working in: just that window.
    case oneWindow
    /// About more than one display: every display.
    case allScreens
}

/// One image to send.
enum ScreenContextTarget {
    case wholeDisplay(displayIndex: Int)
    case singleWindow(ScreenContextVisibleWindow)
    /// A sharp close-up of the area the user highlighted with the mouse.
    case highlightedArea(displayIndex: Int, areaInDisplayPointsTopLeftOrigin: CGRect)
}

struct ScreenContextDecision {
    /// Empty means no screenshot is sent.
    let targets: [ScreenContextTarget]
    /// True when less than every full display is sent, so the reply is
    /// allowed to ask for the full screens with [NEED_SCREEN].
    let sendsLessThanEveryFullDisplay: Bool
    /// Short explanation printed to the console, for tuning.
    let reasonForLogs: String
}

/// The closest example group for a question, with the similarity scores
/// so the caller can tell a confident answer from a close call.
struct ScreenContextIntentClassification {
    let intent: ScreenContextIntent
    let bestSimilarity: Double
    let runnerUpSimilarity: Double

    var marginOverRunnerUp: Double { bestSimilarity - runnerUpSimilarity }
}

/// Picks the example group a question is closest to in meaning. "Closeness"
/// comes from NLEmbedding.sentenceEmbedding, which turns a sentence into a
/// list of numbers where sentences with similar meaning get similar numbers.
/// No training: improving it means adding example phrases below.
final class ScreenContextIntentClassifier {
    /// Short, lowercase example questions for each intent. The question is
    /// compared with every example and each intent is scored by its closest
    /// few examples.
    static let examplePhrasesByIntent: [ScreenContextIntent: [String]] = [
        .noScreen: [
            "who is virat kohli",
            "what's the capital of australia",
            "tell me a joke",
            "how many ounces are in a cup",
            "what's the weather usually like in tokyo in march",
            "explain how black holes form",
            "who won the cricket world cup in 2011",
            "convert thirty celsius to fahrenheit",
            "what does photosynthesis mean",
            "give me a name for my startup",
            "how do i make cold brew coffee",
            "what year did the berlin wall fall",
            "translate good morning into spanish",
            "recommend a good book about habits",
            "how far is the moon from earth",
            "what's the difference between a virus and bacteria",
            "suggest a movie for tonight",
            "how do you say thank you in japanese"
        ],
        .cursorScreen: [
            "what's on my screen",
            "what am i looking at",
            "can you see my screen",
            "where should i click",
            "what do you think of this",
            "is this right",
            "where's the export button",
            "how do i do this in this app",
            "help me with what i'm doing",
            "point at the settings",
            "where is the save button",
            "what am i doing wrong here",
            "which one should i pick",
            "what's this icon",
            "how do i turn this off",
            "where do i find the menu for this"
        ],
        .oneWindow: [
            "summarize this article",
            "what does this error mean",
            "fix this code",
            "explain this function",
            "what should i reply to this email",
            "proofread this paragraph",
            "what is this page about",
            "summarize this document",
            "is there a bug in this code",
            "what does this chart show",
            "translate this text",
            "rewrite this message so it sounds nicer",
            "what's wrong with my spreadsheet formula",
            "explain this slide"
        ],
        .allScreens: [
            "compare my two screens",
            "what's on my other monitor",
            "look at both screens",
            "compare the windows on each display",
            "what's on the second screen",
            "check all my monitors",
            "is the thing on my left screen the same as this one",
            "what's on the other display"
        ]
    ]

    /// How many of the closest examples are averaged per intent. Averaging a
    /// few instead of taking the single closest makes one odd example matter less.
    private static let closestExamplesAveragedPerIntent = 3

    private var sentenceEmbedding: NLEmbedding?
    private var exampleVectorsByIntent: [ScreenContextIntent: [[Double]]] = [:]
    private var hasAttemptedPreparation = false

    /// Loads the embedding and embeds every example once. Cheap enough to
    /// run at launch; called again lazily if launch didn't get to it.
    func prepareIfNeeded() {
        guard !hasAttemptedPreparation else { return }
        hasAttemptedPreparation = true

        let preparationStartDate = Date()
        guard let loadedSentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english) else {
            print("⚠️ Screen decision: Apple's English sentence embedding isn't available, falling back to rules only")
            return
        }
        sentenceEmbedding = loadedSentenceEmbedding

        for (intent, examplePhrases) in Self.examplePhrasesByIntent {
            exampleVectorsByIntent[intent] = examplePhrases.compactMap { examplePhrase in
                loadedSentenceEmbedding.vector(for: examplePhrase)
            }
        }
        let preparationMilliseconds = Int(Date().timeIntervalSince(preparationStartDate) * 1000)
        print("🖼️ Screen decision: embedded example phrases in \(preparationMilliseconds) ms")
    }

    /// Returns the closest intent among `allowedIntents`, or nil if the
    /// embedding is unavailable or couldn't embed the question.
    func classify(transcript: String, allowedIntents: Set<ScreenContextIntent>) -> ScreenContextIntentClassification? {
        prepareIfNeeded()
        guard let sentenceEmbedding,
              let questionVector = sentenceEmbedding.vector(for: Self.normalizedForComparison(transcript)) else {
            return nil
        }

        var averageSimilarityByIntent: [(intent: ScreenContextIntent, averageSimilarity: Double)] = []
        for intent in ScreenContextIntent.allCases where allowedIntents.contains(intent) {
            guard let exampleVectors = exampleVectorsByIntent[intent], !exampleVectors.isEmpty else { continue }
            let closestSimilarities = exampleVectors
                .map { exampleVector in Self.cosineSimilarity(questionVector, exampleVector) }
                .sorted(by: >)
                .prefix(Self.closestExamplesAveragedPerIntent)
            let averageSimilarity = closestSimilarities.reduce(0, +) / Double(closestSimilarities.count)
            averageSimilarityByIntent.append((intent, averageSimilarity))
        }

        let rankedIntents = averageSimilarityByIntent.sorted { $0.averageSimilarity > $1.averageSimilarity }
        guard let bestIntent = rankedIntents.first else { return nil }
        let runnerUpSimilarity = rankedIntents.count > 1 ? rankedIntents[1].averageSimilarity : -1

        return ScreenContextIntentClassification(
            intent: bestIntent.intent,
            bestSimilarity: bestIntent.averageSimilarity,
            runnerUpSimilarity: runnerUpSimilarity
        )
    }

    /// Lowercased, punctuation stripped, so "What's THIS?" and "what's this"
    /// compare the same way the examples are written.
    static func normalizedForComparison(_ transcript: String) -> String {
        let lowercasedTranscript = transcript.lowercased()
        let keptCharacters = lowercasedTranscript.unicodeScalars.filter { unicodeScalar in
            CharacterSet.alphanumerics.contains(unicodeScalar)
                || CharacterSet.whitespaces.contains(unicodeScalar)
                || unicodeScalar == "'"
        }
        return String(keptCharacters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cosineSimilarity(_ firstVector: [Double], _ secondVector: [Double]) -> Double {
        guard firstVector.count == secondVector.count, !firstVector.isEmpty else { return 0 }
        var dotProduct = 0.0
        var firstVectorSquaredLength = 0.0
        var secondVectorSquaredLength = 0.0
        for componentIndex in 0..<firstVector.count {
            dotProduct += firstVector[componentIndex] * secondVector[componentIndex]
            firstVectorSquaredLength += firstVector[componentIndex] * firstVector[componentIndex]
            secondVectorSquaredLength += secondVector[componentIndex] * secondVector[componentIndex]
        }
        let lengthProduct = firstVectorSquaredLength.squareRoot() * secondVectorSquaredLength.squareRoot()
        return lengthProduct > 0 ? dotProduct / lengthProduct : 0
    }
}

final class ScreenContextDecider {
    let intentClassifier = ScreenContextIntentClassifier()

    /// The screenshot is skipped only when "no screen" beats the next best
    /// intent by at least this much. A wrong skip ("I can't see your screen")
    /// is worse than a wasted upload, so this errs toward sending.
    /// Starting value: tune it with the 40-question test, using the scores
    /// printed in the console.
    static let minimumMarginToSkipScreen = 0.03

    /// A window that is more than this much hidden behind other windows is
    /// not cropped; its whole display is sent instead.
    static let maximumCoveredFractionForWindowCrop: CGFloat = 0.3

    /// Mentions of another display or several displays.
    private static let multipleScreensPattern =
        #"\b(both|all|two|other|second|left|right|each|every)( of)?( my)? (screens?|monitors?|displays?)\b"#

    /// Asking about the whole screen rather than one thing on it.
    private static let wholeScreenPattern =
        #"\b(my|the|this|whole|entire|full) (screen|display|monitor)\b|\blook at my\b|\bcan you see\b"#

    /// Words that point at something visible. When present, "no screen" is
    /// not an option. "that" and "those" are left out on purpose: they are
    /// too common in plain questions ("a word that means happy"), so the
    /// example-phrase comparison handles them instead.
    private static let pointingWordPattern =
        #"\b(this|these|here)\b"#

    func decide(transcript: String, snapshot: ScreenContextSnapshot) -> ScreenContextDecision {
        let lowercasedTranscript = transcript.lowercased()
        let displayCount = snapshot.capturedDisplays.count
        let cursorDisplayIndex = snapshot.cursorDisplayIndex
        let everyFullDisplay = (0..<displayCount).map { displayIndex in
            ScreenContextTarget.wholeDisplay(displayIndex: displayIndex)
        }
        let cursorFullDisplay = [ScreenContextTarget.wholeDisplay(displayIndex: cursorDisplayIndex)]

        // Rule: asks about another display or several.
        if Self.matches(Self.multipleScreensPattern, in: lowercasedTranscript) {
            return makeDecision(targets: everyFullDisplay, displayCount: displayCount, reasonForLogs: "rule: mentions several or other screens")
        }

        let mentionsWholeScreen = Self.matches(Self.wholeScreenPattern, in: lowercasedTranscript)
        let hasPointingWord = Self.matches(Self.pointingWordPattern, in: lowercasedTranscript)

        // Rule: an app with a visible window was named ("what did Priya say in Slack").
        let namedWindows = topWindowsOfApplicationsNamed(in: lowercasedTranscript, visibleWindows: snapshot.visibleWindows)
        if !namedWindows.isEmpty {
            var targets = namedWindows.map { namedWindow in target(for: namedWindow) }
            // "Compare this with what's in Slack" needs the screen they're on too.
            if mentionsWholeScreen || hasPointingWord {
                targets.insert(contentsOf: cursorFullDisplay, at: 0)
            }
            let namedApplicationNames = namedWindows.map(\.owningApplicationName).joined(separator: ", ")
            return makeDecision(targets: targets, displayCount: displayCount, reasonForLogs: "rule: named \(namedApplicationNames)")
        }

        // Rule: asks about the screen as a whole.
        if mentionsWholeScreen {
            return makeDecision(targets: cursorFullDisplay, displayCount: displayCount, reasonForLogs: "rule: mentions the screen")
        }

        // Example-phrase comparison.
        var allowedIntents = Set(ScreenContextIntent.allCases)
        if hasPointingWord {
            allowedIntents.remove(.noScreen)
        }
        guard let classification = intentClassifier.classify(transcript: transcript, allowedIntents: allowedIntents) else {
            return makeDecision(targets: cursorFullDisplay, displayCount: displayCount, reasonForLogs: "classifier unavailable, sending cursor screen")
        }

        let scoresForLogs = "\(classification.intent.rawValue) best=\(String(format: "%.3f", classification.bestSimilarity)) margin=\(String(format: "%.3f", classification.marginOverRunnerUp))"

        switch classification.intent {
        case .noScreen:
            if classification.marginOverRunnerUp >= Self.minimumMarginToSkipScreen {
                return makeDecision(targets: [], displayCount: displayCount, reasonForLogs: "classifier: \(scoresForLogs)")
            }
            return makeDecision(targets: cursorFullDisplay, displayCount: displayCount, reasonForLogs: "classifier unsure, sending cursor screen: \(scoresForLogs)")
        case .cursorScreen:
            return makeDecision(targets: cursorFullDisplay, displayCount: displayCount, reasonForLogs: "classifier: \(scoresForLogs)")
        case .allScreens:
            return makeDecision(targets: everyFullDisplay, displayCount: displayCount, reasonForLogs: "classifier: \(scoresForLogs)")
        case .oneWindow:
            if let workingWindow = windowTheUserIsWorkingIn(visibleWindows: snapshot.visibleWindows) {
                return makeDecision(targets: [target(for: workingWindow)], displayCount: displayCount, reasonForLogs: "classifier: \(scoresForLogs), window: \(workingWindow.owningApplicationName)")
            }
            return makeDecision(targets: cursorFullDisplay, displayCount: displayCount, reasonForLogs: "classifier: \(scoresForLogs), no clear window, sending cursor screen")
        }
    }

    /// Every display, full, in display order. Used for the "Always send all
    /// my screens" setting and when the reply asks for more with [NEED_SCREEN].
    static func everyFullDisplayDecision(snapshot: ScreenContextSnapshot, reasonForLogs: String) -> ScreenContextDecision {
        let everyFullDisplay = (0..<snapshot.capturedDisplays.count).map { displayIndex in
            ScreenContextTarget.wholeDisplay(displayIndex: displayIndex)
        }
        return ScreenContextDecision(targets: everyFullDisplay, sendsLessThanEveryFullDisplay: false, reasonForLogs: reasonForLogs)
    }

    /// Only the display the mouse is on, in full. Used for the next step of
    /// a walkthrough, where the user just clicked (a menu or dialog that
    /// opened is on that display, but not always inside one window).
    static func cursorDisplayDecision(snapshot: ScreenContextSnapshot, reasonForLogs: String) -> ScreenContextDecision {
        return ScreenContextDecision(
            targets: [.wholeDisplay(displayIndex: snapshot.cursorDisplayIndex)],
            sendsLessThanEveryFullDisplay: snapshot.capturedDisplays.count > 1,
            reasonForLogs: reasonForLogs
        )
    }

    // MARK: - Highlight

    /// The close-up always shows at least this much around the highlight,
    /// so a tiny circle still includes enough surrounding context.
    private static let minimumHighlightCloseUpSizeInPoints: CGFloat = 240

    /// When the user highlighted something: the display they marked (the
    /// trail is drawn into it) plus a full-resolution close-up of the marked
    /// area, instead of HeyClicky's every-display-with-no-crop. With
    /// `alsoSendEveryDisplay` (the "Always send all my screens" setting),
    /// every display plus the close-up. Nil if the marked display wasn't
    /// captured.
    static func highlightDecision(
        snapshot: ScreenContextSnapshot,
        screenHighlightGesture: ScreenHighlightGesture,
        alsoSendEveryDisplay: Bool
    ) -> ScreenContextDecision? {
        let highlightedDisplayCenter = CGPoint(
            x: screenHighlightGesture.displayFrameInAppKitCoordinates.midX,
            y: screenHighlightGesture.displayFrameInAppKitCoordinates.midY
        )
        guard let highlightedDisplayIndex = snapshot.capturedDisplays.firstIndex(where: { capturedDisplay in
            capturedDisplay.displayFrameInAppKitCoordinates.contains(highlightedDisplayCenter)
        }) else { return nil }

        let displaySizeInPoints = snapshot.capturedDisplays[highlightedDisplayIndex].displayFrameInAppKitCoordinates.size
        let closeUpArea = paddedCloseUpArea(
            around: screenHighlightGesture.markedAreaInDisplayPointsTopLeftOrigin,
            displaySizeInPoints: displaySizeInPoints
        )
        let closeUpTarget = ScreenContextTarget.highlightedArea(
            displayIndex: highlightedDisplayIndex,
            areaInDisplayPointsTopLeftOrigin: closeUpArea
        )

        if alsoSendEveryDisplay {
            let everyFullDisplay = (0..<snapshot.capturedDisplays.count).map { displayIndex in
                ScreenContextTarget.wholeDisplay(displayIndex: displayIndex)
            }
            return ScreenContextDecision(
                targets: everyFullDisplay + [closeUpTarget],
                sendsLessThanEveryFullDisplay: false,
                reasonForLogs: "highlight, with \"Always send all my screens\" on"
            )
        }

        return ScreenContextDecision(
            targets: [.wholeDisplay(displayIndex: highlightedDisplayIndex), closeUpTarget],
            sendsLessThanEveryFullDisplay: snapshot.capturedDisplays.count > 1,
            reasonForLogs: "rule: highlight"
        )
    }

    /// Adds 15% (at least 40 points) on every side, grows to the minimum
    /// close-up size around the same center, and keeps it on the display.
    private static func paddedCloseUpArea(around markedArea: CGRect, displaySizeInPoints: CGSize) -> CGRect {
        let horizontalPadding = max(40, markedArea.width * 0.15)
        let verticalPadding = max(40, markedArea.height * 0.15)
        var closeUpArea = markedArea.insetBy(dx: -horizontalPadding, dy: -verticalPadding)

        if closeUpArea.width < minimumHighlightCloseUpSizeInPoints {
            closeUpArea = closeUpArea.insetBy(dx: -(minimumHighlightCloseUpSizeInPoints - closeUpArea.width) / 2, dy: 0)
        }
        if closeUpArea.height < minimumHighlightCloseUpSizeInPoints {
            closeUpArea = closeUpArea.insetBy(dx: 0, dy: -(minimumHighlightCloseUpSizeInPoints - closeUpArea.height) / 2)
        }

        let displayBounds = CGRect(origin: .zero, size: displaySizeInPoints)
        let clippedCloseUpArea = closeUpArea.intersection(displayBounds)
        return clippedCloseUpArea.isNull ? displayBounds : clippedCloseUpArea
    }

    // MARK: - Window Scoring

    /// Scores each window: +2 for the top window of the app in front (where
    /// typing goes), +1 if the mouse is over it. The window must score at
    /// least 2 and beat the runner-up by at least 1, otherwise there's no
    /// clear answer and the caller sends the whole screen.
    private func windowTheUserIsWorkingIn(visibleWindows: [ScreenContextVisibleWindow]) -> ScreenContextVisibleWindow? {
        let scoredWindows = visibleWindows.map { visibleWindow -> (window: ScreenContextVisibleWindow, score: Int) in
            var score = 0
            if visibleWindow.isFrontmostApplicationTopWindow { score += 2 }
            if visibleWindow.isUnderMouseCursor { score += 1 }
            return (visibleWindow, score)
        }.sorted { $0.score > $1.score }

        guard let bestScoredWindow = scoredWindows.first, bestScoredWindow.score >= 2 else { return nil }
        let runnerUpScore = scoredWindows.count > 1 ? scoredWindows[1].score : 0
        guard bestScoredWindow.score - runnerUpScore >= 1 else { return nil }
        return bestScoredWindow.window
    }

    /// For each app whose name is said out loud right after a word like
    /// "in", "on", "from" or "my" ("what did Priya say in Slack", "summarize
    /// my Notes"), returns that app's frontmost visible window. At most two
    /// apps. The leading word is required because many app names are plain
    /// English words: "what are messages in kafka" must not send the
    /// Messages window. Names shorter than three letters are ignored.
    private func topWindowsOfApplicationsNamed(
        in lowercasedTranscript: String,
        visibleWindows: [ScreenContextVisibleWindow]
    ) -> [ScreenContextVisibleWindow] {
        var namedWindows: [ScreenContextVisibleWindow] = []
        var alreadyNamedApplicationNames: Set<String> = []

        for visibleWindow in visibleWindows {
            let lowercasedApplicationName = visibleWindow.owningApplicationName.lowercased()
            guard lowercasedApplicationName.count >= 3,
                  !alreadyNamedApplicationNames.contains(lowercasedApplicationName) else { continue }
            let applicationNamePattern = #"\b(in|on|from|inside|my) "#
                + NSRegularExpression.escapedPattern(for: lowercasedApplicationName)
                + #"\b"#
            if Self.matches(applicationNamePattern, in: lowercasedTranscript) {
                alreadyNamedApplicationNames.insert(lowercasedApplicationName)
                namedWindows.append(visibleWindow)
            }
            if namedWindows.count == 2 { break }
        }
        return namedWindows
    }

    /// Crops to the window unless it's mostly covered by other windows, in
    /// which case its whole display is sent.
    /// A window left out of the capture (never send list, private window)
    /// would crop to nothing but a box, so its display is sent instead.
    private func target(for visibleWindow: ScreenContextVisibleWindow) -> ScreenContextTarget {
        if visibleWindow.isLeftOutOfCapture
            || visibleWindow.fractionCoveredByWindowsInFront > Self.maximumCoveredFractionForWindowCrop {
            return .wholeDisplay(displayIndex: visibleWindow.displayIndex)
        }
        return .singleWindow(visibleWindow)
    }

    // MARK: - Helpers

    /// Removes duplicates (a window whose display is already sent whole) and
    /// works out whether less than every full display is being sent.
    private func makeDecision(targets: [ScreenContextTarget], displayCount: Int, reasonForLogs: String) -> ScreenContextDecision {
        var wholeDisplayIndexesAlreadyAdded: Set<Int> = []
        for target in targets {
            if case .wholeDisplay(let displayIndex) = target {
                wholeDisplayIndexesAlreadyAdded.insert(displayIndex)
            }
        }

        var deduplicatedTargets: [ScreenContextTarget] = []
        var wholeDisplayIndexesInResult: Set<Int> = []
        for target in targets {
            switch target {
            case .wholeDisplay(let displayIndex):
                guard !wholeDisplayIndexesInResult.contains(displayIndex) else { continue }
                wholeDisplayIndexesInResult.insert(displayIndex)
                deduplicatedTargets.append(target)
            case .singleWindow(let visibleWindow):
                guard !wholeDisplayIndexesAlreadyAdded.contains(visibleWindow.displayIndex) else { continue }
                deduplicatedTargets.append(target)
            case .highlightedArea:
                deduplicatedTargets.append(target)
            }
        }

        let sendsEveryFullDisplay = deduplicatedTargets.count == displayCount
            && wholeDisplayIndexesInResult.count == displayCount
        return ScreenContextDecision(
            targets: deduplicatedTargets,
            sendsLessThanEveryFullDisplay: !sendsEveryFullDisplay,
            reasonForLogs: reasonForLogs
        )
    }

    private static func matches(_ regularExpressionPattern: String, in text: String) -> Bool {
        return text.range(of: regularExpressionPattern, options: .regularExpression) != nil
    }
}
