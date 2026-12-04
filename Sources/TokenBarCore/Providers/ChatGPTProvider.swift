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
        guard let data = try? Data(contentsOf: authURL), let auth = try? jsonObject(data),
              let tokens = auth["tokens"] as? JSONObject, let token = nonempty(tokens["access_token"]) else { return login }
        do {
            let json = try await http.request(URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
                                              token: token, account: nonempty(tokens["account_id"]))
            return snapshot(json, now: .now)
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            return login
        } catch {
            return ProviderSnapshot(provider: kind, status: .error, statusMessage: "暂时无法读取 ChatGPT 额度，请稍后刷新。",
                                    sourceDescription: source)
        }
    }

    private func snapshot(_ json: JSONObject, now: Date) -> ProviderSnapshot {
        let limits = json["rate_limit"] as? JSONObject ?? [:]
        var windows: [QuotaWindow] = []
        func date(_ seconds: Double?) -> Date? {
            guard let seconds, (0...Date.distantFuture.timeIntervalSince1970).contains(seconds) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }

        func addWindow(_ data: Any?, id: String, title: String? = nil, blocked: Bool = false) {
            guard let object = data as? JSONObject, let used = number(object["used_percent"]),
                  !windows.contains(where: { $0.id == id }) else { return }
            let duration = number(object["limit_window_seconds"])
            let relativeReset = number(object["reset_after_seconds"]).flatMap { seconds -> Date? in
                guard (0...Date.distantFuture.timeIntervalSince(now)).contains(seconds) else { return nil }
                return now.addingTimeInterval(seconds)
            }
            let reset = date(number(object["reset_at"])) ?? relativeReset
            let period = windowLabel(duration)
            let label = title.map { period.isEmpty ? $0 : "\($0) · \(period)" } ?? (period.isEmpty ? "使用额度" : period)
            windows.append(QuotaWindow(id: id, label: label, usedPercent: used, windowDurationSeconds: duration,
                                       resetAt: reset, isLimitReached: used >= 100 || blocked))
        }

        let base = ["primary", "secondary"]
        let blocked = limits["limit_reached"] as? Bool == true || limits["allowed"] as? Bool == false
        let limitingID = base.max {
            let left = limits["\($0)_window"] as? JSONObject
            let right = limits["\($1)_window"] as? JSONObject
            return (number(left?["used_percent"]) ?? -1) < (number(right?["used_percent"]) ?? -1)
        }
        for id in base {
            addWindow(limits["\(id)_window"], id: id, blocked: blocked && id == limitingID)
        }
        for item in json["additional_rate_limits"] as? [JSONObject] ?? [] {
            guard let name = nonempty(item["id"]) ?? nonempty(item["limit_name"]) ?? nonempty(item["title"]) else { continue }
            let data = item["rate_limit"] as? JSONObject ?? item
            for id in base {
                addWindow(data["\(id)_window"], id: "additional.\(name).\(id)", title: nonempty(item["title"]) ?? name)
            }
        }
        let review = json["code_review_rate_limit"] as? JSONObject
        addWindow(review?["primary_window"], id: "code_review", title: "代码审查")

        let usage = json["model_usage"] as? JSONObject ?? [:]
        let models = usage.keys.sorted().compactMap { key -> ModelAvailability? in
            guard let model = usage[key] as? JSONObject, let available = model["available"] as? Bool else { return nil }
            return ModelAvailability(id: key, modelName: key, available: available,
                                     availableAt: date(number(model["available_at"])))
        }
        let balance = (json["credits"] as? JSONObject)?["balance"]
        let creditBalance = nonempty(balance) ?? number(balance).map { NSNumber(value: $0).stringValue }
        let plan = nonempty(json["plan_type"]).map { "ChatGPT " + $0.replacingOccurrences(of: "_", with: " ").capitalized }
        return ProviderSnapshot(provider: kind, accountLabel: nonempty(json["email"]), planTitle: plan,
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
