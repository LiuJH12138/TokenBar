import CryptoKit
import Foundation

public actor GeminiLocalProvider: QuotaProvider {
    public nonisolated let kind = ProviderKind.geminiLocal
    private let credentialURLs: [URL]
    private let antigravityURL: URL
    private let keychain: KeychainStore?
    private let http: QuotaHTTP
    private let hasCustomPath: Bool
    private var cachedProject: (key: SHA256.Digest, project: String)?
    private var refreshID: UInt64 = 0

    public static let standardCredentialURLs = [".gemini/oauth_creds.json", ".config/gemini/oauth_creds.json"].map {
        URL.homeDirectory.appending(path: $0)
    }

    public init(credentialURLs: [URL] = GeminiLocalProvider.standardCredentialURLs,
                customPath: String = "", antigravityURL: URL = URL.homeDirectory.appending(path: ".gemini/antigravity"),
                keychain: KeychainStore? = KeychainStore()) {
        self.init(credentialURLs: credentialURLs, customPath: customPath, antigravityURL: antigravityURL,
                  keychain: keychain, http: .live)
    }

    init(credentialURLs: [URL], customPath: String = "", antigravityURL: URL, keychain: KeychainStore?, http: QuotaHTTP) {
        let override = nonempty(customPath).map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
        self.hasCustomPath = override != nil
        self.credentialURLs = override.map { [$0] } ?? credentialURLs
        self.antigravityURL = antigravityURL
        self.keychain = keychain
        self.http = http
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        var source = "~/.gemini 本地凭证"
        guard !Task.isCancelled else { return state(.error, QuotaHTTPError.cancelled.message, source) }
        refreshID &+= 1
        let id = refreshID
        var token: String?
        var credentialAccount: String?
        defer { if token == nil { cachedProject = nil } }
        for url in credentialURLs {
            let data: Data
            do { data = try readCredential(at: url) }
            catch {
                if error == .missing && !hasCustomPath { continue }
                return state(.error, error.message, hasCustomPath ? "自定义凭证文件" : source)
            }
            source = url.path.replacingOccurrences(of: URL.homeDirectory.path + "/", with: "~/")
            guard let json = try? jsonObject(data),
                  let access = nonempty(json["access_token"]) else {
                return state(.needsAuth, "凭证文件无法读取，请在设置中重新选择，或运行 gemini 登录。", source)
            }
            if let expiry = number(json["expiry_date"]) {
                let seconds = expiry > 100_000_000_000 ? expiry / 1000 : expiry
                if seconds <= Date.now.timeIntervalSince1970 {
                    return state(.needsAuth, "本机凭证已过期，请运行 gemini 更新登录状态，或在设置中重新导入凭证。", source)
                }
            }
            credentialAccount = nonempty(json["email"]) ?? nonempty(json["account"])
            token = access
            break
        }
        if token == nil {
            do {
                token = nonempty(try keychain?.readToken())
                if token != nil { source = "macOS 钥匙串" }
            } catch {
                let message = (error as? KeychainError)?.message ?? "无法读取钥匙串凭证。"
                return state(.error, message, "macOS 钥匙串")
            }
        }
        guard let token else {
            var directory: ObjCBool = false
            let detected = FileManager.default.fileExists(atPath: antigravityURL.path, isDirectory: &directory) && directory.boolValue
            let prefix = detected ? "检测到 ~/.gemini/antigravity，但还没有 Gemini CLI 登录凭证。" : "尚未找到本机 Gemini 登录凭证。"
            return state(.needsAuth, prefix + "请运行 gemini 登录，或在设置中导入 OAuth 凭证。Gemini 网页版可以直接使用 Google 登录同步。", source)
        }

        let key = SHA256.hash(data: Data(token.utf8))
        let tokenDigest = key.map { String(format: "%02x", $0) }.joined()
        if cachedProject?.key != key { cachedProject = nil }
        var project = cachedProject?.project
        var rediscovered = false
        do throws(QuotaHTTPError) {
            while true {
                if project == nil {
                    do {
                        let info = try await post("loadCodeAssist", token: token, body: [:])
                        let value = info["cloudaicompanionProject"]
                        project = nonempty(value) ?? nonempty((value as? JSONObject)?["id"])
                    } catch .server {
                        // A subset of accounts can query quota without project discovery.
                    }
                }
                guard id == refreshID else { throw QuotaHTTPError.cancelled }
                do throws(QuotaHTTPError) {
                    let quota = try await post("retrieveUserQuota", token: token, body: project.map { ["project": $0] } ?? [:])
                    guard id == refreshID else { throw QuotaHTTPError.cancelled }
                    if let project { cachedProject = (key, project) }
                    let accountIdentifier = credentialAccount.map { "account:\($0)" }
                        ?? project.map { "project:\($0)" }
                        ?? "token:\(tokenDigest)"
                    return parse(quota, source: source, accountLabel: credentialAccount, accountIdentifier: accountIdentifier)
                } catch {
                    guard id == refreshID, project != nil, case .status(let code) = error,
                          [400, 404, 410, 422].contains(code) else { throw error }
                    cachedProject = nil
                    guard !rediscovered else { throw error }
                    rediscovered = true
                    project = nil
                }
            }
        } catch {
            if id == refreshID, error == .unauthorized || error == .forbidden { cachedProject = nil }
            if error == .unauthorized {
                return state(.needsAuth, "Google 登录状态失效，请运行 gemini 登录后刷新。", source)
            }
            return state(.error, error.message, source)
        }
    }

    private func post(_ method: String, token: String, body: [String: String]) async throws(QuotaHTTPError) -> JSONObject {
        try await http.request(URL(string: "https://cloudcode-pa.googleapis.com/v1internal:\(method)")!, token: token, body: body)
    }

    private func state(_ status: ProviderAuthStatus, _ message: String, _ source: String) -> ProviderSnapshot {
        ProviderSnapshot(provider: kind, status: status, statusMessage: message, sourceDescription: source)
    }

    private func parse(_ json: JSONObject, source: String, accountLabel: String?, accountIdentifier: String?) -> ProviderSnapshot {
        var tiers: [String: QuotaWindow] = [:]
        var models: [ModelAvailability] = []
        var counts: [String: Int] = [:]
        for case let bucket as JSONObject in json["buckets"] as? [Any] ?? [] {
            guard let model = nonempty(bucket["modelId"]), let remaining = number(bucket["remainingFraction"]),
                  (0...1).contains(remaining) else { continue }
            let modelID = model.lowercased()
            let tier: String
            let label: String
            if modelID.contains("flash") { tier = "flash"; label = "Gemini Flash" }
            else if modelID.contains("pro") { tier = "pro"; label = "Gemini Pro" }
            else { tier = modelID; label = model }
            let reset = nonempty(bucket["resetTime"]).flatMap {
                (try? Date($0, strategy: .iso8601.time(includingFractionalSeconds: true))) ?? (try? Date($0, strategy: .iso8601))
            }
            let used = 100 * (1 - remaining)
            if used > (tiers[tier]?.usedPercent ?? -1) {
                tiers[tier] = QuotaWindow(id: tier, label: label, usedPercent: used, resetAt: reset, isLimitReached: remaining == 0)
            }
            let count = counts[model, default: 0]
            counts[model] = count + 1
            models.append(ModelAvailability(id: count == 0 ? model : "\(model)#\(count)", modelName: model,
                                            available: remaining > 0, availableAt: remaining == 0 ? reset : nil))
        }
        let windows = tiers.values.sorted { ($0.id == "pro" ? "" : $0.id) < ($1.id == "pro" ? "" : $1.id) }
        return ProviderSnapshot(provider: kind, accountLabel: accountLabel, accountIdentifier: accountIdentifier,
                                status: windows.isEmpty ? .degraded : .connected,
                                statusMessage: windows.isEmpty ? "Google 暂未返回可读的模型配额。" : nil,
                                sourceDescription: source, windows: windows, modelStatuses: models)
    }
}
