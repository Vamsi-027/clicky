//
//  OpenAIResponsesAPI.swift
//  leanring-buddy
//
//  Streaming vision client for OpenAI's Responses API. Used two ways:
//  with the access token from "Sign in with ChatGPT" (the request is paid
//  for by the user's ChatGPT plan) or with a pasted OpenAI API key.
//
//  The ChatGPT plan route only accepts a subset of the Responses API
//  (https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations):
//  `store: false` and `stream: true` are required, history goes in `input`
//  (no `previous_response_id`), the system prompt goes in `instructions`,
//  and sampling fields like `temperature` must be left out. This client
//  sticks to that subset for both routes so they behave the same.
//

import Foundation

final class OpenAIResponsesAPI: BuddyChatProvider {
    private static let responsesEndpointURL = URL(string: "https://api.openai.com/v1/responses")!

    var model: String
    /// Returns the bearer credential for each request: a fresh ChatGPT
    /// access token or the user's API key.
    private let bearerCredentialProvider: () async throws -> String
    /// True when requests are paid for by the user's ChatGPT plan, so plan
    /// usage-limit errors can be turned into a spoken explanation.
    private let isUsingChatGPTPlan: Bool
    private let session: URLSession

    init(
        model: String,
        isUsingChatGPTPlan: Bool,
        bearerCredentialProvider: @escaping () async throws -> String
    ) {
        self.model = model
        self.isUsingChatGPTPlan = isUsingChatGPTPlan
        self.bearerCredentialProvider = bearerCredentialProvider

        // Same session setup as ClaudeAPI: cached TLS tickets for large image
        // uploads, but no URL or cookie caching on disk.
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = true
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        self.session = URLSession(configuration: configuration)
    }

    private let connectionWarmer = ChatConnectionWarmer()

    /// Called when the push-to-talk keys go down: opens the connection
    /// while the user talks. On the ChatGPT plan it also renews an access
    /// token that is about to expire, so that doesn't wait until the
    /// question is sent.
    func warmUpConnection() {
        connectionWarmer.warmUpConnection(toHostOf: Self.responsesEndpointURL, using: session)
        if isUsingChatGPTPlan {
            let bearerCredentialProvider = self.bearerCredentialProvider
            Task {
                _ = try? await bearerCredentialProvider()
            }
        }
    }

    /// Do it for me runs keep one WebSocket open per task, so later turns
    /// send only what's new (LinkedModelConversation.swift). Nil once the
    /// WebSocket route failed to connect in this launch.
    func makeLinkedModelConversation() -> (any LinkedModelConversation)? {
        guard !model.isEmpty, !OpenAIResponsesWebSocketConversation.isUnavailableThisLaunch else { return nil }
        return OpenAIResponsesWebSocketConversation(
            model: model,
            isUsingChatGPTPlan: isUsingChatGPTPlan,
            bearerCredentialProvider: bearerCredentialProvider
        )
    }

    func analyzeImageStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        allowWebSearch: Bool,
        thinking: ChatRequestThinking,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()

        guard !model.isEmpty else {
            throw BuddyChatProviderSetupError.noModelSelected
        }

        let bearerCredential = try await bearerCredentialProvider()

        var inputMessages: [[String: Any]] = []

        // Earlier turns are plain text: the transcript and what Clicky said.
        for (userPlaceholder, assistantResponse) in conversationHistory {
            inputMessages.append(["role": "user", "content": userPlaceholder])
            inputMessages.append(["role": "assistant", "content": assistantResponse])
        }

        // Current turn: each screenshot followed by its label, then the
        // transcript. Data URLs keep everything in one request (the ChatGPT
        // plan route doesn't support the Files upload API).
        var currentTurnContentParts: [[String: Any]] = []
        for image in images {
            currentTurnContentParts.append([
                "type": "input_image",
                "image_url": "data:\(Self.detectImageMediaType(for: image.data));base64,\(image.data.base64EncodedString())"
            ])
            currentTurnContentParts.append([
                "type": "input_text",
                "text": image.label
            ])
        }
        currentTurnContentParts.append([
            "type": "input_text",
            "text": userPrompt
        ])
        inputMessages.append(["role": "user", "content": currentTurnContentParts])

        var baseRequestBody: [String: Any] = [
            "model": model,
            "instructions": systemPrompt,
            "input": inputMessages,
            "store": false,
            "stream": true
        ]
        if allowWebSearch {
            // OpenAI's hosted web search tool. The model decides whether to
            // search; results come back as ordinary output text.
            baseRequestBody["tools"] = [["type": "web_search"]]
        }

        // Ask for the lowest reasoning effort so the first word comes
        // sooner (see ChatRequestSpeedups.swift). A model that doesn't
        // take the field (an older non-reasoning model) answers 400; then
        // the question is sent once more without it, and the model is
        // remembered so later questions skip it.
        // Do it for me in the Fast pace asks for "none" (no reasoning
        // tokens before the reply). A model that turns that down gets
        // "low" instead, remembered for this launch.
        var includesReasoningSetting = !ChatModelThinkingSettings.modelRejectsThinkingSetting(model)
        var reasoningEffortToSend = ChatModelThinkingSettings.openAIReasoningEffort(for: thinking, model: model)
        var successfulByteStream: URLSession.AsyncBytes?
        var successfulHTTPResponse: HTTPURLResponse?
        while successfulByteStream == nil {
            var requestBody = baseRequestBody
            if includesReasoningSetting {
                requestBody["reasoning"] = ["effort": reasoningEffortToSend]
            }

            var request = URLRequest(url: Self.responsesEndpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 120
            request.setValue("Bearer \(bearerCredential)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

            let requestBodyData = try JSONSerialization.data(withJSONObject: requestBody)
            request.httpBody = requestBodyData
            let payloadMB = Double(requestBodyData.count) / 1_048_576.0
            print("🌐 OpenAI Responses streaming request (\(isUsingChatGPTPlan ? "ChatGPT plan" : "API key"), \(model)): \(String(format: "%.1f", payloadMB))MB, \(images.count) image(s)\(allowWebSearch ? ", web search on" : "")\(includesReasoningSetting ? ", reasoning \(reasoningEffortToSend)" : "")")

            let (responseByteStream, response) = try await session.bytes(for: request)

            guard let responseAsHTTPResponse = response as? HTTPURLResponse else {
                throw NSError(domain: "OpenAIResponsesAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
            }

            guard (200...299).contains(responseAsHTTPResponse.statusCode) else {
                var errorBodyLines: [String] = []
                for try await line in responseByteStream.lines {
                    errorBodyLines.append(line)
                }
                let errorBody = errorBodyLines.joined(separator: "\n")
                if includesReasoningSetting
                    && reasoningEffortToSend != ChatModelThinkingSettings.openAIReasoningEffort
                    && ChatModelThinkingSettings.errorIsAboutThinkingSetting(statusCode: responseAsHTTPResponse.statusCode, errorText: errorBody) {
                    print("⚡ \(model) doesn't take reasoning effort \(reasoningEffortToSend); asking again with \(ChatModelThinkingSettings.openAIReasoningEffort)")
                    ChatModelThinkingSettings.rememberModelRejectsLeastReasoningEffort(model)
                    reasoningEffortToSend = ChatModelThinkingSettings.openAIReasoningEffort
                    continue
                }
                if includesReasoningSetting
                    && ChatModelThinkingSettings.errorIsAboutThinkingSetting(statusCode: responseAsHTTPResponse.statusCode, errorText: errorBody) {
                    print("⚡ \(model) doesn't take a reasoning effort; asking again without it")
                    ChatModelThinkingSettings.rememberModelRejectsThinkingSetting(model)
                    includesReasoningSetting = false
                    continue
                }
                throw makeError(statusCode: responseAsHTTPResponse.statusCode, errorDetails: Self.parseJSONObject(errorBody), rawErrorText: errorBody)
            }

            successfulByteStream = responseByteStream
            successfulHTTPResponse = responseAsHTTPResponse
        }
        guard let byteStream = successfulByteStream, let httpResponse = successfulHTTPResponse else {
            throw NSError(domain: "OpenAIResponsesAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
        }

        var accumulatedResponseText = ""
        var didReceiveCompletedEvent = false

        // Each SSE event carries its type inside the JSON payload, so the
        // `event:` lines can be skipped.
        for try await line in byteStream.lines {
            guard line.hasPrefix("data:") else { continue }
            let eventJSONString = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            guard eventJSONString != "[DONE]",
                  let eventPayload = Self.parseJSONObject(eventJSONString),
                  let eventType = eventPayload["type"] as? String else {
                continue
            }

            switch eventType {
            case "response.output_text.delta":
                if let textDelta = eventPayload["delta"] as? String {
                    accumulatedResponseText += textDelta
                    let currentAccumulatedText = accumulatedResponseText
                    await onTextChunk(currentAccumulatedText)
                }
            case "response.failed":
                let failureDetails = (eventPayload["response"] as? [String: Any])?["error"] as? [String: Any]
                throw makeError(statusCode: httpResponse.statusCode, errorDetails: failureDetails, rawErrorText: eventJSONString)
            case "error":
                throw makeError(statusCode: httpResponse.statusCode, errorDetails: eventPayload, rawErrorText: eventJSONString)
            case "response.incomplete":
                // Usually the output token limit. Keep the partial text
                // rather than failing the whole reply.
                print("⚠️ OpenAI response incomplete; using partial text")
                didReceiveCompletedEvent = true
            case "response.completed":
                didReceiveCompletedEvent = true
            default:
                break
            }

            if didReceiveCompletedEvent { break }
        }

        // OpenAI's docs say to treat a reply as successful only after
        // `response.completed`; anything else is an interrupted stream.
        guard didReceiveCompletedEvent else {
            throw NSError(
                domain: "OpenAIResponsesAPI",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "The response stream ended before it completed."]
            )
        }

        let duration = Date().timeIntervalSince(startTime)
        return (text: accumulatedResponseText, duration: duration)
    }

    // MARK: - Errors

    /// Error codes OpenAI uses when a ChatGPT plan has no usage left for
    /// this app, per the Sign in with ChatGPT docs.
    private static let chatGPTPlanUsageUnavailableErrorCodes: Set<String> = [
        "subscription_sharing_usage_limit_exceeded",
        "subscription_sharing_usage_unavailable"
    ]

    private func makeError(statusCode: Int, errorDetails: [String: Any]?, rawErrorText: String) -> Error {
        Self.makeError(statusCode: statusCode, errorDetails: errorDetails, rawErrorText: rawErrorText, isUsingChatGPTPlan: isUsingChatGPTPlan)
    }

    /// Shared with the WebSocket route (LinkedModelConversation.swift).
    static func makeError(statusCode: Int, errorDetails: [String: Any]?, rawErrorText: String, isUsingChatGPTPlan: Bool) -> Error {
        // The error object is either the payload itself or nested under "error".
        let nestedErrorDetails = (errorDetails?["error"] as? [String: Any]) ?? errorDetails
        let errorCode = nestedErrorDetails?["code"] as? String

        if isUsingChatGPTPlan {
            if let errorCode, Self.chatGPTPlanUsageUnavailableErrorCodes.contains(errorCode) {
                return BuddyChatProviderSetupError.chatGPTUsageLimitReached
            }
            if statusCode == 401 {
                return BuddyChatProviderSetupError.chatGPTSessionExpired
            }
        }

        let errorMessage = (nestedErrorDetails?["message"] as? String) ?? rawErrorText
        return NSError(
            domain: "OpenAIResponsesAPI",
            code: statusCode,
            userInfo: [NSLocalizedDescriptionKey: "API Error (\(statusCode), \(errorCode ?? "no code")): \(errorMessage)"]
        )
    }

    // MARK: - Helpers

    static func parseJSONObject(_ jsonString: String) -> [String: Any]? {
        guard let jsonData = jsonString.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any]
    }

    /// Screen captures are JPEG; pasted images may be PNG. The declared type
    /// has to match the bytes.
    static func detectImageMediaType(for imageData: Data) -> String {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        if imageData.count >= 4 && [UInt8](imageData.prefix(4)) == pngSignature {
            return "image/png"
        }
        return "image/jpeg"
    }
}
