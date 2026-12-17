import Darwin
import Foundation
import Synchronization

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
        let paths = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        let override = nonempty(environment["ANTIGRAVITY_CLI_PATH"]).map { URL(filePath: $0) }
        self.searchPaths = [override].compactMap { $0 } + searchPaths + paths.map { URL(filePath: $0).appending(path: "agy") }

        let allowed: Set<String> = [
            "HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"
        ]
        var child = environment.filter { allowed.contains($0.key) || $0.key.hasPrefix("LC_") }
        child["HOME"] = nonempty(child["HOME"]) ?? URL.homeDirectory.path
        child["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        let defaults = [URL.homeDirectory.appending(path: ".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        child["PATH"] = (defaults + paths).joined(separator: ":")
        self.environment = child
        self.runner = runner
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        guard !Task.isCancelled else {
            return ProviderSnapshot(provider: kind, status: .error, statusMessage: "刷新已取消。", sourceDescription: "Antigravity CLI")
        }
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

        do {
            try Task.checkCancellation()
            let output = try await runner(
                executableURL,
                ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"],
                environment,
                35
            )
            try Task.checkCancellation()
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
        func executable(_ url: URL) -> URL? {
            guard url.isFileURL, url.relativePath.hasPrefix("/") else { return nil }
            let target = url.resolvingSymlinksInPath()
            let fm = FileManager.default
            guard let attributes = try? fm.attributesOfItem(atPath: target.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  fm.isExecutableFile(atPath: target.path) else { return nil }
            return target
        }
        if let override = nonempty(customCLIPath) {
            return executable(URL(filePath: (override as NSString).expandingTildeInPath))
        }
        return searchPaths.lazy.compactMap(executable).first
    }

    static func liveRun(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> AntigravityCLIOutput {
        try Task.checkCancellation()
        let cancelled = Mutex(false)
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        let output: AntigravityCLIOutput = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue(label: "com.tokenbar.agy.io", qos: .utility).async {
                    continuation.resume(with: Result {
                        try CLIProcess.run(executableURL, arguments, environment, deadline: deadline,
                                           isCancelled: { cancelled.withLock { $0 } })
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return output
    }
}

// One queue owns both pipes and the child. Never reap the leader while a pipe is
// open: its PID also identifies the group we may still need to terminate.
private enum CLIProcess {
    static func run(_ executable: URL, _ arguments: [String], _ environment: [String: String],
                    deadline: ContinuousClock.Instant, isCancelled: () -> Bool) throws -> AntigravityCLIOutput {
        guard !isCancelled() else { throw CancellationError() }
        let workDir = FileManager.default.temporaryDirectory.appending(path: "TokenBar-agy-\(UUID())")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workDir) }

        let pipes = [Pipe(), Pipe()]
        let readers = pipes.map(\.fileHandleForReading)
        let writers = pipes.map(\.fileHandleForWriting)
        defer {
            for handle in readers + writers { try? handle.close() }
        }
        var descriptors = try readers.map { handle in
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
            return pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        }
        guard !isCancelled() else { throw CancellationError() }
        let pid = try spawn(executable.path, arguments, environment, workDir.path, writers)
        for handle in writers { try? handle.close() }

        var streams = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var status: Int32 = 0
        var killAt: ContinuousClock.Instant?
        var ioError = false
        while true {
            let now = ContinuousClock.now
            if killAt == nil && (isCancelled() || now >= deadline || ioError) {
                if kill(-pid, SIGTERM) == -1 { kill(pid, SIGTERM) }
                killAt = now + .milliseconds(200)
            }
            if let killAt, now >= killAt {
                if kill(-pid, SIGKILL) == -1 { kill(pid, SIGKILL) }
                // Even a writer that left the group cannot extend the deadline.
                for handle in readers { try? handle.close() }
                status = reapAfterKill(pid)
                if ioError { throw POSIXError(.EIO) }
                break
            }
            if killAt == nil && descriptors.allSatisfy({ $0.fd < 0 }) {
                let exited = waitpid(pid, &status, WNOHANG)
                if exited == pid { break }
                if exited < 0 && errno != EINTR { throw POSIXError(.ECHILD) }
            }

            let ready = poll(&descriptors, nfds_t(descriptors.count), 20)
            if ready < 0 && errno != EINTR { ioError = true }
            guard ready > 0 else { continue }
            // At most one chunk per stream per turn, even for a continuous writer.
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = Darwin.read(descriptors[index].fd, &buffer, buffer.count)
                if count > 0 {
                    let room = 1_048_576 - streams[index].count
                    if room > 0 { streams[index].append(contentsOf: buffer.prefix(min(count, room))) }
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    if count < 0 { ioError = true }
                    descriptors[index].fd = -1
                }
            }
        }
        let signal = status & 0x7f
        let exitCode = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return AntigravityCLIOutput(exitCode: exitCode, stdout: streams[0], stderr: streams[1], timedOut: killAt != nil)
    }

    private static func reapAfterKill(_ pid: pid_t) -> Int32 {
        let deadline = ContinuousClock.now + .milliseconds(100)
        var status: Int32 = 0
        repeat {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { return status }
            if result < 0 && errno != EINTR { return SIGKILL }
            usleep(2_000)
        } while ContinuousClock.now < deadline

        // A task stuck in kernel I/O can delay delivery of SIGKILL. Keep the
        // reaping obligation off the refresh path in that exceptional case.
        DispatchQueue.global(qos: .utility).async {
            var finalStatus: Int32 = 0
            while waitpid(pid, &finalStatus, 0) == -1 && errno == EINTR {}
        }
        return SIGKILL
    }

    private static func spawn(_ path: String, _ arguments: [String], _ environment: [String: String],
                              _ directory: String, _ writers: [FileHandle]) throws -> pid_t {
        func check(_ code: Int32) throws {
            if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        // Dispatch workers block SIGTERM. The CLI must be able to handle it
        // during the grace period, independently of the app's signal policy.
        var mask = sigset_t()
        var defaults = sigset_t()
        sigaddset(&defaults, SIGTERM)
        sigaddset(&defaults, SIGPIPE)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, writers[0].fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, writers[1].fileDescriptor, STDERR_FILENO))
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, directory))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, directory))
        }
        #else
        try check(posix_spawn_file_actions_addchdir_np(&actions, directory))
        #endif

        var argv = ([path] + arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (argv + envp).forEach { free($0) } }
        guard !argv.contains(nil), !envp.contains(nil) else { throw POSIXError(.ENOMEM) }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawn(&pid, path, &actions, &attributes, &argv, &envp))
        return pid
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
        let json = extractUsage(from: stdout)
        let command = json?["command"] as? JSONObject
        let data = command?["data"] as? JSONObject
        let status = nonempty(json?["status"])?.uppercased()
        guard exitCode == 0, status == nil || status == "SUCCESS",
              let groups = data?["groups"] as? [Any] else {
            let auth = isAuthError(stderr) || isAuthError(stdout)
            let missing = exitCode == 0 && json != nil && (status == nil || status == "SUCCESS")
            let message = auth ? "Antigravity 需要重新登录，请运行 agy 或打开 Antigravity.app。"
                : missing ? "Antigravity 暂未返回配额分组数据。"
                : "未能从 Antigravity 获取配额数据，请检查 CLI 与网络后重试。"
            return ProviderSnapshot(provider: .antigravity, status: auth ? .needsAuth : missing ? .degraded : .error,
                                    statusMessage: message, sourceDescription: sourceDescription, fetchedAt: now)
        }

        var windows: [QuotaWindow] = []
        var models: [ModelAvailability] = []
        var seenModels: Set<String> = []
        var ids: Set<String> = []
        var nextSuffix: [String: Int] = [:]
        var periods: Set<String> = []
        let sortedGroups = groups.compactMap { $0 as? JSONObject }.sorted { lhs, rhs in
            groupOrder(nonempty(lhs["name"]) ?? "") < groupOrder(nonempty(rhs["name"]) ?? "")
        }
        for group in sortedGroups {
            let name = nonempty(group["name"]) ?? "模型配额"
            let shortGroup = displayGroupName(name)
            let groupID = nonempty(group["id"]) ?? nonempty(group["group_id"]) ?? stableGroupID(name)
            let buckets = (group["buckets"] as? [Any] ?? []).compactMap { $0 as? JSONObject }.sorted { lhs, rhs in
                windowOrder(nonempty(lhs["window"]) ?? "") < windowOrder(nonempty(rhs["window"]) ?? "")
            }
            let firstWindow = windows.count
            var exhausted = false
            var unknownReset = false
            var latestReset: Date?
            for bucket in buckets {
                guard let remaining = number(bucket["remaining_fraction"]), (0...1).contains(remaining) else { continue }
                let windowType = nonempty(bucket["window"])?.lowercased() ?? "period"
                let (period, label, duration): (String, String, TimeInterval?)
                switch windowOrder(windowType) {
                case 0: (period, label, duration) = ("5h", "5 小时", 18_000)
                case 1: (period, label, duration) = ("daily", "24 小时", 86_400)
                case 2: (period, label, duration) = ("weekly", "7 天", 604_800)
                default: (period, label, duration) = (windowType, nonempty(bucket["name"]) ?? "周期", nil)
                }
                periods.insert(period)
                let base = "\(groupID)-\(period)"
                var id = base
                while !ids.insert(id).inserted {
                    let suffix = nextSuffix[base, default: 2]
                    id = "\(base)#\(suffix)"
                    nextSuffix[base] = suffix + 1
                }
                let reset = parseResetDate(nonempty(bucket["reset_time"]))
                let fallback = remaining >= 0.999 ? "未使用 · 满额" : "重置时间未知"
                let reached = remaining <= 0.0001
                if reached {
                    exhausted = true
                    if let reset { latestReset = max(latestReset ?? reset, reset) }
                    else { unknownReset = true }
                }
                windows.append(QuotaWindow(id: id,
                                           label: "\(shortGroup) · \(label)", usedPercent: 100 * (1 - remaining),
                                           windowDurationSeconds: duration, resetAt: reset,
                                           resetTextFallback: reset == nil ? fallback : nil, isLimitReached: reached,
                                           poolID: groupID))
            }

            if windows.count > firstWindow, let description = nonempty(group["description"]) {
                for model in extractModelNames(from: description) where seenModels.insert(model).inserted {
                    models.append(ModelAvailability(id: model, modelName: model, available: !exhausted,
                                                    availableAt: unknownReset ? nil : latestReset))
                }
            }
        }

        let labels = [("5h", "5h"), ("daily", "24h"), ("weekly", "周")].compactMap { periods.contains($0.0) ? $0.1 : nil }
        let suffix = labels.last == "周" ? "配额" : " 配额"
        let plan = labels.isEmpty ? "反重力" : "反重力 · " + labels.joined(separator: " / ") + suffix
        let email = nonempty(data?["email"]) ?? nonempty(data?["user_email"]) ?? nonempty(json?["email"])
        let accountIdentifier = nonempty(data?["account_id"]) ?? nonempty(json?["account_id"]) ?? email
        return ProviderSnapshot(provider: .antigravity, accountLabel: email, accountIdentifier: accountIdentifier,
                                planTitle: plan, status: windows.isEmpty ? .degraded : .connected,
                                statusMessage: windows.isEmpty ? "Antigravity 暂未返回可读的模型配额。" : nil,
                                sourceDescription: sourceDescription, windows: windows, modelStatuses: models, fetchedAt: now)
    }

    // Scan bytes so non-UTF8 log noise and braces in escaped strings cannot
    // corrupt the bounds of a JSON object. Decode only complete candidates.
    private static func extractUsage(from data: Data) -> JSONObject? {
        var start = data.startIndex
        var depth = 0
        var previous: UInt8 = 0
        var quoted = false
        var escaped = false
        var fallback: JSONObject?
        for index in data.indices {
            let byte = data[index]
            if quoted {
                if byte == 10 || byte == 13 {
                    // Literal newlines are illegal inside a JSON string.
                    depth = 0
                    quoted = false
                    escaped = false
                } else if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
                continue
            }
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 { continue }
            defer { previous = byte }
            switch byte {
            case UInt8(ascii: "\"") where depth > 0: quoted = true
            case UInt8(ascii: "{"):
                // A nested object can only follow a colon, array opener or comma.
                // Otherwise abandon a truncated log prefix and restart here.
                let nested = previous == UInt8(ascii: ":") || previous == UInt8(ascii: "[") || previous == UInt8(ascii: ",")
                if depth == 0 || !nested {
                    start = index
                    depth = 0
                }
                depth += 1
            case UInt8(ascii: "}") where depth > 0:
                depth -= 1
                guard depth == 0, let object = try? jsonObject(data[start...index]) else { continue }
                let command = object["command"] as? JSONObject
                if let name = nonempty(command?["name"]), !["usage", "/usage"].contains(name.lowercased()) { continue }
                if let payload = command?["data"] as? JSONObject, payload["groups"] is [Any] { return object }
                if command != nil || object["status"] != nil { fallback = object }
            default: break
            }
        }
        return fallback
    }

    private static func stableGroupID(_ name: String) -> String {
        switch name.lowercased() {
        case "gemini", "gemini models": "gemini"
        case "claude and gpt models", "claude / gpt", "3p": "3p"
        default: name.lowercased()
        }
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

    private static let authPattern = try! NSRegularExpression(
        pattern: #"\b(?:unauthenticated|unauthorized|not (?:authenticated|logged in|signed in)|(?:please|must|need to) (?:sign in|log ?in|authenticate)|(?:sign[- ]?in|log[- ]?in|authentication|oauth) (?:required|failed|expired)|(?:invalid|expired|missing) (?:credentials|token)|(?:credentials|token|session) (?:are |has |is )?(?:expired|invalid|missing)|(?:http(?:/[0-9.]{1,5})?|status(?: code)?|error)[:= ]{1,5}401)\b"#,
        options: .caseInsensitive
    )

    private static func isAuthError(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        return authPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
