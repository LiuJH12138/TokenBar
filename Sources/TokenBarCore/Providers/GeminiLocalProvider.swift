import Foundation

public actor GeminiLocalProvider: QuotaProvider {
    public nonisolated let kind = ProviderKind.geminiLocal
    private let credentialURLs: [URL]
    private let antigravityURL: URL
    private let keychain: KeychainStore?
    private let http: QuotaHTTP
    private var cachedProject: (token: String, project: String)?

    public static let standardCredentialURLs = [".gemini/oauth_creds.json", ".config/gemini/oauth_creds.json"].map {
        URL.homeDirectory.appending(path: $0)
    }

    public init(credentialURLs: [URL] = GeminiLocalProvider.standardCredentialURLs,
                customPath: String = "", antigravityURL: URL = URL.homeDirectory.appending(path: ".gemini/antigravity"),
                keychain: KeychainStore? = KeychainStore()) {
        let override = nonempty(customPath).map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
        self.init(credentialURLs: override.map { [$0] } ?? credentialURLs, antigravityURL: antigravityURL,
                  keychain: keychain, http: .live)
    }

    init(credentialURLs: [URL], antigravityURL: URL, keychain: KeychainStore?, http: QuotaHTTP) {
        self.credentialURLs = credentialURLs
        self.antigravityURL = antigravityURL
        self.keychain = keychain
        self.http = http
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        var source = "~/.gemini 本地凭证"
        var token: String?
        for url in credentialURLs where FileManager.default.fileExists(atPath: url.path) {
            source = url.path.replacingOccurrences(of: URL.homeDirectory.path + "/", with: "~/")
            guard let data = try? Data(contentsOf: url), let json = try? jsonObject(data),
                  let access = nonempty(json["access_token"]) else {
                return state(.needsAuth, "凭证文件无法读取，请在设置中重新选择，或运行 gemini 登录。", source)
            }
            if let expiry = number(json["expiry_date"]) {
                let seconds = expiry > 100_000_000_000 ? expiry / 1000 : expiry
                if seconds <= Date.now.timeIntervalSince1970 {
                    return state(.needsAuth, "本机凭证已过期，请运行 gemini 更新登录状态，或在设置中重新导入凭证。", source)
                }
            }
            token = access
            break
        }
        if token == nil {
            do {
                token = nonempty(try keychain?.readToken())
                if token != nil { source = "macOS 钥匙串" }
            } catch {
                return state(.error, "无法读取钥匙串，请解锁后刷新。", "macOS 钥匙串")
            }
        }
        guard let token else {
            var directory: ObjCBool = false
            let detected = FileManager.default.fileExists(atPath: antigravityURL.path, isDirectory: &directory) && directory.boolValue
            let prefix = detected ? "检测到 ~/.gemini/antigravity，但还没有 Gemini CLI 登录凭证。" : "尚未找到本机 Gemini 登录凭证。"
            return state(.needsAuth, prefix + "请运行 gemini 登录，或在设置中导入 OAuth 凭证。Gemini 网页版可以直接使用 Google 登录同步。", source)
        }

        do {
            var project = cachedProject?.token == token ? cachedProject?.project : nil
            if project == nil {
                // Some accounts support quota retrieval without project discovery.
                if let info = try? await post("loadCodeAssist", token: token, body: [:]) {
                    let projectInfo = info["cloudaicompanionProject"]
                    project = nonempty(projectInfo) ?? nonempty((projectInfo as? JSONObject)?["id"])
                    if let project { cachedProject = (token, project) }
                }
            }
            let quota = try await post("retrieveUserQuota", token: token, body: project.map { ["project": $0] } ?? [:])
            return parse(quota, source: source)
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            return state(.needsAuth, "Google 登录状态失效或没有配额访问权限，请运行 gemini 登录后刷新。", source)
        } catch {
            return state(.error, "暂时无法连接 Google 配额服务，请稍后刷新。", source)
        }
    }

    private func post(_ method: String, token: String, body: [String: String]) async throws -> JSONObject {
        try await http.request(URL(string: "https://cloudcode-pa.googleapis.com/v1internal:\(method)")!, token: token, body: body)
    }

    private func state(_ status: ProviderAuthStatus, _ message: String, _ source: String) -> ProviderSnapshot {
        ProviderSnapshot(provider: kind, status: status, statusMessage: message, sourceDescription: source)
    }

    private func parse(_ json: JSONObject, source: String) -> ProviderSnapshot {
        var tiers: [String: QuotaWindow] = [:]
        var models: [ModelAvailability] = []
        var counts: [String: Int] = [:]
        for bucket in json["buckets"] as? [JSONObject] ?? [] {
            guard let model = nonempty(bucket["modelId"]), let fraction = number(bucket["remainingFraction"]) else { continue }
            let remaining = min(1, max(0, fraction))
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
        return ProviderSnapshot(provider: kind, status: windows.isEmpty ? .degraded : .connected,
                                statusMessage: windows.isEmpty ? "Google 暂未返回可读的模型配额。" : nil,
                                sourceDescription: source, windows: windows, modelStatuses: models)
    }
}
