//
//  LinkedModelConversation.swift
//  leanring-buddy
//
//  Clicky Drive phase 2: one open connection per Do it for me task. Over
//  plain HTTP every turn sends the whole story again (the goal, every step
//  so far, the whole window outline, the screenshot) and the server reads
//  it all from scratch. OpenAI's Responses API has a WebSocket mode
//  (https://developers.openai.com/api/docs/guides/websocket-mode): the
//  connection stays open for the task, each turn names the reply before it
//  (`previous_response_id`) and sends only the new input, and the server
//  keeps the earlier turns in memory for that connection only (nothing is
//  stored: `store: false` still holds, which the ChatGPT plan route needs;
//  its preview notes say WebSocket continuation works within one
//  authenticated connection). OpenAI reports up to ~40% faster loops.
//
//  When a turn can't build on the last reply (the connection dropped, the
//  server lost it, an error), the turn is sent again in full on a fresh
//  chain. When the WebSocket can't connect at all, the run goes back to
//  the usual HTTP request for the rest of this launch.
//

import Foundation

/// A conversation whose turns build on each other over one connection.
@MainActor
protocol LinkedModelConversation: AnyObject {
    /// Starts connecting now, so the handshake happens while Clicky looks
    /// at the screen. Best effort.
    func openConnectionAhead()

    /// Waits (at most a few seconds) for the last reply to finish on the
    /// server, even when Clicky stopped reading it early. True when the
    /// next turn can send only what's new.
    func waitUntilReadyToContinue() async -> Bool

    /// Sends one turn and streams the reply's text. With
    /// `continuesFromLastReply`, the model still has every earlier turn;
    /// otherwise this starts a fresh chain and the prompt must say
    /// everything. Throws `LinkedModelConversationError` when the turn has
    /// to be sent another way.
    func streamReply(
        images: [(data: Data, label: String)],
        instructions: String,
        userPrompt: String,
        continuesFromLastReply: Bool,
        thinking: ChatRequestThinking,
        onTextChunk: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String

    /// Closes the connection (the run is over).
    func close()

    /// Short words for logs, like "WebSocket".
    var routeNameForLogs: String { get }
}

nonisolated enum LinkedModelConversationError: Error, LocalizedError {
    /// The server no longer has the earlier turns (connection dropped,
    /// reply not found, an error on a linked turn): send this turn again
    /// in full on a fresh chain.
    case lostEarlierTurns(reason: String)
    /// The connection couldn't be opened; use the usual HTTP request.
    case couldNotConnect(reason: String)

    var errorDescription: String? {
        switch self {
        case .lostEarlierTurns(let reason): return "The linked conversation lost its earlier turns: \(reason)"
        case .couldNotConnect(let reason): return "The linked conversation couldn't connect: \(reason)"
        }
    }
}

// MARK: - Event rules (pure, tested)

/// How one server event of the Responses WebSocket is handled.
nonisolated enum ResponsesWebSocketEvent: Equatable {
    case responseCreated(responseIdentifier: String)
    case textDelta(String)
    /// `response.completed`, or `response.incomplete` (partial text kept,
    /// like the HTTP route).
    case responseFinished(responseIdentifier: String?)
    case responseFailed(errorCode: String?, message: String)
    case error(statusCode: Int, errorCode: String?, message: String)
    case other

    static func parse(_ eventPayload: [String: Any]) -> ResponsesWebSocketEvent {
        guard let eventType = eventPayload["type"] as? String else { return .other }
        let responseObject = eventPayload["response"] as? [String: Any]
        switch eventType {
        case "response.created", "response.in_progress":
            if let responseIdentifier = responseObject?["id"] as? String {
                return .responseCreated(responseIdentifier: responseIdentifier)
            }
            return .other
        case "response.output_text.delta":
            return .textDelta(eventPayload["delta"] as? String ?? "")
        case "response.completed", "response.incomplete":
            return .responseFinished(responseIdentifier: responseObject?["id"] as? String)
        case "response.failed":
            let failureDetails = responseObject?["error"] as? [String: Any]
            return .responseFailed(
                errorCode: failureDetails?["code"] as? String,
                message: failureDetails?["message"] as? String ?? "the response failed"
            )
        case "error":
            let errorDetails = (eventPayload["error"] as? [String: Any]) ?? eventPayload
            return .error(
                statusCode: eventPayload["status"] as? Int ?? 400,
                errorCode: errorDetails["code"] as? String,
                message: errorDetails["message"] as? String ?? "unknown error"
            )
        default:
            return .other
        }
    }

    /// Errors that mean "the server lost the earlier turns", so the turn
    /// can be sent again in full instead of failing the run.
    static func errorMeansEarlierTurnsAreLost(errorCode: String?) -> Bool {
        errorCode == "previous_response_not_found"
    }
}

// MARK: - OpenAI Responses over WebSocket

@MainActor
final class OpenAIResponsesWebSocketConversation: LinkedModelConversation {

    private static let webSocketURL = URL(string: "wss://api.openai.com/v1/responses")!
    /// Images are sent inline as data URLs; replies are small, but the
    /// receive limit is raised well past URLSession's 1 MB default anyway.
    private static let maximumMessageSizeInBytes = 16 * 1024 * 1024
    /// How long the next turn waits for an earlier reply (that Clicky
    /// stopped reading after its first screen-changing action) to finish.
    private static let maximumWaitForEarlierReplyInSeconds: TimeInterval = 5

    /// Set when a connection couldn't be opened at all, so later runs in
    /// this launch go straight to HTTP instead of trying again.
    static var isUnavailableThisLaunch = false

    let routeNameForLogs = "WebSocket"

    private let model: String
    private let isUsingChatGPTPlan: Bool
    private let bearerCredentialProvider: () async throws -> String
    private let urlSession: URLSession

    private var webSocketTask: URLSessionWebSocketTask?
    private var connectingTask: Task<URLSessionWebSocketTask, Error>?
    private var receiveLoopTask: Task<Void, Never>?
    /// True once any server message arrived on the current connection.
    private var hasHeardFromServer = false

    /// The reply now being written by the server (one at a time: all
    /// turns use the default lane, which runs them in order).
    private var replyInProgress: ReplyInProgress?
    /// The newest reply that finished on this connection; the next turn
    /// builds on it.
    private var lastFinishedResponseIdentifier: String?

    /// One reply's state while its events come in.
    private final class ReplyInProgress {
        var responseIdentifier: String?
        var accumulatedText = ""
        var isFinished = false
        /// Cleared when the caller stopped reading (the run went on);
        /// the reply still finishes on the server and is kept.
        var onTextChunk: (@MainActor @Sendable (String) -> Void)?
        var continuation: CheckedContinuation<String, Error>?
        var resultWaitingForContinuation: Result<String, Error>?
        let reasoningEffortSent: String?
        let continuedFromEarlierReply: Bool

        init(onTextChunk: @escaping @MainActor @Sendable (String) -> Void, reasoningEffortSent: String?, continuedFromEarlierReply: Bool) {
            self.onTextChunk = onTextChunk
            self.reasoningEffortSent = reasoningEffortSent
            self.continuedFromEarlierReply = continuedFromEarlierReply
        }

        func finish(with result: Result<String, Error>) {
            guard !isFinished else { return }
            isFinished = true
            onTextChunk = nil
            if let continuation {
                self.continuation = nil
                continuation.resume(with: result)
            } else {
                resultWaitingForContinuation = result
            }
        }
    }

    init(model: String, isUsingChatGPTPlan: Bool, bearerCredentialProvider: @escaping () async throws -> String) {
        self.model = model
        self.isUsingChatGPTPlan = isUsingChatGPTPlan
        self.bearerCredentialProvider = bearerCredentialProvider
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        self.urlSession = URLSession(configuration: configuration)
    }

    // MARK: Connection

    func openConnectionAhead() {
        Task { @MainActor [weak self] in
            _ = try? await self?.connectedWebSocketTask()
        }
    }

    private func connectedWebSocketTask() async throws -> URLSessionWebSocketTask {
        if let webSocketTask { return webSocketTask }
        if let connectingTask { return try await connectingTask.value }

        let newConnectingTask = Task<URLSessionWebSocketTask, Error> { @MainActor [urlSession, bearerCredentialProvider] in
            let bearerCredential = try await bearerCredentialProvider()
            var request = URLRequest(url: Self.webSocketURL)
            request.setValue("Bearer \(bearerCredential)", forHTTPHeaderField: "Authorization")
            let newWebSocketTask = urlSession.webSocketTask(with: request)
            newWebSocketTask.maximumMessageSize = Self.maximumMessageSizeInBytes
            newWebSocketTask.resume()
            return newWebSocketTask
        }
        connectingTask = newConnectingTask
        do {
            let newWebSocketTask = try await newConnectingTask.value
            connectingTask = nil
            webSocketTask = newWebSocketTask
            hasHeardFromServer = false
            startReceiving(on: newWebSocketTask)
            print("🔌 Do it link: opening a WebSocket to the Responses API (\(isUsingChatGPTPlan ? "ChatGPT plan" : "API key"), \(model))")
            return newWebSocketTask
        } catch {
            connectingTask = nil
            throw error
        }
    }

    private func startReceiving(on receivingWebSocketTask: URLSessionWebSocketTask) {
        receiveLoopTask?.cancel()
        receiveLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await receivingWebSocketTask.receive()
                    guard let self, self.webSocketTask === receivingWebSocketTask else { return }
                    self.hasHeardFromServer = true
                    let messageText: String?
                    switch message {
                    case .string(let text): messageText = text
                    case .data(let data): messageText = String(data: data, encoding: .utf8)
                    @unknown default: messageText = nil
                    }
                    if let messageText, let eventPayload = OpenAIResponsesAPI.parseJSONObject(messageText) {
                        self.handleServerEvent(eventPayload, rawText: messageText)
                    }
                } catch {
                    guard let self, self.webSocketTask === receivingWebSocketTask else { return }
                    self.connectionEnded(reason: error.localizedDescription)
                    return
                }
            }
        }
    }

    /// The connection is gone: every earlier turn with it.
    private func connectionEnded(reason: String) {
        let endedWithoutHearingFromServer = !hasHeardFromServer
        print("🔌 Do it link: the WebSocket closed (\(reason))")
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        receiveLoopTask = nil
        lastFinishedResponseIdentifier = nil
        if let replyInProgress, !replyInProgress.isFinished {
            // Nothing ever came back: the WebSocket route isn't usable here
            // (refused upgrade, blocked network). Text already streamed
            // can't be redone, so that turn just ends as a lost link.
            if endedWithoutHearingFromServer && replyInProgress.accumulatedText.isEmpty {
                replyInProgress.finish(with: .failure(LinkedModelConversationError.couldNotConnect(reason: reason)))
            } else {
                replyInProgress.finish(with: .failure(LinkedModelConversationError.lostEarlierTurns(reason: "the connection closed: \(reason)")))
            }
        }
        replyInProgress = nil
    }

    func close() {
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        connectingTask?.cancel()
        connectingTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        lastFinishedResponseIdentifier = nil
        replyInProgress?.finish(with: .failure(CancellationError()))
        replyInProgress = nil
    }

    // MARK: Events

    private func handleServerEvent(_ eventPayload: [String: Any], rawText: String) {
        guard let replyInProgress else { return }
        switch ResponsesWebSocketEvent.parse(eventPayload) {
        case .responseCreated(let responseIdentifier):
            replyInProgress.responseIdentifier = responseIdentifier
        case .textDelta(let textDelta):
            replyInProgress.accumulatedText += textDelta
            replyInProgress.onTextChunk?(replyInProgress.accumulatedText)
        case .responseFinished(let responseIdentifier):
            if let responseIdentifier { replyInProgress.responseIdentifier = responseIdentifier }
            lastFinishedResponseIdentifier = replyInProgress.responseIdentifier
            replyInProgress.finish(with: .success(replyInProgress.accumulatedText))
            self.replyInProgress = nil
        case .responseFailed(let errorCode, let message):
            lastFinishedResponseIdentifier = nil
            finishWithServerError(replyInProgress, statusCode: 500, errorCode: errorCode, message: message, rawText: rawText)
        case .error(let statusCode, let errorCode, let message):
            // A 4xx or 5xx on a linked turn drops the earlier turns from
            // the connection's memory (per OpenAI's docs).
            lastFinishedResponseIdentifier = nil
            finishWithServerError(replyInProgress, statusCode: statusCode, errorCode: errorCode, message: message, rawText: rawText)
        case .other:
            break
        }
    }

    private func finishWithServerError(_ failedReply: ReplyInProgress, statusCode: Int, errorCode: String?, message: String, rawText: String) {
        self.replyInProgress = nil
        // A model that turns down the reasoning setting is remembered, the
        // same way as on the HTTP route, and the turn is sent again.
        if let reasoningEffortSent = failedReply.reasoningEffortSent,
           ChatModelThinkingSettings.errorIsAboutThinkingSetting(statusCode: statusCode, errorText: rawText) {
            if reasoningEffortSent != ChatModelThinkingSettings.openAIReasoningEffort {
                print("⚡ \(model) doesn't take reasoning effort \(reasoningEffortSent) over the WebSocket; the next try uses \(ChatModelThinkingSettings.openAIReasoningEffort)")
                ChatModelThinkingSettings.rememberModelRejectsLeastReasoningEffort(model)
            } else {
                print("⚡ \(model) doesn't take a reasoning effort over the WebSocket; the next try leaves it out")
                ChatModelThinkingSettings.rememberModelRejectsThinkingSetting(model)
            }
            failedReply.finish(with: .failure(LinkedModelConversationError.lostEarlierTurns(reason: "reasoning setting turned down")))
            return
        }
        if failedReply.accumulatedText.isEmpty,
           failedReply.continuedFromEarlierReply || ResponsesWebSocketEvent.errorMeansEarlierTurnsAreLost(errorCode: errorCode) {
            failedReply.finish(with: .failure(LinkedModelConversationError.lostEarlierTurns(reason: "\(errorCode ?? "error \(statusCode)"): \(message)")))
            return
        }
        failedReply.finish(with: .failure(OpenAIResponsesAPI.makeError(
            statusCode: statusCode,
            errorDetails: ["error": ["code": errorCode as Any, "message": message]],
            rawErrorText: rawText,
            isUsingChatGPTPlan: isUsingChatGPTPlan
        )))
    }

    // MARK: Turns

    func waitUntilReadyToContinue() async -> Bool {
        let waitStartDate = Date()
        while let replyInProgress, !replyInProgress.isFinished {
            guard Date().timeIntervalSince(waitStartDate) < Self.maximumWaitForEarlierReplyInSeconds,
                  !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        if let replyInProgress, !replyInProgress.isFinished {
            // Still writing after 5 s: start over on a new connection
            // rather than wait behind it.
            print("🔌 Do it link: the last reply is still going after \(Int(Self.maximumWaitForEarlierReplyInSeconds)) s; starting a new connection")
            close()
            return false
        }
        return webSocketTask != nil && lastFinishedResponseIdentifier != nil
    }

    func streamReply(
        images: [(data: Data, label: String)],
        instructions: String,
        userPrompt: String,
        continuesFromLastReply: Bool,
        thinking: ChatRequestThinking,
        onTextChunk: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        guard !model.isEmpty else { throw BuddyChatProviderSetupError.noModelSelected }

        let previousResponseIdentifier = lastFinishedResponseIdentifier
        if continuesFromLastReply && previousResponseIdentifier == nil {
            throw LinkedModelConversationError.lostEarlierTurns(reason: "no finished reply to build on")
        }
        if let replyInProgress, !replyInProgress.isFinished {
            // Never two replies at once on one lane: their events would mix.
            close()
            if continuesFromLastReply {
                throw LinkedModelConversationError.lostEarlierTurns(reason: "the last reply was still going")
            }
        }

        let activeWebSocketTask: URLSessionWebSocketTask
        do {
            activeWebSocketTask = try await connectedWebSocketTask()
        } catch {
            if error is CancellationError { throw error }
            Self.isUnavailableThisLaunch = true
            throw LinkedModelConversationError.couldNotConnect(reason: error.localizedDescription)
        }

        var currentTurnContentParts: [[String: Any]] = []
        for image in images {
            currentTurnContentParts.append([
                "type": "input_image",
                "image_url": "data:\(OpenAIResponsesAPI.detectImageMediaType(for: image.data));base64,\(image.data.base64EncodedString())"
            ])
            currentTurnContentParts.append(["type": "input_text", "text": image.label])
        }
        currentTurnContentParts.append(["type": "input_text", "text": userPrompt])

        // Same fields as the HTTP request minus `stream` (implicit here).
        // Instructions aren't carried over from the earlier reply, so they
        // go with every turn (the server's prompt cache makes that cheap).
        var createEvent: [String: Any] = [
            "type": "response.create",
            "model": model,
            "instructions": instructions,
            "input": [["role": "user", "content": currentTurnContentParts]],
            "store": false
        ]
        if continuesFromLastReply, let previousResponseIdentifier {
            createEvent["previous_response_id"] = previousResponseIdentifier
        }
        var reasoningEffortSent: String?
        if !ChatModelThinkingSettings.modelRejectsThinkingSetting(model) {
            let reasoningEffort = ChatModelThinkingSettings.openAIReasoningEffort(for: thinking, model: model)
            createEvent["reasoning"] = ["effort": reasoningEffort]
            reasoningEffortSent = reasoningEffort
        }

        let createEventData = try JSONSerialization.data(withJSONObject: createEvent)
        guard let createEventText = String(data: createEventData, encoding: .utf8) else {
            throw LinkedModelConversationError.lostEarlierTurns(reason: "couldn't encode the request")
        }
        print("🔌 OpenAI Responses WebSocket request (\(isUsingChatGPTPlan ? "ChatGPT plan" : "API key"), \(model)): \(String(format: "%.2f", Double(createEventData.count) / 1_048_576.0))MB, \(images.count) image(s), \(continuesFromLastReply ? "builds on the last reply" : "new chain")\(reasoningEffortSent.map { ", reasoning \($0)" } ?? "")")

        let newReply = ReplyInProgress(
            onTextChunk: onTextChunk,
            reasoningEffortSent: reasoningEffortSent,
            continuedFromEarlierReply: continuesFromLastReply
        )
        replyInProgress = newReply

        do {
            try await activeWebSocketTask.send(.string(createEventText))
        } catch {
            if replyInProgress === newReply { replyInProgress = nil }
            let neverHeardFromServer = !hasHeardFromServer
            connectionEnded(reason: error.localizedDescription)
            if neverHeardFromServer {
                Self.isUnavailableThisLaunch = true
                throw LinkedModelConversationError.couldNotConnect(reason: error.localizedDescription)
            }
            throw LinkedModelConversationError.lostEarlierTurns(reason: "sending failed: \(error.localizedDescription)")
        }

        // Stopping early (the run acted on the first lines and moved on,
        // Escape, the 45 s limit) only stops reading: the reply still
        // finishes on the server, and the next turn builds on it.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                if let resultWaitingForContinuation = newReply.resultWaitingForContinuation {
                    newReply.resultWaitingForContinuation = nil
                    continuation.resume(with: resultWaitingForContinuation)
                } else if newReply.isFinished {
                    continuation.resume(throwing: CancellationError())
                } else {
                    newReply.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in
                newReply.onTextChunk = nil
                if let continuation = newReply.continuation {
                    newReply.continuation = nil
                    continuation.resume(throwing: CancellationError())
                }
            }
        }
    }
}
