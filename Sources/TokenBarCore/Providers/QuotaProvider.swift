import Darwin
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

enum CredentialFileError: Error {
    case missing, unreadable, tooLarge

    var message: String {
        switch self {
        case .missing: "找不到指定的凭证文件，请检查路径。"
        case .unreadable: "请确认凭证路径指向可读取的普通文件。"
        case .tooLarge: "凭证文件过大，已停止读取（上限 1 MiB）。"
        }
    }
}

// Check the descriptor we actually read. O_NONBLOCK also prevents a FIFO from
// blocking before fstat, and the read cap still applies if the file grows.
func readCredential(at url: URL) throws(CredentialFileError) -> Data {
    guard url.isFileURL else { throw .unreadable }
    let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw errno == ENOENT ? .missing : .unreadable }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .unreadable }
    let limit = 1_048_576
    guard info.st_size <= limit else { throw .tooLarge }
    guard let data = try? handle.read(upToCount: limit + 1) else { throw .unreadable }
    guard data.count <= limit else { throw .tooLarge }
    return data
}

enum QuotaHTTPError: Error, Equatable {
    case unauthorized, forbidden, rateLimited(retryAfter: TimeInterval?)
    case server(Int), status(Int), timedOut, cancelled, network, tooLarge, invalidResponse

    var message: String {
        switch self {
        case .unauthorized: "登录状态已失效，请重新登录。"
        case .forbidden: "当前账号没有访问配额的权限。"
        case .rateLimited(let delay?) where (0...Double(UInt32.max)).contains(delay):
            "请求过于频繁，请在 \(Int(delay.rounded(.up))) 秒后重试。"
        case .rateLimited: "请求过于频繁，请稍后重试。"
        case .server: "配额服务暂时不可用，请稍后重试。"
        case .status(let code): "配额请求失败（HTTP \(code)）。"
        case .timedOut: "配额请求超时，请稍后重试。"
        case .cancelled: "刷新已取消。"
        case .network: "无法连接配额服务，请检查网络后重试。"
        case .tooLarge: "配额响应过大，已停止读取（上限 4 MiB）。"
        case .invalidResponse: "无法识别配额服务的响应格式。"
        }
    }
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
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static let responseLimit = 4 * 1_048_576
    static let live = streaming(session: session)

    static func streaming(session: URLSession) -> Self {
        Self { request in
            let (bytes, response) = try await session.bytes(for: request)
            do {
                guard let http = response as? HTTPURLResponse else { throw QuotaHTTPError.invalidResponse }
                try validate(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
                guard http.expectedContentLength <= responseLimit else { throw QuotaHTTPError.tooLarge }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < responseLimit else { throw QuotaHTTPError.tooLarge }
                    data.append(byte)
                }
                return (data, http.statusCode)
            } catch {
                bytes.task.cancel()
                throw error
            }
        }
    }

    private static func validate(_ status: Int, retryAfter: String? = nil) throws(QuotaHTTPError) {
        switch status {
        case 200..<300: return
        case 401: throw .unauthorized
        case 403: throw .forbidden
        case 408: throw .timedOut
        case 429: throw .rateLimited(retryAfter: retryDelay(retryAfter))
        case 500..<600: throw .server(status)
        case 300..<500: throw .status(status)
        default: throw .invalidResponse
        }
    }

    static func retryDelay(_ raw: String?, now: Date = .now) -> TimeInterval? {
        guard let value = nonempty(raw), value.utf8.count <= 64 else { return nil }
        if let seconds = UInt32(value) { return TimeInterval(seconds) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    func request(_ url: URL, token: String, body: [String: String]? = nil,
                 account: String? = nil) async throws(QuotaHTTPError) -> JSONObject {
        guard !Task.isCancelled else { throw .cancelled }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("TokenBar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let data = try? JSONEncoder().encode(body) else { throw .invalidResponse }
            request.httpBody = data
        }
        do {
            let (bytes, status) = try await load(request)
            try Task.checkCancellation()
            try Self.validate(status)
            guard bytes.count <= Self.responseLimit else { throw QuotaHTTPError.tooLarge }
            guard let json = try? jsonObject(bytes) else { throw QuotaHTTPError.invalidResponse }
            return json
        } catch {
            if Task.isCancelled || error is CancellationError { throw .cancelled }
            if let error = error as? QuotaHTTPError { throw error }
            switch (error as? URLError)?.code {
            case .timedOut: throw .timedOut
            case .cancelled: throw .cancelled
            case .userAuthenticationRequired: throw .unauthorized
            case .cannotParseResponse, .badServerResponse, .cannotDecodeContentData: throw .invalidResponse
            default: throw .network
            }
        }
    }
}
