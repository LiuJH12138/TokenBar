import Foundation

public struct ChatGPTProvider: QuotaProvider {
    public let kind = ProviderKind.chatgpt
    private let authURL: URL
    private let http: QuotaHTTP
    private let source = "~/.codex 本地登录态"

    public init(authURL: URL = URL.homeDirectory.appending(path: ".codex/auth.json")) {
        self.init(authURL: authURL, http: .live)
    }

    init(authURL: URL, http: QuotaHTTP) {
        self.authURL = authURL
        self.http = http
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        let login = ProviderSnapshot(provider: kind, status: .needsAuth, statusMessage: "请运行 codex login 登录 ChatGPT，然后刷新。",
                                     sourceDescription: source)
        let data: Data
        do { data = try readCredential(at: authURL) }
        catch {
            if error == .missing { return login }
            return ProviderSnapshot(provider: kind, status: .error, statusMessage: error.message, sourceDescription: source)
        }
        guard let auth = try? jsonObject(data), let tokens = auth["tokens"] as? JSONObject,
              let token = nonempty(tokens["access_token"]) else { return login }
        let authAccount = nonempty(tokens["account_id"])
        do {
            let json = try await http.request(URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
                                              token: token, account: authAccount)
            return snapshot(json, authAccountID: authAccount, now: .now)
        } catch {
            if error == .unauthorized { return login }
            return ProviderSnapshot(provider: kind, status: .error, statusMessage: error.message, sourceDescription: source)
        }
    }

    private func snapshot(_ json: JSONObject, authAccountID: String?, now: Date) -> ProviderSnapshot {
        var windows: [QuotaWindow] = []
        func date(_ seconds: Double?) -> Date? {
            guard let seconds, (0...Date.distantFuture.timeIntervalSince1970).contains(seconds) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }

        func blocked(_ data: JSONObject) -> Bool {
            data["limit_reached"] as? Bool == true || data["allowed"] as? Bool == false
        }

        var seen: Set<String> = []
        func addLimits(_ container: JSONObject, prefix: String, title: String? = nil) {
            let limits = container["rate_limit"] as? JSONObject ?? container
            let candidates = ["primary", "secondary"].compactMap { slot -> (id: String, data: JSONObject, used: Double)? in
                guard let window = limits["\(slot)_window"] as? JSONObject, let used = number(window["used_percent"]),
                      (-0.000001...100.000001).contains(used) else { return nil }
                let id = prefix == "code_review." && slot == "primary" ? "code_review" : prefix + slot
                return (id, window, min(100, max(0, used)))
            }
            // Group-level denial applies to the tightest valid window.
            let denied = blocked(container) || blocked(limits)
            let limitingID = denied ? candidates.max { $0.used < $1.used }?.id : nil
            for (id, data, used) in candidates where seen.insert(id).inserted {
                let duration = number(data["limit_window_seconds"]).flatMap { $0 > 0 ? $0 : nil }
                let relativeReset = number(data["reset_after_seconds"]).flatMap { seconds -> Date? in
                    guard (0...Date.distantFuture.timeIntervalSince(now)).contains(seconds) else { return nil }
                    return now.addingTimeInterval(seconds)
                }
                let reset = date(number(data["reset_at"])) ?? relativeReset
                let period = windowLabel(duration)
                let label = title.map { period.isEmpty ? $0 : "\($0) · \(period)" } ?? (period.isEmpty ? "使用额度" : period)
                windows.append(QuotaWindow(id: id, label: label, usedPercent: used, windowDurationSeconds: duration,
                                           resetAt: reset, isLimitReached: used >= 100 || id == limitingID || blocked(data)))
            }
        }

        if let limits = json["rate_limit"] as? JSONObject { addLimits(limits, prefix: "") }
        for case let item as JSONObject in json["additional_rate_limits"] as? [Any] ?? [] {
            guard let name = nonempty(item["id"]) ?? nonempty(item["limit_name"]) ?? nonempty(item["title"]) else { continue }
            addLimits(item, prefix: "additional.\(name).", title: nonempty(item["title"]) ?? name)
        }
        if let review = json["code_review_rate_limit"] as? JSONObject {
            addLimits(review, prefix: "code_review.", title: "代码审查")
        }

        let usage = json["model_usage"] as? JSONObject ?? [:]
        let models = usage.keys.sorted().compactMap { key -> ModelAvailability? in
            guard let model = usage[key] as? JSONObject, let available = model["available"] as? Bool else { return nil }
            return ModelAvailability(id: key, modelName: key, available: available,
                                     availableAt: date(number(model["available_at"])))
        }
        let balance = (json["credits"] as? JSONObject)?["balance"]
        let creditBalance = nonempty(balance) ?? number(balance).map { NSNumber(value: $0).stringValue }
        let plan = nonempty(json["plan_type"]).map { "ChatGPT " + $0.replacingOccurrences(of: "_", with: " ").capitalized }
        let email = nonempty(json["email"])
        let accountIdentifier = authAccountID ?? nonempty(json["account_id"]) ?? email
        return ProviderSnapshot(provider: kind, accountLabel: email, accountIdentifier: accountIdentifier, planTitle: plan,
                                status: windows.isEmpty ? .degraded : .connected,
                                statusMessage: windows.isEmpty ? "已连接，服务暂未返回可读的配额窗口。" : nil,
                                sourceDescription: source, windows: windows, modelStatuses: models, fetchedAt: now,
                                creditBalance: creditBalance)
    }

    private func windowLabel(_ duration: Double?) -> String {
        guard let duration, duration > 0 else { return "" }
        let hours = duration / 3600
        if hours > 24 && hours.truncatingRemainder(dividingBy: 24) == 0 {
            return "\((hours / 24).formatted(.number.locale(Locale(identifier: "zh_CN")))) 天配额"
        }
        if hours < 1 { return "\((duration / 60).formatted()) 分钟窗口" }
        return "\(hours.formatted()) 小时窗口"
    }
}
