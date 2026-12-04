import Foundation

public struct AntigravityCLIOutput: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public actor AntigravityProvider: QuotaProvider {
    public nonisolated let kind = ProviderKind.antigravity
    public typealias CommandRunner = @Sendable (_ executableURL: URL, _ arguments: [String], _ environment: [String: String], _ timeoutSeconds: TimeInterval) async throws -> AntigravityCLIOutput

    private let customCLIPath: String
    private let searchPaths: [URL]
    private let environment: [String: String]
    private let runner: CommandRunner

    public static var standardCLIURLs: [URL] {
        [
            URL.homeDirectory.appending(path: ".local/bin/agy"),
            URL(filePath: "/opt/homebrew/bin/agy"),
            URL(filePath: "/usr/local/bin/agy"),
            URL(filePath: "/Applications/Antigravity.app/Contents/Resources/bin/agy")
        ]
    }

    public init(customCLIPath: String = "") {
        self.init(
            customCLIPath: customCLIPath,
            searchPaths: Self.standardCLIURLs,
            environment: ProcessInfo.processInfo.environment,
            runner: Self.liveRun
        )
    }

    init(
        customCLIPath: String,
        searchPaths: [URL],
        environment: [String: String],
        runner: @escaping CommandRunner
    ) {
        self.customCLIPath = customCLIPath
        self.searchPaths = searchPaths
        self.environment = environment
        self.runner = runner
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        guard let executableURL = resolveExecutableURL() else {
            return ProviderSnapshot(
                provider: kind,
                status: .needsAuth,
                statusMessage: "尚未检测到 Antigravity CLI（agy）。请运行官网安装脚本安装，或在偏好设置中指定 agy 路径。",
                sourceDescription: "~/.local/bin/agy"
            )
        }

        let shortPath = executableURL.path.replacingOccurrences(of: URL.homeDirectory.path + "/", with: "~/")
        let source = "Antigravity CLI (\(shortPath))"

        var childEnv = environment
        childEnv["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        if childEnv["HOME"] == nil || childEnv["HOME"]?.isEmpty == true {
            childEnv["HOME"] = URL.homeDirectory.path
        }
        let defaultPaths = [
            URL.homeDirectory.appending(path: ".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ]
        if let existing = childEnv["PATH"], !existing.isEmpty {
            childEnv["PATH"] = (defaultPaths + [existing]).joined(separator: ":")
        } else {
            childEnv["PATH"] = defaultPaths.joined(separator: ":")
        }

        do {
            let output = try await runner(
                executableURL,
                ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"],
                childEnv,
                35
            )
            if output.timedOut {
                return ProviderSnapshot(
                    provider: kind,
                    status: .error,
                    statusMessage: "查询 Antigravity 配额超时，请检查网络或稍后刷新。",
                    sourceDescription: source
                )
            }
            return AntigravityUsageParser.parse(
                stdout: output.stdout,
                stderr: output.stderr,
                exitCode: output.exitCode,
                sourceDescription: source
            )
        } catch is CancellationError {
            return ProviderSnapshot(
                provider: kind,
                status: .error,
                statusMessage: "刷新已取消。",
                sourceDescription: source
            )
        } catch {
            return ProviderSnapshot(
                provider: kind,
                status: .error,
                statusMessage: "无法启动 Antigravity CLI（agy），请检查安装路径与执行权限。",
                sourceDescription: source
            )
        }
    }

    private func resolveExecutableURL() -> URL? {
        let fm = FileManager.default
        if let override = nonempty(customCLIPath) {
            let expanded = (override as NSString).expandingTildeInPath
            let url = URL(filePath: expanded)
            return fm.isExecutableFile(atPath: url.path) ? url : nil
        }
        if let envPath = nonempty(environment["ANTIGRAVITY_CLI_PATH"]) {
            let expanded = (envPath as NSString).expandingTildeInPath
            let url = URL(filePath: expanded)
            return fm.isExecutableFile(atPath: url.path) ? url : nil
        }
        for url in searchPaths where fm.isExecutableFile(atPath: url.path) {
            return url
        }
        if let pathEnv = nonempty(environment["PATH"]) {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(filePath: String(dir)).appending(path: "agy")
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static let maxOutputBytes = 1_048_576

    private static func liveRun(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> AntigravityCLIOutput {
        let workDir = FileManager.default.temporaryDirectory.appending(path: "TokenBar-agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workDir

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe

        try process.run()
        try? stdinPipe.fileHandleForWriting.close()

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let readTask = Task.detached(priority: .utility) { () async -> (Data, Data) in
            async let outData = Task.detached(priority: .utility) {
                Self.readBounded(handle: outHandle, limit: Self.maxOutputBytes)
            }.value
            async let errData = Task.detached(priority: .utility) {
                Self.readBounded(handle: errHandle, limit: Self.maxOutputBytes)
            }.value
            return await (outData, errData)
        }

        let timedOutFlag = LockedFlag()
        let timeoutTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            if !Task.isCancelled && process.isRunning {
                timedOutFlag.set()
                process.terminate()
                try? await Task.sleep(for: .seconds(2))
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        let exitCode: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }

        timeoutTask.cancel()
        let (stdout, stderr) = await readTask.value
        if Task.isCancelled {
            throw CancellationError()
        }
        return AntigravityCLIOutput(
            exitCode: exitCode,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOutFlag.value
        )
    }

    private static func readBounded(handle: FileHandle, limit: Int) -> Data {
        var result = Data()
        while true {
            let chunk = (try? handle.read(upToCount: 16_384)) ?? Data()
            if chunk.isEmpty { break }
            if result.count < limit {
                let remaining = limit - result.count
                result.append(chunk.prefix(remaining))
            }
        }
        try? handle.close()
        return result
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

public enum AntigravityUsageParser {
    public static func parse(
        stdout: Data,
        stderr: Data = Data(),
        exitCode: Int32 = 0,
        sourceDescription: String = "Antigravity CLI",
        now: Date = .now
    ) -> ProviderSnapshot {
        let stderrText = String(data: stderr, encoding: .utf8) ?? ""
        let stdoutText = String(data: stdout, encoding: .utf8) ?? ""

        if let json = extractJSONObject(from: stdout) {
            return parseJSON(json, stderrText: stderrText, exitCode: exitCode, sourceDescription: sourceDescription, now: now)
        }

        let combined = (stderrText + "\n" + stdoutText).lowercased()
        if isAuthError(combined) {
            return ProviderSnapshot(
                provider: .antigravity,
                status: .needsAuth,
                statusMessage: "Antigravity 尚未登录或会话已失效，请在终端运行 agy 或打开 Antigravity.app 完成 Google 登录。",
                sourceDescription: sourceDescription,
                fetchedAt: now
            )
        }

        let message = exitCode == 0
            ? "未能解析 Antigravity 配额返回数据，请稍后刷新。"
            : "Antigravity CLI 返回异常，请确认已登录且网络正常后重试。"
        return ProviderSnapshot(
            provider: .antigravity,
            status: .error,
            statusMessage: message,
            sourceDescription: sourceDescription,
            fetchedAt: now
        )
    }

    private static func parseJSON(
        _ json: JSONObject,
        stderrText: String,
        exitCode: Int32,
        sourceDescription: String,
        now: Date
    ) -> ProviderSnapshot {
        let statusText = nonempty(json["status"])?.uppercased()
        let errorText = [
            nonempty(json["error"]),
            nonempty(json["message"]),
            nonempty(json["response"]),
            stderrText
        ].compactMap { $0 }.joined(separator: " ")

        if let statusText, statusText != "SUCCESS" {
            if isAuthError(errorText.lowercased()) {
                return ProviderSnapshot(
                    provider: .antigravity,
                    status: .needsAuth,
                    statusMessage: "Antigravity 尚未登录或会话已失效，请在终端运行 agy 或打开 Antigravity.app 完成 Google 登录。",
                    sourceDescription: sourceDescription,
                    fetchedAt: now
                )
            }
            return ProviderSnapshot(
                provider: .antigravity,
                status: .error,
                statusMessage: "Antigravity 暂未返回可用配额，请确认已登录后刷新。",
                sourceDescription: sourceDescription,
                fetchedAt: now
            )
        }

        guard let command = json["command"] as? JSONObject,
              let data = command["data"] as? JSONObject,
              let groups = data["groups"] as? [JSONObject] else {
            if exitCode != 0 || isAuthError(errorText.lowercased()) {
                return ProviderSnapshot(
                    provider: .antigravity,
                    status: isAuthError(errorText.lowercased()) ? .needsAuth : .error,
                    statusMessage: isAuthError(errorText.lowercased())
                        ? "Antigravity 需要重新登录，请运行 agy 或打开 Antigravity.app。"
                        : "未能从 Antigravity 获取配额数据，请稍后刷新。",
                    sourceDescription: sourceDescription,
                    fetchedAt: now
                )
            }
            return ProviderSnapshot(
                provider: .antigravity,
                status: .degraded,
                statusMessage: "Antigravity 暂未返回配额分组数据。",
                sourceDescription: sourceDescription,
                fetchedAt: now
            )
        }

        var windows: [QuotaWindow] = []
        var models: [ModelAvailability] = []
        var seenModels: Set<String> = []
        var hasFiveHour = false

        let sortedGroups = groups.sorted { lhs, rhs in
            groupOrder(nonempty(lhs["name"]) ?? "") < groupOrder(nonempty(rhs["name"]) ?? "")
        }

        for group in sortedGroups {
            let groupName = nonempty(group["name"]) ?? "模型配额"
            let shortGroup = displayGroupName(groupName)
            let rawBuckets = group["buckets"] as? [JSONObject] ?? []

            let sortedBuckets = rawBuckets.sorted { lhs, rhs in
                windowOrder(nonempty(lhs["window"]) ?? "") < windowOrder(nonempty(rhs["window"]) ?? "")
            }

            var groupExhausted = false
            var earliestExhaustedReset: Date?

            for (index, bucket) in sortedBuckets.enumerated() {
                guard let fraction = number(bucket["remaining_fraction"]) else { continue }
                let remaining = min(1, max(0, fraction))
                let used = 100 * (1 - remaining)
                let windowType = nonempty(bucket["window"])?.lowercased() ?? ""
                let bucketID = nonempty(bucket["id"]) ?? "\(shortGroup.lowercased())-\(windowType.isEmpty ? "\(index)" : windowType)"

                let duration: TimeInterval?
                let windowLabel: String
                switch windowType {
                case "5h", "five_hour", "fivehour":
                    duration = 18_000
                    windowLabel = "5 小时"
                    hasFiveHour = true
                case "weekly", "week", "7d":
                    duration = 604_800
                    windowLabel = "7 天"
                case "daily", "day", "24h":
                    duration = 86_400
                    windowLabel = "24 小时"
                default:
                    duration = nil
                    windowLabel = nonempty(bucket["name"]) ?? "周期"
                }

                let parsedReset = parseResetDate(nonempty(bucket["reset_time"]))
                let fallback: String? = parsedReset == nil ? (remaining >= 0.999 ? "未使用 · 满额" : "重置时间未知") : nil
                let isReached = remaining <= 0.0001
                if isReached {
                    groupExhausted = true
                    if let parsedReset {
                        if let existing = earliestExhaustedReset {
                            earliestExhaustedReset = min(existing, parsedReset)
                        } else {
                            earliestExhaustedReset = parsedReset
                        }
                    }
                }

                windows.append(QuotaWindow(
                    id: bucketID,
                    label: "\(shortGroup) · \(windowLabel)",
                    usedPercent: used,
                    windowDurationSeconds: duration,
                    resetAt: parsedReset,
                    resetTextFallback: fallback,
                    isLimitReached: isReached
                ))
            }

            if let desc = nonempty(group["description"]) {
                for modelName in extractModelNames(from: desc) where seenModels.insert(modelName).inserted {
                    models.append(ModelAvailability(
                        id: modelName,
                        modelName: modelName,
                        available: !groupExhausted,
                        availableAt: groupExhausted ? earliestExhaustedReset : nil
                    ))
                }
            }
        }

        let planTitle = hasFiveHour ? "反重力 · 5h / 周配额" : "反重力 · 周配额"
        return ProviderSnapshot(
            provider: .antigravity,
            planTitle: windows.isEmpty ? "反重力" : planTitle,
            status: windows.isEmpty ? .degraded : .connected,
            statusMessage: windows.isEmpty ? "Antigravity 暂未返回可读的模型配额。" : nil,
            sourceDescription: sourceDescription,
            windows: windows,
            modelStatuses: models,
            fetchedAt: now
        )
    }

    private static func extractJSONObject(from data: Data) -> JSONObject? {
        if let obj = try? jsonObject(data) {
            return obj
        }
        guard let text = String(data: data, encoding: .utf8),
              let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let slice = String(text[start...end])
        return try? jsonObject(Data(slice.utf8))
    }

    private static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let date = (try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(raw, strategy: .iso8601))
        guard let date, date.timeIntervalSince1970 > 1 else { return nil }
        return date
    }

    private static func displayGroupName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("claude") || lower.contains("gpt") { return "Claude / GPT" }
        return name
    }

    private static func groupOrder(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("gemini") { return 0 }
        if lower.contains("claude") || lower.contains("gpt") { return 1 }
        return 2
    }

    private static func windowOrder(_ window: String) -> Int {
        switch window.lowercased() {
        case "5h", "five_hour", "fivehour": return 0
        case "daily", "day", "24h": return 1
        case "weekly", "week", "7d": return 2
        default: return 3
        }
    }

    private static func extractModelNames(from description: String) -> [String] {
        guard let range = description.range(of: ":") else { return [] }
        let tail = description[range.upperBound...]
        return tail
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func isAuthError(_ lowercasedText: String) -> Bool {
        let needles = [
            "sign in", "login", "log in", "unauthenticated", "unauthorized",
            "not authenticated", "authenticate", "credentials", "401", "oauth"
        ]
        return needles.contains { lowercasedText.contains($0) }
    }
}
