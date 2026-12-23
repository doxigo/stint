import Foundation

struct APIError: LocalizedError {
    let status: Int
    let detail: String

    var errorDescription: String? {
        switch status {
        case 401: Product.isKeito ? "Keito rejected the sign-in (401). Check the API key and Company ID in Account."
                                  : "Teamwork rejected the sign-in (401). Sign in again in Settings."
        case 403: "\(Product.service) denied access (403).\(reason.map { " \($0)" } ?? "")"
        case 429: "\(Product.service) is still rate-limiting requests (429). Try again in a minute."
        default: "\(Product.service) returned \(status). \(reason ?? String(detail.prefix(300)))"
        }
    }

#if KEITO
    /// Keito's own explanation (`{"error", "error_description", "message"}`), if there is one.
    var reason: String? {
        struct Body: Decodable { let error: String?; let error_description: String?; let message: String? }
        guard let body = try? JSONDecoder().decode(Body.self, from: Data(detail.utf8)) else { return nil }
        return [body.error_description, body.message, body.error].compactMap { $0 }.first { !$0.isEmpty }
    }
#else
    /// Teamwork's own explanation from a v3 error body (`{"errors":[{"title","detail"}]}`), if there is one.
    var reason: String? {
        struct Body: Decodable {
            struct Item: Decodable { let title: String?; let detail: String? }
            let errors: [Item]?
        }
        guard let item = (try? JSONDecoder().decode(Body.self, from: Data(detail.utf8)))?.errors?.first else { return nil }
        return [item.detail, item.title].compactMap { $0 }.first { !$0.isEmpty }
    }
#endif
}

/// The only HTTP layer. What it asks for is in `TeamworkClient.swift` or, in Stint for Keito, `KeitoClient.swift`:
/// a build has one or the other, with the same calls for the store.
actor APIClient {
    let credentials: Credentials
    let decoder = APIClient.makeDecoder()
    /// Told when requests start (true) and stop (false) waiting out a rate limit, for a status line.
    private let onRateLimit: (@MainActor @Sendable (Bool) -> Void)?
    /// After a 429, no request goes out before this.
    private var resumeAt = Date.distantPast
    private var waiting = 0
#if KEITO
    var keito = KeitoState()
#endif

    /// Retries of one request after 429s (Teamwork allows about 150 requests a minute).
    static let rateLimitRetries = 3
    /// Ephemeral, so nothing the service returns (timers, time, task and project names) is cached on disk. Also used
    /// for the Launchpad sign-in; a `var` only so the checks can route it through their mock transport.
    nonisolated(unsafe) static var session = URLSession(configuration: .ephemeral)

    init(credentials: Credentials, onRateLimit: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        self.credentials = credentials
        self.onRateLimit = onRateLimit
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
#if KEITO
        decoder.keyDecodingStrategy = .convertFromSnakeCase
#endif
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = date(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unreadable date \(text)"))
        }
        return decoder
    }

    /// An ISO 8601 date and time, with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    // MARK: Transport

    func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T {
        try decoder.decode(T.self, from: try await send("GET", path, query: query))
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
              headers: [String: String] = [:]) async throws -> Data {
        try Task.checkCancellation()
        var components = URLComponents(url: credentials.site.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            // URLComponents leaves "+" alone, which servers read as a space ("C++" → "C  ").
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        // Never answered from the session's memory cache: a poll must see time changed on the web.
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        for (name, value) in credentials.headers.merging(headers, uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var retries = 0
        while true {
            try await waitOutRateLimit()
            let (data, response) = try await Self.session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            // A 429 is refused before Teamwork processes the request, so even a time entry's POST is safe to send
            // again. Every request waits, so paging through a large list doesn't keep hitting the limit.
            if status == 429, retries < Self.rateLimitRetries {
                retries += 1
                resumeAt = max(resumeAt, .now.addingTimeInterval(Self.retryDelay(http?.value(forHTTPHeaderField: "Retry-After"))))
                continue
            }
            guard (200..<300).contains(status) else {
                throw APIError(status: status, detail: String(decoding: data.prefix(4000), as: UTF8.self))
            }
            return data
        }
    }

    private func waitOutRateLimit() async throws {
        guard resumeAt > .now else { return }
        waiting += 1
        if waiting == 1 { await onRateLimit?(true) }
        var failure: (any Error)?
        while failure == nil, case let delay = resumeAt.timeIntervalSinceNow, delay > 0 {
            do { try await Task.sleep(for: .seconds(delay)) } catch { failure = error }
        }
        waiting -= 1
        if waiting == 0 { await onRateLimit?(false) }
        if let failure { throw failure }
    }

    /// Seconds to wait after a 429: `Retry-After` (capped at 5 minutes), else 60, as Teamwork documents.
    // ponytail: delay-seconds only; an HTTP-date Retry-After gets the 60 s default.
    static func retryDelay(_ retryAfter: String?) -> TimeInterval {
        guard let seconds = retryAfter.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), seconds >= 0 else { return 60 }
        return TimeInterval(min(seconds, 300))
    }
}
