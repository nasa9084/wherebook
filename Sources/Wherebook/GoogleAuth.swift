import CryptoKit
import Foundation
import Security

/// Signing in to Google for the Drive backup: OAuth 2.0 for installed apps with PKCE, written without an SDK.
/// The browser part (ASWebAuthenticationSession) is driven by the settings screen; this type builds the request,
/// checks the response, exchanges the code, and keeps the refresh token in the keychain
@MainActor
final class GoogleAuth: ObservableObject {
    static let shared = GoogleAuth()

    /// The iOS OAuth client in Google Cloud (not a secret; installed apps cannot keep one)
    nonisolated static let clientID = "725205403751-n8a9jdkals28qjvt63ip7tthadakgqdu.apps.googleusercontent.com"
    /// Only files and folders that Wherebook itself creates (a non-sensitive scope)
    nonisolated static let scope = "https://www.googleapis.com/auth/drive.file"

    /// The reversed client ID, which Google accepts as the redirect scheme of an iOS client
    nonisolated static var callbackScheme: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    nonisolated static var redirectURI: String { "\(callbackScheme):/oauth2redirect" }

    enum AuthError: LocalizedError {
        case cancelled
        case badResponse
        case denied(String)
        case signedOut
        case server(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: String(localized: "ログインをやめました。")
            case .badResponse: String(localized: "Google からの応答を読めませんでした。")
            case .denied(let reason): String(localized: "ログインできませんでした（\(reason)）。")
            case .signedOut: String(localized: "Google のログインが切れました。もう一度ログインしてください。")
            case .server(let message): String(localized: "Google とのやりとりに失敗しました（\(message)）。")
            }
        }
    }

    /// One sign-in attempt: the URL to open in the browser and the values needed to finish it
    struct Request {
        let url: URL
        let verifier: String
        let state: String
    }

    @Published private(set) var isSignedIn: Bool

    private let keychain: Keychain
    private var accessToken: String?
    private var accessTokenExpiry: Date?

    init(keychain: Keychain = Keychain(service: "tech.web-apps.wherebook.google")) {
        self.keychain = keychain
        isSignedIn = keychain.read("refreshToken") != nil
    }

    // MARK: - Signing in

    nonisolated static func makeRequest() -> Request {
        let verifier = randomURLSafeString(byteCount: 32)
        let state = randomURLSafeString(byteCount: 16)
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return Request(url: components.url!, verifier: verifier, state: state)
    }

    /// The authorization code from the URL the browser came back with
    nonisolated static func authorizationCode(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw error == "access_denied" ? AuthError.cancelled : AuthError.denied(error)
        }
        guard value("state") == expectedState, let code = value("code"), !code.isEmpty else {
            throw AuthError.badResponse
        }
        return code
    }

    /// Finish signing in with the URL the browser came back with
    func completeSignIn(callback: URL, request: Request) async throws {
        let code = try Self.authorizationCode(from: callback, expectedState: request.state)
        let tokens = try await tokenRequest([
            "client_id": Self.clientID,
            "code": code,
            "code_verifier": request.verifier,
            "grant_type": "authorization_code",
            "redirect_uri": Self.redirectURI,
        ])
        guard let refreshToken = tokens.refreshToken else { throw AuthError.badResponse }
        try keychain.write(refreshToken, "refreshToken")
        store(tokens)
        isSignedIn = true
    }

    /// Sign out: tell Google to cancel the grant (best effort) and forget the tokens on this device
    func signOut() async {
        if let token = keychain.read("refreshToken") {
            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(["token": token])
            _ = try? await URLSession.shared.data(for: request)
        }
        forget()
    }

    // MARK: - Access tokens

    /// A valid access token, refreshed when it is about to expire
    func validAccessToken(session: URLSession = .shared) async throws -> String {
        if let accessToken, let accessTokenExpiry, accessTokenExpiry > Date().addingTimeInterval(60) {
            return accessToken
        }
        return try await refresh(session: session)
    }

    /// Drop the cached access token (after the API rejects it)
    func invalidateAccessToken() {
        accessToken = nil
        accessTokenExpiry = nil
    }

    private func refresh(session: URLSession) async throws -> String {
        guard let refreshToken = keychain.read("refreshToken") else { throw AuthError.signedOut }
        do {
            let tokens = try await tokenRequest([
                "client_id": Self.clientID,
                "refresh_token": refreshToken,
                "grant_type": "refresh_token",
            ], session: session)
            store(tokens)
            return tokens.accessToken
        } catch AuthError.denied("invalid_grant") {
            // Revoked in the Google account, or expired: the user has to sign in again
            forget()
            throw AuthError.signedOut
        }
    }

    private func store(_ tokens: TokenResponse) {
        accessToken = tokens.accessToken
        accessTokenExpiry = Date().addingTimeInterval(TimeInterval(tokens.expiresIn ?? 3600))
    }

    private func forget() {
        keychain.delete("refreshToken")
        invalidateAccessToken()
        isSignedIn = false
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let expiresIn: Int?
        let refreshToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
        }
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    private func tokenRequest(_ fields: [String: String], session: URLSession = .shared) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(fields)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error ?? "HTTP \(status)"
            throw AuthError.denied(reason)
        }
        guard let tokens = try? JSONDecoder().decode(TokenResponse.self, from: data) else { throw AuthError.badResponse }
        return tokens
    }

    // MARK: - Helpers

    /// PKCE S256: base64url(SHA-256(verifier)) without padding
    nonisolated static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        if SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) != errSecSuccess {
            bytes = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max) }
        }
        return base64URL(Data(bytes))
    }

    nonisolated static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8) ?? Data()
    }
}

/// Generic passwords in the keychain. Readable after the first unlock so backups can run in the background,
/// and never copied to another device
struct Keychain {
    let service: String

    func read(_ account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String, _ account: String) throws {
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery(account).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GoogleAuth.AuthError.server(String(localized: "キーチェーン \(Int(status))")) }
    }

    func delete(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
