//
//  BuddyChatProvider.swift
//  leanring-buddy
//
//  Shared protocol surface for the AI model that answers push-to-talk
//  questions, mirroring the transcription and speech synthesis provider
//  layers. Each backend takes the same labeled screenshots, system prompt,
//  conversation history and transcript, streams text back, and returns the
//  full reply so the [POINT:...] tag parsing in CompanionManager works the
//  same no matter which model answered.
//

import Foundation

/// A chat backend that can look at screenshots and stream a text reply.
protocol BuddyChatProvider: AnyObject {
    /// The model identifier sent with each request (e.g. "gpt-6.2-sol").
    var model: String { get set }

    /// Sends the screenshots and transcript to the model and streams the reply.
    /// Calls `onTextChunk` with the accumulated text so far each time new text
    /// arrives. Returns the full reply and how long the request took.
    /// `allowWebSearch` turns on the provider's own server-side web search
    /// tool (used for highlight-to-search and for questions about news
    /// and other current things), so the model can look things up. The search runs on the provider's servers and
    /// only the answer text streams back.
    /// `thinking` asks for the usual thinking setting or the least the
    /// model takes (Do it for me in the Fast pace, where each step is a
    /// small choice and the wait is felt on every click). Only OpenAI's
    /// Responses API has a lower setting than the usual one today; Claude
    /// and Gemini already send their lowest (see ChatRequestSpeedups.swift).
    func analyzeImageStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        allowWebSearch: Bool,
        thinking: ChatRequestThinking,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval)

    /// Opens the connection to the provider's API ahead of the question
    /// (called when the push-to-talk keys go down), so the handshake is
    /// done while the user is still talking. Best effort; errors ignored.
    func warmUpConnection()

    /// A conversation whose turns build on each other over one open
    /// connection, so a Do it for me run's later turns send only what's
    /// new (LinkedModelConversation.swift). Nil when the provider has no
    /// such route; the run then sends every turn in full as before.
    func makeLinkedModelConversation() -> (any LinkedModelConversation)?
}

extension BuddyChatProvider {
    /// Providers without a warm-up do nothing.
    func warmUpConnection() {}

    /// Only OpenAI's Responses API has a linked route today.
    func makeLinkedModelConversation() -> (any LinkedModelConversation)? { nil }

    /// The usual thinking setting.
    func analyzeImageStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        allowWebSearch: Bool,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        return try await analyzeImageStreaming(
            images: images,
            systemPrompt: systemPrompt,
            conversationHistory: conversationHistory,
            userPrompt: userPrompt,
            allowWebSearch: allowWebSearch,
            thinking: .usual,
            onTextChunk: onTextChunk
        )
    }

    /// The usual request, without web search.
    func analyzeImageStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        return try await analyzeImageStreaming(
            images: images,
            systemPrompt: systemPrompt,
            conversationHistory: conversationHistory,
            userPrompt: userPrompt,
            allowWebSearch: false,
            thinking: .usual,
            onTextChunk: onTextChunk
        )
    }
}

/// Which service answers the user's questions. Persisted to UserDefaults by
/// its raw value, so do not rename the raw values.
nonisolated enum BuddyChatProviderKind: String, CaseIterable, Identifiable {
    /// The user's ChatGPT Plus or Pro plan, through OpenAI's
    /// "Sign in with ChatGPT". This is the default because it needs no API
    /// key and no Cloudflare Worker.
    case chatGPTSignIn
    /// The user's own OpenAI API key, billed to their OpenAI account.
    case openAIAPIKey
    /// The user's own Anthropic API key, billed to their Anthropic account.
    case anthropicAPIKey
    /// The user's own Gemini API key from Google AI Studio (has a free tier).
    case geminiAPIKey
    /// The original setup: Claude through the project's Cloudflare Worker,
    /// which holds the Anthropic key as a secret.
    case clickyWorker

    var id: String { rawValue }

    static let defaultProviderKind: BuddyChatProviderKind = .chatGPTSignIn

    /// The choices in the panel's "Answers from" menu. The Clicky Worker
    /// is left out: it needs the project's own Cloudflare Worker, which
    /// people downloading Clicky don't have. Its code stays for now.
    static let choicesShownInAnswersFromMenu: [BuddyChatProviderKind] = [
        .chatGPTSignIn, .openAIAPIKey, .anthropicAPIKey, .geminiAPIKey
    ]

    /// Name shown in the provider picker in the menu bar panel.
    var displayName: String {
        switch self {
        case .chatGPTSignIn: return "ChatGPT plan"
        case .openAIAPIKey: return "OpenAI API key"
        case .anthropicAPIKey: return "Claude API key"
        case .geminiAPIKey: return "Gemini API key"
        case .clickyWorker: return "Clicky Worker"
        }
    }

    /// Keychain account name the pasted key is saved under, if any.
    var apiKeyKeychainAccountName: String? {
        switch self {
        case .openAIAPIKey: return "openai-api-key"
        case .anthropicAPIKey: return "anthropic-api-key"
        case .geminiAPIKey: return "gemini-api-key"
        case .chatGPTSignIn, .clickyWorker: return nil
        }
    }

    /// Placeholder shown in the key field, hinting at the key's format.
    var apiKeyFieldPlaceholder: String {
        switch self {
        case .openAIAPIKey: return "Paste your OpenAI key (sk-...)"
        case .anthropicAPIKey: return "Paste your Anthropic key (sk-ant-...)"
        case .geminiAPIKey: return "Paste your Gemini key (AIza...)"
        case .chatGPTSignIn, .clickyWorker: return ""
        }
    }

    /// Where the user can create a key for this provider.
    var apiKeyCreationPageURL: URL? {
        switch self {
        case .openAIAPIKey: return URL(string: "https://platform.openai.com/api-keys")
        case .anthropicAPIKey: return URL(string: "https://platform.claude.com/settings/keys")
        case .geminiAPIKey: return URL(string: "https://aistudio.google.com/apikey")
        case .chatGPTSignIn, .clickyWorker: return nil
        }
    }

    /// Fixed model choices for providers whose model list isn't fetched at
    /// runtime. The ChatGPT plan's models come from OpenAI's model catalog
    /// for the signed-in account instead, so that list is empty here.
    var builtInModelOptions: [BuddyChatModelOption] {
        switch self {
        case .chatGPTSignIn:
            return []
        case .openAIAPIKey:
            return [
                BuddyChatModelOption(modelIdentifier: "gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
                BuddyChatModelOption(modelIdentifier: "gpt-6.1-terra", displayName: "GPT-6.1 Terra"),
                BuddyChatModelOption(modelIdentifier: "gpt-6.2-astra", displayName: "GPT-6.2 Astra")
            ]
        case .anthropicAPIKey:
            return [
                BuddyChatModelOption(modelIdentifier: "claude-opus-5-5", displayName: "Opus 5.5"),
                BuddyChatModelOption(modelIdentifier: "claude-sonnet-5-5", displayName: "Sonnet 5.5"),
                BuddyChatModelOption(modelIdentifier: "claude-haiku-5-5", displayName: "Haiku 5.5")
            ]
        case .geminiAPIKey:
            return [
                BuddyChatModelOption(modelIdentifier: "gemini-3.8-flash", displayName: "3.8 Flash"),
                BuddyChatModelOption(modelIdentifier: "gemini-3.5-flash-lite", displayName: "3.5 Flash-Lite")
            ]
        case .clickyWorker:
            return [
                BuddyChatModelOption(modelIdentifier: "claude-sonnet-4-6", displayName: "Sonnet"),
                BuddyChatModelOption(modelIdentifier: "claude-opus-4-6", displayName: "Opus")
            ]
        }
    }

    /// UserDefaults key that remembers the chosen model for this provider, so
    /// switching providers back and forth keeps each provider's choice.
    var selectedModelUserDefaultsKey: String {
        switch self {
        // Keeps the key the app used before providers existed, so existing
        // Worker users keep their Sonnet/Opus choice.
        case .clickyWorker: return "selectedClaudeModel"
        default: return "selectedChatModel.\(rawValue)"
        }
    }
}

/// One model the user can pick in the panel.
nonisolated struct BuddyChatModelOption: Identifiable, Hashable {
    let modelIdentifier: String
    let displayName: String

    var id: String { modelIdentifier }
}

/// Errors that should be spoken to the user in plain words instead of the
/// generic "couldn't get an answer" line, because the user can fix them.
nonisolated enum BuddyChatProviderSetupError: LocalizedError {
    case chatGPTNotSignedIn
    case chatGPTPlanUsageNotEnabled
    case chatGPTUsageLimitReached
    case chatGPTSessionExpired
    case missingAPIKey(providerDisplayName: String)
    case noModelSelected

    var errorDescription: String? { spokenExplanation }

    /// Short sentence Clicky says out loud when this error happens.
    var spokenExplanation: String {
        switch self {
        case .chatGPTNotSignedIn:
            return "You're not signed in to ChatGPT yet. Open Clicky from the menu bar and choose Continue with ChatGPT."
        case .chatGPTPlanUsageNotEnabled:
            return "ChatGPT plan usage isn't turned on for Clicky. Sign in with ChatGPT again and allow plan usage."
        case .chatGPTUsageLimitReached:
            return "You've reached your ChatGPT plan's usage limit for Clicky. You can check it under Manage usage in Clicky's menu."
        case .chatGPTSessionExpired:
            return "Your ChatGPT sign-in expired. Open Clicky from the menu bar and sign in again."
        case .missingAPIKey(let providerDisplayName):
            return "There's no \(providerDisplayName) saved yet. Open Clicky from the menu bar and paste one in."
        case .noModelSelected:
            return "No model is selected yet. Open Clicky from the menu bar and pick one."
        }
    }
}
