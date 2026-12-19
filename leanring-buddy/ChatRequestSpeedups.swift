//
//  ChatRequestSpeedups.swift
//  leanring-buddy
//
//  Two things that make the chat model answer sooner, borrowed from
//  Freefall (https://github.com/walidboulanouar/freefall, MIT, credited in
//  Acknowledgements.txt):
//
//  1. The lowest "thinking" setting each model accepts. Spoken answers are
//     short, and a model that thinks at its default level can spend
//     seconds before the first word. Claude already asks for low effort
//     (ClaudeAPI); this does the same for OpenAI and Gemini.
//  2. Warming the connection when the push-to-talk keys go down, so the
//     TLS handshake is done while the user is still talking instead of
//     after they let go.
//

import Foundation

// MARK: - Thinking settings

/// How much thinking a request asks for.
nonisolated enum ChatRequestThinking: Sendable {
    /// The lowest setting every current model takes (OpenAI "low").
    case usual
    /// The least the model takes (OpenAI "none"), for Do it for me in the
    /// Fast pace: each step is a small choice ("click the next target"),
    /// and reasoning tokens are paid in waiting on every click. Open Voice
    /// Cursor's Quick mode drives with effort none on gpt-6.1-terra.
    case least
}

/// Which thinking setting to send for a model, and which models turned it
/// down (so the next question doesn't fail and retry again).
nonisolated enum ChatModelThinkingSettings {

    /// OpenAI's lowest reasoning effort that every current reasoning model
    /// accepts. Some GPT-6.x models (Sol) reject "none" and "minimal" and
    /// OpenAI's own migration guide says to send "low" instead; their
    /// default is higher. Terra takes "none" (see `openAILeastReasoningEffort`).
    static let openAIReasoningEffort = "low"

    /// OpenAI's "no reasoning" effort, sent for `ChatRequestThinking.least`.
    /// Not every model takes it; one that answers 400 gets "low" instead
    /// for the rest of this launch.
    static let openAILeastReasoningEffort = "none"

    /// The effort to send for a request.
    static func openAIReasoningEffort(for thinking: ChatRequestThinking, model modelIdentifier: String) -> String {
        switch thinking {
        case .usual:
            return openAIReasoningEffort
        case .least:
            return modelRejectsLeastReasoningEffort(modelIdentifier) ? openAIReasoningEffort : openAILeastReasoningEffort
        }
    }

    /// Gemini's fastest thinking setting for a model, or nil to leave the
    /// model's default alone. Ported from Freefall's
    /// `providers/gemini.py` `default_thinking`:
    /// - Gemini 2.x Flash: `thinkingBudget: 0` (no thinking).
    /// - Gemini 3.x Flash: `thinkingLevel: minimal`, except 3.8 and later,
    ///   which reject "minimal" and take "low".
    /// - Gemini 4 models: `thinkingLevel: low`.
    /// - Pro models before 4 keep their defaults.
    static func geminiThinkingConfig(forModel modelIdentifier: String) -> [String: Any]? {
        let lowercasedModelIdentifier = modelIdentifier.lowercased()
        let geminiVersion = geminiMajorAndMinorVersion(of: lowercasedModelIdentifier)

        if geminiVersion.major >= 4 {
            let tagsWithoutThinking = ["live", "image", "tts", "embedding", "decision"]
            if tagsWithoutThinking.contains(where: { lowercasedModelIdentifier.contains($0) }) {
                return nil
            }
            return ["thinkingLevel": "low"]
        }
        guard lowercasedModelIdentifier.contains("flash") else { return nil }
        if geminiVersion.major < 3 {
            return ["thinkingBudget": 0]
        }
        if geminiVersion.major == 3 && geminiVersion.minor >= 8 {
            return ["thinkingLevel": "low"]
        }
        return ["thinkingLevel": "minimal"]
    }

    /// "gemini-3.5-flash-lite" → (3, 5). A name without a version counts
    /// as 2.0, like Freefall.
    static func geminiMajorAndMinorVersion(of lowercasedModelIdentifier: String) -> (major: Int, minor: Int) {
        guard let versionRange = lowercasedModelIdentifier.range(of: #"gemini-(\d+)(\.(\d+))?"#, options: .regularExpression) else {
            return (major: 2, minor: 0)
        }
        let versionText = lowercasedModelIdentifier[versionRange].dropFirst("gemini-".count)
        let versionParts = versionText.split(separator: ".")
        let majorVersion = versionParts.first.flatMap { Int($0) } ?? 2
        let minorVersion = versionParts.count > 1 ? (Int(versionParts[1]) ?? 0) : 0
        return (major: majorVersion, minor: minorVersion)
    }

    /// True when an error reply is about the thinking field itself (an
    /// older non-reasoning model, or a level the model doesn't take), so
    /// the request can be sent again without it.
    static func errorIsAboutThinkingSetting(statusCode: Int, errorText: String) -> Bool {
        guard statusCode == 400 else { return false }
        let lowercasedErrorText = errorText.lowercased()
        return ["reasoning", "thinking", "effort"].contains { lowercasedErrorText.contains($0) }
    }

    // Models that answered 400 to the thinking field during this launch.
    private static let modelsThatRejectThinkingSettingLock = NSLock()
    nonisolated(unsafe) private static var modelsThatRejectThinkingSetting: Set<String> = []

    static func modelRejectsThinkingSetting(_ modelIdentifier: String) -> Bool {
        modelsThatRejectThinkingSettingLock.lock()
        defer { modelsThatRejectThinkingSettingLock.unlock() }
        return modelsThatRejectThinkingSetting.contains(modelIdentifier)
    }

    static func rememberModelRejectsThinkingSetting(_ modelIdentifier: String) {
        modelsThatRejectThinkingSettingLock.lock()
        modelsThatRejectThinkingSetting.insert(modelIdentifier)
        modelsThatRejectThinkingSettingLock.unlock()
    }

    // Models that answered 400 to effort "none" during this launch (they
    // still take "low").
    nonisolated(unsafe) private static var modelsThatRejectLeastReasoningEffort: Set<String> = []

    static func modelRejectsLeastReasoningEffort(_ modelIdentifier: String) -> Bool {
        modelsThatRejectThinkingSettingLock.lock()
        defer { modelsThatRejectThinkingSettingLock.unlock() }
        return modelsThatRejectLeastReasoningEffort.contains(modelIdentifier)
    }

    static func rememberModelRejectsLeastReasoningEffort(_ modelIdentifier: String) {
        modelsThatRejectThinkingSettingLock.lock()
        modelsThatRejectLeastReasoningEffort.insert(modelIdentifier)
        modelsThatRejectThinkingSettingLock.unlock()
    }
}

// MARK: - Connection warm-up

/// Opens (or keeps open) the HTTPS connection to a chat API host with a
/// tiny HEAD request on the same URLSession the question will use, so the
/// question reuses a live connection. Called when the push-to-talk keys go
/// down; at most once every `minimumSecondsBetweenWarmUps` per host.
nonisolated final class ChatConnectionWarmer: @unchecked Sendable {

    /// Idle HTTPS connections usually stay open for about a minute, so
    /// warming more often than this does nothing useful.
    static let minimumSecondsBetweenWarmUps: TimeInterval = 20

    private let lastWarmUpDateLock = NSLock()
    private var lastWarmUpDate: Date?

    func warmUpConnection(toHostOf apiURL: URL, using session: URLSession) {
        lastWarmUpDateLock.lock()
        if let lastWarmUpDate, Date().timeIntervalSince(lastWarmUpDate) < Self.minimumSecondsBetweenWarmUps {
            lastWarmUpDateLock.unlock()
            return
        }
        lastWarmUpDate = Date()
        lastWarmUpDateLock.unlock()

        guard var warmUpURLComponents = URLComponents(url: apiURL, resolvingAgainstBaseURL: false) else { return }
        // Only the host matters: the connection is per host.
        warmUpURLComponents.path = "/"
        warmUpURLComponents.query = nil
        warmUpURLComponents.fragment = nil
        guard let warmUpURL = warmUpURLComponents.url else { return }

        var warmUpRequest = URLRequest(url: warmUpURL)
        warmUpRequest.httpMethod = "HEAD"
        warmUpRequest.timeoutInterval = 10
        let warmUpStartDate = Date()
        session.dataTask(with: warmUpRequest) { _, _, warmUpError in
            // Any answer (even 404) means the connection is up.
            let warmUpMilliseconds = Int(Date().timeIntervalSince(warmUpStartDate) * 1000)
            if let warmUpError {
                print("⚡ Warm-up: \(warmUpURL.host ?? "host") failed after \(warmUpMilliseconds) ms (\(warmUpError.localizedDescription))")
            } else {
                print("⚡ Warm-up: connection to \(warmUpURL.host ?? "host") ready in \(warmUpMilliseconds) ms")
            }
        }.resume()
    }
}
