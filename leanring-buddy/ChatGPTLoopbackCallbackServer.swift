//
//  ChatGPTLoopbackCallbackServer.swift
//  leanring-buddy
//
//  A tiny one-shot HTTP server on 127.0.0.1 that receives the browser
//  redirect at the end of "Sign in with ChatGPT". OpenAI only allows HTTP
//  loopback redirect URIs on 127.0.0.1 for local apps (not `localhost` and
//  not custom URL schemes), so Clicky listens there for the single
//  `/auth/callback?code=...&state=...` request and then shuts down.
//

import Foundation
import Network

nonisolated enum ChatGPTLoopbackCallbackError: LocalizedError {
    case couldNotStartListener
    case listenerStopped
    case timedOut
    case cancelled

    var errorDescription: String? {
        switch self {
        case .couldNotStartListener:
            return "Clicky couldn't open a local port for the ChatGPT sign-in. Close other copies of Clicky and try again."
        case .listenerStopped:
            return "The local sign-in listener stopped. Please try again."
        case .timedOut:
            return "Sign-in timed out. Please try again."
        case .cancelled:
            return "Sign-in was cancelled."
        }
    }
}

/// All state is touched only on `serverQueue`, which is why this is safe to
/// mark as `@unchecked Sendable`. It is `nonisolated` because the project
/// defaults every type to the main actor, and this server's work happens on
/// its own queue.
nonisolated final class ChatGPTLoopbackCallbackServer: @unchecked Sendable {
    static let callbackPath = "/auth/callback"

    /// The port OpenAI's docs use in their examples. If it is busy, the
    /// server falls back to any free port; OpenAI allows the port to change
    /// between sign-ins as long as the scheme, host and path stay the same.
    private static let preferredPortNumber: UInt16 = 1455

    /// How long to wait for the user to finish signing in in the browser.
    private static let callbackTimeoutInSeconds: TimeInterval = 300

    private let serverQueue = DispatchQueue(label: "com.clicky.chatgpt-loopback-callback")
    private var listener: NWListener?
    /// Resumed once the listener is ready (with its port) or fails to start.
    private var listenerStartContinuation: CheckedContinuation<UInt16, Error>?
    private var listeningPortNumber: UInt16 = 0
    private var expectedStateValue: String = ""

    private var callbackContinuation: CheckedContinuation<[String: String], Error>?
    /// Holds the result if the browser redirect arrives before anyone is
    /// awaiting it.
    private var earlyCallbackResult: Result<[String: String], Error>?
    private var hasFinished = false

    /// Starts listening and returns the redirect URI to put in the
    /// authorization URL. `expectedStateValue` is the random `state` sent to
    /// OpenAI; requests that don't echo it back are ignored.
    func startListening(expectedStateValue: String) async throws -> String {
        serverQueue.sync {
            self.expectedStateValue = expectedStateValue
        }

        let candidatePortNumbers: [UInt16] = [Self.preferredPortNumber, 0]
        for candidatePortNumber in candidatePortNumbers {
            if let boundPortNumber = try? await startListener(onPortNumber: candidatePortNumber) {
                serverQueue.sync {
                    self.listeningPortNumber = boundPortNumber
                }
                serverQueue.asyncAfter(deadline: .now() + Self.callbackTimeoutInSeconds) { [weak self] in
                    self?.finish(with: .failure(ChatGPTLoopbackCallbackError.timedOut))
                }
                return "http://127.0.0.1:\(boundPortNumber)\(Self.callbackPath)"
            }
        }
        throw ChatGPTLoopbackCallbackError.couldNotStartListener
    }

    /// Waits for the browser redirect and returns its query parameters
    /// (`code`, `state`, `client_id`, or `error`).
    func waitForCallbackQueryParameters() async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                serverQueue.async {
                    if let earlyCallbackResult = self.earlyCallbackResult {
                        continuation.resume(with: earlyCallbackResult)
                    } else if self.hasFinished {
                        continuation.resume(throwing: ChatGPTLoopbackCallbackError.listenerStopped)
                    } else {
                        self.callbackContinuation = continuation
                    }
                }
            }
        } onCancel: {
            self.finish(with: .failure(ChatGPTLoopbackCallbackError.cancelled))
        }
    }

    /// Stops listening. Any pending wait fails with `cancelled`.
    func stop() {
        finish(with: .failure(ChatGPTLoopbackCallbackError.cancelled))
    }

    // MARK: - Listener

    private func startListener(onPortNumber portNumber: UInt16) async throws -> UInt16 {
        let listenerParameters = NWParameters.tcp
        listenerParameters.allowLocalEndpointReuse = true
        // Bind to the loopback address only, so nothing on the network can
        // reach the callback server.
        let localPort: NWEndpoint.Port = portNumber == 0 ? .any : (NWEndpoint.Port(rawValue: portNumber) ?? .any)
        listenerParameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: localPort)

        let newListener = try NWListener(using: listenerParameters, on: localPort)

        return try await withCheckedThrowingContinuation { continuation in
            serverQueue.sync {
                self.listenerStartContinuation = continuation
                self.listener = newListener
            }

            newListener.stateUpdateHandler = { [weak self, weak newListener] listenerState in
                guard let self else { return }
                switch listenerState {
                case .ready:
                    let boundPortNumber = newListener?.port?.rawValue ?? portNumber
                    if let listenerStartContinuation = self.listenerStartContinuation {
                        self.listenerStartContinuation = nil
                        listenerStartContinuation.resume(returning: boundPortNumber)
                    }
                case .failed(let listenerError):
                    newListener?.cancel()
                    if let listenerStartContinuation = self.listenerStartContinuation {
                        self.listenerStartContinuation = nil
                        listenerStartContinuation.resume(throwing: listenerError)
                    } else {
                        self.finish(with: .failure(ChatGPTLoopbackCallbackError.listenerStopped))
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] incomingConnection in
                self?.handleIncomingConnection(incomingConnection)
            }

            newListener.start(queue: serverQueue)
        }
    }

    // MARK: - Request Handling

    private func handleIncomingConnection(_ incomingConnection: NWConnection) {
        incomingConnection.start(queue: serverQueue)
        receiveRequestHead(on: incomingConnection, accumulatedRequestData: Data())
    }

    /// Reads until the end of the HTTP request headers. The callback is a
    /// plain GET with no body, so the headers are all we need.
    private func receiveRequestHead(on incomingConnection: NWConnection, accumulatedRequestData: Data) {
        incomingConnection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] receivedData, _, isComplete, receiveError in
            guard let self else { return }

            var requestData = accumulatedRequestData
            if let receivedData {
                requestData.append(receivedData)
            }

            let headerTerminator = Data("\r\n\r\n".utf8)
            if requestData.range(of: headerTerminator) != nil {
                self.respondToRequest(requestData, on: incomingConnection)
            } else if isComplete || receiveError != nil || requestData.count > 65_536 {
                incomingConnection.cancel()
            } else {
                self.receiveRequestHead(on: incomingConnection, accumulatedRequestData: requestData)
            }
        }
    }

    private func respondToRequest(_ requestData: Data, on incomingConnection: NWConnection) {
        guard let requestText = String(data: requestData, encoding: .utf8) else {
            sendResponse(statusLine: "400 Bad Request", htmlBody: "Invalid request", on: incomingConnection)
            return
        }

        let requestLines = requestText.components(separatedBy: "\r\n")
        let requestLineParts = (requestLines.first ?? "").split(separator: " ")
        guard requestLineParts.count >= 2,
              requestLineParts[0] == "GET",
              let requestURLComponents = URLComponents(string: "http://127.0.0.1\(requestLineParts[1])"),
              requestURLComponents.path == Self.callbackPath,
              !hasFinished else {
            sendResponse(statusLine: "404 Not Found", htmlBody: "Not found", on: incomingConnection)
            return
        }

        // Reject requests whose Host header isn't our exact loopback address,
        // which blocks DNS-rebinding pages from poking the callback server.
        let expectedHostHeaderValue = "127.0.0.1:\(listeningPortNumber)"
        let hostHeaderValue = requestLines
            .first(where: { $0.lowercased().hasPrefix("host:") })?
            .dropFirst("host:".count)
            .trimmingCharacters(in: .whitespaces)
        guard hostHeaderValue == expectedHostHeaderValue else {
            sendResponse(statusLine: "404 Not Found", htmlBody: "Not found", on: incomingConnection)
            return
        }

        var callbackQueryParameters: [String: String] = [:]
        for queryItem in requestURLComponents.queryItems ?? [] {
            // A repeated parameter is a sign of tampering; refuse the request.
            if callbackQueryParameters[queryItem.name] != nil {
                sendResponse(statusLine: "400 Bad Request", htmlBody: "Invalid sign-in response.", on: incomingConnection)
                return
            }
            callbackQueryParameters[queryItem.name] = queryItem.value ?? ""
        }

        // An unrelated request that doesn't carry our state must not end the
        // pending sign-in, so answer it and keep waiting.
        guard callbackQueryParameters["state"] == expectedStateValue else {
            sendResponse(
                statusLine: "400 Bad Request",
                htmlBody: "Invalid sign-in state. Return to the browser tab that started sign-in.",
                on: incomingConnection
            )
            return
        }

        let returnToAppPage = """
        <!doctype html><html lang="en"><meta charset="utf-8"><title>Return to Clicky</title>
        <style>body{font:17px -apple-system,system-ui;max-width:32rem;margin:18vh auto;padding:24px;color:#202123}h1{font-size:26px}</style>
        <h1>You're all set</h1><p>Clicky is finishing your ChatGPT sign-in. You can close this tab.</p></html>
        """
        sendResponse(statusLine: "200 OK", htmlBody: returnToAppPage, on: incomingConnection)
        finish(with: .success(callbackQueryParameters))
    }

    private func sendResponse(statusLine: String, htmlBody: String, on incomingConnection: NWConnection) {
        let bodyData = Data(htmlBody.utf8)
        let responseHead = [
            "HTTP/1.1 \(statusLine)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var responseData = Data(responseHead.utf8)
        responseData.append(bodyData)

        incomingConnection.send(content: responseData, completion: .contentProcessed { _ in
            incomingConnection.cancel()
        })
    }

    // MARK: - Completion

    /// Delivers the result once, then shuts the listener down. Safe to call
    /// from any thread.
    private func finish(with callbackResult: Result<[String: String], Error>) {
        serverQueue.async {
            guard !self.hasFinished else { return }
            self.hasFinished = true

            if let callbackContinuation = self.callbackContinuation {
                self.callbackContinuation = nil
                callbackContinuation.resume(with: callbackResult)
            } else {
                self.earlyCallbackResult = callbackResult
            }

            // Give the browser's response a moment to flush before closing.
            self.serverQueue.asyncAfter(deadline: .now() + 1) {
                self.listener?.cancel()
                self.listener = nil
            }
        }
    }
}
