import Foundation
import CoreFoundation

public protocol QuotaProvider: Sendable {
    var kind: ProviderKind { get }
    func fetchSnapshot() async -> ProviderSnapshot
}

typealias JSONObject = [String: Any]

func jsonObject(_ data: Data) throws -> JSONObject {
    guard let object = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
        throw URLError(.cannotParseResponse)
    }
    return object
}

func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
        return nil
    }
    return n.doubleValue
}

func nonempty(_ value: Any?) -> String? {
    guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct QuotaHTTP: Sendable {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, Int)
    let load: Load

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static let live = Self { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func request(_ url: URL, token: String, body: [String: String]? = nil, account: String? = nil) async throws -> JSONObject {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("TokenBar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (bytes, status) = try await load(request)
        if status == 401 || status == 403 { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        return try jsonObject(bytes)
    }
}
