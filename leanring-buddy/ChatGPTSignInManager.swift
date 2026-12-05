//
//  ChatGPTSignInManager.swift
//  leanring-buddy
//
//  "Sign in with ChatGPT": lets someone with a ChatGPT Plus or Pro plan power
//  Clicky with their plan's included usage instead of an API key. OpenAI
//  supports this for open-source and locally run apps. Docs:
//  https://developers.openai.com/siwc/token-sharing-open-source
//
//  Flow: Clicky opens the browser to auth.openai.com with PKCE, the user
//  signs in and allows plan usage, the browser redirects to a one-shot
//  server on 127.0.0.1, Clicky exchanges the code for tokens and keeps them
//  in the Keychain. Requests then go to the public Responses API with the
//  access token, which is refreshed shortly before it expires.
//

import AppKit
import Combine
import CryptoKit
import Foundation
import Security

@MainActor
final class ChatGPTSignInManager: ObservableObject {
    // MARK: - OpenAI Endpoints and Constants

    private static let issuerURLString = "https://auth.openai.com"
    private static let authorizationEndpointURLString = "https://auth.openai.com/api/accounts/authorize"
    private static let tokenEndpointURLString = "https://auth.openai.com/api/accounts/oauth/token"
    private static let openIDConfigurationURLString = "https://auth.openai.com/.well-known/openid-configuration"
    private static let modelCatalogURLString = "https://api.openai.com/v1/models"
    /// The API audience the tokens are issued for.
    private static let tokenResourceURLString = "https://api.openai.com/v1"
    /// Identity scopes, a refresh token (`offline_access`), and permission to
    /// call the API with the user's ChatGPT plan (`resource.invoke` +
    /// `chatgpt.tokens.use.direct`).
    private static let requestedScopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let planUsageScope = "chatgpt.tokens.use.direct"
    /// Used only on the very first sign-in; OpenAI then issues a client id
    /// for this installation, which every later sign-in reuses.
    private static let firstTimeRegistrationClientIdentifier = "dynamic_agent_client"
    private static let appNameShownToUserDuringRegistration = "Clicky"
    /// Where users review and cap how much of their plan Clicky can use.
    static let manageUsagePageURL = URL(string: "https://chatgpt.com/settings/usage")!

    // MARK: - Persistence Keys

    private static let credentialsKeychainAccountName = "chatgpt-sign-in-credentials"
    private static let externalAgentHostIdentifierUserDefaultsKey = "chatGPTExternalAgentHostIdentifier"
    private static let issuedClientIdentifierUserDefaultsKey = "chatGPTIssuedClientIdentifier"

    // MARK: - Published State for the Panel

    @Published private(set) var isSigningIn = false
    @Published private(set) var signedInAccountEmail: String?
    /// False when the user signed in but declined "use my ChatGPT plan".
    @Published private(set) var isPlanUsageEnabled = false
    @Published private(set) var availableModelOptions: [BuddyChatModelOption] = []
    @Published private(set) var lastSignInErrorMessage: String?

    var isSignedIn: Bool { storedCredentials != nil }

    // MARK: - Private State

    private var storedCredentials: ChatGPTStoredCredentials?
    private var signInTask: Task<Void, Never>?
    /// Refresh tokens rotate, so two refreshes running at once would make
    /// one of them use an already-spent token. All callers share this task.
    private var inFlightTokenRefreshTask: Task<String, Error>?

    private let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    init() {
        storedCredentials = Self.loadStoredCredentialsFromKeychain()
        publishSignInState()
        if storedCredentials != nil {
            Task { await refreshAvailableModels() }
        }
    }

    // MARK: - Sign In

    /// Opens the browser to sign in with ChatGPT. Set `forceConsentScreen`
    /// when the user previously declined plan usage and wants to allow it.
    func startSignIn(forceConsentScreen: Bool = false) {
        guard !isSigningIn else { return }

        isSigningIn = true
        lastSignInErrorMessage = nil

        signInTask = Task {
            do {
                try await performSignIn(forceConsentScreen: forceConsentScreen)
            } catch is CancellationError {
                // The user pressed Cancel.
            } catch ChatGPTLoopbackCallbackError.cancelled {
                // The user pressed Cancel.
            } catch {
                print("⚠️ ChatGPT sign-in failed: \(error)")
                lastSignInErrorMessage = error.localizedDescription
            }
            isSigningIn = false
            signInTask = nil
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    private func performSignIn(forceConsentScreen: Bool) async throws {
        let stateValue = Self.makeRandomURLSafeValue()
        let nonceValue = Self.makeRandomURLSafeValue()
        let pkceCodeVerifier = Self.makeRandomURLSafeValue()
        let pkceCodeChallenge = Self.base64URLEncodedString(
            Data(SHA256.hash(data: Data(pkceCodeVerifier.utf8)))
        )

        let previouslyIssuedClientIdentifier = UserDefaults.standard.string(forKey: Self.issuedClientIdentifierUserDefaultsKey)

        let callbackServer = ChatGPTLoopbackCallbackServer()
        defer { callbackServer.stop() }
        let redirectURI = try await callbackServer.startListening(expectedStateValue: stateValue)

        var authorizationURLComponents = URLComponents(string: Self.authorizationEndpointURLString)!
        var authorizationQueryItems: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: previouslyIssuedClientIdentifier ?? Self.firstTimeRegistrationClientIdentifier),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: Self.requestedScopes),
            URLQueryItem(name: "resource", value: Self.tokenResourceURLString),
            URLQueryItem(name: "state", value: stateValue),
            URLQueryItem(name: "nonce", value: nonceValue),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: pkceCodeChallenge),
            URLQueryItem(name: "ext_agent_host_id", value: Self.externalAgentHostIdentifier())
        ]
        if previouslyIssuedClientIdentifier == nil {
            authorizationQueryItems.append(URLQueryItem(name: "agent_name_hint", value: Self.appNameShownToUserDuringRegistration))
        }
        if let previousAccountEmail = storedCredentials?.accountEmail {
            authorizationQueryItems.append(URLQueryItem(name: "login_hint", value: previousAccountEmail))
        }
        if forceConsentScreen {
            authorizationQueryItems.append(URLQueryItem(name: "prompt", value: "consent"))
        }
        authorizationURLComponents.queryItems = authorizationQueryItems

        guard let authorizationURL = authorizationURLComponents.url else {
            throw ChatGPTSignInError.invalidAuthorizationURL
        }
        NSWorkspace.shared.open(authorizationURL)

        let callbackQueryParameters = try await callbackServer.waitForCallbackQueryParameters()

        if let callbackErrorCode = callbackQueryParameters["error"] {
            throw callbackErrorCode == "access_denied"
                ? ChatGPTSignInError.userDeniedAccess
                : ChatGPTSignInError.serverReturnedError(errorCode: callbackErrorCode)
        }

        guard let authorizationCode = callbackQueryParameters["code"], !authorizationCode.isEmpty else {
            throw ChatGPTSignInError.registrationIncomplete
        }

        // A first sign-in returns the newly issued client id. A later sign-in
        // may omit it, and must never return a different one.
        let returnedClientIdentifier = callbackQueryParameters["client_id"]
        if let previouslyIssuedClientIdentifier,
           let returnedClientIdentifier,
           returnedClientIdentifier != previouslyIssuedClientIdentifier {
            throw ChatGPTSignInError.registrationIncomplete
        }
        guard let issuedClientIdentifier = returnedClientIdentifier ?? previouslyIssuedClientIdentifier,
              issuedClientIdentifier != Self.firstTimeRegistrationClientIdentifier else {
            throw ChatGPTSignInError.registrationIncomplete
        }

        // Save the client id before exchanging the code, so that if the
        // exchange fails the next attempt reuses this registration instead of
        // registering Clicky again.
        UserDefaults.standard.set(issuedClientIdentifier, forKey: Self.issuedClientIdentifierUserDefaultsKey)

        let tokenResponse = try await requestTokens(formFields: [
            "grant_type": "authorization_code",
            "client_id": issuedClientIdentifier,
            "code": authorizationCode,
            "code_verifier": pkceCodeVerifier,
            "redirect_uri": redirectURI,
            "resource": Self.tokenResourceURLString
        ])

        guard let identityToken = tokenResponse["id_token"] as? String else {
            throw ChatGPTSignInError.invalidIdentityToken
        }
        let verifiedIdentity = try Self.validateIdentityTokenClaims(
            identityToken: identityToken,
            expectedClientIdentifier: issuedClientIdentifier,
            expectedNonce: nonceValue
        )

        let newCredentials = try Self.makeCredentials(
            fromTokenResponse: tokenResponse,
            clientIdentifier: issuedClientIdentifier,
            accountEmail: verifiedIdentity.email,
            accountSubject: verifiedIdentity.subject,
            previousCredentials: nil
        )

        saveCredentials(newCredentials)
        await refreshAvailableModels()
    }

    // MARK: - Sign Out

    /// Forgets the tokens on this Mac and asks OpenAI to revoke them. The
    /// issued client id is kept so signing in again reuses Clicky's
    /// registration instead of creating another one.
    func signOut() {
        let credentialsToRevoke = storedCredentials
        storedCredentials = nil
        inFlightTokenRefreshTask?.cancel()
        inFlightTokenRefreshTask = nil
        ClickyKeychainStore.deleteSecret(forAccountName: Self.credentialsKeychainAccountName)
        availableModelOptions = []
        publishSignInState()

        if let credentialsToRevoke {
            Task { await revokeRefreshTokenBestEffort(credentials: credentialsToRevoke) }
        }
    }

    private func revokeRefreshTokenBestEffort(credentials: ChatGPTStoredCredentials) async {
        do {
            let (configurationData, _) = try await urlSession.data(from: URL(string: Self.openIDConfigurationURLString)!)
            guard let configuration = try JSONSerialization.jsonObject(with: configurationData) as? [String: Any],
                  let revocationEndpointString = configuration["revocation_endpoint"] as? String,
                  let revocationEndpointURL = URL(string: revocationEndpointString),
                  revocationEndpointURL.host == URL(string: Self.issuerURLString)?.host else {
                return
            }

            var revocationRequest = URLRequest(url: revocationEndpointURL)
            revocationRequest.httpMethod = "POST"
            revocationRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            revocationRequest.httpBody = Self.formURLEncodedBody([
                "token": credentials.refreshToken,
                "token_type_hint": "refresh_token",
                "client_id": credentials.clientIdentifier
            ])
            _ = try await urlSession.data(for: revocationRequest)
        } catch {
            print("⚠️ ChatGPT token revocation failed (local sign-out still done): \(error)")
        }
    }

    // MARK: - Access Tokens

    /// Returns an access token that is valid for at least another minute,
    /// refreshing it first if needed. Throws a `BuddyChatProviderSetupError`
    /// the user can act on when there is no usable sign-in.
    func validAccessToken() async throws -> String {
        guard let currentCredentials = storedCredentials else {
            throw BuddyChatProviderSetupError.chatGPTNotSignedIn
        }
        guard currentCredentials.grantedScopes.contains(Self.planUsageScope) else {
            throw BuddyChatProviderSetupError.chatGPTPlanUsageNotEnabled
        }

        let refreshSafetyMarginInSeconds: TimeInterval = 60
        let accessTokenIsStillFresh = currentCredentials.accessTokenExpirationDate.timeIntervalSinceNow > refreshSafetyMarginInSeconds
        if accessTokenIsStillFresh {
            return currentCredentials.accessToken
        }

        // OpenAI may say a refresh isn't allowed until a certain time. If the
        // current token still works until then, keep using it.
        if let earliestAllowedRefreshDate = currentCredentials.earliestAllowedRefreshDate,
           earliestAllowedRefreshDate > Date(),
           currentCredentials.accessTokenExpirationDate > Date() {
            return currentCredentials.accessToken
        }

        if let inFlightTokenRefreshTask {
            return try await inFlightTokenRefreshTask.value
        }

        let tokenRefreshTask = Task<String, Error> {
            try await self.refreshAccessToken(using: currentCredentials)
        }
        inFlightTokenRefreshTask = tokenRefreshTask
        defer { inFlightTokenRefreshTask = nil }
        return try await tokenRefreshTask.value
    }

    private func refreshAccessToken(using currentCredentials: ChatGPTStoredCredentials) async throws -> String {
        let tokenResponse: [String: Any]
        do {
            tokenResponse = try await requestTokens(formFields: [
                "grant_type": "refresh_token",
                "client_id": currentCredentials.clientIdentifier,
                "refresh_token": currentCredentials.refreshToken,
                "resource": Self.tokenResourceURLString
            ])
        } catch ChatGPTSignInError.serverReturnedError(let errorCode) where Self.unusableRefreshTokenErrorCodes.contains(errorCode) {
            // The refresh token is dead: forget it so the panel shows the
            // sign-in button again.
            print("⚠️ ChatGPT refresh token unusable (\(errorCode)); signing out locally")
            signOut()
            throw BuddyChatProviderSetupError.chatGPTSessionExpired
        }

        var refreshedAccountSubject = currentCredentials.accountSubject
        var refreshedAccountEmail = currentCredentials.accountEmail
        if let refreshedIdentityToken = tokenResponse["id_token"] as? String {
            let refreshedIdentity = try Self.validateIdentityTokenClaims(
                identityToken: refreshedIdentityToken,
                expectedClientIdentifier: currentCredentials.clientIdentifier,
                expectedNonce: nil
            )
            guard refreshedIdentity.subject == currentCredentials.accountSubject else {
                signOut()
                throw BuddyChatProviderSetupError.chatGPTSessionExpired
            }
            refreshedAccountSubject = refreshedIdentity.subject
            refreshedAccountEmail = refreshedIdentity.email ?? refreshedAccountEmail
        }

        let refreshedCredentials = try Self.makeCredentials(
            fromTokenResponse: tokenResponse,
            clientIdentifier: currentCredentials.clientIdentifier,
            accountEmail: refreshedAccountEmail,
            accountSubject: refreshedAccountSubject,
            previousCredentials: currentCredentials
        )
        saveCredentials(refreshedCredentials)
        return refreshedCredentials.accessToken
    }

    /// Error codes from OpenAI's docs that mean the refresh token can never
    /// work again and the user has to sign in.
    private static let unusableRefreshTokenErrorCodes: Set<String> = [
        "invalid_grant",
        "invalid_refresh_token",
        "token_expired",
        "refresh_token_expired",
        "refresh_token_invalidated",
        "refresh_token_reused"
    ]

    // MARK: - Model Catalog

    /// Loads the models this ChatGPT account may use. The list depends on the
    /// account's plan, so it is fetched instead of hard coded.
    func refreshAvailableModels() async {
        guard isSignedIn, isPlanUsageEnabled else {
            availableModelOptions = []
            return
        }

        do {
            let accessToken = try await validAccessToken()
            var modelCatalogRequest = URLRequest(url: URL(string: Self.modelCatalogURLString)!)
            modelCatalogRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            modelCatalogRequest.setValue("application/json", forHTTPHeaderField: "Accept")

            let (catalogData, catalogResponse) = try await urlSession.data(for: modelCatalogRequest)
            guard let httpResponse = catalogResponse as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode),
                  let catalogJSON = try JSONSerialization.jsonObject(with: catalogData) as? [String: Any],
                  let catalogEntries = catalogJSON["models"] as? [[String: Any]] else {
                print("⚠️ ChatGPT model catalog: unexpected response")
                return
            }

            // Keep only models meant to be shown, in the server's order.
            availableModelOptions = catalogEntries.compactMap { catalogEntry in
                guard (catalogEntry["visibility"] as? String) == "list",
                      let modelSlug = catalogEntry["slug"] as? String, !modelSlug.isEmpty else {
                    return nil
                }
                let modelDisplayName = (catalogEntry["display_name"] as? String) ?? modelSlug
                return BuddyChatModelOption(modelIdentifier: modelSlug, displayName: modelDisplayName)
            }
            print("🤖 ChatGPT plan models: \(availableModelOptions.map(\.modelIdentifier))")
        } catch {
            print("⚠️ ChatGPT model catalog failed: \(error)")
        }
    }

    // MARK: - Token Endpoint

    private func requestTokens(formFields: [String: String]) async throws -> [String: Any] {
        var tokenRequest = URLRequest(url: URL(string: Self.tokenEndpointURLString)!)
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        tokenRequest.httpBody = Self.formURLEncodedBody(formFields)

        let (responseData, response) = try await urlSession.data(for: tokenRequest)
        let responseJSON = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any]

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode),
              let responseJSON else {
            let serverErrorCode = (responseJSON?["error"] as? String)
                ?? ((responseJSON?["error"] as? [String: Any])?["code"] as? String)
                ?? "http_\((response as? HTTPURLResponse)?.statusCode ?? -1)"
            throw ChatGPTSignInError.serverReturnedError(errorCode: serverErrorCode)
        }
        return responseJSON
    }

    // MARK: - Credentials

    private static func makeCredentials(
        fromTokenResponse tokenResponse: [String: Any],
        clientIdentifier: String,
        accountEmail: String?,
        accountSubject: String,
        previousCredentials: ChatGPTStoredCredentials?
    ) throws -> ChatGPTStoredCredentials {
        guard let accessToken = tokenResponse["access_token"] as? String, !accessToken.isEmpty,
              let tokenType = tokenResponse["token_type"] as? String, tokenType.lowercased() == "bearer",
              let expiresInSeconds = (tokenResponse["expires_in"] as? NSNumber)?.doubleValue, expiresInSeconds > 0 else {
            throw ChatGPTSignInError.incompleteTokenResponse
        }

        // Refresh tokens rotate: every refresh returns a replacement.
        guard let refreshToken = (tokenResponse["refresh_token"] as? String) ?? previousCredentials?.refreshToken,
              !refreshToken.isEmpty else {
            throw ChatGPTSignInError.incompleteTokenResponse
        }

        // A refresh may leave out `scope` when the grant didn't change.
        let grantedScopes: [String]
        if let scopeString = tokenResponse["scope"] as? String {
            grantedScopes = scopeString.split(separator: " ").map(String.init)
        } else if let previousCredentials {
            grantedScopes = previousCredentials.grantedScopes
        } else {
            throw ChatGPTSignInError.incompleteTokenResponse
        }

        return ChatGPTStoredCredentials(
            clientIdentifier: clientIdentifier,
            accessToken: accessToken,
            refreshToken: refreshToken,
            accessTokenExpirationDate: Date().addingTimeInterval(expiresInSeconds),
            earliestAllowedRefreshDate: parseEarliestRefreshDate(tokenResponse["earliest_refresh_at"]),
            grantedScopes: grantedScopes,
            accountEmail: accountEmail,
            accountSubject: accountSubject
        )
    }

    /// `earliest_refresh_at` may arrive as Unix seconds or an ISO 8601 string.
    private static func parseEarliestRefreshDate(_ earliestRefreshValue: Any?) -> Date? {
        if let unixSeconds = (earliestRefreshValue as? NSNumber)?.doubleValue {
            return Date(timeIntervalSince1970: unixSeconds)
        }
        if let isoDateString = earliestRefreshValue as? String {
            return ISO8601DateFormatter().date(from: isoDateString)
        }
        return nil
    }

    private func saveCredentials(_ credentials: ChatGPTStoredCredentials) {
        storedCredentials = credentials
        if let encodedCredentials = try? JSONEncoder().encode(credentials),
           let encodedCredentialsString = String(data: encodedCredentials, encoding: .utf8) {
            ClickyKeychainStore.saveSecret(encodedCredentialsString, forAccountName: Self.credentialsKeychainAccountName)
        }
        publishSignInState()
    }

    private static func loadStoredCredentialsFromKeychain() -> ChatGPTStoredCredentials? {
        guard let encodedCredentialsString = ClickyKeychainStore.readSecret(forAccountName: credentialsKeychainAccountName),
              let encodedCredentials = encodedCredentialsString.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(ChatGPTStoredCredentials.self, from: encodedCredentials)
    }

    private func publishSignInState() {
        signedInAccountEmail = storedCredentials?.accountEmail
        isPlanUsageEnabled = storedCredentials?.grantedScopes.contains(Self.planUsageScope) ?? false
    }

    // MARK: - Identity Token

    /// Checks the ID token's issuer, audience, expiry and nonce, and returns
    /// the account it identifies.
    ///
    /// The token's signature is not checked here. That is allowed because
    /// Clicky receives this token directly from OpenAI's token endpoint over
    /// TLS (OpenID Connect Core section 3.1.3.7 lets TLS server validation
    /// stand in for signature validation in that case). It is only used to
    /// show the signed-in email and to make sure a refresh stays on the same
    /// account; access to the API is enforced by OpenAI on the access token.
    private static func validateIdentityTokenClaims(
        identityToken: String,
        expectedClientIdentifier: String,
        expectedNonce: String?
    ) throws -> (subject: String, email: String?) {
        let tokenSegments = identityToken.split(separator: ".")
        guard tokenSegments.count == 3,
              let payloadData = base64URLDecodedData(String(tokenSegments[1])),
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        guard (payload["iss"] as? String) == issuerURLString else {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        let audienceValues: [String]
        if let singleAudience = payload["aud"] as? String {
            audienceValues = [singleAudience]
        } else {
            audienceValues = (payload["aud"] as? [String]) ?? []
        }
        guard audienceValues.contains(expectedClientIdentifier) else {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        if let expirationSeconds = (payload["exp"] as? NSNumber)?.doubleValue,
           Date(timeIntervalSince1970: expirationSeconds).addingTimeInterval(5) < Date() {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        if let expectedNonce, (payload["nonce"] as? String) != expectedNonce {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        guard let subject = payload["sub"] as? String, !subject.isEmpty else {
            throw ChatGPTSignInError.invalidIdentityToken
        }

        return (subject: subject, email: payload["email"] as? String)
    }

    // MARK: - Helpers

    /// A stable, random id for this installation of Clicky, created once and
    /// sent on every sign-in as OpenAI's `ext_agent_host_id`.
    private static func externalAgentHostIdentifier() -> String {
        if let existingHostIdentifier = UserDefaults.standard.string(forKey: externalAgentHostIdentifierUserDefaultsKey) {
            return existingHostIdentifier
        }
        let newHostIdentifier = "urn:uuid:\(UUID().uuidString.lowercased())"
        UserDefaults.standard.set(newHostIdentifier, forKey: externalAgentHostIdentifierUserDefaultsKey)
        return newHostIdentifier
    }

    private static func makeRandomURLSafeValue() -> String {
        var randomBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        return base64URLEncodedString(Data(randomBytes))
    }

    private static func base64URLEncodedString(_ data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecodedData(_ base64URLString: String) -> Data? {
        var base64String = base64URLString
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddingLength = (4 - base64String.count % 4) % 4
        base64String += String(repeating: "=", count: paddingLength)
        return Data(base64Encoded: base64String)
    }

    private static func formURLEncodedBody(_ formFields: [String: String]) -> Data {
        // Encode everything except unreserved characters, so "+" and "="
        // inside tokens survive form decoding.
        var allowedCharacters = CharacterSet.alphanumerics
        allowedCharacters.insert(charactersIn: "-._~")

        let encodedPairs = formFields.map { fieldName, fieldValue in
            let encodedFieldName = fieldName.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? fieldName
            let encodedFieldValue = fieldValue.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? fieldValue
            return "\(encodedFieldName)=\(encodedFieldValue)"
        }
        return Data(encodedPairs.joined(separator: "&").utf8)
    }
}

/// Everything Clicky keeps about one ChatGPT sign-in. Stored as JSON in the
/// Keychain, never on disk in plain text.
nonisolated struct ChatGPTStoredCredentials: Codable {
    let clientIdentifier: String
    let accessToken: String
    let refreshToken: String
    let accessTokenExpirationDate: Date
    let earliestAllowedRefreshDate: Date?
    let grantedScopes: [String]
    let accountEmail: String?
    let accountSubject: String
}

nonisolated enum ChatGPTSignInError: LocalizedError {
    case invalidAuthorizationURL
    case userDeniedAccess
    case registrationIncomplete
    case invalidIdentityToken
    case incompleteTokenResponse
    case serverReturnedError(errorCode: String)

    var errorDescription: String? {
        switch self {
        case .invalidAuthorizationURL:
            return "Clicky couldn't build the ChatGPT sign-in link."
        case .userDeniedAccess:
            return "Sign-in was cancelled in the browser."
        case .registrationIncomplete:
            return "ChatGPT didn't finish registering Clicky. Please try again."
        case .invalidIdentityToken:
            return "ChatGPT's sign-in response couldn't be verified. Please try again."
        case .incompleteTokenResponse:
            return "ChatGPT returned incomplete sign-in details. Please try again."
        case .serverReturnedError(let errorCode):
            return "ChatGPT sign-in failed (\(errorCode)). Please try again."
        }
    }
}
