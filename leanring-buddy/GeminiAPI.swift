//
//  GeminiAPI.swift
//  leanring-buddy
//
//  Streaming vision client for the Gemini API, using a key the user pasted
//  from Google AI Studio (https://aistudio.google.com/apikey). Google offers
//  a free tier for Flash models; on that tier Google may use the requests,
//  screenshots included, to improve its products.
//

import Foundation

final class GeminiAPI: BuddyChatProvider {
    var model: String
    private let apiKey: String
    private let session: URLSession

    init(apiKey: String, model: String) {
        self.apiKey = apiKey
        self.model = model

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

    private static let geminiAPIHostURL = URL(string: "https://generativelanguage.googleapis.com/")!
    private let connectionWarmer = ChatConnectionWarmer()

    /// Called when the push-to-talk keys go down: opens the connection
    /// while the user talks.
    func warmUpConnection() {
        connectionWarmer.warmUpConnection(toHostOf: Self.geminiAPIHostURL, using: session)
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

        // `alt=sse` makes streamGenerateContent return Server-Sent Events
        // instead of one long JSON array.
        guard let encodedModelName = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let streamingEndpointURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModelName):streamGenerateContent?alt=sse") else {
            throw BuddyChatProviderSetupError.noModelSelected
        }

        var conversationContents: [[String: Any]] = []

        // Gemini calls the assistant role "model".
        for (userPlaceholder, assistantResponse) in conversationHistory {
            conversationContents.append(["role": "user", "parts": [["text": userPlaceholder]]])
            conversationContents.append(["role": "model", "parts": [["text": assistantResponse]]])
        }

        var currentTurnParts: [[String: Any]] = []
        for image in images {
            currentTurnParts.append([
                "inlineData": [
                    "mimeType": Self.detectImageMediaType(for: image.data),
                    "data": image.data.base64EncodedString()
                ]
            ])
            currentTurnParts.append(["text": image.label])
        }
        currentTurnParts.append(["text": userPrompt])
        conversationContents.append(["role": "user", "parts": currentTurnParts])

        var requestBody: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": conversationContents
        ]
        if allowWebSearch {
            // Grounding with Google Search, run on Google's side.
            requestBody["tools"] = [["google_search": [String: Any]()]]
        }

        // The fastest thinking setting this model takes (see
        // ChatRequestSpeedups.swift). If the model turns it down (400), the
        // question is sent once more without it and the model remembered.
        var thinkingConfigToSend = ChatModelThinkingSettings.modelRejectsThinkingSetting(model)
            ? nil
            : ChatModelThinkingSettings.geminiThinkingConfig(forModel: model)
        var successfulByteStream: URLSession.AsyncBytes?
        while successfulByteStream == nil {
            var requestBodyForThisAttempt = requestBody
            if let thinkingConfigToSend {
                requestBodyForThisAttempt["generationConfig"] = ["thinkingConfig": thinkingConfigToSend]
            }

            var request = URLRequest(url: streamingEndpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 120
            // Send the key as a header, not a URL parameter, so it doesn't end up
            // in logs that record URLs.
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let requestBodyData = try JSONSerialization.data(withJSONObject: requestBodyForThisAttempt)
            request.httpBody = requestBodyData
            let payloadMB = Double(requestBodyData.count) / 1_048_576.0
            let thinkingDescription = thinkingConfigToSend.map { thinkingConfig in
                ", thinking \(thinkingConfig.map { "\($0.key) \($0.value)" }.joined(separator: ", "))"
            } ?? ""
            print("🌐 Gemini streaming request (\(model)): \(String(format: "%.1f", payloadMB))MB, \(images.count) image(s)\(allowWebSearch ? ", web search on" : "")\(thinkingDescription)")

            let (responseByteStream, response) = try await session.bytes(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw NSError(domain: "GeminiAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                var errorBodyLines: [String] = []
                for try await line in responseByteStream.lines {
                    errorBodyLines.append(line)
                }
                let errorBody = errorBodyLines.joined(separator: "\n")
                if thinkingConfigToSend != nil
                    && ChatModelThinkingSettings.errorIsAboutThinkingSetting(statusCode: httpResponse.statusCode, errorText: errorBody) {
                    print("⚡ \(model) doesn't take that thinking setting; asking again without it")
                    ChatModelThinkingSettings.rememberModelRejectsThinkingSetting(model)
                    thinkingConfigToSend = nil
                    continue
                }
                throw NSError(
                    domain: "GeminiAPI",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "API Error (\(httpResponse.statusCode)): \(errorBody)"]
                )
            }

            successfulByteStream = responseByteStream
        }
        guard let byteStream = successfulByteStream else {
            throw NSError(domain: "GeminiAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
        }

        var accumulatedResponseText = ""

        for try await line in byteStream.lines {
            guard line.hasPrefix("data:") else { continue }
            let chunkJSONString = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            guard let chunkJSONData = chunkJSONString.data(using: .utf8),
                  let chunkPayload = (try? JSONSerialization.jsonObject(with: chunkJSONData)) as? [String: Any],
                  let candidates = chunkPayload["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first,
                  let candidateContent = firstCandidate["content"] as? [String: Any],
                  let contentParts = candidateContent["parts"] as? [[String: Any]] else {
                continue
            }

            for contentPart in contentParts {
                // Skip thought summaries; only the answer is spoken.
                let isThoughtPart = (contentPart["thought"] as? Bool) ?? false
                guard !isThoughtPart, let textChunk = contentPart["text"] as? String else { continue }
                accumulatedResponseText += textChunk
                let currentAccumulatedText = accumulatedResponseText
                await onTextChunk(currentAccumulatedText)
            }
        }

        let duration = Date().timeIntervalSince(startTime)
        return (text: accumulatedResponseText, duration: duration)
    }

    /// Screen captures are JPEG; pasted images may be PNG. The declared type
    /// has to match the bytes.
    private static func detectImageMediaType(for imageData: Data) -> String {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        if imageData.count >= 4 && [UInt8](imageData.prefix(4)) == pngSignature {
            return "image/png"
        }
        return "image/jpeg"
    }
}
