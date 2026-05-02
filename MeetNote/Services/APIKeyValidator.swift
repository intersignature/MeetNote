import Foundation

/// State machine for API key verification. Lives in `AppState` so it survives
/// Settings window close/reopen — we only re-run validation after an app
/// relaunch or when the user edits the key.
enum KeyValidationState: Equatable {
    case idle
    case validating
    case valid(APIKeyValidator.RateLimitInfo)
    case invalid(String)
}

extension Result where Success == APIKeyValidator.RateLimitInfo, Failure == APIKeyValidator.ValidationError {
    var toState: KeyValidationState {
        switch self {
        case .success(let info): return .valid(info)
        case .failure(let err): return .invalid(err.errorDescription ?? "Validation failed.")
        }
    }
}

enum APIKeyValidator {
    enum Provider {
        case openAI
        case anthropic

        var usageDashboardURL: URL {
            switch self {
            case .openAI:
                return URL(string: "https://platform.openai.com/usage")!
            case .anthropic:
                return URL(string: "https://console.anthropic.com/settings/billing")!
            }
        }
    }

    /// Rate-limit snapshot parsed from the validation response headers.
    /// Neither provider exposes a credit balance via a user/project key, so
    /// this is the closest "how much runway is left?" signal available.
    struct RateLimitInfo: Equatable {
        var requestsRemaining: Int?
        var requestsLimit: Int?
        var tokensRemaining: Int?
        var tokensLimit: Int?
        var resetLabel: String?

        var isEmpty: Bool {
            requestsRemaining == nil && requestsLimit == nil
                && tokensRemaining == nil && tokensLimit == nil
        }
    }

    enum ValidationError: LocalizedError {
        case empty
        case unauthorized
        case network(String)
        case unexpectedStatus(Int, String)

        var errorDescription: String? {
            switch self {
            case .empty:
                return "Key is empty."
            case .unauthorized:
                return "Key was rejected by the server (401/403). Double-check the value."
            case .network(let msg):
                return "Couldn't reach the API: \(msg)"
            case .unexpectedStatus(let code, let body):
                let trimmed = body.prefix(160)
                return "Unexpected response (\(code)): \(trimmed)"
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Performs a minimal authenticated request to verify the key is accepted.
    /// On success, returns rate-limit headers parsed from the response (may be
    /// empty if the listing endpoint doesn't expose them).
    /// OpenAI:    `GET /v1/models`
    /// Anthropic: `GET /v1/models`
    static func validate(_ key: String, provider: Provider) async -> Result<RateLimitInfo, ValidationError> {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }

        var request: URLRequest
        switch provider {
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.httpMethod = "GET"
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
            request.httpMethod = "GET"
            request.setValue(trimmed, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }

        let started = AppLogger.shared.logRequest(
            tag: "APIKeyValidator",
            method: "GET",
            url: request.url,
            extra: "provider=\(provider == .openAI ? "openai" : "anthropic")"
        )

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                AppLogger.shared.logResponse(tag: "APIKeyValidator", started: started, status: -1, bodySize: data.count, message: "non-HTTP response")
                return .failure(.network("no HTTP response"))
            }
            switch http.statusCode {
            case 200:
                AppLogger.shared.logResponse(tag: "APIKeyValidator", started: started, status: 200, bodySize: data.count)
                return .success(parseRateLimits(http: http, provider: provider))
            case 401, 403:
                AppLogger.shared.logResponse(tag: "APIKeyValidator", started: started, status: http.statusCode, bodySize: data.count, message: "unauthorized")
                return .failure(.unauthorized)
            default:
                let body = String(data: data, encoding: .utf8) ?? ""
                AppLogger.shared.logResponse(tag: "APIKeyValidator", started: started, status: http.statusCode, bodySize: data.count, message: body)
                return .failure(.unexpectedStatus(http.statusCode, body))
            }
        } catch {
            AppLogger.shared.logResponseError(tag: "APIKeyValidator", started: started, error: error)
            return .failure(.network(error.localizedDescription))
        }
    }

    private static func parseRateLimits(http: HTTPURLResponse, provider: Provider) -> RateLimitInfo {
        func intHeader(_ name: String) -> Int? {
            guard let raw = http.value(forHTTPHeaderField: name) else { return nil }
            return Int(raw.trimmingCharacters(in: .whitespaces))
        }
        func stringHeader(_ name: String) -> String? {
            http.value(forHTTPHeaderField: name)
        }

        switch provider {
        case .openAI:
            return RateLimitInfo(
                requestsRemaining: intHeader("x-ratelimit-remaining-requests"),
                requestsLimit: intHeader("x-ratelimit-limit-requests"),
                tokensRemaining: intHeader("x-ratelimit-remaining-tokens"),
                tokensLimit: intHeader("x-ratelimit-limit-tokens"),
                resetLabel: stringHeader("x-ratelimit-reset-tokens")
                    ?? stringHeader("x-ratelimit-reset-requests")
            )
        case .anthropic:
            return RateLimitInfo(
                requestsRemaining: intHeader("anthropic-ratelimit-requests-remaining"),
                requestsLimit: intHeader("anthropic-ratelimit-requests-limit"),
                tokensRemaining: intHeader("anthropic-ratelimit-tokens-remaining"),
                tokensLimit: intHeader("anthropic-ratelimit-tokens-limit"),
                resetLabel: stringHeader("anthropic-ratelimit-tokens-reset")
                    ?? stringHeader("anthropic-ratelimit-requests-reset")
            )
        }
    }
}
